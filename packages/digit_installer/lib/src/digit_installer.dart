import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:digit_downloader/digit_downloader.dart' as downloads;

import 'models/install_mode.dart';
import 'models/installer_config.dart';
import 'models/package_identity.dart';
import 'models/update_manifest.dart';
import 'platform_interface/digit_installer_platform.dart';
import 'state/install_progress_event.dart';
import 'state/silent_install_eligibility.dart';
import 'state/update_failure.dart';
import 'state/update_state.dart';

/// Self-hosted APK auto-updater: checks a manifest, downloads and verifies
/// the update, then installs it — without any dependency on Google Play
/// Store or Play Services.
///
/// Drive it via [updates] (a broadcast `Stream<UpdateState>`) and the
/// imperative methods below; every method emits into that same stream
/// rather than returning results directly, so a single `StreamBuilder`
/// can render the whole lifecycle with an exhaustive `switch`.
class DigitInstaller {
  DigitInstaller(this.config, {downloads.Downloader? downloader, http.Client? httpClient})
    : _downloader = downloader ?? downloads.DigitDownloader(),
      _httpClient = httpClient ?? http.Client();

  final DigitInstallerConfig config;
  final downloads.Downloader _downloader;
  final http.Client _httpClient;
  // sync: true so a listener has already observed an emitted state by the
  // time the method that emitted it (e.g. checkForUpdate()) finishes
  // awaiting — otherwise the default async broadcast dispatch can resolve
  // the caller's await before the corresponding stream event is delivered.
  final _stateController = StreamController<UpdateState>.broadcast(sync: true);

  UpdateManifest? _lastManifest;
  String? _lastFilePath;

  /// Counts the releases that [adopt] brought, so a running [download] sees
  /// that its own is no longer the one on screen.
  int _releases = 0;

  /// Counts the [download] calls; [_cancelledDownload] is the number of the
  /// call that [cancelDownload] stopped last.
  int _downloads = 0;
  int? _cancelledDownload;

  /// The newest [download] call that listens to the downloader.
  int? _reporting;

  /// The running [install]'s events, and the end of that [install] call.
  StreamSubscription<InstallProgressEvent>? _installEvents;
  Completer<void>? _installDone;

  /// The install session that waits for the user on Android's screen.
  int? _waitingSessionId;
  double _installFraction = 0;

  Stream<UpdateState> get updates => _stateController.stream;

  UpdateManifest? get lastManifest => _lastManifest;

  /// Path of the downloaded (and, once past [UpdateVerified], checksum- and
  /// signature-verified) update file. Set once [download] reaches
  /// [UpdateVerified]/[UpdateInstalled]; hosts that want to delete it after
  /// a successful install — it isn't cleaned up automatically — can do so
  /// via this path.
  String? get lastFilePath => _lastFilePath;

  /// The download task (and file name) for [manifest]'s update file.
  static String taskIdFor(UpdateManifest manifest) => '$taskIdPrefix${manifest.versionCode}.${manifest.sha256}';

  /// Start of every update file name this package downloads.
  static const taskIdPrefix = 'digit_installer.';

  String _taskIdFor(UpdateManifest manifest) => taskIdFor(manifest);

  /// Makes [manifest] the update that [download] and [install] act on. A
  /// file verified for another release is forgotten, also one whose download
  /// still runs, so [install] can never put an old file in under a new
  /// release's name.
  void adopt(UpdateManifest manifest) {
    final previous = _lastManifest;
    if (previous == null || _taskIdFor(previous) != _taskIdFor(manifest)) {
      _lastFilePath = null;
      _releases++;
    }
    _lastManifest = manifest;
  }

  /// Whether [manifest]'s update file is already downloaded and
  /// checksum-verified at its expected destination — e.g. left over from a
  /// previous [download] that was never followed by [install]. Hosts can
  /// check this after [UpdateAvailable] to offer an "Install" affordance
  /// instead of "Download": calling [download] in that case still runs (to
  /// populate [lastFilePath] and reach [UpdateVerified]) but skips the
  /// network transfer entirely, since [downloads.Downloader] implementations
  /// are expected to detect the same match and short-circuit.
  Future<bool> isDownloaded(UpdateManifest manifest) {
    return _downloader.isComplete(
      downloads.DownloadRequest(url: manifest.downloadUrl, taskId: _taskIdFor(manifest), expectedSha256: manifest.sha256),
    );
  }

  Future<void> checkForUpdate({required int currentVersionCode, required String currentVersion}) async {
    _emit(const UpdateChecking());
    final result = await fetchLatest(currentVersionCode: currentVersionCode, currentVersion: currentVersion);
    // Only an accepted manifest can be downloaded.
    if (result is UpdateAvailable) adopt(result.manifest);
    _emit(result);
  }

  /// Fetches the manifest and says what it offers — [UpdateAvailable],
  /// [UpdateUpToDate] or [UpdateFailed] — without emitting anything or
  /// changing what [download] and [install] act on. A host that must decide
  /// before acting (is it still the release on screen?) calls this, then
  /// [adopt]. Gives up after [DigitInstallerConfig.checkTimeout]. When no
  /// release is published, it is a [NetworkFailure] with status 404.
  Future<UpdateState> fetchLatest({required int currentVersionCode, required String currentVersion}) async {
    try {
      final loader = config.manifestLoader;
      final record = await (loader == null ? _getManifest() : loader(_httpClient).timeout(config.checkTimeout));
      if (record == null) return const UpdateFailed(NetworkFailure('No release is published', null, 404));
      final manifest = _read(() => UpdateManifest.fromJson(record));

      // Before the version: an older release of another server says nothing
      // about this app, so it must not read as "up to date".
      final mismatch = targetMismatch(
        expectedBaseUrl: config.expectedBaseUrl,
        expectedTenantId: config.expectedTenantId,
        baseUrl: manifest.baseUrl,
        tenantId: manifest.tenantId,
      );
      if (mismatch != null) return UpdateFailed(mismatch);
      if (manifest.versionCode <= currentVersionCode) return UpdateUpToDate(currentVersion);
      return UpdateAvailable(manifest);
    } catch (e, st) {
      return UpdateFailed(_mapNetworkError(e, st));
    }
  }

  Future<Map<String, dynamic>> _getManifest() async {
    final headers = await config.headersBuilder?.call() ?? <String, String>{};
    final response = await _httpClient.get(config.manifestUrl!, headers: headers).timeout(config.checkTimeout);
    if (response.statusCode != 200) {
      throw NetworkFailure('Unexpected status ${response.statusCode} fetching manifest', null, response.statusCode);
    }
    return _read(() => jsonDecode(response.body) as Map<String, dynamic>);
  }

  static T _read<T>(T Function() read) {
    try {
      return read();
    } catch (e) {
      throw ManifestParseFailure(_textOf(e));
    }
  }

  /// Downloads and verifies the adopted release. Emits [UpdateInitializing]
  /// at once. From then on it always ends in a state, never in an exception.
  Future<void> download() async {
    final manifest = _lastManifest;
    if (manifest == null) {
      _emit(const UpdateFailed(UnknownFailure('download() called before an update was available')));
      return;
    }
    if (kIsWeb) {
      _emit(const UpdateFailed(UnsupportedPlatform(platform: 'web', operation: 'download')));
      return;
    }

    // A file verified for an earlier manifest must not be installed for this one.
    _lastFilePath = null;

    final call = ++_downloads;
    final release = _releases;
    bool replaced() => _releases != release;
    _emit(const UpdateInitializing());

    var url = manifest.downloadUrl;
    UpdateFailure? failure;
    final resolver = config.downloadUrlResolver;
    if (resolver != null) {
      try {
        url = await resolver(_httpClient, url).timeout(config.checkTimeout);
      } catch (e, st) {
        failure = _mapNetworkError(e, st);
      }
    }
    // Disposed, or a later call that owns the stream now: say nothing.
    if (_stateController.isClosed || _downloads != call) return;
    // A cancel wins over the failure that came with it.
    if (_cancelledDownload == call || replaced()) failure = const UserCancelled();
    if (failure != null) {
      _emit(UpdateFailed(failure));
      return;
    }

    final request = downloads.DownloadRequest(
      url: url,
      taskId: _taskIdFor(manifest),
      headersBuilder: config.headersBuilder,
      chunkCount: config.chunkCount,
      minChunkSize: config.minChunkSize,
      maxRetriesPerChunk: config.maxRetriesPerChunk,
      expectedSha256: manifest.sha256,
      certificatePins: config.certificatePins,
      backgroundMode: config.backgroundDownloadMode,
      freeSpaceRule: config.freeSpaceRule,
    );

    // From here on this call reports. An older one that still runs falls
    // silent: Android keeps one download of a release, and both hear of it.
    _reporting = call;
    bool silent() => replaced() || _reporting != call;

    try {
      await for (final state in _downloader.start(request)) {
        // Read on to the end: the file may stay for later, but nothing about
        // it belongs to the release that is on screen now.
        if (silent()) continue;
        switch (state) {
          case downloads.DownloadIdle():
            break;
          case downloads.DownloadStarting():
            _emit(const UpdateInitializing());
          case downloads.DownloadInProgress(:final progress):
            _emit(UpdateDownloading(progress));
          case downloads.DownloadPaused(:final progress):
            _emit(UpdatePaused(progress));
          case downloads.DownloadCompleted(:final filePath):
            await _verify(filePath, manifest, silent);
          case downloads.DownloadFailed(:final reason):
            _emit(UpdateFailed(_mapDownloadFailure(reason)));
        }
      }
    } catch (e, st) {
      if (!silent()) _emit(UpdateFailed(_mapNetworkError(e, st)));
    }
    if (replaced() && _downloads == call) _emit(const UpdateFailed(UserCancelled()));
  }

  /// [silent] says whether another release was adopted, or a newer call
  /// reports, meanwhile: then the file is not kept and nothing is emitted.
  Future<void> _verify(String filePath, UpdateManifest manifest, bool Function() silent) async {
    _emit(UpdateVerifying(filePath));
    final platform = DigitInstallerPlatform.instance;

    final UpdateFailure? failure;
    try {
      failure = await _verifyFailure(platform, filePath, manifest);
    } catch (e, st) {
      // Not a refusal: the file may be fine, so keep it for the next try.
      if (!silent()) _emit(UpdateFailed(UnknownFailure(e, st)));
      return;
    }
    if (failure != null) await _deleteRejected(filePath);
    if (silent()) return;
    if (failure != null) {
      _emit(UpdateFailed(failure));
      return;
    }

    // Only a verified file can be installed.
    _lastFilePath = filePath;
    _emit(UpdateVerified(filePath, manifest));
  }

  Future<UpdateFailure?> _verifyFailure(
    DigitInstallerPlatform platform,
    String filePath,
    UpdateManifest manifest,
  ) async {
    // Desktop and iOS cannot read or install an APK, so there is nothing to compare.
    if (!platform.supportsSignatureVerification) return null;

    final apk = await platform.getPackageIdentity(apkFilePath: filePath);
    final installed = await platform.getPackageIdentity();
    final mismatch = apkMismatch(
      apk: apk,
      installed: installed,
      manifest: manifest,
      expectedBaseUrl: config.expectedBaseUrl,
      expectedTenantId: config.expectedTenantId,
    );
    if (mismatch != null) return mismatch;

    final expected = manifest.signingCertSha256;
    if (expected != null) {
      final actual = await platform.getApkSigningCertSha256(filePath);
      // A record can be written by hand: tools print a key as "AB:CD:…" too.
      if (actual == null || actual != expected.replaceAll(RegExp(r'[:\s]'), '').toLowerCase()) {
        return SignatureMismatch(expectedSha256: expected, actualSha256: actual ?? '');
      }
    }
    return null;
  }

  /// A refused APK must not stay in storage or be offered for install again.
  Future<void> _deleteRejected(String filePath) async {
    try {
      final file = File(filePath);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best effort: the next download writes the same path again.
    }
  }

  Future<void> pauseDownload() async {
    final manifest = _lastManifest;
    if (manifest == null) return;
    await _downloader.pause(_taskIdFor(manifest));
  }

  /// Stops the newest [download] call, also while it still waits for its
  /// address: it then ends with [UserCancelled] once that wait is over (at
  /// most [DigitInstallerConfig.checkTimeout]). A later call is not touched.
  Future<void> cancelDownload() async {
    final manifest = _lastManifest;
    if (manifest == null) return;
    _cancelledDownload = _downloads;
    await _downloader.cancel(_taskIdFor(manifest));
  }

  /// Queried proactively so hosts using [InstallMode.silentDeviceOwner] can
  /// react to ineligibility before calling [install] — `install()` itself
  /// never blindly attempts the silent path.
  Future<SilentInstallEligibility> checkSilentInstallEligibility() {
    final platform = DigitInstallerPlatform.instance;
    if (!platform.supportsInstall) return Future.value(const SilentInstallNotAndroid());
    return platform.checkSilentInstallEligibility();
  }

  /// Android-only: installs the verified APK via the PackageInstaller
  /// Session API. On other platforms this emits `UnsupportedPlatform` —
  /// desktop hosts should call [runDownloadedInstaller] instead once
  /// [UpdateVerified] is reached.
  Future<void> install() async {
    final filePath = _lastFilePath;
    final manifest = _lastManifest;
    if (filePath == null || manifest == null) {
      _emit(const UpdateFailed(UnknownFailure('install() called before an update was verified')));
      return;
    }
    if (kIsWeb) {
      _emit(const UpdateFailed(UnsupportedPlatform(platform: 'web', operation: 'install')));
      return;
    }

    final platform = DigitInstallerPlatform.instance;
    if (!platform.supportsInstall) {
      _emit(UpdateFailed(UnsupportedPlatform(platform: _currentPlatformName(), operation: 'install')));
      return;
    }

    if (!(await platform.canRequestPackageInstalls())) {
      _emit(const UpdateFailed(InstallUnknownAppsNotPermitted()));
      return;
    }

    var silent = false;
    if (config.installMode == InstallMode.silentDeviceOwner) {
      silent = await checkSilentInstallEligibility() is SilentInstallEligible;
    }

    // Best-effort — a declined/unavailable notification permission means no
    // reopen prompt after install, not a blocked install.
    if (config.reopenAfterInstall) {
      await platform.ensureNotificationPermission();
    }

    final int sizeBytes;
    try {
      sizeBytes = await File(filePath).length();
    } catch (e, st) {
      // The verified file is gone (for example, app storage was cleared).
      _lastFilePath = null;
      _emit(UpdateFailed(UnknownFailure(e, st)));
      return;
    }
    // Listened to rather than `await for`, so [cancelInstall] and
    // [openInstallConfirmation] can end this call while Android waits.
    final done = Completer<void>();
    // Deleting a file Android refused; [install] returns once it is gone.
    Future<void>? cleanup;
    _installDone = done;
    _installFraction = 0;
    _waitingSessionId = null;
    _installEvents = platform
        .install(
          apkFilePath: filePath,
          sizeBytes: sizeBytes,
          silent: silent,
          reopenAfterInstall: config.reopenAfterInstall,
        )
        .listen(
          (event) {
            switch (event) {
              case InstallProgress(:final fraction):
                // Progress after the wait means the user confirmed.
                _waitingSessionId = null;
                _installFraction = fraction;
                _emit(UpdateInstalling(fraction));
              case InstallWaitingForUser(:final sessionId):
                _waitingSessionId = sessionId;
                _emit(UpdateInstalling(_installFraction, waitingForUser: true));
              case InstallSucceeded():
                _emit(UpdateInstalled(manifest.version));
              case InstallFailed(:final userCancelled, :final nativeStatusCode, :final message):
                if (userCancelled) {
                  _emit(const UpdateFailed(UserCancelled()));
                } else {
                  final failure = installFailure(nativeStatusCode: nativeStatusCode, message: message);
                  if (failure is IdentityMismatch) {
                    // Android refused this file for good: free the space
                    // and never offer it for install again.
                    _lastFilePath = null;
                    cleanup = _deleteRejected(filePath);
                  }
                  _emit(UpdateFailed(failure));
                }
            }
          },
          onDone: () {
            _endInstall(done);
            if (!done.isCompleted) done.complete(cleanup);
          },
          onError: (Object e, StackTrace st) {
            _endInstall(done);
            if (!done.isCompleted) done.completeError(e, st);
          },
          cancelOnError: true,
        );
    await done.future;
  }

  void _endInstall(Completer<void> done) {
    if (identical(_installDone, done)) {
      _installEvents = null;
      _installDone = null;
      _waitingSessionId = null;
    }
  }

  /// Whether an [install] waits for the user on Android's confirmation
  /// screen (see [UpdateInstalling.waitingForUser]).
  bool get waitingForInstallConfirmation => _waitingSessionId != null;

  /// Shows Android's confirmation screen again while [install] waits for
  /// the user. When Android dropped the session meanwhile, the install ends
  /// with an [InstallerError] so the host can offer it again. Returns
  /// whether the screen was shown.
  Future<bool> openInstallConfirmation() async {
    final sessionId = _waitingSessionId;
    if (sessionId == null) return false;
    bool opened;
    try {
      opened = await DigitInstallerPlatform.instance.openInstallConfirmation(sessionId);
    } catch (_) {
      opened = false;
    }
    if (opened || _waitingSessionId != sessionId) return opened;
    await _stopWaitingInstall(
      sessionId,
      const UpdateFailed(InstallerError(message: 'The install was stopped. Try again.')),
    );
    return false;
  }

  /// Drops the install that waits for the user and goes back to
  /// [UpdateVerified], so it can be started again.
  Future<void> cancelInstall() async {
    final sessionId = _waitingSessionId;
    final filePath = _lastFilePath;
    final manifest = _lastManifest;
    if (sessionId == null) return;
    await _stopWaitingInstall(
      sessionId,
      filePath != null && manifest != null ? UpdateVerified(filePath, manifest) : const UpdateFailed(UserCancelled()),
    );
  }

  Future<void> _stopWaitingInstall(int sessionId, UpdateState then) async {
    final events = _installEvents;
    final done = _installDone;
    _waitingSessionId = null;
    _installEvents = null;
    _installDone = null;
    // Stop listening first: dropping the session makes Android report
    // "aborted", which must not reach the card afterwards.
    await events?.cancel();
    try {
      await DigitInstallerPlatform.instance.abandonInstall(sessionId);
    } catch (_) {
      // Already gone: nothing is left to drop.
    }
    _emit(then);
    if (done != null && !done.isCompleted) done.complete();
  }

  Future<void> openInstallUnknownAppsSettings() => DigitInstallerPlatform.instance.openInstallUnknownAppsSettings();

  /// Desktop-only: launches the verified installer/executable in direct
  /// response to an explicit host-app call. Never invoked automatically.
  Future<void> runDownloadedInstaller() async {
    final filePath = _lastFilePath;
    if (filePath == null) {
      _emit(const UpdateFailed(UnknownFailure('runDownloadedInstaller() called before an update was verified')));
      return;
    }
    await DigitInstallerPlatform.instance.runInstaller(filePath);
  }

  /// Desktop-only convenience: reveal the verified file in the OS file
  /// manager instead of running it directly.
  Future<void> revealDownloadedFileInFolder() async {
    final filePath = _lastFilePath;
    if (filePath == null) return;
    await DigitInstallerPlatform.instance.revealInFileManager(filePath);
  }

  void dispose() {
    _httpClient.close();
    _stateController.close();
  }

  /// After [dispose], what still runs has nobody to tell.
  void _emit(UpdateState state) {
    if (!_stateController.isClosed) _stateController.add(state);
  }

  String _currentPlatformName() {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'ios';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return Platform.operatingSystem;
  }

  /// The failure for [e]. It carries only a text, never [e] itself: many
  /// errors print the address, and a signed address must not be shown or
  /// logged. A failure that the host threw goes out as it is.
  UpdateFailure _mapNetworkError(Object e, StackTrace st) => switch (e) {
    UpdateFailure() => e,
    // TlsException: no secure connection, for example a wrong clock.
    http.ClientException() || SocketException() || TimeoutException() || TlsException() => NetworkFailure(_textOf(e)),
    _ => UnknownFailure(_textOf(e), st),
  };

  /// What [e] says, without an address. The first three add it to their own
  /// text, after a redirect also without its "https://".
  static String _textOf(Object e) => _withoutAddress(switch (e) {
    http.ClientException(:final message) => message,
    HttpException(:final message) => message,
    FormatException(:final message) => message,
    _ => '$e',
  });

  static String _withoutAddress(String text) =>
      text.replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '<address>');

  UpdateFailure _mapDownloadFailure(downloads.DownloadFailure reason) {
    return switch (reason) {
      downloads.DownloadNetworkFailure(:final message) => NetworkFailure(_withoutAddress(message)),
      downloads.DownloadChecksumMismatch(:final expectedSha256, :final actualSha256) => ChecksumMismatch(
        expectedSha256: expectedSha256,
        actualSha256: actualSha256,
      ),
      downloads.DownloadCertificatePinningFailure(:final host) => CertificatePinningFailure(host),
      downloads.DownloadCancelled() => const UserCancelled(),
      downloads.DownloadIncomplete(:final bytesReceived, :final totalBytes) => DownloadIncomplete(
        bytesReceived: bytesReceived,
        totalBytes: totalBytes,
      ),
      downloads.DownloadInsufficientStorage(:final neededBytes, :final availableBytes) => InsufficientStorage(
        neededBytes: neededBytes,
        availableBytes: availableBytes,
      ),
      downloads.DownloadUnknownFailure(:final error, :final stackTrace) => UnknownFailure(_textOf(error), stackTrace),
    };
  }
}

/// Android `PackageInstaller.STATUS_FAILURE_STORAGE`.
const _statusFailureStorage = 6;

/// Android `PackageInstaller` statuses that refuse this APK for good
/// (android-35 android.jar): INVALID, CONFLICT, INCOMPATIBLE.
const _statusesRefusingTheApk = {4, 5, 7};

/// The failure for an install that Android ended with [nativeStatusCode]
/// and [message]. Too little storage shows as [InsufficientStorage]: as
/// Android's storage status, or as a full disk while the APK was copied
/// into the install session (an error message only). A refusal of the APK
/// itself (another key, a lower version, an unsupported phone) is an
/// [IdentityMismatch] ([IdentityField.installRefused]): trying the same
/// file again cannot help.
UpdateFailure installFailure({int? nativeStatusCode, String? message}) {
  if (nativeStatusCode == _statusFailureStorage || _saysOutOfSpace(message)) {
    return const InsufficientStorage();
  }
  if (_statusesRefusingTheApk.contains(nativeStatusCode)) {
    return IdentityMismatch(field: IdentityField.installRefused, expected: '$nativeStatusCode', actual: message ?? '');
  }
  return InstallerError(nativeStatusCode: nativeStatusCode, message: message ?? 'Install failed');
}

bool _saysOutOfSpace(String? message) {
  if (message == null) return false;
  final text = message.toLowerCase();
  return text.contains('enospc') ||
      text.contains('no space left on device') ||
      text.contains('insufficient_storage');
}

/// Why an update built for [baseUrl] and [tenantId] must not reach this
/// app, or null when it may. Only the expected values that are set are
/// checked; a missing actual value counts as different.
IdentityMismatch? targetMismatch({
  required String? expectedBaseUrl,
  required String? expectedTenantId,
  required String? baseUrl,
  required String? tenantId,
}) {
  for (final (field, expected, actual) in [
    (IdentityField.baseUrl, expectedBaseUrl, baseUrl),
    (IdentityField.tenantId, expectedTenantId, tenantId),
  ]) {
    if (expected == null) continue;
    if (actual == null || _normalized(actual) != _normalized(expected)) {
      return IdentityMismatch(field: field, expected: expected, actual: actual ?? '');
    }
  }
  return null;
}

String _normalized(String value) => value.trim().replaceAll(RegExp(r'/+$'), '').toLowerCase();

/// Why the downloaded APK must not replace the installed app, or null when
/// it may. The package name and the server and tenant in the APK's own .env
/// (covered by its signature, unlike the manifest) must be readable and the
/// same. Certificates are compared only when Android returns both: when it
/// does not, Android itself still refuses an update signed with another key.
IdentityMismatch? apkMismatch({
  required PackageIdentity? apk,
  required PackageIdentity? installed,
  required UpdateManifest manifest,
  String? expectedBaseUrl,
  String? expectedTenantId,
}) {
  if (apk == null || installed == null || apk.packageName != installed.packageName) {
    return IdentityMismatch(
      field: IdentityField.packageName,
      expected: installed?.packageName ?? '',
      actual: apk?.packageName ?? '',
    );
  }
  final apkCert = apk.signingCertSha256;
  final installedCert = installed.signingCertSha256;
  if (apkCert != null && installedCert != null && apkCert != installedCert) {
    return IdentityMismatch(field: IdentityField.signingCert, expected: installedCert, actual: apkCert);
  }
  if (apk.versionCode != manifest.versionCode) {
    return IdentityMismatch(
      field: IdentityField.versionCode,
      expected: '${manifest.versionCode}',
      actual: '${apk.versionCode}',
    );
  }
  return targetMismatch(
    expectedBaseUrl: expectedBaseUrl,
    expectedTenantId: expectedTenantId,
    baseUrl: apk.env?['BASE_URL'],
    tenantId: apk.env?['TENANT_ID'],
  );
}
