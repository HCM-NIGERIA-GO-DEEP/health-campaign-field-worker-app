import 'dart:async';

import 'package:digit_installer/digit_installer.dart';
import 'package:digit_ui_components/digit_components.dart';
import 'package:digit_ui_components/theme/ComponentTheme/toast_theme_data.dart';
import 'package:digit_ui_components/theme/digit_extended_theme.dart';
import 'package:digit_ui_components/widgets/atoms/digit_tag.dart';
import 'package:digit_ui_components/widgets/atoms/pop_up_card.dart';
import 'package:digit_ui_components/widgets/molecules/digit_card.dart';
import 'package:digit_ui_components/widgets/molecules/show_pop_up.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sync_service/blocs/sync/sync.dart';

import '../utils/environment_config.dart';
import '../utils/extensions/extensions.dart';
import 'app_update_controller.dart';
import 'update_decisions.dart';

/// Home-screen card that only appears while there's an update to act on —
/// available, downloading, ready to install, or a failed download/install.
/// Checks run in [AppUpdateController]; see there for when.
class InstallerCard extends StatefulWidget {
  const InstallerCard({
    super.key,
    @visibleForTesting this.controller,
    this.onSyncNow,
  });

  /// For tests only. The app gives none and uses
  /// [AppUpdateController.instance].
  final AppUpdateController? controller;

  /// Starts a sync, as Home's Sync tile does. "Sync now" shows on the card
  /// while Home is locked, so every role can sync (ruling P10).
  final VoidCallback? onSyncNow;

  @override
  State<InstallerCard> createState() => _InstallerCardState();
}

class _InstallerCardState extends State<InstallerCard> {
  late final _controller = widget.controller ?? AppUpdateController.instance;

  /// While a one-tap update waits to install, or a required update waits
  /// to be shown once: checks every second whether Home is on screen
  /// ([_homeOnScreen]).
  Timer? _homeGate;

  /// The "Update required" popup is open.
  bool _reminderOpen = false;

  @override
  void initState() {
    super.initState();
    // The "when the home screen opens" check; sync ticks cover the rest.
    _controller.checkForUpdate();
    _controller.addListener(_watchReadyToContinue);
    _watchReadyToContinue();
  }

  @override
  void dispose() {
    _controller.removeListener(_watchReadyToContinue);
    _homeGate?.cancel();
    super.dispose();
  }

  void _watchReadyToContinue() {
    if (_controller.readyToContinue ||
        _controller.reminderDue(_userIdOrNull())) {
      _homeGate ??= Timer.periodic(const Duration(seconds: 1), (_) {
        _tryContinue();
        _tryRemind();
      });
    } else {
      _homeGate?.cancel();
      _homeGate = null;
    }
  }

  /// Amit (Q1 a): when the download ends away from Home, the install starts
  /// the next time Home is on screen, in this run of the app. The install
  /// closes the app, so it never starts over a form, a popup, or while the
  /// app is in the background (Android would not show its screen there).
  void _tryContinue() {
    if (!mounted || !_controller.readyToContinue || !_mayContinueNow()) return;
    if (!_controller.continueAllowedFor(_userIdOrNull())) return;
    _run(
      UpdateAction.continueUpdate,
      // The server check before the install can take seconds: Home must
      // still be on screen when it ends.
      mayInstallNow: () => mounted && _mayContinueNow(),
    );
  }

  /// A required update covers the app, so only the foreground counts; a
  /// normal one waits for Home ([mayContinueNow]).
  bool _mayContinueNow() => mayContinueNow(
        blocked: _controller.blocked,
        resumed: WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed,
        homeOnScreen: _homeOnScreen(),
      );

  /// Amit (ruling 4): each user is told once per app start that a required
  /// update waits. It has no update button: the worker taps the card, so
  /// every rule has one way in. Only OK marks it as seen; a popup closed by
  /// other code opens again.
  Future<void> _tryRemind() async {
    final userId = _userIdOrNull();
    if (!mounted ||
        _reminderOpen ||
        !_controller.reminderDue(userId) ||
        !_homeOnScreen()) {
      return;
    }
    final version = _controller.manifest?.version;
    _reminderOpen = true;
    final Object? seen;
    try {
      seen = await showCustomPopup(
        context: context,
        // A stray tap beside the popup must not close it unread.
        barrierDismissible: false,
        builder: (popupContext) => Popup(
          title: 'Update required',
          description: 'Version $version must be installed on this phone. '
              'Sync your records, then start the update from the card on '
              'this screen. $requiredBeforeTapMessage',
          actions: [
            DigitButton(
              label: 'OK',
              type: DigitButtonType.primary,
              size: DigitButtonSize.large,
              onPressed: () =>
                  Navigator.of(popupContext, rootNavigator: true).pop(true),
            ),
          ],
        ),
      );
    } finally {
      // Also when the popup could not open: the next tick tries again. Left
      // set, the reminder would never show again in this run of the app.
      _reminderOpen = false;
    }
    if (seen == true && userId != null) _controller.markReminded(userId);
  }

  /// The app is in front and this card's route is the top route at every
  /// navigator level: no page and no dialog (any navigator) covers Home.
  bool _homeOnScreen() {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return false;
    }
    return routeChainIsCurrent(context);
  }

  /// The logged-in user, or null when no one is logged in.
  String? _userIdOrNull() {
    try {
      return context.loggedInUserUuid;
    } catch (_) {
      return null;
    }
  }

  /// Read fresh at each tap, for the user logged in at that moment.
  Future<int?> _pendingRecords() =>
      context.read<SyncBloc>().pendingSyncCount(context.loggedInUserUuid);

  /// Every tap goes through the controller: internet first, then a fresh
  /// check that the release on the card is still the one offered.
  Future<void> _run(
    UpdateAction action, {
    UpdateManifest? shownAtTap,
    int? agreedPending,
    bool Function()? mayInstallNow,
  }) async {
    final shown = shownAtTap ?? _controller.manifest;
    final result = await _controller.runAction(
      action,
      pendingRecords: _pendingRecords,
      shownAtTap: shown,
      userId: _userIdOrNull(),
      agreedPending: agreedPending,
      mayInstallNow: mayInstallNow,
    );
    // For the popup below. Not [shown]: this check can have lifted the
    // requirement, and "Update anyway" does nothing for a required release.
    // Not read after the popup: a release that arrives meanwhile is not the
    // one that the worker agreed to.
    final shownInPopup = _controller.manifest;
    if (!mounted) return;
    if (result.outcome == UpdateOutcome.recordsWaiting &&
        _controller.requiredNow) {
      await _showSyncFirst(result.pending);
      return;
    }
    if (result.outcome == UpdateOutcome.recordsWaiting) {
      // Before the download (Amit, Q2) the popup offers to update anyway;
      // with the file already verified, to install anyway.
      final verified =
          _controller.state is UpdateVerified || _controller.canRetryInstall;
      final goOn = await _askInstallAnyway(result.pending,
          beforeDownload: !verified);
      // Checked again after the popup: it can stay open a long time.
      if (goOn && mounted) {
        await _run(
          verified ? UpdateAction.installAnyway : UpdateAction.updateAnyway,
          shownAtTap: shownInPopup,
          agreedPending: result.pending,
        );
      }
      return;
    }
    final message =
        actionMessage(result.outcome, version: _controller.manifest?.version);
    if (message == null) return;
    Toast.showToast(
      context,
      message: message,
      type: toastTypeOf(result.outcome),
      sentenceCaseEnabled: false,
      digitToastThemeData: const DigitToastThemeData(maxLine: 4),
    );
  }

  /// Amit (ruling 2): a required update installs only with every record
  /// synced, so this popup has no "anyway" button.
  Future<void> _showSyncFirst(int? pending) async {
    final userId = _userIdOrNull();
    if (userId != null) context.read<SyncBloc>().add(SyncRefreshEvent(userId));
    await showCustomPopup(
      context: context,
      builder: (popupContext) => Popup(
        title: 'Sync first',
        description: requiredRecordsMessage(pending),
        actions: [
          DigitButton(
            label: 'OK',
            type: DigitButtonType.primary,
            size: DigitButtonSize.large,
            onPressed: () =>
                Navigator.of(popupContext, rootNavigator: true).pop(),
          ),
        ],
      ),
    );
  }

  Future<bool> _askInstallAnyway(int? pending,
      {required bool beforeDownload}) async {
    // Bring the card's count up to date, then say why nothing happened.
    context.read<SyncBloc>().add(SyncRefreshEvent(context.loggedInUserUuid));
    final anyway = beforeDownload ? 'Update anyway' : 'Install anyway';
    // A record the server keeps rejecting never leaves the count, so a
    // supervisor can still let the update through, knowing the risk.
    final installAnyway = await showCustomPopup(
      context: context,
      builder: (popupContext) => Popup(
        title: 'Records not synced',
        description: '${pending == null ? "Couldn't check for records waiting to sync." : _waitingToSyncMessage(pending)}\n\n'
            'If the new version has a problem, records that are not synced '
            'can be lost. $anyway only when your supervisor agrees.',
        actions: [
          DigitButton(
            label: 'Cancel',
            type: DigitButtonType.primary,
            size: DigitButtonSize.large,
            onPressed: () =>
                Navigator.of(popupContext, rootNavigator: true).pop(false),
          ),
          DigitButton(
            label: anyway,
            type: DigitButtonType.secondary,
            size: DigitButtonSize.large,
            onPressed: () =>
                Navigator.of(popupContext, rootNavigator: true).pop(true),
          ),
        ],
      ),
    );
    return installAnyway == true;
  }

  /// "Sync now" under the same rule as Home's Sync tile (ruling 10, P9).
  void _syncNow() {
    final env = envConfig.variables.envType;
    final allowed = manualSyncAllowed(
      prodBuild: env != EnvType.qa && env != EnvType.dev && env != EnvType.uat,
      homeLocked: _controller.homeLock.value,
      lastEnablesManualSync: _controller.lastEnablesManualSync,
    );
    if (allowed) {
      widget.onSyncNow?.call();
    } else {
      Toast.showToast(
        context,
        message: syncRunningMessage,
        type: ToastType.info,
        sentenceCaseEnabled: false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final info = _controller.packageInfo;
        final installer = _controller.installer;
        final locked = _controller.homeLock.value;
        if (info == null ||
            installer == null ||
            !(_controller.isVisible || locked)) {
          return _backBlocked(const SizedBox.shrink());
        }
        final state = _controller.state;
        final checkingExistingDownload = _controller.checkingExistingDownload;

        return _backBlocked(DigitCard(
          margin: const EdgeInsets.all(spacer2),
          children: [
            _Header(
              currentVersion: info.version,
              required: _controller.requiredNow,
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topCenter,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.topLeft,
                  children: [...previous, if (current != null) current],
                ),
                child: _StateView(
                  key: ValueKey((
                    state.runtimeType,
                    checkingExistingDownload,
                    _controller.fromSaved,
                  )),
                  state: state,
                  installer: installer,
                  manifest: _controller.manifest,
                  checkingExistingDownload: checkingExistingDownload,
                  fromSaved: _controller.fromSaved,
                  savedFileReady: _controller.savedFileReady,
                  busy: _controller.busy,
                  resumingByItself: _controller.resumingByItself,
                  updateRequested: _controller.updateRequested,
                  onUpdate: () => _run(UpdateAction.update),
                  onInstall: () => _run(UpdateAction.install),
                  // A failed install retries the install; anything else
                  // runs the whole update again.
                  onRetry: () => _run(_controller.canRetryInstall
                      ? UpdateAction.retry
                      : UpdateAction.update),
                  onOpenInstallScreen: _controller.openInstallConfirmation,
                  onCancelInstall: _controller.cancelInstall,
                ),
              ),
            ),
            if (_controller.checkingBeforeAction)
              const _ProgressView(label: 'Checking for the latest version…'),
            if (_controller.requiredNow &&
                !_controller.blocked &&
                (state is UpdateAvailable || state is UpdateVerified))
              const _BodyText(requiredBeforeTapMessage),
            if (locked) ...[
              const _BodyText(lockedCardMessage),
              if (widget.onSyncNow != null)
                _ActionButton(
                  label: 'Sync now',
                  icon: Icons.sync,
                  type: DigitButtonType.secondary,
                  enabled: !_controller.blocked,
                  onPressed: _syncNow,
                ),
            ],
          ],
        ));
      },
    );
  }

  /// On Android 13+ Back reaches Flutter only while Flutter has told
  /// Android that it handles Back. This makes Flutter say so while a
  /// required update covers the app, and work the answer out again when it
  /// ends. Around the hidden card too: a refused release hides the card
  /// while the app is still covered.
  Widget _backBlocked(Widget child) =>
      PopScope(canPop: !_controller.blocked, child: child);
}

/// Whether nothing covers the route that holds [context]: it is the top
/// route of its navigator, and at every navigator above, the top route is
/// the one that holds the navigator below. A page or a dialog pushed on any
/// level (Home sits in a nested router; popups go to the root navigator)
/// makes this false, and so does an open side menu (a drawer is not a
/// route: it is a local history entry of the route under it). Reads routes
/// only: pops nothing, and registers a dependency on [context] alone.
@visibleForTesting
bool routeChainIsCurrent(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route != null && (!route.isCurrent || route.willHandlePopInternally)) {
    return false;
  }
  var navigator = Navigator.maybeOf(context);
  while (navigator != null) {
    // Not Navigator.maybeOf: on a navigator's own context it returns that
    // navigator.
    final parent = navigator.context.findAncestorStateOfType<NavigatorState>();
    if (parent == null) return true;
    Route<dynamic>? top;
    // A predicate true for the first route it sees pops nothing.
    parent.popUntil((r) {
      top = r;
      return true;
    });
    final host = top;
    if (host is! ModalRoute || host.willHandlePopInternally) return false;
    final hostContext = host.subtreeContext;
    if (hostContext == null || !_isAncestor(hostContext, navigator.context)) {
      return false;
    }
    navigator = parent;
  }
  return true;
}

bool _isAncestor(BuildContext ancestor, BuildContext of) {
  var found = false;
  of.visitAncestorElements((element) {
    if (identical(element, ancestor)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

/// Runs an update check from the side menu and reports the result as a
/// toast, since the card itself stays hidden unless there's an update.
Future<void> checkForUpdateFromMenu(BuildContext context) async {
  final controller = AppUpdateController.instance;
  final outcome = await controller.checkNow();
  if (!context.mounted) return;

  Toast.showToast(
    context,
    message: menuCheckMessage(outcome, controller),
    type: menuToastTypeOf(outcome, controller),
    sentenceCaseEnabled: false,
    digitToastThemeData: const DigitToastThemeData(maxLine: 4),
  );
}

/// The colour of the message after a tap on the card: an error when the tap
/// could not go on.
@visibleForTesting
ToastType toastTypeOf(UpdateOutcome outcome) => switch (outcome) {
      UpdateOutcome.newer ||
      UpdateOutcome.replaced ||
      UpdateOutcome.older ||
      UpdateOutcome.upToDate ||
      UpdateOutcome.becameRequired =>
        ToastType.info,
      _ => ToastType.error,
    };

/// The colour of [menuCheckMessage].
@visibleForTesting
ToastType menuToastTypeOf(
  UpdateOutcome outcome,
  AppUpdateController controller,
) =>
    switch (outcome) {
      _ when _menuShowsRefusal(outcome, controller) => ToastType.error,
      UpdateOutcome.upToDate => ToastType.success,
      UpdateOutcome.noInternet ||
      UpdateOutcome.unreachable ||
      UpdateOutcome.refused =>
        ToastType.error,
      UpdateOutcome.notFound when _menuCountsCard(controller) =>
        ToastType.error,
      _ => ToastType.info,
    };

/// The side-menu toast after a check that ended in [outcome]. A refused
/// update on the card is named as refused: the check finds the same
/// release again, which alone would read as "available".
String menuCheckMessage(UpdateOutcome outcome, AppUpdateController controller) {
  final state = controller.state;
  if (_menuShowsRefusal(outcome, controller) &&
      state is UpdateFailed &&
      state.reason is IdentityMismatch) {
    return 'An update was found but refused. '
        '${_identityMessage(state.reason as IdentityMismatch)}';
  }
  return menuMessage(
    outcome,
    cardShown: _menuCountsCard(controller),
    version: controller.manifest?.version,
    currentVersion: controller.packageInfo?.version ?? '',
  );
}

/// Home shows an update to act on. While Home is locked its card is there
/// also after an install, when [AppUpdateController.isVisible] is false. A
/// refused card offers nothing to update to.
bool _menuCountsCard(AppUpdateController controller) =>
    (controller.isVisible || controller.homeLock.value) &&
    !controller.isRefused;

/// No answer (offline, server not reached) says nothing new: it is shown
/// as such, even over a refused card. So does no record: the refused update
/// is not offered any more.
bool _menuShowsRefusal(UpdateOutcome outcome, AppUpdateController controller) =>
    controller.isRefused &&
    outcome != UpdateOutcome.noInternet &&
    outcome != UpdateOutcome.unreachable &&
    outcome != UpdateOutcome.notFound;

class _Header extends StatelessWidget {
  const _Header({required this.currentVersion, required this.required});

  final String currentVersion;

  /// The update on the card is required for this phone.
  final bool required;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.digitTextTheme(context);
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(spacer2),
          decoration: BoxDecoration(
            color: theme.colorTheme.primary.primaryBg,
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.system_update_alt,
            color: theme.colorTheme.primary.primary1,
            size: spacer6,
          ),
        ),
        const SizedBox(width: spacer3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'App update',
                style: textTheme.headingS
                    .copyWith(color: theme.colorTheme.text.primary),
              ),
              const SizedBox(height: spacer1),
              Text(
                'Current version $currentVersion',
                style: textTheme.bodyS
                    .copyWith(color: theme.colorTheme.text.secondary),
              ),
            ],
          ),
        ),
        if (required) ...[
          const SizedBox(width: spacer2),
          const Tag(label: 'Required', type: TagType.warning),
        ],
      ],
    );
  }
}

class _StateView extends StatelessWidget {
  const _StateView({
    super.key,
    required this.state,
    required this.installer,
    required this.manifest,
    required this.checkingExistingDownload,
    required this.fromSaved,
    required this.savedFileReady,
    required this.busy,
    required this.resumingByItself,
    required this.updateRequested,
    required this.onUpdate,
    required this.onInstall,
    required this.onRetry,
    required this.onOpenInstallScreen,
    required this.onCancelInstall,
  });

  final UpdateState state;
  final DigitInstaller installer;
  final UpdateManifest? manifest;

  /// See [AppUpdateController.checkingExistingDownload].
  final bool checkingExistingDownload;

  /// See [AppUpdateController.fromSaved] and [AppUpdateController.savedFileReady].
  final bool fromSaved;
  final bool savedFileReady;

  /// A tap is being handled: buttons are disabled.
  final bool busy;

  /// See [AppUpdateController.resumingByItself].
  final bool resumingByItself;

  /// See [AppUpdateController.updateRequested].
  final bool updateRequested;

  final VoidCallback onUpdate;
  final VoidCallback onInstall;
  final VoidCallback onRetry;
  final VoidCallback onOpenInstallScreen;
  final VoidCallback onCancelInstall;

  /// "Version 1.2.3" when the in-flight manifest is known, else a generic
  /// fallback — keeps every in-progress label naming what's being fetched.
  String _versionLabel(String fallback) {
    final version = manifest?.version;
    return version == null ? fallback : 'version $version';
  }

  @override
  Widget build(BuildContext context) {
    return switch (state) {
      // The card is hidden in these — see AppUpdateController.isVisible.
      UpdateIdle() ||
      UpdateChecking() ||
      UpdateUpToDate() ||
      UpdateInstalled() =>
        const SizedBox.shrink(),
      UpdateAvailable(:final manifest) => checkingExistingDownload
          ? const _ProgressView(label: 'Checking for a previous download…')
          : _AvailableView(
              manifest: manifest,
              fromSaved: fromSaved,
              savedFileReady: savedFileReady,
              busy: busy,
              onUpdate: onUpdate,
              onInstall: onInstall,
            ),
      UpdateInitializing() => const _ProgressView(label: 'Preparing download…'),
      UpdateDownloading(:final progress) => _Section(children: [
          _ProgressView(
            label: 'Downloading ${_versionLabel('update')}',
            fraction: progress.fraction,
            detail: _transferDetail(
              progress.bytesReceived,
              progress.totalBytes,
              progress.bytesPerSecond,
            ),
          ),
          // Not for a background check of a file already on the phone.
          if (updateRequested)
            const _BodyText(
              'When the download ends, the update installs the next time '
              'this screen is open. The app then closes and reopens.',
            ),
        ]),
      UpdatePaused(:final progress) => _Section(children: [
          _ProgressView(
            label: 'Download paused',
            fraction: progress.fraction,
            detail: _transferDetail(
              progress.bytesReceived,
              progress.totalBytes,
            ),
          ),
          _ActionButton(
            label: 'Resume download',
            icon: Icons.play_arrow,
            enabled: !busy,
            onPressed: onUpdate,
          ),
        ]),
      UpdateVerifying() => const _ProgressView(label: 'Verifying download…'),
      UpdateVerified(:final manifest) =>
        _VerifiedView(manifest: manifest, busy: busy, onInstall: onInstall),
      // Android may show nothing and report nothing (its screen left with
      // Home or hidden behind the app), so the card offers a way on.
      UpdateInstalling(waitingForUser: true) => _Section(children: [
          _BodyText(
            'Confirm the update of ${_versionLabel('the app')} on the '
            'Android screen. If you cannot see that screen, open it again.',
          ),
          _ActionButton(
            label: 'Open install screen',
            icon: Icons.open_in_new,
            onPressed: onOpenInstallScreen,
          ),
          _ActionButton(
            label: 'Cancel install',
            icon: Icons.close,
            type: DigitButtonType.secondary,
            onPressed: onCancelInstall,
          ),
        ]),
      UpdateInstalling(:final fraction) => _ProgressView(
          label: 'Installing ${_versionLabel('update')}',
          fraction: fraction,
        ),
      UpdateFailed(:final reason) => _FailureView(
          reason: reason,
          installer: installer,
          busy: busy,
          resumingByItself: resumingByItself,
          onRetry: onRetry,
        ),
    };
  }
}

/// Shown for [UpdateVerified], with a warning while the sync count shows
/// records waiting. The tap counts again before installing and, when records
/// wait, asks before installing anyway, so a stale count here never lets an
/// install through unasked.
class _VerifiedView extends StatelessWidget {
  const _VerifiedView({
    required this.manifest,
    required this.busy,
    required this.onInstall,
  });

  final UpdateManifest manifest;
  final bool busy;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SyncBloc, SyncState>(
      builder: (context, syncState) {
        final pending = syncState.maybeWhen(
          pendingSync: (count) => count,
          orElse: () => 0,
        );
        return _Section(children: [
          _BodyText(
            'Version ${manifest.version} is downloaded and verified. '
            'The app will close and reopen to finish installing.',
          ),
          if (pending > 0)
            InfoCard(
              type: InfoType.warning,
              title: 'Sync first',
              description: _waitingToSyncMessage(pending),
              capitalizedLetter: false,
            ),
          _ActionButton(
            label: 'Install now',
            icon: Icons.install_mobile,
            enabled: !busy,
            onPressed: onInstall,
          ),
        ]);
      },
    );
  }
}

String _waitingToSyncMessage(int pending) =>
    '$pending ${pending == 1 ? 'record is' : 'records are'} waiting to sync. '
    'Sync them, then install, so no data is lost.';

/// Why an update is not for this app, in words a field supervisor can pass on.
String _identityMessage(IdentityMismatch reason) => switch (reason.field) {
      IdentityField.baseUrl =>
        'It is for another server (${reason.actual.isEmpty ? 'not named' : reason.actual}).',
      IdentityField.tenantId =>
        'It is for another tenant (${reason.actual.isEmpty ? 'not named' : reason.actual}).',
      IdentityField.packageName => reason.actual.isEmpty
          ? 'The downloaded file could not be read as an app.'
          : 'It is for another app.',
      IdentityField.signingCert =>
        'It is signed with another key than expected.',
      IdentityField.versionCode =>
        'The file is version code ${reason.actual}, not ${reason.expected} as announced.',
      IdentityField.installRefused => reason.actual.isEmpty
          ? 'Android refused to install it over this app.'
          : 'Android refused to install it over this app (${reason.actual}).',
    };

/// Shown for [UpdateAvailable]: what's new and how big it is — enough for a
/// field worker on metered data to decide now.
class _AvailableView extends StatelessWidget {
  const _AvailableView({
    required this.manifest,
    required this.fromSaved,
    required this.savedFileReady,
    required this.busy,
    required this.onUpdate,
    required this.onInstall,
  });

  final UpdateManifest manifest;

  /// Found in an earlier run and not yet confirmed: every action needs
  /// internet first, so the card says so before the tap.
  final bool fromSaved;

  /// The saved release's file is already on the phone.
  final bool savedFileReady;
  final bool busy;
  final VoidCallback onUpdate;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.digitTextTheme(context);
    final size = manifest.size;
    final releaseNotes = manifest.releaseNotes?.trim() ?? '';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Version ${manifest.version} is available',
          // headingXS is 12px on mobile — smaller than the body copy.
          style: textTheme.bodyS.copyWith(
            color: theme.colorTheme.text.primary,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (size != null && size > 0) ...[
          const SizedBox(height: spacer1),
          _BodyText('Download size ${_formatBytes(size)}'),
        ],
        if (releaseNotes.isNotEmpty) ...[
          const SizedBox(height: spacer3),
          _ReleaseNotes(releaseNotes),
        ],
        if (fromSaved) ...[
          const SizedBox(height: spacer3),
          InfoCard(
            type: InfoType.info,
            title: savedFileReady ? 'Downloaded' : 'Found earlier',
            description: savedFileReady
                ? 'Version ${manifest.version} is on this phone. Internet is '
                    'needed to check it is still the latest, then install.'
                : 'Internet is needed to download this update.',
            capitalizedLetter: false,
          ),
        ],
        const SizedBox(height: spacer4),
        fromSaved && savedFileReady
            ? _ActionButton(
                label: 'Install now',
                icon: Icons.install_mobile,
                enabled: !busy,
                onPressed: onInstall,
              )
            : _ActionButton(
                label: 'Update now',
                icon: Icons.system_update,
                enabled: !busy,
                onPressed: onUpdate,
              ),
      ],
    );
  }
}

/// Release notes clipped to [_collapsedLines], with a "Show more" toggle only
/// when they actually run longer. The card's [AnimatedSize] animates the
/// height change.
class _ReleaseNotes extends StatefulWidget {
  const _ReleaseNotes(this.text);

  final String text;

  static const _collapsedLines = 4;

  @override
  State<_ReleaseNotes> createState() => _ReleaseNotesState();
}

class _ReleaseNotesState extends State<_ReleaseNotes> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme
        .digitTextTheme(context)
        .bodyS
        .copyWith(color: theme.colorTheme.text.primary);

    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _ReleaseNotes._collapsedLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              maxLines: _expanded ? null : _ReleaseNotes._collapsedLines,
              overflow: _expanded ? null : TextOverflow.ellipsis,
              style: style,
            ),
            if (overflows)
              DigitButton(
                label: _expanded ? 'Show less' : 'Show more',
                suffixIcon: _expanded ? Icons.expand_less : Icons.expand_more,
                type: DigitButtonType.link,
                size: DigitButtonSize.medium,
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
          ],
        );
      },
    );
  }
}

/// Label + bar for every busy state. A null [fraction] renders an
/// indeterminate bar, so checking → preparing → downloading → verifying keep
/// the bar in the same place instead of swapping between spinner and bar.
class _ProgressView extends StatelessWidget {
  const _ProgressView({required this.label, this.fraction, this.detail});

  final String label;
  final double? fraction;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.digitTextTheme(context);
    final fraction = this.fraction;
    final detail = this.detail;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: textTheme.bodyS
                    .copyWith(color: theme.colorTheme.text.primary),
              ),
            ),
            if (fraction != null)
              Text(
                _formatPercent(fraction),
                style: textTheme.label
                    .copyWith(color: theme.colorTheme.primary.primary1),
              ),
          ],
        ),
        const SizedBox(height: spacer2),
        LinearProgressIndicator(
          value: fraction,
          semanticsLabel: label,
          backgroundColor: theme.colorTheme.generic.background,
          valueColor: AlwaysStoppedAnimation<Color>(
            theme.colorTheme.primary.primary1,
          ),
          minHeight: 7.0,
          borderRadius: BorderRadius.circular(spacer1),
        ),
        if (detail != null) ...[
          const SizedBox(height: spacer2),
          _BodyText(detail),
        ],
      ],
    );
  }
}

/// The failure card's text while the download waits to continue by itself.
@visibleForTesting
const resumingByItselfMessage =
    'The download stopped. It continues by itself when the connection '
    'works again. Tap Try again to continue now.';

/// The failure card's title for [reason].
String updateFailureTitle(UpdateFailure reason) => switch (reason) {
      UserCancelled() => 'Update cancelled',
      IdentityMismatch() => 'Update refused',
      InstallUnknownAppsNotPermitted() => 'Permission needed',
      InsufficientStorage() => 'Not enough storage',
      ChecksumMismatch() || SignatureMismatch() => 'Verification failed',
      _ => 'Update failed',
    };

const _noFileMessage =
    'The update file cannot be reached on the server. Try again later. '
    'If this happens again, tell the team that publishes updates.';

/// The failure card's text for [reason] — pattern-matched exhaustively so
/// a new [UpdateFailure] variant fails to compile here instead of silently
/// falling back to a raw `toString()`.
String updateFailureMessage(UpdateFailure reason) => switch (reason) {
      // The server did answer, but not with the file: it is gone, nobody may
      // have it, or its size is not named.
      ManifestParseFailure() => _noFileMessage,
      NetworkFailure(:final statusCode, :final message)
          when (statusCode ?? downloadStatusIn(message)) != null ||
              message.contains('no usable file size') =>
        _noFileMessage,
      // Only downloads show failures on the card; the download keeps
      // what it has and continues from there.
      NetworkFailure() =>
        'The internet connection was lost. Tap Try again to continue the '
            'download from where it stopped.',
      // The downloader deletes the file before reporting this.
      ChecksumMismatch() =>
        'The downloaded file does not match the published update, so it was '
            'deleted. Tap Try again to download it again. If this happens '
            'again, tell the team that publishes updates.',
      SignatureMismatch() =>
        "The downloaded app's signing certificate didn't match.",
      final IdentityMismatch mismatch => '${_identityMessage(mismatch)} '
          'Tell the team that publishes updates. The app checks again for '
          'a corrected update.',
      CertificatePinningFailure(:final host) =>
        'The secure connection to $host could not be verified.',
      UserCancelled() => 'The update was cancelled before it finished.',
      InstallUnknownAppsNotPermitted() =>
        'Allow this app to install updates: tap Open settings, turn on '
            '"Allow from this source", then come back and tap Try again.',
      UnsupportedPlatform(:final operation, :final platform) =>
        "$operation isn't supported on $platform.",
      InsufficientStorage(:final neededBytes, :final availableBytes) =>
        insufficientStorageMessage(
          neededBytes: neededBytes,
          availableBytes: availableBytes,
        ),
      InstallerError(:final message) => 'Installation failed: $message',
      DownloadIncomplete(:final bytesReceived, :final totalBytes) =>
        'The download stopped early (${_formatBytes(bytesReceived)} of '
            '${_formatBytes(totalBytes)}).',
      UnknownFailure(:final error) => 'Unexpected error: $error',
    };

class _FailureView extends StatelessWidget {
  const _FailureView({
    required this.reason,
    required this.installer,
    required this.busy,
    required this.resumingByItself,
    required this.onRetry,
  });

  final UpdateFailure reason;
  final DigitInstaller installer;
  final bool busy;

  /// The download starts again by itself: say so instead of asking for a tap.
  final bool resumingByItself;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return _Section(children: [
      InfoCard(
        type: reason is UserCancelled ? InfoType.warning : InfoType.error,
        title: resumingByItself
            ? 'Waiting to continue'
            : updateFailureTitle(reason),
        description: resumingByItself
            ? resumingByItselfMessage
            : updateFailureMessage(reason),
        // Its default sentence-casing lowercases hostnames, versions and
        // native error text.
        capitalizedLetter: false,
      ),
      if (reason is InstallUnknownAppsNotPermitted)
        _ActionButton(
          label: 'Open settings',
          icon: Icons.settings,
          type: DigitButtonType.secondary,
          onPressed: installer.openInstallUnknownAppsSettings,
        ),
      // Trying again downloads the same refused file.
      if (reason is! IdentityMismatch)
        _ActionButton(
          label: 'Try again',
          icon: Icons.refresh,
          enabled: !busy,
          onPressed: onRetry,
        ),
    ]);
  }
}

/// Stacks a state's blocks with consistent spacing between them.
class _Section extends StatelessWidget {
  const _Section({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: spacer4),
          children[i],
        ],
      ],
    );
  }
}

class _BodyText extends StatelessWidget {
  const _BodyText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme
          .digitTextTheme(context)
          .bodyS
          .copyWith(color: theme.colorTheme.text.secondary),
    );
  }
}

/// Full-width, large (48dp) so the card's one action is an easy tap target.
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.type = DigitButtonType.primary,
    this.enabled = true,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final DigitButtonType type;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return DigitButton(
      label: label,
      prefixIcon: icon,
      type: type,
      size: DigitButtonSize.large,
      mainAxisSize: MainAxisSize.max,
      isDisabled: !enabled,
      onPressed: onPressed,
    );
  }
}

/// "12.4 MB of 85.3 MB" (+ " · 1.2 MB/s" while transferring). Falls back to
/// just the received amount when the server didn't report a total. Takes
/// the fields rather than `DownloadProgress`, which `digit_installer`
/// doesn't re-export.
String _transferDetail(
  int bytesReceived,
  int totalBytes, [
  double bytesPerSecond = 0,
]) {
  final received = _formatBytes(bytesReceived);
  final amount =
      totalBytes > 0 ? '$received of ${_formatBytes(totalBytes)}' : received;
  return bytesPerSecond > 0
      ? '$amount · ${_formatBytes(bytesPerSecond)}/s'
      : amount;
}

/// The card text for [InsufficientStorage]: the amounts when known, what
/// to do, and that saved records are not touched (nothing of the update
/// is installed and the partial download is already deleted).
@visibleForTesting
String insufficientStorageMessage({int? neededBytes, int? availableBytes}) {
  final amounts = neededBytes != null && availableBytes != null
      ? 'The update needs ${_formatBytes(neededBytes)} of free space. This '
          'phone has ${_formatBytes(availableBytes)} free. '
      : 'This phone does not have enough free space for the update. ';
  return '${amounts}Delete files or apps you do not need, then tap Try '
      'again. Your saved records are not affected.';
}

String _formatBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}

String _formatPercent(double fraction) =>
    '${(fraction.clamp(0, 1) * 100).toStringAsFixed(0)}%';
