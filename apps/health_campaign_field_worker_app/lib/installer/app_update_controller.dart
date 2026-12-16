import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/environment_config.dart';
import 'installer_config.dart';
import 'update_decisions.dart';

export 'update_decisions.dart'
    show RecheckDecision, UpdateAction, UpdateOutcome, manifestKey;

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

/// What a tap on the card did; [pending] is set for
/// [UpdateOutcome.recordsWaiting] (null: the count is unknown).
typedef ActionResult = ({UpdateOutcome outcome, int? pending});

/// A one-tap update ([UpdateAction.update]) asked for in this run of the
/// app: the release [key] to install once verified, the user who tapped,
/// and how many records waiting to sync they agreed to ([consented]; null:
/// the count was unknown).
typedef _UpdateRequest = ({String key, String? userId, int? consented});

/// Owns the app's single [DigitInstaller] and decides when to check for an
/// update and what the home card shows.
///
/// - The last update found is saved, so the card shows it after an offline
///   restart ([fromSaved]).
/// - Every action on the card ([runAction]) needs internet and first asks
///   the server again: it acts only when the release on the card is still
///   the one offered, and otherwise shows what is offered now.
/// - Background checks (home screen opens, auto-sync tick) only look for an
///   update while none is confirmed on the card, so they never change a card
///   the user is acting on.
/// - "Update now" ([UpdateAction.update]) is one tap: permission and records
///   are checked before the download, a dropped download continues by
///   itself, and once the file is verified the card starts the install part
///   ([UpdateAction.continueUpdate]) when Home is on screen. Only a tap in
///   this run of the app leads to an install.
///
/// App-lifetime rather than owned by `InstallerCard`, so a download in
/// progress survives the home page being rebuilt or replaced.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController._()
      : _isConnected = _deviceIsConnected,
        _connectivityChanges = _deviceConnectivityChanges,
        _resumeDelays = defaultResumeDelays,
        _now = DateTime.now;

  /// A controller with [installer] already set up, and no background
  /// service or file clean-up.
  @visibleForTesting
  AppUpdateController.test({
    required DigitInstaller installer,
    required PackageInfo packageInfo,
    required Future<bool> Function() isConnected,
    required String repo,
    String? expectedBaseUrl,
    String? expectedTenantId,
    DateTime Function()? now,
    Stream<bool> Function()? connectivityChanges,
    List<Duration>? resumeDelays,
  })  : _isConnected = isConnected,
        _connectivityChanges =
            connectivityChanges ?? (() => const Stream<bool>.empty()),
        _resumeDelays = resumeDelays ?? defaultResumeDelays,
        _now = now ?? DateTime.now {
    _repo = repo;
    _expectedBaseUrl = expectedBaseUrl;
    _expectedTenantId = expectedTenantId;
    _starting = _attach(installer, packageInfo);
  }

  static final instance = AppUpdateController._();

  /// SharedPreferences key of the last update found ([encodeSavedUpdate]).
  static const savedUpdateKey = 'app_update_saved';

  /// SharedPreferences key of the last release refused ([encodeRefusal]).
  static const refusalKey = 'app_update_refused';

  /// Shortest time between two auto-sync-tick checks: ticks come several
  /// times a minute.
  static const tickCheckInterval = Duration(minutes: 10);

  /// Automatic restarts of a one-tap update's download in a row without it
  /// downloading more (Amit: "capped at a few tries").
  static const maxAutoResumes = 3;

  /// Wait before each automatic restart; the last one repeats.
  static const defaultResumeDelays = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  final Future<bool> Function() _isConnected;

  /// True whenever the phone gets a connection (wifi, mobile, ethernet).
  final Stream<bool> Function() _connectivityChanges;
  final List<Duration> _resumeDelays;
  final DateTime Function() _now;

  Future<void>? _starting;
  PackageInfo? _packageInfo;
  DigitInstaller? _installer;
  String _repo = '';
  String? _expectedBaseUrl;
  String? _expectedTenantId;
  Future<UpdateState>? _inFlightFetch;
  DateTime? _lastTickCheck;

  UpdateState _state = const UpdateIdle();

  /// Release on the card. [UpdateDownloading] and friends don't carry it,
  /// but the card keeps naming the version in flight.
  UpdateManifest? _manifest;

  /// The card shows the saved update, not yet confirmed by the server in
  /// this run of the app.
  bool _fromSaved = false;

  /// The saved update's file is already downloaded and checksum-verified.
  bool _savedFileReady = false;

  /// A tap is being handled (its check, then its action).
  bool _busy = false;

  /// True while checking whether [UpdateAvailable]'s manifest is already
  /// downloaded on disk — see [_skipDownloadIfAlreadyPresent].
  bool _checkingExistingDownload = false;

  /// Whether the last [UpdateFailed] came out of [DigitInstaller.install]
  /// (the APK is still on disk and verified), so "Try again" can go straight
  /// back to installing instead of downloading again.
  bool _failedDuringInstall = false;

  /// Key of the release on the card that was refused as not this app's
  /// ([IdentityMismatch]) after download.
  String? _refusedManifestKey;

  /// The last refused release and why, also kept across restarts.
  (String, IdentityMismatch)? _refusal;

  /// Whether the last [UpdateFailed] came out of a download or install the
  /// user started. Those are shown so they can retry.
  bool _failedWhileUpdating = false;

  /// The one-tap update asked for in this run. In memory only, so nothing
  /// installs by itself after a restart; dropped by anything that ends it
  /// (a failure that does not resume by itself, a new release, another user).
  _UpdateRequest? _request;

  /// Automatic restarts since the download last got more bytes.
  int _autoResumes = 0;

  /// Bytes the download had: last reported, and when it last stopped.
  int _lastBytes = 0;
  int _bytesAtStop = 0;

  /// An automatic restart is waiting for its delay or for a connection.
  bool _resumePending = false;
  Timer? _resumeTimer;
  StreamSubscription<bool>? _resumeWait;

  /// Bumped by every cancel, so a wait already under way does nothing.
  int _resumeGeneration = 0;

  PackageInfo? get packageInfo => _packageInfo;
  DigitInstaller? get installer => _installer;
  UpdateState get state => _state;
  UpdateManifest? get manifest => _manifest;
  bool get checkingExistingDownload => _checkingExistingDownload;
  bool get fromSaved => _fromSaved;
  bool get savedFileReady => _savedFileReady;

  /// A tap is being handled: the card disables its buttons.
  bool get busy => _busy;

  /// The server is being asked before an action: the card says so.
  bool get checkingBeforeAction => _busy && !_working;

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

  /// A one-tap update has its file verified and waits for Home to be on
  /// screen to install it ([UpdateAction.continueUpdate]).
  bool get readyToContinue {
    final request = _request;
    final state = _state;
    return request != null &&
        !_busy &&
        state is UpdateVerified &&
        manifestKey(state.manifest) == request.key;
  }

  /// A one-tap update is asked for: its download ends in an install.
  bool get updateRequested => _request != null;

  /// The download of a one-tap update stopped and starts again by itself
  /// when the connection is back.
  bool get resumingByItself => _resumePending;

  /// The last failure came out of the install and the verified file is
  /// still there: "Try again" installs again instead of downloading.
  bool get canRetryInstall =>
      _state is UpdateFailed &&
      _failedDuringInstall &&
      _installer?.lastFilePath != null;

  /// Whether [userId], logged in now, may continue the one-tap update: only
  /// the user who tapped. Anyone else, or no one, drops it, so the card falls
  /// back to "Install now" and its own records check.
  bool continueAllowedFor(String? userId) {
    final request = _request;
    if (request == null) return false;
    if (userId != null && request.userId == userId) return true;
    _dropRequest();
    notifyListeners();
    return false;
  }

  /// Whether the update was refused as not this app's: another package,
  /// key, server or tenant. Trying again cannot help; a new release can.
  bool get isRefused => switch (_state) {
        UpdateFailed(:final reason) => reason is IdentityMismatch,
        _ => false,
      };

  /// A download, verification or install is running.
  bool get _working =>
      _checkingExistingDownload ||
      switch (_state) {
        UpdateInitializing() ||
        UpdateDownloading() ||
        UpdateVerifying() ||
        UpdateInstalling() =>
          true,
        _ => false,
      };

  int get _currentBuild => int.tryParse(_packageInfo?.buildNumber ?? '') ?? 1;

  /// The release the card offers, or null when the card is hidden.
  UpdateManifest? get _shown => isVisible ? _manifest : null;

  /// Sets up the installer, restores the saved update and subscribes to the
  /// auto-sync tick. Idempotent.
  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    // Nothing to check against — the card stays hidden.
    if (!isGithubReleaseHostConfigured) return;

    _repo = githubReleaseHost;
    _expectedBaseUrl = envConfig.variables.baseUrl;
    _expectedTenantId = envConfig.variables.tenantId;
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
        expectedBaseUrl: _expectedBaseUrl,
        expectedTenantId: _expectedTenantId,
      ),
    );
    await _attach(installer, info);
    unawaited(_deleteStaleDownloads());

    // The background service sends this with enablesManualSync: false once
    // at the start of every auto-sync tick (see background_service.dart).
    FlutterBackgroundService().on('serviceRunning').listen((event) {
      if (event?['enablesManualSync'] == false) _onSyncTick();
    });
  }

  Future<void> _attach(DigitInstaller installer, PackageInfo info) async {
    installer.updates.listen(_onState);
    _packageInfo = info;
    _installer = installer;
    await _restoreSaved();
    notifyListeners();
  }

  /// Shows the saved update when this build may still offer it.
  Future<void> _restoreSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _refusal = decodeRefusal(prefs.getString(refusalKey));
      final saved = usableSavedUpdate(
        prefs.getString(savedUpdateKey),
        repo: _repo,
        currentVersionCode: _currentBuild,
        expectedBaseUrl: _expectedBaseUrl,
        expectedTenantId: _expectedTenantId,
        refusedKey: _refusal?.$1,
      );
      if (saved == null) {
        await prefs.remove(savedUpdateKey);
        return;
      }
      _manifest = saved;
      _state = UpdateAvailable(saved);
      _fromSaved = true;
      _savedFileReady = await _isDownloaded(saved);
    } catch (e) {
      debugPrint('Could not read the saved update: $e');
    }
  }

  /// Deletes update files left by earlier runs: the APK of the update that
  /// was installed (the install ends this process before anything can
  /// delete it) and partial downloads of releases no longer offered. Only
  /// at start: the native download service outlives the app.
  Future<void> _deleteStaleDownloads() async {
    try {
      final support = await getApplicationSupportDirectory();
      final manifest = _manifest;
      await deleteStaleUpdateFiles(
        Directory('${support.path}${Platform.pathSeparator}digit_downloader'),
        keepTaskId: _fromSaved && manifest != null
            ? DigitInstaller.taskIdFor(manifest)
            : null,
        now: _now(),
      );
    } catch (e) {
      debugPrint('Could not delete old update files: $e');
    }
  }

  void _onSyncTick() {
    final now = _now();
    final last = _lastTickCheck;
    if (last != null &&
        !now.isBefore(last) &&
        now.difference(last) < tickCheckInterval) {
      return;
    }
    _lastTickCheck = now;
    checkForUpdate();
  }

  /// A background check (home screen opens, auto-sync tick). Runs only
  /// while no confirmed update is on the card.
  Future<UpdateOutcome> checkForUpdate() => _check(userAsked: false);

  /// "Check for updates" in the side menu: also checks while a confirmed
  /// update is on the card, and shows what the server offers now.
  Future<UpdateOutcome> checkNow() => _check(userAsked: true);

  Future<UpdateOutcome> _check({required bool userAsked}) async {
    await start();
    if (_installer == null || _packageInfo == null) return UpdateOutcome.skipped;
    if (_busy || _working) return UpdateOutcome.busy;
    if (!userAsked && isVisible && !isRefused && !_fromSaved) {
      return UpdateOutcome.skipped;
    }
    if (!await _isConnected()) return UpdateOutcome.noInternet;
    final result = await _fetch();
    final decision = recheckDecision(result, shown: _shown);
    await _apply(result, fromAction: false);
    return outcomeOf(decision);
  }

  /// One manifest request at a time; callers made while it runs share it.
  Future<UpdateState> _fetch() => _inFlightFetch ??= _installer!
      .fetchLatest(
        currentVersionCode: _currentBuild,
        currentVersion: _packageInfo!.version,
      )
      .whenComplete(() => _inFlightFetch = null);

  /// A tap on the card. Needs internet, asks the server again, and runs
  /// [action] only when the release offered is still [shownAtTap] (default:
  /// the one on the card now). A popup left open must pass the release it
  /// was opened for. [userId] is the user logged in at the tap: a one-tap
  /// update continues only for them ([continueAllowedFor]).
  /// [agreedPending]: for [UpdateAction.updateAnyway], the count the popup
  /// showed (the user agreed to that, not to records saved later).
  /// [mayInstallNow]: for [UpdateAction.continueUpdate], asked again right
  /// before installing or asking about records, since the server check in
  /// between can take seconds: false keeps the update waiting for Home.
  Future<ActionResult> runAction(
    UpdateAction action, {
    required PendingRecordCount pendingRecords,
    UpdateManifest? shownAtTap,
    String? userId,
    int? agreedPending,
    bool Function()? mayInstallNow,
  }) async {
    await start();
    final installer = _installer;
    final tap = shownAtTap ?? _manifest;
    if (installer == null || tap == null) {
      return (outcome: UpdateOutcome.skipped, pending: null);
    }
    if (_busy || _working) return (outcome: UpdateOutcome.busy, pending: null);
    _UpdateRequest? request;
    if (action == UpdateAction.continueUpdate) {
      // One go per request: whatever this ends in, a later install needs a
      // tap, so nothing loops (Cancel install returns to the verified file).
      request = _request;
      _dropRequest();
    }
    _busy = true;
    notifyListeners();
    try {
      if (!await _isConnected()) {
        return (outcome: UpdateOutcome.noInternet, pending: null);
      }
      final result = await _fetch();
      final decision = recheckDecision(result, shown: tap);
      await _apply(result, fromAction: true);
      if (decision != RecheckDecision.same) {
        return (outcome: outcomeOf(decision), pending: null);
      }
      if (_working) return (outcome: UpdateOutcome.busy, pending: null);
      if (action != UpdateAction.continueUpdate) {
        // A tap that acts ends what was asked before (an update or Install
        // now starts its own); one that stopped earlier (offline, a newer
        // release) leaves a waiting restart alone.
        _dropRequest();
      }
      return await _perform(action, installer, pendingRecords,
          request: request,
          userId: userId,
          agreedPending: agreedPending,
          mayInstallNow: mayInstallNow);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// "Open install screen" while Android waits for the user to confirm.
  /// Local only: no internet or busy check, since the install that waits
  /// keeps [busy] set until it ends.
  Future<void> openInstallConfirmation() async {
    await _installer?.openInstallConfirmation();
  }

  /// "Cancel install" while Android waits: back to "Install now".
  Future<void> cancelInstall() async {
    await _installer?.cancelInstall();
  }

  Future<ActionResult> _perform(
    UpdateAction action,
    DigitInstaller installer,
    PendingRecordCount pendingRecords, {
    _UpdateRequest? request,
    String? userId,
    int? agreedPending,
    bool Function()? mayInstallNow,
  }) async {
    const done = (outcome: UpdateOutcome.done, pending: null);
    switch (action) {
      case UpdateAction.update || UpdateAction.updateAnyway:
        // Already verified, or the install failed with the file kept: only
        // the install is left, with today's records check.
        if (_state is UpdateVerified || canRetryInstall) {
          if (action == UpdateAction.updateAnyway) {
            await installer.install();
            return done;
          }
          return _installWhenSynced(installer, pendingRecords);
        }
        return _startUpdate(
          installer,
          pendingRecords,
          userId: userId,
          askFirst: action == UpdateAction.update,
          agreedPending: agreedPending,
        );
      case UpdateAction.continueUpdate:
        final state = _state;
        if (request == null ||
            state is! UpdateVerified ||
            manifestKey(state.manifest) != request.key) {
          return (outcome: UpdateOutcome.skipped, pending: null);
        }
        final pending = await _countPending(pendingRecords);
        // Home can be covered by now (the check above took a while): wait
        // for it again, with the request kept.
        if (mayInstallNow != null && !mayInstallNow()) {
          _request = request;
          return (outcome: UpdateOutcome.skipped, pending: null);
        }
        if (!installWithoutAsking(
          pendingNow: pending,
          consented: request.consented,
        )) {
          return (outcome: UpdateOutcome.recordsWaiting, pending: pending);
        }
        await installer.install();
        return done;
      case UpdateAction.download:
        unawaited(installer.download());
        return done;
      case UpdateAction.retry:
        // The verified file can be gone (storage cleared): download it again.
        if (canRetryInstall) {
          return _installWhenSynced(installer, pendingRecords);
        }
        unawaited(installer.download());
        return done;
      case UpdateAction.install:
        if (_state is! UpdateVerified) {
          // A file already on disk is only checked, not fetched again.
          await installer.download();
          if (_state is! UpdateVerified) return done;
        }
        return _installWhenSynced(installer, pendingRecords);
      case UpdateAction.installAnyway:
        // Also after a failed install with the file kept: the popup that
        // offers this comes from "Try again" there too.
        if (_state is! UpdateVerified && !canRetryInstall) return done;
        await installer.install();
        return done;
    }
  }

  /// The download part of a one-tap update. Everything that would stop the
  /// install is checked first, so no data is spent on a file that cannot be
  /// installed: the "install unknown apps" permission, then (with
  /// [askFirst]) records waiting to sync. Free space is checked by the
  /// download itself before its first byte.
  Future<ActionResult> _startUpdate(
    DigitInstaller installer,
    PendingRecordCount pendingRecords, {
    required String? userId,
    required bool askFirst,
    int? agreedPending,
  }) async {
    if (!await _mayInstallApps()) {
      _dropRequest();
      _failedWhileUpdating = true;
      _failedDuringInstall = false;
      _state = const UpdateFailed(InstallUnknownAppsNotPermitted());
      notifyListeners();
      return (outcome: UpdateOutcome.permissionNeeded, pending: null);
    }
    final pending = await _countPending(pendingRecords);
    if (askFirst && pending != 0) {
      return (outcome: UpdateOutcome.recordsWaiting, pending: pending);
    }
    _request = (
      key: manifestKey(_manifest!),
      userId: userId,
      // "Update anyway" agreed to the count the popup showed.
      consented: askFirst ? pending : agreedPending,
    );
    _autoResumes = 0;
    _lastBytes = 0;
    _bytesAtStop = 0;
    unawaited(installer.download());
    return (outcome: UpdateOutcome.done, pending: null);
  }

  /// Unknown (the read failed or the platform cannot say) counts as allowed:
  /// [DigitInstaller.install] asks again and shows "Permission needed".
  static Future<bool> _mayInstallApps() async {
    final platform = DigitInstallerPlatform.instance;
    if (!platform.supportsInstall) return true;
    try {
      return await platform.canRequestPackageInstalls();
    } catch (e) {
      debugPrint('Could not read the install permission: $e');
      return true;
    }
  }

  /// Null when the count fails to load: an unknown count never installs
  /// unasked.
  static Future<int?> _countPending(PendingRecordCount pendingRecords) async {
    try {
      return await pendingRecords();
    } catch (e) {
      debugPrint('Could not count records waiting to sync: $e');
      return null;
    }
  }

  void _dropRequest() {
    _request = null;
    _cancelAutoResume();
  }

  /// After a failure of a one-tap update's download: start it again by
  /// itself when that can help (Amit: continue when the connection is back,
  /// same run only, a few tries); otherwise the update ends and the card
  /// shows the failure with "Try again".
  void _afterUpdateFailure(UpdateFailure reason) {
    final request = _request;
    final manifest = _manifest;
    if (request == null) return;
    final resume = !_failedDuringInstall &&
        resumesByItself(reason) &&
        _autoResumes < maxAutoResumes &&
        manifest != null &&
        manifestKey(manifest) == request.key;
    if (!resume) {
      _dropRequest();
      return;
    }
    _bytesAtStop = _lastBytes;
    _scheduleAutoResume();
  }

  void _scheduleAutoResume() {
    _cancelAutoResume();
    final delay =
        _resumeDelays[_autoResumes.clamp(0, _resumeDelays.length - 1)];
    _autoResumes++;
    _resumePending = true;
    final generation = _resumeGeneration;
    void arm() {
      _resumeWait?.cancel();
      _resumeWait = null;
      _resumeTimer ??= Timer(delay, _autoResume);
    }

    // Listen before asking, so a connection that comes back in between is
    // not missed.
    _resumeWait = _connectivityChanges().where((c) => c).take(1).listen((_) {
      if (generation == _resumeGeneration) arm();
    });
    unawaited(_isConnected().then((online) {
      if (online && generation == _resumeGeneration) arm();
    }));
  }

  void _cancelAutoResume() {
    _resumeGeneration++;
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _resumeWait?.cancel();
    _resumeWait = null;
    _resumePending = false;
  }

  /// Continues the stopped download from its last byte (same task id), when
  /// the update is still the one asked for and nothing else runs.
  void _autoResume() {
    _resumeTimer = null;
    if (_busy) {
      // A tap is being handled; it may end without starting anything
      // (offline, a popup cancelled), so look again shortly.
      _resumeTimer = Timer(_resumeDelays.first, _autoResume);
      return;
    }
    _resumePending = false;
    final installer = _installer;
    final request = _request;
    final manifest = _manifest;
    final stillAsked = installer != null &&
        request != null &&
        manifest != null &&
        manifestKey(manifest) == request.key &&
        _state is UpdateFailed &&
        !_working;
    notifyListeners();
    if (stillAsked) unawaited(installer.download());
  }

  Future<ActionResult> _installWhenSynced(
    DigitInstaller installer,
    PendingRecordCount pendingRecords,
  ) async {
    final pending = await installWhenSynced(
      pendingRecords: pendingRecords,
      install: installer.install,
    );
    return pending == 0
        ? (outcome: UpdateOutcome.done, pending: null)
        : (outcome: UpdateOutcome.recordsWaiting, pending: pending);
  }

  /// Brings the card in line with a server answer.
  Future<void> _apply(UpdateState result, {required bool fromAction}) async {
    // A download started meanwhile owns the card.
    if (_working) return;
    final shown = _shown;
    switch (recheckDecision(result, shown: shown)) {
      case RecheckDecision.unreachable:
        return;
      case RecheckDecision.same:
        if (!_fromSaved) return;
        final manifest = (result as UpdateAvailable).manifest;
        _installer!.adopt(manifest);
        _fromSaved = false;
        notifyListeners();
        // An action downloads by itself; a background confirmation of a
        // file already on disk moves the card to "Install now".
        if (!fromAction && _savedFileReady) {
          await _skipDownloadIfAlreadyPresent(manifest);
        }
      case RecheckDecision.older when shown != null && !_fromSaved && !isRefused:
        // GitHub's "latest" can lag a publish: keep a confirmed card.
        return;
      case RecheckDecision.newer ||
            RecheckDecision.replaced ||
            RecheckDecision.older:
        await _show((result as UpdateAvailable).manifest);
      case RecheckDecision.upToDate || RecheckDecision.notFound:
        _resetCard();
        _state = const UpdateIdle();
        notifyListeners();
        await _forgetSaved();
      case RecheckDecision.refused:
        // Not shown on the card (it is not a download the user started);
        // the side menu says why.
        _resetCard();
        _state = result;
        notifyListeners();
        await _forgetSaved();
    }
  }

  Future<void> _show(UpdateManifest manifest) async {
    _resetCard();
    _manifest = manifest;
    final refusal = _refusal;
    if (refusal != null && refusal.$1 == manifestKey(manifest)) {
      _refusedManifestKey = refusal.$1;
      _failedWhileUpdating = true;
      _state = UpdateFailed(refusal.$2);
      notifyListeners();
      return;
    }
    _installer!.adopt(manifest);
    _state = UpdateAvailable(manifest);
    notifyListeners();
    await _save(manifest);
    await _skipDownloadIfAlreadyPresent(manifest);
  }

  void _resetCard() {
    // Another release, or none: what was asked for is gone.
    _dropRequest();
    _fromSaved = false;
    _savedFileReady = false;
    _failedDuringInstall = false;
    _failedWhileUpdating = false;
    _refusedManifestKey = null;
  }

  Future<void> _save(UpdateManifest manifest) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        savedUpdateKey,
        encodeSavedUpdate(repo: _repo, manifest: manifest),
      );
    } catch (e) {
      debugPrint('Could not save the update: $e');
    }
  }

  Future<void> _forgetSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(savedUpdateKey);
    } catch (e) {
      debugPrint('Could not delete the saved update: $e');
    }
  }

  Future<void> _saveRefusal(String key, IdentityMismatch reason) async {
    _refusal = (key, reason);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(refusalKey, encodeRefusal(key, reason));
      await prefs.remove(savedUpdateKey);
    } catch (e) {
      debugPrint('Could not save the refusal: $e');
    }
  }

  /// States of a download or install the user started.
  void _onState(UpdateState state) {
    if (state is UpdateFailed) {
      final reason = state.reason;
      final manifest = _manifest;
      // Refused after download (our checks) or by Android during install
      // (also a retry that fails before reporting progress).
      if (reason is IdentityMismatch &&
          (_state is UpdateVerifying ||
              _state is UpdateVerified ||
              _state is UpdateInstalling ||
              _state is UpdateFailed) &&
          manifest != null) {
        _refusedManifestKey = manifestKey(manifest);
        unawaited(_saveRefusal(_refusedManifestKey!, reason));
      }
      // Checks never come through this stream (see fetchLatest), so every
      // failure here is from a download or install the user started, even
      // one that failed before reporting progress: show it.
      _failedWhileUpdating = true;
      // A retry can fail before emitting a progress state of its own, so
      // keep the previous failure's classification in that case.
      if (_state is! UpdateFailed) {
        _failedDuringInstall =
            _state is UpdateVerified || _state is UpdateInstalling;
      }
      _afterUpdateFailure(reason);
    }
    if (state is UpdateDownloading) {
      final bytes = state.progress.bytesReceived;
      // More than it had when it last stopped: the restarts are working.
      if (bytes > _bytesAtStop) _autoResumes = 0;
      _lastBytes = bytes;
    }
    if (state is UpdateVerified) {
      _manifest = state.manifest;
      unawaited(_save(state.manifest));
    }
    _state = state;
    notifyListeners();
  }

  Future<bool> _isDownloaded(UpdateManifest manifest) async {
    try {
      return await _installer!.isDownloaded(manifest);
    } catch (e) {
      debugPrint('Could not check the downloaded update file: $e');
      return false;
    }
  }

  /// A previous [DigitInstaller.download] may have already fetched and
  /// verified this exact manifest's file without a follow-up install — e.g.
  /// the app was closed before the user tapped Install. Then start
  /// [DigitInstaller.download] right away (it finds the file and skips the
  /// transfer), so the card moves straight to "Install now".
  Future<void> _skipDownloadIfAlreadyPresent(UpdateManifest manifest) async {
    final installer = _installer;
    if (installer == null) return;
    _checkingExistingDownload = true;
    notifyListeners();
    bool alreadyDownloaded;
    try {
      alreadyDownloaded = await _isDownloaded(manifest);
    } finally {
      _checkingExistingDownload = false;
      notifyListeners();
    }
    final stillShown = _state is UpdateAvailable &&
        _manifest != null &&
        manifestKey(_manifest!) == manifestKey(manifest);
    if (alreadyDownloaded && stillShown) unawaited(installer.download());
  }

  static Stream<bool> _deviceConnectivityChanges() =>
      Connectivity().onConnectivityChanged.map(
            (result) =>
                result.contains(ConnectivityResult.wifi) ||
                result.contains(ConnectivityResult.mobile) ||
                result.contains(ConnectivityResult.ethernet),
          );

  static Future<bool> _deviceIsConnected() async {
    try {
      final result = await Connectivity().checkConnectivity();
      return result.contains(ConnectivityResult.wifi) ||
          result.contains(ConnectivityResult.mobile) ||
          result.contains(ConnectivityResult.ethernet);
    } catch (_) {
      // Unknown: let the request decide.
      return true;
    }
  }
}
