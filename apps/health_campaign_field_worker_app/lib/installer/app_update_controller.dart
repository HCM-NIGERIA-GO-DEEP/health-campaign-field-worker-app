import 'dart:io';

import 'package:digit_installer/digit_installer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../utils/environment_config.dart';
import 'installer_config.dart';

/// Counts the logged-in user's records that still have to sync. Null when
/// the count is unknown.
typedef PendingRecordCount = Future<int?> Function();

/// Runs [install] only when [pendingRecords] reads exactly 0, so records
/// that never reached the server cannot be lost to a faulty new build.
/// Returns the count it read; anything but 0 means nothing was installed.
/// An unknown count, or one that fails to load, blocks the install.
Future<int?> installWhenSynced({
  required PendingRecordCount pendingRecords,
  required Future<void> Function() install,
}) async {
  int? pending;
  try {
    pending = await pendingRecords();
  } catch (e) {
    debugPrint('Could not count records waiting to sync: $e');
  }
  if (pending != 0) return pending;
  await install();
  return 0;
}

/// Identifies one release: a re-check that finds the same key found nothing new.
String manifestKey(UpdateManifest manifest) =>
    '${manifest.versionCode}:${manifest.sha256}';

/// What a re-check does to a card that shows a refused update.
enum RecheckOutcome {
  /// Nothing new (still checking, the same release, offline): the refusal stays.
  keepRefusal,

  /// The refused release was withdrawn and none replaced it: hide the card.
  hide,

  /// Something new (another release, up to date, another refusal): show it.
  show,
}

RecheckOutcome recheckOutcome(
  UpdateState state, {
  required String? refusedManifestKey,
}) =>
    switch (state) {
      UpdateChecking() => RecheckOutcome.keepRefusal,
      UpdateAvailable(:final manifest) =>
        manifestKey(manifest) == refusedManifestKey
            ? RecheckOutcome.keepRefusal
            : RecheckOutcome.show,
      UpdateFailed(reason: NetworkFailure(statusCode: 404)) =>
        RecheckOutcome.hide,
      // Any other failure (offline, TLS, a bad manifest) says nothing about
      // the refused release: replacing the refusal would offer Try again,
      // which downloads it again.
      UpdateFailed(:final reason) => reason is IdentityMismatch
          ? RecheckOutcome.show
          : RecheckOutcome.keepRefusal,
      _ => RecheckOutcome.show,
    };

/// Owns the app's single [DigitInstaller] and decides when to check for an
/// update: when the home screen opens, on every auto-sync tick of the
/// background service, and on demand from the side menu.
///
/// App-lifetime rather than owned by `InstallerCard`, so a download in
/// progress survives the home page being rebuilt or replaced, and the side
/// menu can trigger a check without the card being on screen.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController._();

  static final instance = AppUpdateController._();

  Future<void>? _starting;
  PackageInfo? _packageInfo;
  DigitInstaller? _installer;
  Future<void>? _inFlightCheck;

  UpdateState _state = const UpdateIdle();

  /// Most recent manifest seen. [UpdateDownloading], [UpdatePaused] and
  /// friends don't carry it, but the card keeps naming the version in flight.
  UpdateManifest? _manifest;

  /// True while checking whether [UpdateAvailable]'s manifest is already
  /// downloaded on disk — see [_skipDownloadIfAlreadyPresent].
  bool _checkingExistingDownload = false;

  /// Whether the last [UpdateFailed] came out of [DigitInstaller.install]
  /// (the APK is still on disk and verified), so "Try again" can go straight
  /// back to installing instead of downloading again.
  bool _failedDuringInstall = false;

  /// versionCode and sha256 of a manifest whose update was refused as not
  /// this app's ([IdentityMismatch]). A re-check that finds the same
  /// manifest keeps showing the refusal instead of offering it again.
  String? _refusedManifestKey;

  /// Whether the last [UpdateFailed] came out of a download or install the
  /// user started. Those are shown so they can retry; a failed background
  /// check (e.g. offline) is not, and the next sync tick simply tries again.
  bool _failedWhileUpdating = false;

  PackageInfo? get packageInfo => _packageInfo;
  DigitInstaller? get installer => _installer;
  UpdateState get state => _state;
  UpdateManifest? get manifest => _manifest;
  bool get checkingExistingDownload => _checkingExistingDownload;

  /// The card is only shown while there's an update to act on.
  bool get isVisible => switch (_state) {
        UpdateIdle() ||
        UpdateChecking() ||
        UpdateUpToDate() ||
        UpdateInstalled() =>
          false,
        UpdateFailed() => _failedWhileUpdating,
        _ => true,
      };

  /// Sets up the installer and subscribes to the auto-sync tick. Idempotent.
  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    // Nothing to check against — the card stays hidden.
    if (!isGithubReleaseHostConfigured) return;

    final info = await PackageInfo.fromPlatform();
    final installer = DigitInstaller(
      DigitInstallerConfig(
        manifestUrl: githubManifestUrl,
        headersBuilder: githubToken.isEmpty
            ? null
            : () async => {'Authorization': 'Bearer $githubToken'},
        // The install always kills this app's process — see
        // DigitInstallerConfig.reopenAfterInstall — so relaunch afterward
        // instead of leaving the user on the home screen.
        reopenAfterInstall: true,
        // UAT and PROD builds share one package name, so only these keep
        // a build from installing an APK made for another server.
        expectedBaseUrl: envConfig.variables.baseUrl,
        expectedTenantId: envConfig.variables.tenantId,
      ),
    );
    installer.updates.listen(_onState);
    _packageInfo = info;
    _installer = installer;

    // The background service sends this with enablesManualSync: false once
    // at the start of every auto-sync tick (see background_service.dart).
    FlutterBackgroundService().on('serviceRunning').listen((event) {
      if (event?['enablesManualSync'] == false) checkForUpdate();
    });
    notifyListeners();
  }

  /// Fetches the manifest unless an update is already found or in flight,
  /// and returns the resulting state. Concurrent calls share one request.
  Future<UpdateState> checkForUpdate() async {
    await start();
    final installer = _installer;
    final info = _packageInfo;
    if (installer == null || info == null) return _state;

    final inFlight = _inFlightCheck;
    if (inFlight != null) {
      await inFlight;
      return _state;
    }
    // Re-checking would reset an available or downloading update. A refused
    // update is re-checked, so a corrected release shows without a restart.
    if (isVisible && !isRefused) return _state;

    final check = installer.checkForUpdate(
      currentVersionCode: int.tryParse(info.buildNumber) ?? 1,
      currentVersion: info.version,
    );
    _inFlightCheck = check;
    try {
      await check;
    } finally {
      _inFlightCheck = null;
    }
    return _state;
  }

  /// Whether the update was refused as not this app's: another package,
  /// key, server or tenant. Trying again cannot help; a new release can.
  bool get isRefused => switch (_state) {
        UpdateFailed(:final reason) => reason is IdentityMismatch,
        _ => false,
      };

  /// "Install now". Installs only when the logged-in user has no records
  /// waiting to sync; see [installWhenSynced] for what it returns.
  Future<int?> install(PendingRecordCount pendingRecords) async {
    final installer = _installer;
    if (installer == null) return null;
    return installWhenSynced(
      pendingRecords: pendingRecords,
      install: installer.install,
    );
  }

  /// "Install anyway": installs although records wait to sync. Only after
  /// the user confirmed a warning that names the risk (a supervisor's call).
  Future<void> installAnyway() async => _installer?.install();

  /// "Try again" after a failed download or install. An install retry goes
  /// through the same sync check as [install]; returns what [install] does,
  /// or 0 after starting a download again.
  Future<int?> retry(PendingRecordCount pendingRecords) async {
    final installer = _installer;
    if (installer == null) return null;
    // The verified file can be gone (storage cleared): download it again.
    if (_failedDuringInstall && installer.lastFilePath != null) {
      return install(pendingRecords);
    }
    installer.download();
    return 0;
  }

  void _onState(UpdateState state) {
    if (isRefused) {
      switch (recheckOutcome(state, refusedManifestKey: _refusedManifestKey)) {
        case RecheckOutcome.keepRefusal:
          return;
        case RecheckOutcome.hide:
          _refusedManifestKey = null;
          _failedWhileUpdating = false;
          _failedDuringInstall = false;
          _state = const UpdateIdle();
          notifyListeners();
          return;
        case RecheckOutcome.show:
          break;
      }
    }
    if (state is UpdateFailed &&
        state.reason is IdentityMismatch &&
        _state is UpdateVerifying) {
      final manifest = _manifest;
      _refusedManifestKey = manifest == null ? null : manifestKey(manifest);
    }
    if (state is UpdateFailed) {
      // A retry can fail before emitting a progress state of its own, so
      // keep the previous failure's classification in that case.
      if (_state is! UpdateFailed) {
        _failedDuringInstall =
            _state is UpdateVerified || _state is UpdateInstalling;
        _failedWhileUpdating = switch (_state) {
          UpdateInitializing() ||
          UpdateDownloading() ||
          UpdatePaused() ||
          UpdateVerifying() ||
          UpdateVerified() ||
          UpdateInstalling() =>
            true,
          _ => false,
        };
      }
    }
    if (state is UpdateAvailable) _manifest = state.manifest;
    if (state is UpdateVerified) _manifest = state.manifest;
    _state = state;
    notifyListeners();

    if (state is UpdateInstalled) _deleteDownloadedApk();
    if (state is UpdateAvailable) {
      _skipDownloadIfAlreadyPresent(state.manifest);
    }
  }

  /// `digit_installer` never deletes the downloaded APK on its own (see
  /// [DigitInstaller.lastFilePath]) — a multi-hundred-MB file would otherwise
  /// sit in app storage indefinitely after every successful update.
  Future<void> _deleteDownloadedApk() async {
    final path = _installer?.lastFilePath;
    if (path == null) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('Failed to delete downloaded APK at $path: $e');
    }
  }

  /// A previous [DigitInstaller.download] may have already fetched and
  /// verified this exact manifest's file without a follow-up [install] —
  /// e.g. the app was closed before the user tapped Install. When that's
  /// the case, skip showing a "Download" button entirely: kick off
  /// [DigitInstaller.download] right away (it detects the match and skips
  /// the network transfer) so the UI moves straight to "Install" instead.
  Future<void> _skipDownloadIfAlreadyPresent(UpdateManifest manifest) async {
    final installer = _installer;
    if (installer == null) return;
    _checkingExistingDownload = true;
    notifyListeners();
    final alreadyDownloaded = await installer.isDownloaded(manifest);
    _checkingExistingDownload = false;
    notifyListeners();
    if (alreadyDownloaded) installer.download();
  }
}
