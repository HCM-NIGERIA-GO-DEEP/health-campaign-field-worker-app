import 'dart:convert';
import 'dart:io';

import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart';
import 'package:digit_flow_builder/utils/conditional_evaluator.dart';
import 'package:digit_flow_builder/utils/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/utils/function_registries.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';

/// Liberia QA: a closed household marked for revisit showed its token, then
/// "No token assigned" once sync ran. The member card and the search card read
/// `identifiers.0`, so a DEFAULT identifier in first place hid the token.
/// Amit's rule: show the token when there is one, otherwise the default id.
/// Runs the shipped rule strings of both config copies.

const _token = 'LR-000123';
const _default = '123e4567-e89b-12d3-a456-426614174000';

IdentifierModel _id(String type, String id) => IdentifierModel(
      clientReferenceId: 'identifier-$type',
      individualClientReferenceId: 'individual-1',
      identifierType: type,
      identifierId: id,
    );

IndividualModel _individual(List<IdentifierModel> identifiers) =>
    IndividualModel(clientReferenceId: 'individual-1', identifiers: identifiers);

Map<String, dynamic> _context(List<IdentifierModel> identifiers) => {
      'item': {
        'individual': [_individual(identifiers)],
        'headIndividual': [_individual(identifiers)],
      },
      'contextData': const [],
    };

/// Every node of [config] that passes [test].
List<Map> _nodes(dynamic config, bool Function(Map) test) {
  final found = <Map>[];
  void walk(dynamic n) {
    if (n is Map) {
      if (test(n)) found.add(n);
      n.values.forEach(walk);
    } else if (n is List) {
      n.forEach(walk);
    }
  }

  walk(config);
  return found;
}

/// The id tags of the member card on Household Overview.
List<Map> _memberTags(dynamic config) => _nodes(
    config, (n) => n['format'] == 'tag' && n['fieldName'] == 'isHead');

/// The id heading of the search result card.
List<Map> _searchHeadings(dynamic config) => _nodes(
    config,
    (n) => n['format'] == 'textTemplate' && n['fieldName'] == 'beneficiaryId');

/// The texts the shown [nodes] display for [identifiers].
List<String> _shown(
  List<Map> nodes,
  String textKey,
  List<IdentifierModel> identifiers,
) {
  final context = _context(identifiers);
  return [
    for (final node in nodes)
      if (node['visible'] == null ||
          ConditionalEvaluator.evaluate(node['visible'], context) == true)
        resolveTemplate(node[textKey].toString(), context).toString().trim(),
  ];
}

/// getBeneficiaryId is registered by the app and needs a BuildContext.
Future<void> _register(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            FunctionRegistries(context).registerAll();
            return const SizedBox.shrink();
          },
        ),
      ),
    );

void main() {
  late dynamic bundled;

  setUpAll(() {
    initializeMappers();
    bundled = jsonDecode(utf8
        .decode(File('assets/configs/json/REGISTRATION.json').readAsBytesSync())
        .replaceFirst('﻿', ''));
  });

  final cases = <String, (List<IdentifierModel>, String)>{
    'token only': ([_id('UNIQUE_BENEFICIARY_ID', _token)], _token),
    'default id only (closed household)': (
      [_id('DEFAULT', _default)],
      _default
    ),
    'default id first, token second (after sync)': (
      [_id('DEFAULT', _default), _id('UNIQUE_BENEFICIARY_ID', _token)],
      _token
    ),
    'token first, national id second': (
      [_id('UNIQUE_BENEFICIARY_ID', _token), _id('NATIONAL_ID', 'N-1')],
      _token
    ),
  };

  for (final copy in ['Dart copy', 'bundled JSON']) {
    dynamic config() => copy == 'Dart copy' ? sampleFlows : bundled;

    test('$copy has the member card tag and the search card heading', () {
      expect(_memberTags(config()), isNotEmpty);
      expect(_searchHeadings(config()), isNotEmpty);
    });

    cases.forEach((name, data) {
      testWidgets('$copy member card: $name', (tester) async {
        await _register(tester);
        expect(_shown(_memberTags(config()), 'label', data.$1), [data.$2]);
      });

      testWidgets('$copy search card: $name', (tester) async {
        await _register(tester);
        expect(_shown(_searchHeadings(config()), 'value', data.$1), [data.$2]);
      });
    });
  }
}
