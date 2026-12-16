import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/installer_card.dart';

// The one-tap update installs (and closes the app) only when nothing covers
// Home. Home sits in a nested router under the root navigator, like the app:
// pages can be pushed on either navigator, popups go to the root one.
void main() {
  late BuildContext home;

  Widget app() => MaterialApp(
        home: Scaffold(
          body: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Builder(builder: (context) {
                home = context;
                return const Text('home');
              }),
            ),
          ),
        ),
      );

  NavigatorState root() => Navigator.of(home, rootNavigator: true);
  NavigatorState nested() => Navigator.of(home);

  testWidgets('Home on top: true', (tester) async {
    await tester.pumpWidget(app());
    expect(routeChainIsCurrent(home), isTrue);
  });

  testWidgets('a page pushed over Home in its own navigator: false; back on Home: true',
      (tester) async {
    await tester.pumpWidget(app());
    nested().push(MaterialPageRoute<void>(builder: (_) => const Text('form')));
    await tester.pumpAndSettle();
    expect(routeChainIsCurrent(home), isFalse);

    nested().pop();
    await tester.pumpAndSettle();
    expect(routeChainIsCurrent(home), isTrue);
  });

  testWidgets('a page pushed on the root navigator: false', (tester) async {
    await tester.pumpWidget(app());
    root().push(MaterialPageRoute<void>(builder: (_) => const Text('module')));
    await tester.pumpAndSettle();
    expect(routeChainIsCurrent(home), isFalse);
  });

  testWidgets('a popup on the root navigator: false, and checking closes nothing', (tester) async {
    await tester.pumpWidget(app());
    showDialog<void>(context: home, builder: (_) => const Text('popup'));
    await tester.pumpAndSettle();

    expect(routeChainIsCurrent(home), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('popup'), findsOneWidget);
  });

  testWidgets('a popup on Home\'s own navigator: false', (tester) async {
    await tester.pumpWidget(app());
    showDialog<void>(
      context: home,
      useRootNavigator: false,
      builder: (_) => const Text('popup'),
    );
    await tester.pumpAndSettle();
    expect(routeChainIsCurrent(home), isFalse);
  });

  testWidgets('the side menu open over Home: false; closed: true', (tester) async {
    final scaffold = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        key: scaffold,
        drawer: const Drawer(child: Text('menu')),
        body: Builder(builder: (context) {
          home = context;
          return const Text('home');
        }),
      ),
    ));
    expect(routeChainIsCurrent(home), isTrue);

    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    expect(routeChainIsCurrent(home), isFalse);

    scaffold.currentState!.closeDrawer();
    await tester.pumpAndSettle();
    expect(routeChainIsCurrent(home), isTrue);
  });
}
