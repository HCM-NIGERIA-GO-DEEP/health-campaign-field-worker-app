import 'package:digit_installer/digit_installer.dart';
import 'package:digit_ui_components/digit_components.dart';
import 'package:digit_ui_components/theme/digit_extended_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_update_controller.dart';
import 'update_decisions.dart';

/// Covers the whole app while a required update runs
/// ([AppUpdateController.blocked]): every screen, the side menu and every
/// popup are under it. Built in `MaterialApp.router(builder:)`, above the
/// root navigator, so no code that closes "the top screen" can close it.
class RequiredUpdateLayer extends StatefulWidget {
  const RequiredUpdateLayer({
    super.key,
    required this.controller,
    required this.child,
  });

  final AppUpdateController controller;
  final Widget child;

  @override
  State<RequiredUpdateLayer> createState() => _RequiredUpdateLayerState();
}

class _RequiredUpdateLayerState extends State<RequiredUpdateLayer>
    with WidgetsBindingObserver {
  /// The layer told Android that Flutter handles Back, and Flutter has not
  /// yet passed on what the app below really says.
  bool _forcedBack = false;

  /// What the app below said while Flutter could not pass it on.
  bool? _missedCanHandlePop;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Flutter drops a navigation report while the app is not in front
  /// (widgets/app.dart, `_defaultOnNavigationNotification`). A run that
  /// ends behind Android's install screen would so leave "Flutter handles
  /// Back" set, and Back on Home would close the app.
  bool get _flutterDropsReports => switch (WidgetsBinding.instance.lifecycleState) {
        null || AppLifecycleState.detached || AppLifecycleState.inactive => true,
        _ => false,
      };

  bool _onNavigation(NavigationNotification notification) {
    if (widget.controller.blocked) {
      // A popup closed by code under the block makes the root navigator
      // report "nothing handles Back"; Android would then send the app to
      // the background at the next Back.
      _forcedBack = true;
      _missedCanHandlePop = null;
      SystemNavigator.setFrameworkHandlesBack(true);
      return true;
    }
    if (_forcedBack) {
      if (_flutterDropsReports) {
        _missedCanHandlePop = notification.canHandlePop;
      } else {
        _forcedBack = false;
        _missedCanHandlePop = null;
      }
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final missed = _missedCanHandlePop;
    if (state != AppLifecycleState.resumed ||
        missed == null ||
        widget.controller.blocked) {
      return;
    }
    _forcedBack = false;
    _missedCanHandlePop = null;
    SystemNavigator.setFrameworkHandlesBack(missed);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      child: widget.child,
      builder: (context, child) {
        final blocked = controller.blocked;
        final state = controller.state;
        // The same shape blocked or not: a shape that changed would build
        // the whole app again at the tap and lose form and sync state.
        return Stack(
          alignment: Alignment.topLeft,
          fit: StackFit.expand,
          children: [
            NotificationListener<NavigationNotification>(
              onNotification: _onNavigation,
              child: IgnorePointer(
                ignoring: blocked,
                child: ExcludeFocus(
                  excluding: blocked,
                  child: ExcludeSemantics(excluding: blocked, child: child),
                ),
              ),
            ),
            if (blocked)
              RequiredUpdatePage(
                // A run always has a phase (the controller ends one that
                // has none); "waiting" shows "Back to Home", which ends it.
                phase: controller.requiredPhase ?? RequiredPhase.waiting,
                progress: state is UpdateDownloading
                    ? state.progress.fraction
                    : null,
                canStopWaiting: controller.canStopWaiting,
                onBackToHome: controller.cancelRequiredUpdate,
                onOpenInstallScreen: controller.openInstallConfirmation,
                onStopWaiting: controller.stopWaitingForInstall,
              )
            else
              const SizedBox.shrink(),
          ],
        );
      },
    );
  }
}

/// What the worker sees while a required update runs. Built from plain
/// values. No `Navigator` is above it: it opens no popup and no toast.
class RequiredUpdatePage extends StatelessWidget {
  const RequiredUpdatePage({
    super.key,
    required this.phase,
    this.progress,
    required this.canStopWaiting,
    required this.onBackToHome,
    required this.onOpenInstallScreen,
    required this.onStopWaiting,
  });

  final RequiredPhase phase;

  /// Download progress from 0 to 1, when known.
  final double? progress;

  /// The run has made no progress for a long time.
  final bool canStopWaiting;

  /// "Back to Home", only while the download waits for a connection.
  final VoidCallback onBackToHome;
  final VoidCallback onOpenInstallScreen;
  final VoidCallback onStopWaiting;

  static const _stopWaitingText =
      'The install may still finish and close the app. Do not start a form. '
      'If nothing happens, close the app and open it again.';

  /// "Stop waiting" before the file reaches Android: nothing installs.
  static const _slowText =
      'This is taking longer than usual. You can wait, or tap Stop Waiting to go back to Home.';

  String get _text => switch (phase) {
        RequiredPhase.checking => 'Checking for the latest version',
        RequiredPhase.preparing => 'Preparing download',
        RequiredPhase.downloading => 'Downloading',
        RequiredPhase.waiting =>
          'The download stopped. It starts again by itself when the connection works. '
              'You can wait here, or tap Back To Home and later tap Try Again on the update card.',
        RequiredPhase.verifying => 'Checking the update',
        RequiredPhase.copying => 'Preparing to install',
        RequiredPhase.confirm =>
          'Confirm the install on the Android screen. To cancel, tap Cancel '
              'on that screen.',
        RequiredPhase.installing => 'Installing. The app will close.',
      };

  /// No Cancel in the app (D9): the only way back is "Back to Home" while
  /// the download waits for a connection, or "Stop waiting".
  bool get _hasBackToHome => phase == RequiredPhase.waiting;

  /// The file has not reached Android yet, so "Stop waiting" installs nothing.
  bool get _beforeCopy => switch (phase) {
        RequiredPhase.checking ||
        RequiredPhase.preparing ||
        RequiredPhase.downloading ||
        RequiredPhase.verifying =>
          true,
        _ => false,
      };

  /// Nothing moves while the download waits or Android waits for a tap.
  bool get _hasBar =>
      phase != RequiredPhase.waiting && phase != RequiredPhase.confirm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.digitTextTheme(context);
    final progress = phase == RequiredPhase.downloading ? this.progress : null;

    return Material(
      color: theme.colorTheme.paper.primary,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(spacer6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.system_update_alt,
                  color: theme.colorTheme.primary.primary1,
                  size: spacer12,
                ),
                const SizedBox(height: spacer4),
                Text(
                  'Required update',
                  textAlign: TextAlign.center,
                  style: textTheme.headingL
                      .copyWith(color: theme.colorTheme.text.primary),
                ),
                const SizedBox(height: spacer6),
                Row(
                  children: [
                    Expanded(
                      // Read out when the phase changes: nothing else
                      // tells a screen-reader user what the app waits for.
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          _text,
                          style: textTheme.bodyL
                              .copyWith(color: theme.colorTheme.text.primary),
                        ),
                      ),
                    ),
                    if (progress != null)
                      Text(
                        '${(progress.clamp(0, 1) * 100).toStringAsFixed(0)}%',
                        style: textTheme.label
                            .copyWith(color: theme.colorTheme.primary.primary1),
                      ),
                  ],
                ),
                if (_hasBar) ...[
                  const SizedBox(height: spacer2),
                  LinearProgressIndicator(
                    value: progress,
                    semanticsLabel: _text,
                    backgroundColor: theme.colorTheme.generic.background,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      theme.colorTheme.primary.primary1,
                    ),
                    minHeight: 7.0,
                    borderRadius: BorderRadius.circular(spacer1),
                  ),
                ],
                if (phase == RequiredPhase.confirm) ...[
                  const SizedBox(height: spacer6),
                  DigitButton(
                    label: 'Open install screen',
                    prefixIcon: Icons.open_in_new,
                    type: DigitButtonType.primary,
                    size: DigitButtonSize.large,
                    mainAxisSize: MainAxisSize.max,
                    onPressed: onOpenInstallScreen,
                  ),
                ],
                if (_hasBackToHome) ...[
                  const SizedBox(height: spacer6),
                  DigitButton(
                    label: 'Back to Home',
                    type: DigitButtonType.secondary,
                    size: DigitButtonSize.large,
                    mainAxisSize: MainAxisSize.max,
                    onPressed: onBackToHome,
                  ),
                ],
                if (canStopWaiting && !_hasBackToHome) ...[
                  const SizedBox(height: spacer6),
                  Text(
                    _beforeCopy ? _slowText : _stopWaitingText,
                    style: textTheme.bodyS
                        .copyWith(color: theme.colorTheme.text.secondary),
                  ),
                  const SizedBox(height: spacer3),
                  DigitButton(
                    label: 'Stop waiting',
                    type: DigitButtonType.secondary,
                    size: DigitButtonSize.large,
                    mainAxisSize: MainAxisSize.max,
                    onPressed: onStopWaiting,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Uses up the Back key while a required update runs, before any screen or
/// popup sees it: Back would close a popup that opened unseen under the
/// block. When not blocked, Back works as before.
class RequiredUpdateBackDispatcher extends RootBackButtonDispatcher {
  RequiredUpdateBackDispatcher({required this.isBlocked});

  final bool Function() isBlocked;

  @override
  Future<bool> didPopRoute() =>
      isBlocked() ? SynchronousFuture(true) : super.didPopRoute();
}
