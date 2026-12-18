import 'package:digit_ui_components/theme/digit_extended_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/required_update_layer.dart';
import 'package:health_campaign_field_worker_app/installer/update_decisions.dart';

const _stopWaitingText =
    'The install may still finish and close the app. Do not start a form. '
    'If nothing happens, close the app and open it again.';

/// "Stop waiting" before the file reaches Android.
const _slowText = 'This is taking longer than usual. You can wait, or tap Stop Waiting to go back to Home.';

const _beforeCopy = {
  RequiredPhase.checking,
  RequiredPhase.preparing,
  RequiredPhase.downloading,
  RequiredPhase.verifying,
};

/// One navigator under the router, as in the app.
class _OneScreen extends RouterDelegate<Object>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<Object> {
  @override
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) => Navigator(
        key: navigatorKey,
        pages: const [MaterialPage(child: Scaffold(body: Text('Home')))],
        onPopPage: (route, result) => route.didPop(result),
      );

  @override
  Future<void> setNewRoutePath(Object configuration) async {}
}

void main() {
  group('RequiredUpdatePage', () {
    late List<String> calls;

    /// The page where the app builds it: above the navigator.
    Future<void> pumpPage(
      WidgetTester tester,
      RequiredPhase phase, {
      double? progress,
      bool canStopWaiting = false,
    }) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      calls = [];
      await tester.pumpWidget(MaterialApp(
        theme: DigitExtendedTheme.instance.getLightTheme(),
        builder: (context, _) => RequiredUpdatePage(
          phase: phase,
          progress: progress,
          canStopWaiting: canStopWaiting,
          onBackToHome: () => calls.add('home'),
          onOpenInstallScreen: () => calls.add('open'),
          onStopWaiting: () => calls.add('stop'),
        ),
        home: const SizedBox.shrink(),
      ));
      await tester.pump();
    }

    const texts = {
      RequiredPhase.checking: 'Checking for the latest version',
      RequiredPhase.preparing: 'Preparing download',
      RequiredPhase.downloading: 'Downloading',
      RequiredPhase.waiting:
          'The download stopped. It starts again by itself when the connection works. '
              'You can wait here, or tap Back To Home and later tap Try Again on the update card.',
      RequiredPhase.verifying: 'Checking the update',
      RequiredPhase.copying: 'Preparing to install',
      RequiredPhase.confirm:
          'Confirm the install on the Android screen. To cancel, tap Cancel '
              'on that screen.',
      RequiredPhase.installing: 'Installing. The app will close.',
    };

    test('every phase has a text', () {
      expect(texts.keys.toSet(), RequiredPhase.values.toSet());
    });

    for (final phase in RequiredPhase.values) {
      testWidgets('${phase.name}: text and buttons, with no Navigator',
          (tester) async {
        await pumpPage(tester, phase);
        expect(tester.takeException(), isNull);
        expect(find.byType(Navigator), findsNothing);
        expect(find.text(texts[phase]!), findsOneWidget);
        expect(find.text('Cancel'), findsNothing, reason: 'no Cancel in the app (D9)');
        expect(find.text('Back To Home'),
            phase == RequiredPhase.waiting ? findsOneWidget : findsNothing);
        expect(
            find.text('Open Install Screen'),
            phase == RequiredPhase.confirm ? findsOneWidget : findsNothing);
        expect(find.text('Stop Waiting'), findsNothing);
        expect(find.text(_stopWaitingText), findsNothing);
        expect(find.text(_slowText), findsNothing);
      });
    }

    testWidgets('a screen reader is told when the text changes', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPage(tester, RequiredPhase.confirm);
      expect(
        tester.getSemantics(find.text(texts[RequiredPhase.confirm]!)),
        matchesSemantics(label: texts[RequiredPhase.confirm], isLiveRegion: true),
      );
      semantics.dispose();
    });

    testWidgets('"Back to Home" calls back', (tester) async {
      await pumpPage(tester, RequiredPhase.waiting);
      await tester.tap(find.text('Back To Home'));
      expect(calls, ['home']);
    });

    testWidgets('downloading shows the percent', (tester) async {
      await pumpPage(tester, RequiredPhase.downloading, progress: 0.4);
      expect(find.text('40%'), findsOneWidget);
      expect(
          tester
              .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator))
              .value,
          0.4);
    });

    testWidgets('a download report outside 0 to 1 shows 0% or 100%, nothing beyond',
        (tester) async {
      await pumpPage(tester, RequiredPhase.downloading, progress: 1.5);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('150%'), findsNothing);

      await pumpPage(tester, RequiredPhase.downloading, progress: -0.2);
      expect(find.text('0%'), findsOneWidget);
      expect(find.textContaining('-'), findsNothing);
    });

    testWidgets('the moving bar names the phase for a screen reader',
        (tester) async {
      for (final phase in RequiredPhase.values) {
        await pumpPage(tester, phase);
        final bar = find.byType(LinearProgressIndicator);
        if (phase == RequiredPhase.waiting || phase == RequiredPhase.confirm) {
          expect(bar, findsNothing, reason: phase.name);
          continue;
        }
        expect(tester.widget<LinearProgressIndicator>(bar).semanticsLabel,
            texts[phase],
            reason: phase.name);
      }
    });

    testWidgets('downloading with no progress yet shows no percent',
        (tester) async {
      await pumpPage(tester, RequiredPhase.downloading);
      expect(find.textContaining('%'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('a percent left over from the download shows in no other phase',
        (tester) async {
      await pumpPage(tester, RequiredPhase.verifying, progress: 0.4);
      expect(find.textContaining('%'), findsNothing);
      expect(
          tester
              .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator))
              .value,
          isNull);
    });

    testWidgets('the waiting and confirm phases show no moving bar',
        (tester) async {
      await pumpPage(tester, RequiredPhase.waiting);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await pumpPage(tester, RequiredPhase.confirm);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('"Open install screen" calls back; the confirm phase has no '
        'Cancel (ruling 5)', (tester) async {
      await pumpPage(tester, RequiredPhase.confirm);
      await tester.tap(find.text('Open Install Screen'));
      expect(calls, ['open']);
    });

    for (final phase in RequiredPhase.values.where((p) => p != RequiredPhase.waiting)) {
      testWidgets('${phase.name}: "Stop waiting" only when it is offered, with the text for the phase',
          (tester) async {
        await pumpPage(tester, phase, canStopWaiting: true);
        final before = _beforeCopy.contains(phase);
        expect(find.text(_slowText), before ? findsOneWidget : findsNothing);
        expect(find.text(_stopWaitingText), before ? findsNothing : findsOneWidget);
        await tester.tap(find.text('Stop Waiting'));
        expect(calls, ['stop']);
        expect(find.text('Cancel'), findsNothing);
      });
    }

    testWidgets('waiting: "Back to Home" only, never "Stop waiting"', (tester) async {
      await pumpPage(tester, RequiredPhase.waiting, canStopWaiting: true);
      expect(find.text('Stop Waiting'), findsNothing);
      expect(find.text('Back To Home'), findsOneWidget);
    });
  });

  group('RequiredUpdateBackDispatcher', () {
    Future<_OneScreen> pumpWithPopup(
        WidgetTester tester, RequiredUpdateBackDispatcher dispatcher) async {
      final screen = _OneScreen();
      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: screen,
        backButtonDispatcher: dispatcher,
      ));
      showDialog<void>(
        context: screen.navigatorKey.currentContext!,
        builder: (_) => const AlertDialog(title: Text('No internet')),
      );
      await tester.pumpAndSettle();
      expect(find.text('No internet'), findsOneWidget);
      return screen;
    }

    testWidgets('blocked: Back is used up and an open popup stays',
        (tester) async {
      final dispatcher = RequiredUpdateBackDispatcher(isBlocked: () => true);
      await pumpWithPopup(tester, dispatcher);

      expect(await dispatcher.didPopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('No internet'), findsOneWidget);
    });

    testWidgets('not blocked: Back closes the popup, as today', (tester) async {
      final dispatcher = RequiredUpdateBackDispatcher(isBlocked: () => false);
      await pumpWithPopup(tester, dispatcher);

      expect(await dispatcher.didPopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('No internet'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
    });

    testWidgets('the answer follows the block as it changes', (tester) async {
      var blocked = true;
      final dispatcher =
          RequiredUpdateBackDispatcher(isBlocked: () => blocked);
      await pumpWithPopup(tester, dispatcher);

      await dispatcher.didPopRoute();
      await tester.pumpAndSettle();
      expect(find.text('No internet'), findsOneWidget);

      blocked = false;
      await dispatcher.didPopRoute();
      await tester.pumpAndSettle();
      expect(find.text('No internet'), findsNothing);
    });
  });
}
