import 'package:digit_ui_components/theme/digit_extended_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/locked_home_tile.dart';
import 'package:health_campaign_field_worker_app/installer/update_decisions.dart';

/// A tile with a value of its own.
class _Tile extends StatefulWidget {
  const _Tile(this.onTap);
  final VoidCallback onTap;

  @override
  State<_Tile> createState() => _TileState();
}

class _TileState extends State<_Tile> {
  var count = 0;

  @override
  Widget build(BuildContext context) => TextButton(
        onPressed: () {
          setState(() => count++);
          widget.onTap();
        },
        child: Text('Register $count'),
      );
}

void main() {
  late ValueNotifier<bool> lock;
  late int taps;

  Future<void> pumpTile(WidgetTester tester, {String label = 'REGISTER'}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: DigitExtendedTheme.instance.getLightTheme(),
      home: Scaffold(
        body: Center(
          child: LockedHomeTile(
            lock: lock,
            label: 'Register',
            locked: (homeLocked) => tileLocked(homeLocked: homeLocked, label: label, lockFree: const {'SYNC'}),
            child: _Tile(() => taps++),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  setUp(() {
    lock = ValueNotifier(false);
    taps = 0;
  });

  testWidgets('unlocked: the tile works as before, with no pause icon', (tester) async {
    await pumpTile(tester);
    await tester.tap(find.text('Register 0'));
    expect(taps, 1);
    expect(find.byIcon(Icons.pause_circle_outline), findsNothing);
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
  });

  testWidgets('locked: a tap does not reach the tile and shows the reason', (tester) async {
    lock.value = true;
    await pumpTile(tester);
    expect(find.byIcon(Icons.pause_circle_outline), findsOneWidget);
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 0.4, reason: 'dimmed');
    await tester.tap(find.text('Register 0'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(taps, 0);
    expect(find.text(lockedTileMessage), findsOneWidget, reason: 'as written, not in sentence case');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the Sync tile stays usable while locked', (tester) async {
    lock.value = true;
    await pumpTile(tester, label: 'SYNC');
    await tester.tap(find.text('Register 0'));
    expect(taps, 1);
    expect(find.byIcon(Icons.pause_circle_outline), findsNothing);
  });

  testWidgets('a screen reader reads a locked tile as disabled, with its name and the reason', (tester) async {
    final semantics = tester.ensureSemantics();
    lock.value = true;
    await pumpTile(tester);
    expect(
      tester.getSemantics(find.byType(LockedHomeTile)),
      matchesSemantics(
        label: 'Register',
        hint: lockedTileMessage,
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: true,
      ),
    );
    expect(find.bySemanticsLabel('Register 0'), findsNothing, reason: "the tile's own button is not read out");
    semantics.dispose();
  });

  testWidgets('the tile keeps its own state when the lock turns on and off', (tester) async {
    await pumpTile(tester);
    await tester.tap(find.text('Register 0'));
    await tester.pump();
    expect(find.text('Register 1'), findsOneWidget);
    lock.value = true;
    await tester.pump();
    lock.value = false;
    await tester.pump();
    expect(find.text('Register 1'), findsOneWidget);
  });
}
