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
import 'release_source.dart';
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

/// One attempt at a required update: the release [key] and the user who
/// tapped. Kept apart from [_UpdateRequest], which is dropped when the
/// install starts.
typedef _RequiredRun = ({String key, String userId});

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
/// - A required update ([isRequired]) blocks the app from the tap until
///   Android installs ([blocked]); it needs a logged-in user and zero
///   records waiting to sync, and has no "anyway". The rules are enforced
///   here, so no button can skip them.
///
/// App-lifetime rather than owned by `InstallerCard`, so a download in
/// progress survives the home page being rebuilt or replaced.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController._()
      : _isConnected = _deviceIsConnected,
        _connectivityChanges = _deviceConnectivityChanges,
        _resumeDelays = defaultResumeDelays,
        _stopWaitingAfter = defaultStopWaitingAfter,
        _now = DateTime.now;

  /// A controller with [installer] already set up, and no background
  /// service or file clean-up.
  @visibleForTesting
  AppUpdateController.test({
    required DigitInstaller installer,
    required PackageInfo packageInfo,
    required Future<bool> Function() isConnected,
    String? expectedBaseUrl,
    String? expectedTenantId,
    DateTime Function()? now,
    Stream<bool> Function()? connectivityChanges,
    List<Duration>? resumeDelays,
    Duration? stopWaitingAfter,
  })  : _isConnected = isConnected,
        _connectivityChanges =
            connectivityChanges ?? (() => const Stream<bool>.empty()),
        _resumeDelays = resumeDelays ?? defaultResumeDelays,
        _stopWaitingAfter = stopWaitingAfter ?? defaultStopWaitingAfter,
        _now = now ?? DateTime.now {
    _expectedBaseUrl = expectedBaseUrl;
    _expectedTenantId = expectedTenantId;
    _starting = _attach(installer, packageInfo);
  }

  static final instance = AppUpdateController._();

  /// The updater installs APKs, so it runs on Android only. Not
  /// `defaultTargetPlatform`: that says Android in a test on a computer.
  static bool get isSupported => Platform.isAndroid;

  /// SharedPreferences key of the last update found ([encodeSavedUpdate]).
  static const savedUpdateKey = 'app_update_saved';

  /// SharedPreferences key of the last release refused ([encodeRefusal]).
  static const refusalKey = 'app_update_refused';

  /// Automatic restarts of a one-tap update's download in a row without it
  /// downloading more (Amit: "capped at a few tries").
  static const maxAutoResumes = 3;

  /// Wait before each automatic restart; the last one repeats.
  static const defaultResumeDelays = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  /// How long an install under the block may report nothing before the
  /// block offers "Stop waiting".
  static const defaultStopWaitingAfter = Duration(minutes: 5);

  final Future<bool> Function() _isConnected;

  /// True whenever the phone gets a connection (wifi, mobile, ethernet).
  final Stream<bool> Function() _connectivityChanges;
  final List<Duration> _resumeDelays;
  final Duration _stopWaitingAfter;
  final DateTime Function() _now;

  Future<void>? _starting;
  PackageInfo? _packageInfo;
  DigitInstaller? _installer;
  String? _expectedBaseUrl;
  String? _expectedTenantId;
  Future<UpdateState>? _inFlightFetch;

  /// Shortest time between two auto-sync-tick checks: ticks come several
  /// times a minute. From the release record, in memory only.
  Duration _checkInterval = minCheckInterval;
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

  /// Key of the release whose download was started last ([_download]). Null
  /// once its reports do not count any more: another release was shown, or
  /// this phone refused the file.
  String? _downloadKey;

  /// That download only looks for a file already on the phone, and nothing of
  /// the file was seen yet ([_skipDownloadIfAlreadyPresent]).
  bool _lookingForFile = false;

  /// The last refusal ([isRefusalOf]) and why, also kept across restarts.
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

  /// Bytes the download had: last reported, and the most at any stop.
  int _lastBytes = 0;
  int _bytesAtStop = 0;

  /// An automatic restart is waiting for its delay or for a connection.
  bool _resumePending = false;
  Timer? _resumeTimer;
  StreamSubscription<bool>? _resumeWait;

  /// Bumped by every cancel, so a wait already under way does nothing.
  int _resumeGeneration = 0;

  /// The required update that blocks the app now.
  _RequiredRun? _requiredRun;

  /// install() of a required update was called and has not returned.
  bool _installCalled = false;

  /// An install that began under the rules of a required update has not
  /// returned. Unlike [_installCalled] it outlives the run, and the release
  /// can be a normal one by then: the server's answer at the tap can lift
  /// the requirement.
  bool _requiredInstallOpen = false;

  /// The worker confirmed the install on Android's screen.
  bool _confirmed = false;

  /// The run has made no progress for [_stopWaitingAfter]: the block
  /// offers "Stop waiting".
  bool _canStopWaiting = false;
  Timer? _stopWaitingTimer;

  /// The phase at the last notification: a new phase is progress.
  RequiredPhase? _lastPhase;

  /// Home is locked (design D8): set only when the value changes.
  final _homeLock = ValueNotifier<bool>(false);

  /// The `enablesManualSync` of the background service's last event.
  bool? _lastEnablesManualSync;

  /// Users who saw the "Update required" reminder in this run of the app.
  final _reminded = <String>{};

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

  /// For the required rule: an unreadable build number is "not required",
  /// not "below every number".
  int? get _buildOrNull => int.tryParse(_packageInfo?.buildNumber ?? '');

  /// A required update runs: the app is covered until it ends.
  bool get blocked => _requiredRun != null;

  /// The card offers a required update (a refused release is not one): the
  /// "Required" tag and the reminder follow this.
  bool get requiredNow {
    final shown = _shown;
    return shown != null && !isRefused && isRequired(shown, _buildOrNull);
  }

  /// What the required update is doing, or null when none runs.
  RequiredPhase? get requiredPhase {
    final run = _requiredRun;
    return run == null ? null : _phaseOf(run);
  }

  RequiredPhase? _phaseOf(_RequiredRun run) => requiredPhaseOf(
        _state,
        busy: _busy,
        resumePending: _resumePending,
        runRequested: _request?.key == run.key,
        installCalled: _installCalled,
        confirmed: _confirmed,
      );

  /// The run has made no progress for a long time: the block offers
  /// "Stop waiting".
  bool get canStopWaiting => _canStopWaiting;

  /// Home is locked: only the allow-listed tiles, the card and the side
  /// menu work. Tells its listeners only when the value flips.
  ValueListenable<bool> get homeLock => _homeLock;

  /// Worked out each time, never stored. `_manifest` is never cleared, so an
  /// "up to date" answer (also a retired release) ends the lock through
  /// [UpdateIdle].
  bool get _homeLocked {
    final manifest = _manifest;
    return manifest != null &&
        _state is! UpdateIdle &&
        isHomeLocked(manifest, _buildOrNull, refused: isRefused);
  }

  void _updateHomeLock() {
    final locked = _homeLocked;
    if (locked == _homeLock.value) return;
    debugPrint('Home lock ${locked ? 'on' : 'off'}: '
        '${_manifest?.version}, ${_state.runtimeType}');
    _homeLock.value = locked;
  }

  /// The background service's last word on manual sync: true allowed,
  /// false a sync runs now, null no event yet.
  bool? get lastEnablesManualSync => _lastEnablesManualSync;

  /// An event of the background service ('serviceRunning').
  @visibleForTesting
  void onServiceRunning(Map<String, dynamic>? event) {
    final allows = event?['enablesManualSync'];
    if (allows is bool) _lastEnablesManualSync = allows;
    // Sent with false once at the start of every auto-sync tick.
    if (allows == false) unawaited(_onSyncTick());
  }

  /// Whether to remind [userId] that a required update waits: once per user
  /// and run of the app, and only while the card rests on "Update now" or
  /// "Install now".
  bool reminderDue(String? userId) =>
      userId != null &&
      requiredNow &&
      !blocked &&
      !_busy &&
      !_checkingExistingDownload &&
      (_state is UpdateAvailable || _state is UpdateVerified) &&
      !_reminded.contains(userId);

  /// [userId] closed the reminder with OK.
  void markReminded(String userId) {
    _reminded.add(userId);
    notifyListeners();
  }

  /// "Back to Home" on the block: shown only while the download waits for
  /// a connection (and when a run has no phase). It ends the run and its
  /// automatic restart; "Try again" on the card starts again. Does nothing
  /// in every other phase: a required update has no Cancel in the app.
  void cancelRequiredUpdate() {
    final phase = requiredPhase;
    if (phase == null || phase == RequiredPhase.waiting) _endRequiredRun();
  }

  /// "Stop waiting" on the block, offered when [canStopWaiting]. A start or
  /// a file check that never reported again is turned into a failure, so
  /// the card shows "Try again" and is not left busy.
  void stopWaitingForInstall() {
    if (!_canStopWaiting) return;
    final stuck = _state is UpdateInitializing || _state is UpdateVerifying;
    _endRequiredRun();
    if (stuck) {
      _onState(const UpdateFailed(UnknownFailure('No progress for 5 minutes')));
    }
  }

  /// The logged-in user is now [userId] (null: no one). A run of another
  /// user ends: nothing new installs without a new tap.
  void endRequiredRunUnlessUser(String? userId) {
    final run = _requiredRun;
    if (run != null && run.userId != userId) _endRequiredRun();
  }

  void _endRequiredRun() {
    if (_requiredRun == null) return;
    _clearRequiredRun();
    notifyListeners();
  }

  /// Never stops a download. An install that waits on Android's screen is
  /// dropped: the worker could confirm it later, over records saved since.
  void _clearRequiredRun() {
    _dropRequest();
    _requiredRun = null;
    _installCalled = false;
    _confirmed = false;
    _stopStopWaitingTimer();
    _lastPhase = null;
    final installer = _installer;
    if (installer != null && installer.waitingForInstallConfirmation) {
      unawaited(installer.cancelInstall());
    }
  }

  void _stopStopWaitingTimer() {
    _stopWaitingTimer?.cancel();
    _stopWaitingTimer = null;
    _canStopWaiting = false;
  }

  /// A required update blocks only while something moves: before every
  /// notification, a run with no phase, or whose release is no longer the
  /// one on the card, ends here. So no path can leave the app covered with
  /// nothing running.
  @override
  void notifyListeners() {
    final run = _requiredRun;
    if (run != null) {
      final manifest = _manifest;
      final phase = _phaseOf(run);
      if (phase == null ||
          manifest == null ||
          manifestKey(manifest) != run.key) {
        _clearRequiredRun();
      } else if (phase == RequiredPhase.waiting) {
        // "Back to Home" is on that screen.
        _stopStopWaitingTimer();
        _lastPhase = phase;
      } else {
        if (phase != _lastPhase) {
          _stopStopWaitingTimer();
          _lastPhase = phase;
        }
        if (!_canStopWaiting) {
          _stopWaitingTimer ??= Timer(_stopWaitingAfter, () {
            _stopWaitingTimer = null;
            _canStopWaiting = true;
            notifyListeners();
          });
        }
      }
    }
    _updateHomeLock();
    super.notifyListeners();
  }

  /// The release the card offers, or null when the card is hidden.
  UpdateManifest? get _shown => isVisible ? _manifest : null;

  /// Sets up the installer, restores the saved update and subscribes to the
  /// auto-sync tick. Idempotent.
  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    if (!isSupported) return;
    _expectedBaseUrl = envConfig.variables.baseUrl;
    _expectedTenantId = envConfig.variables.tenantId;
    final info = await PackageInfo.fromPlatform();
    final installer = DigitInstaller(
      installerConfigFor(
        baseUrl: envConfig.variables.baseUrl,
        mdmsPath: envConfig.variables.mdmsApiPath,
        tenantId: envConfig.variables.tenantId,
        packageName: info.packageName,
        onCheckInterval: setCheckInterval,
      ),
    );
    await _attach(installer, info);
    unawaited(deleteStaleDownloads());

    // See background_service.dart: false when a sync starts, true when done.
    FlutterBackgroundService().on('serviceRunning').listen(onServiceRunning);
  }

  /// This app updates from the server it already uses: its record in MDMS
  /// and its file in the file service. No request sends a login.
  @visibleForTesting
  static DigitInstallerConfig installerConfigFor({
    required String baseUrl,
    required String mdmsPath,
    required String tenantId,
    required String packageName,
    void Function(Object? minutes)? onCheckInterval,
  }) {
    final source = ReleaseSource(
      baseUrl: baseUrl,
      mdmsPath: mdmsPath,
      tenantId: tenantId,
      packageName: packageName,
      onCheckInterval: onCheckInterval,
    );
    return DigitInstallerConfig(
      manifestLoader: source.loadRecord,
      downloadUrlResolver: source.resolveDownloadUrl,
      // The install always kills this app's process — see
      // DigitInstallerConfig.reopenAfterInstall — so relaunch afterward
      // instead of leaving the user on the home screen.
      reopenAfterInstall: true,
      // UAT and PROD builds share one package name, so only these keep
      // a build from installing an APK made for another server.
      expectedBaseUrl: baseUrl,
      expectedTenantId: tenantId,
    );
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
      // Home locks before the file check; no notify, so the card and the
      // reminder do not change until it ends.
      _updateHomeLock();
      _savedFileReady = await _isDownloaded(saved);
    } catch (e) {
      debugPrint('Could not read the saved update: $e');
    }
  }

  /// Deletes update files left by earlier runs: the APK of the update that
  /// was installed (the install ends this process before anything can
  /// delete it) and partial downloads of releases no longer offered. Only
  /// at start: the native download service outlives the app.
  @visibleForTesting
  Future<void> deleteStaleDownloads() async {
    // Read before anything is awaited: a check can confirm the saved release
    // meanwhile, and its file must stay.
    final manifest = _manifest;
    final keepTaskId = _fromSaved && manifest != null
        ? DigitInstaller.taskIdFor(manifest)
        : null;
    try {
      final support = await getApplicationSupportDirectory();
      await deleteOldDownloadFolder(support);
      await deleteStaleUpdateFiles(
        Directory('${support.path}${Platform.pathSeparator}digit_downloader'),
        keepTaskId: keepTaskId,
        now: _now(),
      );
    } catch (e) {
      debugPrint('Could not delete old update files: $e');
    }
  }

  /// The `checkIntervalMinutes` of the release record that was read last, as
  /// it stands there ([checkIntervalFrom]).
  void setCheckInterval(Object? minutes) =>
      _checkInterval = checkIntervalFrom(minutes);

  Future<void> _onSyncTick() async {
    final now = _now();
    final last = _lastTickCheck;
    // While Home is locked the phone must learn soon that the lock is lifted.
    final interval = _homeLocked ? minCheckInterval : _checkInterval;
    if (last != null &&
        !now.isBefore(last) &&
        now.difference(last) < interval) {
      return;
    }
    _lastTickCheck = now;
    // Ticks also come without a network: such a one asked nobody, so the next
    // one checks again.
    if (await checkForUpdate() == UpdateOutcome.noInternet) {
      _lastTickCheck = null;
    }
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
    // While Home is locked and no run is active a check always asks, so a
    // release that lifts the lock reaches the phone.
    if (!userAsked &&
        isVisible &&
        !isRefused &&
        !_fromSaved &&
        !(_homeLocked && !blocked)) {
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
    const skipped = (outcome: UpdateOutcome.skipped, pending: null);
    const becameRequired =
        (outcome: UpdateOutcome.becameRequired, pending: null);
    // A required update blocks the app from the tap, so its run starts
    // before anything is awaited: start() can still be pending (Home rebuilt
    // while the saved file is looked for), and a form opened in that time
    // would be covered half-way.
    final atTap = _installer == null ? null : shownAtTap ?? _manifest;
    final startsRun = atTap != null &&
        (action == UpdateAction.update ||
            action == UpdateAction.install ||
            action == UpdateAction.retry) &&
        isRequired(atTap, _buildOrNull);
    if (startsRun) {
      if (_busy || _working) {
        return (outcome: UpdateOutcome.busy, pending: null);
      }
      // No user, no count of their records: a required update needs both.
      if (userId == null) {
        return (outcome: UpdateOutcome.recordsWaiting, pending: null);
      }
      // A restart that still waits was asked for before this tap. It must not
      // download under the block of a run that ends before its count.
      if (_resumePending) _dropRequest();
      _requiredRun = (key: manifestKey(atTap), userId: userId);
    } else {
      await start();
    }
    final installer = _installer;
    final tap = shownAtTap ?? _manifest;
    if (installer == null || tap == null) return skipped;
    if (!startsRun && (_busy || _working)) {
      return (outcome: UpdateOutcome.busy, pending: null);
    }
    // A run ends as it began, also when the release was required only until
    // the check of its own tap.
    final required = isRequired(tap, _buildOrNull) || blocked;
    // A required update has no "anyway".
    if (required &&
        (action == UpdateAction.updateAnyway ||
            action == UpdateAction.installAnyway)) {
      return skipped;
    }
    _UpdateRequest? request;
    if (action == UpdateAction.continueUpdate) {
      // One go per request: whatever this ends in, a later install needs a
      // tap, so nothing loops (Cancel install returns to the verified file).
      request = _request;
      _dropRequest();
      // A required update installs only under its block. A request can be
      // left without one: a normal one-tap update whose release a check in
      // the menu found required since.
      if (required && !blocked) {
        notifyListeners();
        return request == null ? skipped : becameRequired;
      }
    }
    // Every step of a required update belongs to its run: once the run has
    // ended (Cancel, "Stop waiting", another user), the step does nothing
    // more and shows nothing. [UpdateAction.download] has no run.
    final needsRun = required && action != UpdateAction.download;
    _busy = true;
    notifyListeners();
    try {
      if (startsRun) await start();
      final online = await _isConnected();
      if (needsRun && !blocked) return skipped;
      if (!online) {
        return (outcome: UpdateOutcome.noInternet, pending: null);
      }
      final result = await _fetch();
      if (needsRun && !blocked) return skipped;
      final decision = recheckDecision(result, shown: tap);
      final wasRefused = isRefused;
      await _apply(result, fromAction: true);
      if (decision != RecheckDecision.same) {
        return (outcome: outcomeOf(decision), pending: null);
      }
      if (_working) return (outcome: UpdateOutcome.busy, pending: null);
      // The record names the wrong signing key again: nothing to download.
      if (isRefused && !wasRefused) {
        return (outcome: UpdateOutcome.refused, pending: null);
      }
      // A required update starts at a tap, with its block and a count of the
      // records: not half-way through a normal one. The card shows it now,
      // and the next tap starts it.
      if (!required && requiredNow) {
        _dropRequest();
        return becameRequired;
      }
      if (action != UpdateAction.continueUpdate) {
        // A tap that acts ends what was asked before (an update or Install
        // now starts its own); a normal one that stopped earlier (offline, a
        // newer release) leaves a waiting restart alone.
        _dropRequest();
      }
      return await _perform(action, installer, pendingRecords,
          request: request,
          userId: userId,
          agreedPending: agreedPending,
          mayInstallNow: mayInstallNow,
          required: needsRun);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// "Open install screen" while Android waits for the user to confirm.
  /// Local only: no internet or busy check, since the install that waits
  /// keeps [busy] set until it ends.
  /// For a required update only under its block: after the block ended,
  /// Android's screen must not come back over records saved since.
  Future<void> openInstallConfirmation() async {
    if (_installLostItsBlock) return;
    await _installer?.openInstallConfirmation();
  }

  /// The install that runs needs the block of a required update, and that
  /// block has ended.
  bool get _installLostItsBlock {
    final manifest = _manifest;
    return !blocked &&
        (_requiredInstallOpen ||
            (manifest != null && isRequired(manifest, _buildOrNull)));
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
    required bool required,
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
          return _installWhenSynced(installer, pendingRecords,
              required: required);
        }
        return _startUpdate(
          installer,
          pendingRecords,
          userId: userId,
          askFirst: action == UpdateAction.update,
          agreedPending: agreedPending,
          required: required,
        );
      case UpdateAction.continueUpdate:
        final state = _state;
        if (request == null ||
            state is! UpdateVerified ||
            manifestKey(state.manifest) != request.key) {
          return (outcome: UpdateOutcome.skipped, pending: null);
        }
        final pending = await _countPending(pendingRecords);
        if (required && !blocked) {
          return (outcome: UpdateOutcome.skipped, pending: null);
        }
        // Home can be covered by now (the check above took a while): wait
        // for it again, with the request kept.
        if (mayInstallNow != null && !mayInstallNow()) {
          _request = request;
          return (outcome: UpdateOutcome.skipped, pending: null);
        }
        // A required update installs only with every record synced,
        // whatever an older request agreed to.
        if (required
            ? pending != 0
            : !installWithoutAsking(
                pendingNow: pending,
                consented: request.consented,
              )) {
          return (outcome: UpdateOutcome.recordsWaiting, pending: pending);
        }
        await (required ? _installRequired(installer) : installer.install());
        return done;
      case UpdateAction.download:
        unawaited(_download(installer));
        return done;
      case UpdateAction.retry:
        // The verified file can be gone (storage cleared): download it again.
        if (canRetryInstall) {
          return _installWhenSynced(installer, pendingRecords,
              required: required);
        }
        if (required) return _startRequiredUpdate(installer, pendingRecords, userId);
        unawaited(_download(installer));
        return done;
      case UpdateAction.install:
        if (_state is! UpdateVerified) {
          if (required) return _startRequiredUpdate(installer, pendingRecords, userId);
          // A file already on disk is only checked, not fetched again.
          await _download(installer);
          if (_state is! UpdateVerified) return done;
        }
        return _installWhenSynced(installer, pendingRecords,
            required: required);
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
    required bool required,
  }) async {
    const skipped = (outcome: UpdateOutcome.skipped, pending: null);
    final allowed = await _mayInstallApps();
    if (required && !blocked) return skipped;
    if (!allowed) {
      _dropRequest();
      _failedWhileUpdating = true;
      _failedDuringInstall = false;
      _state = const UpdateFailed(InstallUnknownAppsNotPermitted());
      notifyListeners();
      return (outcome: UpdateOutcome.permissionNeeded, pending: null);
    }
    final pending = await _countPending(pendingRecords);
    // Downloads only under its block; nothing is awaited from here to the
    // download call.
    if (required && !blocked) return skipped;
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
    unawaited(_download(installer));
    return (outcome: UpdateOutcome.done, pending: null);
  }

  /// "Install now" or "Try again" of a required update whose file must still
  /// be checked or fetched: the whole update, so records are counted first,
  /// a dropped download restarts by itself and the card installs the file.
  Future<ActionResult> _startRequiredUpdate(
    DigitInstaller installer,
    PendingRecordCount pendingRecords,
    String? userId,
  ) =>
      _startUpdate(installer, pendingRecords,
          userId: userId, askFirst: true, required: true);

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
    // The most, not the last: a storage that begins at zero each time would
    // get "more bytes" again and again, and never reach the limit.
    if (_lastBytes > _bytesAtStop) _bytesAtStop = _lastBytes;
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
    if (stillAsked) unawaited(_download(installer));
  }

  /// Every download of this controller. It remembers for which release, so
  /// that [_onState] knows a late report. It always ends in a state, never in
  /// an exception. [lookingForFile]: nobody asked for it, it only finds a file
  /// already on the phone.
  Future<void> _download(DigitInstaller installer,
      {bool lookingForFile = false}) {
    _downloadKey = manifestKey(_manifest!);
    _lookingForFile = lookingForFile;
    return installer.download();
  }

  Future<ActionResult> _installWhenSynced(
    DigitInstaller installer,
    PendingRecordCount pendingRecords, {
    required bool required,
  }) async {
    final pending = await installWhenSynced(
      pendingRecords: pendingRecords,
      install: required ? () => _installRequired(installer) : installer.install,
    );
    if (required && !blocked) {
      return (outcome: UpdateOutcome.skipped, pending: null);
    }
    return pending == 0
        ? (outcome: UpdateOutcome.done, pending: null)
        : (outcome: UpdateOutcome.recordsWaiting, pending: pending);
  }

  /// Every install() of a required update. Only under its block, with
  /// nothing awaited between that check and the call. The mark moves the
  /// block to "Preparing to install", which has no Cancel, before the
  /// installer reads the permission and the file.
  Future<void> _installRequired(DigitInstaller installer) async {
    if (!blocked) return;
    _installCalled = true;
    _requiredInstallOpen = true;
    notifyListeners();
    try {
      await installer.install();
    } catch (_) {
      // The installer says nothing more: the app must not stay covered
      // with no Cancel.
      _endRequiredRun();
      rethrow;
    } finally {
      _installCalled = false;
      _requiredInstallOpen = false;
    }
  }

  /// Brings the card in line with a server answer.
  Future<void> _apply(UpdateState result, {required bool fromAction}) async {
    // A download started meanwhile owns the card.
    if (_working) return;
    final shown = _shown;
    final change = cardChangeFor(
      recheckDecision(result, shown: shown),
      // Home can be locked with no card: after an install this app can still
      // run for a moment.
      releaseShown: shown != null || _homeLocked,
      contentChanged: shown != null &&
          result is UpdateAvailable &&
          !sameContent(result.manifest, shown),
    );
    switch (change) {
      case CardChange.keep:
        return;
      case CardChange.confirm:
        if (!_fromSaved) return;
        await _confirm((result as UpdateAvailable).manifest,
            fromAction: fromAction);
      case CardChange.takeOver:
        await _takeOver((result as UpdateAvailable).manifest,
            fromAction: fromAction);
      case CardChange.show:
        await _show((result as UpdateAvailable).manifest);
      case CardChange.close:
        _resetCard();
        _state = const UpdateIdle();
        notifyListeners();
        await _forgetSaved();
      case CardChange.refuse:
        // Not shown on the card (it is not a download the user started);
        // the side menu says why.
        _resetCard();
        _state = result;
        notifyListeners();
        await _forgetSaved();
    }
  }

  /// The server offers the release on the card.
  Future<void> _confirm(UpdateManifest manifest,
      {required bool fromAction}) async {
    final fromSaved = _fromSaved;
    _installer!.adopt(manifest);
    _fromSaved = false;
    notifyListeners();
    // An action downloads by itself; a background confirmation of a file
    // already on disk moves the card to "Install now".
    if (fromSaved && !fromAction && _savedFileReady) {
      await _skipDownloadIfAlreadyPresent(manifest);
    }
  }

  /// The release on the card with other content: another lock, requirement,
  /// address or text. The file, the update that was asked for and a refusal
  /// belong to the release and stay, so this is not [_show].
  Future<void> _takeOver(UpdateManifest manifest,
      {required bool fromAction}) async {
    // The signing key in the record was corrected, or is wrong again.
    if (isRefused != isRefusalOf(manifest, _refusal?.$1)) {
      return _show(manifest);
    }
    _manifest = manifest;
    // The card reads the release from the state.
    _state = switch (_state) {
      UpdateAvailable() => UpdateAvailable(manifest),
      UpdateVerified(:final filePath) => UpdateVerified(filePath, manifest),
      final other => other,
    };
    // A refused release is not saved: a restart must not offer it.
    if (!isRefused) unawaited(_save(manifest));
    await _confirm(manifest, fromAction: fromAction);
  }

  Future<void> _show(UpdateManifest manifest) async {
    _resetCard();
    // Another release: what a download still reports is not about it. Also not
    // when the first release comes back later.
    if (manifestKey(manifest) != _downloadKey) _downloadKey = null;
    _manifest = manifest;
    // Also for a refused release: the installer must never keep another
    // release than the card, or its file would get the name of this one.
    _installer!.adopt(manifest);
    final refusal = _refusal;
    if (refusal != null && isRefusalOf(manifest, refusal.$1)) {
      _failedWhileUpdating = true;
      _state = UpdateFailed(refusal.$2);
      notifyListeners();
      // The release saved before is not offered any more.
      await _forgetSaved();
      return;
    }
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
  }

  Future<void> _save(UpdateManifest manifest) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        savedUpdateKey,
        encodeSavedUpdate(manifest: manifest),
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

  /// States of a download or install of the release on the card.
  void _onState(UpdateState state) {
    final manifest = _manifest;
    // A download can end long after "Stop waiting". When the card is closed
    // by then, or shows another release, nothing of that report counts: it
    // must not bring back an old release or its lock.
    if (!isVisible ||
        manifest == null ||
        manifestKey(manifest) != _downloadKey) {
      return;
    }
    if (_lookingForFile && state is! UpdateInitializing) {
      _lookingForFile = false;
      // No link or no answer: the worker started nothing, so there is nothing
      // to say. "Update now" tries again.
      if (state is UpdateFailed) {
        _state = UpdateAvailable(manifest);
        notifyListeners();
        return;
      }
    }
    var refusedAs = manifestKey(manifest);
    if (state case UpdateFailed(reason: SignatureMismatch(:final expectedSha256?, :final actualSha256))
        when actualSha256.isNotEmpty &&
            expectedSha256 == manifest.signingCertSha256) {
      // The file is read, and the record names another key: no download can
      // pass, so it is a refusal like the others. Not when the record was
      // corrected since this download started.
      refusedAs = wrongKeyRefusal(manifest);
      state = UpdateFailed(IdentityMismatch(
        field: IdentityField.signingCert,
        expected: expectedSha256,
        actual: actualSha256,
      ));
    }
    if (state is UpdateVerified) {
      // The newest content: a check can have changed it since the download
      // started.
      state = UpdateVerified(state.filePath, manifest);
      unawaited(_save(manifest));
    }
    if (state is UpdateFailed) {
      final reason = state.reason;
      // Refused after download (our checks) or by Android during install
      // (also a retry that fails before reporting progress).
      if (reason is IdentityMismatch &&
          (_state is UpdateVerifying ||
              _state is UpdateVerified ||
              _state is UpdateInstalling ||
              _state is UpdateFailed)) {
        unawaited(_saveRefusal(refusedAs, reason));
        // Final for this file: an older download of it that ends later must
        // not offer it, or lock Home with it, again.
        _downloadKey = null;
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
    // A download report with no new bytes is not progress for "Stop waiting"
    // (the first report of a download is a new phase, which is).
    final noNewBytes =
        state is UpdateDownloading && state.progress.bytesReceived <= _lastBytes;
    if (state is UpdateDownloading) {
      final bytes = state.progress.bytesReceived;
      // More than it had at any stop: the restarts are working.
      if (bytes > _bytesAtStop) _autoResumes = 0;
      _lastBytes = bytes;
    }
    // Progress after the wait on Android's screen: the worker confirmed.
    final before = _state;
    _confirmed = state is UpdateInstalling &&
        !state.waitingForUser &&
        (_confirmed || (before is UpdateInstalling && before.waitingForUser));
    // A report: the wait for "Stop waiting" starts again.
    if (!noNewBytes) _stopStopWaitingTimer();
    _state = state;
    notifyListeners();
    // A required update's install may wait on Android's screen only under
    // its block ("Stop waiting" or another user ended it during the copy).
    if (state is UpdateInstalling &&
        state.waitingForUser &&
        _installLostItsBlock) {
      unawaited(_installer?.cancelInstall());
    }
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
    if (alreadyDownloaded && stillShown) {
      unawaited(_download(installer, lookingForFile: true));
    }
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
