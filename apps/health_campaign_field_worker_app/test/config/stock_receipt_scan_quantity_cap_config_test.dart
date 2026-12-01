// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_scanner/utils/scanned_stock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/manage_stock.dart';

/// SL CR13: the Accept screen's bale/piece scanner refuses a scan that takes
/// the scanned pieces over the dispatched quantity. Both config copies must
/// turn it on the same way, against a field that exists on the page, and the
/// bale's pieces must match the bales row's divideBy.
void main() {
  final configs = {
    'manage_stock.dart': sampleInventoryFlows,
    'INVENTORY.json': jsonDecode(
        File('assets/configs/json/INVENTORY.json').readAsStringSync()),
  };

  /// Every page (a map with a `properties` list) holding a field [name].
  List<List> pagesWith(Object? node, String name) {
    final found = <List>[];
    void walk(Object? n) {
      if (n is Map) {
        final props = n['properties'];
        if (props is List &&
            props.any((p) => p is Map && p['fieldName'] == name)) {
          found.add(props);
        }
        n.values.forEach(walk);
      } else if (n is List) {
        n.forEach(walk);
      }
    }

    walk(node);
    return found;
  }

  Map field(List props, String name) =>
      props.firstWhere((p) => p is Map && p['fieldName'] == name) as Map;

  for (final entry in configs.entries) {
    group(entry.key, () {
      final pages = pagesWith(entry.value, 'scannedStock');

      test('the Accept scanner caps scans at the page quantity', () {
        expect(pages, hasLength(1));
        final props = pages.single;
        final validations = field(props, 'scannedStock')['validations'] as List;
        final cap = validations.singleWhere(
                (v) => v['type'] == maxScannedQuantityValidationType) as Map;
        expect(cap['value'], 'quantity');
        expect(cap['message'], 'INVENTORY_SCAN_EXCEEDS_EXPECTED_QUANTITY');
        // The named field is on the same page, so the forms engine finds it.
        expect(field(props, cap['value'] as String)['readOnly'], isTrue);
      });

      test('a bale counts as many pieces as the bales row divides by', () {
        final props = pages.single;
        final scanTypes = (field(props, 'scannedStock')['validations'] as List)
            .singleWhere((v) => v['type'] == scanTypesValidationType) as Map;
        final rules = scanTypeRulesFrom(scanTypes['value']);
        final divideBy =
            (field(props, 'bales')['computedValue'] as Map)['divideBy'] as num;
        expect({for (final r in rules) r.type: r.quantity},
            {'bale': divideBy.toInt(), 'piece': 1});
      });
    });
  }
}
