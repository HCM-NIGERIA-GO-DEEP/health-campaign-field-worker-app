// ignore_for_file: depend_on_referenced_packages
import 'package:digit_scanner/models/scanner_validation.dart';
import 'package:digit_scanner/pages/qr_scanner.dart';
import 'package:digit_scanner/utils/scanned_stock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gs1_barcode_parser/gs1_barcode_parser.dart';

/// SL CR13: the Accept screen's bale/piece scanner refuses a scan that takes
/// the scanned pieces (bale = 50, net = 1, from config) over the expected
/// quantity. Switched on by a `maxScannedQuantity` validation; scanning fewer
/// stays allowed.
void main() {
  const gs = '\x1d';
  const bale1 = '00176402178112799276';
  const bale2 = '00376402178112799270';
  const net1 = '010764021781161211250400' '10104925${gs}2132ABD3F11';
  const net2 = '010764021781161211250600' '10600725${gs}215EF6E92D5';

  GS1Barcode parse(String code) => GS1BarcodeParser.defaultParser().parse(code);

  final scanTypes = ScannerValidation(type: scanTypesValidationType, value: [
    {'type': 'bale', 'ai': '00', 'saveKey': 'baleScannedStock', 'quantity': 50},
    {'type': 'piece', 'ai': '21', 'saveKey': 'piecesScannedStock'},
  ]);

  DigitScannerPage page(Object? max) => DigitScannerPage(validations: [
        scanTypes,
        if (max != null)
          ScannerValidation(
              type: maxScannedQuantityValidationType,
              value: max,
              message: 'INVENTORY_SCAN_EXCEEDS_EXPECTED_QUANTITY'),
      ]);

  group('ScanTypeRule.quantity', () {
    test('reads the configured pieces per code, 1 when absent', () {
      final rules = scanTypeRulesFrom(scanTypes.value);
      expect(rules.map((r) => r.quantity), [50, 1]);
    });

    test('a zero, negative or non-number quantity counts as 1', () {
      final rules = scanTypeRulesFrom([
        {'type': 'a', 'ai': '00', 'saveKey': 'a', 'quantity': 0},
        {'type': 'b', 'ai': '21', 'saveKey': 'b', 'quantity': -5},
        {'type': 'c', 'ai': '01', 'saveKey': 'c', 'quantity': 'x'},
        {'type': 'd', 'ai': '02', 'saveKey': 'd', 'quantity': '50'},
      ]);
      expect(rules.map((r) => r.quantity), [1, 1, 1, 50]);
    });
  });

  group('exceedsScannedQuantity', () {
    final rules = scanTypeRulesFrom(scanTypes.value);

    test('no limit configured: never exceeds', () {
      expect(
          exceedsScannedQuantity(
              [parse(bale1)], parse(bale2), rules, null),
          isFalse);
    });

    test('reaching the limit exactly is allowed', () {
      // 50 + 1 + 1 = 52
      expect(
          exceedsScannedQuantity(
              [parse(bale1), parse(net1)], parse(net2), rules, 52),
          isFalse);
    });

    test('one piece over the limit is refused', () {
      expect(
          exceedsScannedQuantity(
              [parse(bale1), parse(net1)], parse(net2), rules, 51),
          isTrue);
    });

    test('a bale over a small remainder is refused', () {
      expect(exceedsScannedQuantity([], parse(bale1), rules, 30), isTrue);
      expect(exceedsScannedQuantity([], parse(net1), rules, 30), isFalse);
    });

    test('a second bale counts 50 more', () {
      expect(
          exceedsScannedQuantity([parse(bale1)], parse(bale2), rules, 100),
          isFalse);
      expect(
          exceedsScannedQuantity([parse(bale1)], parse(bale2), rules, 99),
          isTrue);
    });

    test('a typed (manual) code counts like a scanned one', () {
      final typed = parse(bale2);
      markManualCode(typed);
      expect(exceedsScannedQuantity([parse(bale1)], typed, rules, 99), isTrue);
    });
  });

  group('DigitScannerPage.maxScannedQuantity', () {
    test('off when the validation is absent', () {
      expect(page(null).maxScannedQuantity, isNull);
      expect(page(null).goesOverScannedQuantity([parse(bale1)], parse(bale2)),
          isFalse);
    });

    test('reads a number or numeric text', () {
      expect(page(100).maxScannedQuantity, 100);
      expect(page(100.0).maxScannedQuantity, 100);
      expect(page(' 100 ').maxScannedQuantity, 100);
    });

    test('an unresolved field name or blank value turns the check off', () {
      // The forms engine swaps a field name for that field's value; a name
      // left in place means the field was missing.
      expect(page('quantity').maxScannedQuantity, isNull);
      expect(page('').maxScannedQuantity, isNull);
    });

    test('refuses with the configured message', () {
      final p = page(60);
      expect(p.goesOverScannedQuantity([parse(bale1)], parse(bale2)), isTrue);
      expect(p.goesOverScannedQuantity([parse(bale1)], parse(net1)), isFalse);
      expect(p.maxScannedQuantityMessage,
          'INVENTORY_SCAN_EXCEEDS_EXPECTED_QUANTITY');
    });
  });

  group('resolveMaxScannedQuantity (forms engine side)', () {
    test('swaps a field name for that field value', () {
      final v = resolveMaxScannedQuantity(
          [scanTypes, ScannerValidation(type: maxScannedQuantityValidationType, value: 'quantity')],
          (field) => field == 'quantity' ? '120' : null);
      expect(v!.last.value, '120');
      expect(v.first, same(scanTypes));
    });

    test('keeps a literal number and leaves other validations alone', () {
      final v = resolveMaxScannedQuantity(
          [ScannerValidation(type: maxScannedQuantityValidationType, value: 80)],
          (_) => throw StateError('not read'));
      expect(v!.single.value, 80);
      expect(resolveMaxScannedQuantity(null, (_) => null), isNull);
    });
  });
}
