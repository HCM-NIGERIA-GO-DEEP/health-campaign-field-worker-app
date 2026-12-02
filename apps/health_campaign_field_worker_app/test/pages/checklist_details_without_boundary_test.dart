// ignore_for_file: depend_on_referenced_packages
import 'dart:io';

import 'package:digit_data_model/data_model.dart';
import 'package:digit_ui_components/digit_components.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:survey_form/blocs/app_localization.dart';
import 'package:survey_form/pages/survey_form_boundary_view.dart';
import 'package:survey_form/survey_form.dart';

/// Liberia QA: a National Supervisor opened the checklist and got "An Unknown
/// Error Occurred".
///
/// The checklist tile went straight into the checklist, so no current boundary
/// had been picked, and the details page read `boundary!` while building.
class _Lang {
  final String value = 'en_LIBERIA';
}

void main() {
  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en', 'LIBERIA'),
      supportedLocales: const [Locale('en', 'LIBERIA')],
      localizationsDelegates: [
        SurveyFormLocalization.getDelegate(Future.value([]), [_Lang()]),
        DefaultMaterialLocalizations.delegate,
        DefaultWidgetsLocalizations.delegate,
      ],
      home: const SurveyFormBoundaryViewPage(),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  // Runs first: the singleton has no way to clear a boundary once set.
  testWidgets('the details page renders when no boundary is set',
      (tester) async {
    expect(SurveyFormSingleton().boundary, isNull);

    await mount(tester);

    expect(tester.takeException(), isNull);
    expect(find.byType(DigitTextFormInput), findsOneWidget);
  });

  testWidgets('the details page shows the current boundary', (tester) async {
    SurveyFormSingleton().setBoundary(boundary: BoundaryModel(code: 'BAFFU'));

    await mount(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('BAFFU'), findsWidgets);
  });

  test('the checklist tile picks the current boundary first', () {
    final home = File('lib/pages/home.dart').readAsStringSync();
    final tile = home.substring(
      home.indexOf('label: i18.home.mySurveyForm,'),
      home.indexOf('i18.home.syncDataLabel:'),
    );
    final pick = tile.indexOf('CurrentBoundaryRoute(');
    final open = tile.indexOf('SurveyFormWrapperRoute()');

    expect(pick, isNot(-1));
    expect(open, greaterThan(pick));
    expect('SurveyFormWrapperRoute()'.allMatches(tile).length, 1);
  });
}
