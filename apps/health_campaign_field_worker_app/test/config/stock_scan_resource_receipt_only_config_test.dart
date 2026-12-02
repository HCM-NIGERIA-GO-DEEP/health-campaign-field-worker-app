// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_forms_engine/models/property_schema/property_schema.dart';
import 'package:digit_forms_engine/utils/utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/manage_stock.dart';

/// SL QA 2026-12-02: "the Scan Resources option should be removed from the
/// Issue and Return flows".
///
/// The Product Details page of Record Stock is one page for a receipt, an
/// issue and a return, picked by `navigation.stockEntryType`. Its
/// `scanResource` field had no show rule, so the button showed on all three.
/// It now shows for a receipt only. Both config copies must say so, with the
/// rule the forms engine really evaluates.
void main() {
  final configs = <String, dynamic>{
    'manage_stock.dart': jsonDecode(jsonEncode(sampleInventoryFlows)),
    'INVENTORY.json': jsonDecode(
        File('assets/configs/json/INVENTORY.json').readAsStringSync()),
  };

  /// Every field named [name], with the name of the flow that holds it.
  List<MapEntry<String, Map>> fieldsNamed(Object? root, String name) {
    final found = <MapEntry<String, Map>>[];
    void walk(Object? n, String flow) {
      if (n is Map) {
        final here =
            n['screenType'] != null && n['name'] is String ? n['name'] as String : flow;
        if (n['fieldName'] == name) found.add(MapEntry(here, n));
        for (final v in n.values) {
          walk(v, here);
        }
      } else if (n is List) {
        for (final v in n) {
          walk(v, flow);
        }
      }
    }

    walk(root, '');
    return found;
  }

  /// Every stockEntryType a NAVIGATION into [flowName] passes.
  Set<String> entryTypesInto(Object? root, String flowName) {
    final types = <String>{};
    void walk(Object? n) {
      if (n is Map) {
        final props = n['properties'];
        if (n['actionType'] == 'NAVIGATION' &&
            props is Map &&
            props['name'] == flowName) {
          for (final d in (props['data'] as List? ?? const [])) {
            if (d is Map && d['key'] == 'stockEntryType') {
              types.add(d['value'] as String);
            }
          }
        }
        n.values.forEach(walk);
      } else if (n is List) {
        n.forEach(walk);
      }
    }

    walk(root);
    return types;
  }

  bool shown(Map field, String entryType) {
    final condition = field['visibilityCondition'];
    if (condition == null) return true;
    final expressions = VisibilityCondition.fromJson(
            Map<String, dynamic>.from(condition as Map))
        .expression;
    if (expressions.isEmpty) return true;
    return evaluateVisibilityExpression(
        expressions, {'navigation.stockEntryType': entryType});
  }

  for (final entry in configs.entries) {
    group(entry.key, () {
      final fields = fieldsNamed(entry.value, 'scanResource');

      test('Scan Resource is one field, on the Record Stock page', () {
        expect(fields.map((f) => f.key), ['RECORDSTOCK']);
        expect(fields.single.value['format'], 'scanner');
      });

      test('the page is opened for a receipt, an issue and a return', () {
        expect(entryTypesInto(entry.value, 'RECORDSTOCK'),
            {'RECEIPT', 'ISSUED', 'RETURNED'});
      });

      test('it is hidden on Issue and on Return', () {
        final field = fields.single.value;
        expect(shown(field, 'ISSUED'), isFalse);
        expect(shown(field, 'RETURNED'), isFalse);
      });

      test('it still shows on a receipt', () {
        expect(shown(fields.single.value, 'RECEIPT'), isTrue);
      });

      test('it is not a required field, so hiding it cannot block Submit', () {
        final validations =
            fields.single.value['validations'] as List? ?? const [];
        expect(
            validations.where((v) => v is Map && v['type'] == 'required'),
            isEmpty);
      });

      test('the team-code scanners on the same flow keep their own rules', () {
        for (final name in ['teamCode', 'deliveryTeam']) {
          final team = fieldsNamed(entry.value, name)
              .where((f) => f.key == 'RECORDSTOCK')
              .single
              .value;
          expect(team['format'], 'scanner', reason: name);
          expect(
              jsonEncode(team['visibilityCondition']), contains('DELIVERY_TEAM'),
              reason: name);
        }
      });
    });
  }

  test('the field is the same in both copies', () {
    Map fieldOf(dynamic config) =>
        fieldsNamed(config, 'scanResource').single.value;
    expect(fieldOf(configs['manage_stock.dart']),
        fieldOf(configs['INVENTORY.json']));
  });
}
