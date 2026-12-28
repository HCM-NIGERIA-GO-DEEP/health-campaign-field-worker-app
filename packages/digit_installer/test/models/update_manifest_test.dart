import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:digit_installer/digit_installer.dart';

void main() {
  group('UpdateManifest', () {
    test('round-trips through JSON with all fields present', () {
      final manifest = UpdateManifest(
        version: '1.2.0',
        versionCode: 12,
        downloadUrl: Uri.parse('https://example.com/app.apk'),
        sha256: 'abc123',
        signingCertSha256: 'def456',
        size: 1024,
        releaseNotes: 'Bug fixes',
        mandatory: true,
        baseUrl: 'https://uat.example.org/',
        tenantId: 'ng',
      );

      final decoded = UpdateManifest.fromJson(manifest.toJson());

      expect(decoded.version, manifest.version);
      expect(decoded.versionCode, manifest.versionCode);
      expect(decoded.downloadUrl, manifest.downloadUrl);
      expect(decoded.sha256, manifest.sha256);
      expect(decoded.signingCertSha256, manifest.signingCertSha256);
      expect(decoded.size, manifest.size);
      expect(decoded.releaseNotes, manifest.releaseNotes);
      expect(decoded.mandatory, isTrue);
      expect(decoded.baseUrl, manifest.baseUrl);
      expect(decoded.tenantId, manifest.tenantId);
    });

    test('a checksum in capitals (PowerShell prints it so) is the same checksum', () {
      final json = {
        'version': '1.0.0',
        'versionCode': 1,
        'downloadUrl': 'https://example.com/app.apk',
        'sha256': 'ABC123DEF',
      };
      // Both engines compare the text with one in small letters.
      expect(UpdateManifest.fromJson(json).sha256, 'abc123def');
    });

    test('optional fields are null-safe when absent from JSON', () {
      final manifest = UpdateManifest.fromJson({
        'version': '1.0.0',
        'versionCode': 1,
        'downloadUrl': 'https://example.com/app.apk',
        'sha256': 'abc123',
      });

      expect(manifest.signingCertSha256, isNull);
      expect(manifest.size, isNull);
      expect(manifest.releaseNotes, isNull);
      expect(manifest.mandatory, isFalse);
      expect(manifest.baseUrl, isNull);
      expect(manifest.tenantId, isNull);
    });
  });

  group('requiredBelowVersionCode', () {
    UpdateManifest read(Object? value, {bool present = true}) =>
        UpdateManifest.fromJson({
          'version': '1.0.0',
          'versionCode': 1,
          'downloadUrl': 'https://example.com/app.apk',
          'sha256': 'abc123',
          if (present) 'requiredBelowVersionCode': value,
        });

    test('absent: not set', () {
      expect(read(null, present: false).requiredBelowVersionCode, isNull);
    });

    test('a positive whole number is read', () {
      expect(read(125).requiredBelowVersionCode, 125);
    });

    test('a wrong type is "not set", never an unreadable manifest', () {
      expect(read('125').requiredBelowVersionCode, isNull);
      expect(read(125.5).requiredBelowVersionCode, isNull);
      expect(read(true).requiredBelowVersionCode, isNull);
      expect(read(null).requiredBelowVersionCode, isNull);
    });

    test('a whole number written as a decimal is "not set"', () {
      // What the phone gets from JSON text: 120.0 decodes as a double.
      final manifest = UpdateManifest.fromJson(
        jsonDecode('{"version": "1.0.0", "versionCode": 1, '
            '"downloadUrl": "https://example.com/app.apk", "sha256": "abc123", '
            '"requiredBelowVersionCode": 120.0}') as Map<String, dynamic>,
      );
      expect(manifest.requiredBelowVersionCode, isNull);
      expect(read(120.0).requiredBelowVersionCode, isNull);
    });

    test('"mandatory": true without the number sets no number', () {
      final manifest = UpdateManifest.fromJson({
        'version': '1.0.0',
        'versionCode': 12,
        'downloadUrl': 'https://example.com/app.apk',
        'sha256': 'abc123',
        'mandatory': true,
      });
      expect(manifest.mandatory, isTrue);
      expect(manifest.requiredBelowVersionCode, isNull);
    });

    test('zero and negative are "not set"', () {
      expect(read(0).requiredBelowVersionCode, isNull);
      expect(read(-3).requiredBelowVersionCode, isNull);
    });

    test('toJson writes it when set, and leaves it out when not', () {
      final set = read(125);
      expect(set.toJson()['requiredBelowVersionCode'], 125);
      expect(
          UpdateManifest.fromJson(set.toJson()).requiredBelowVersionCode, 125);
      expect(read(null, present: false).toJson(),
          isNot(contains('requiredBelowVersionCode')));
    });
  });

  group('lockHome', () {
    UpdateManifest read(Object? value, {bool present = true}) =>
        UpdateManifest.fromJson({
          'version': '1.0.0',
          'versionCode': 1,
          'downloadUrl': 'https://example.com/app.apk',
          'sha256': 'abc123',
          if (present) 'lockHome': value,
        });

    test('absent: off', () {
      expect(read(null, present: false).lockHome, isFalse);
    });

    test('only the JSON value true is on', () {
      expect(read(true).lockHome, isTrue);
      expect(read(false).lockHome, isFalse);
      expect(read('true').lockHome, isFalse);
      expect(read(1).lockHome, isFalse);
      expect(read(null).lockHome, isFalse);
    });

    test('toJson writes it only when on, and a round trip keeps it', () {
      expect(read(true).toJson()['lockHome'], isTrue);
      expect(UpdateManifest.fromJson(read(true).toJson()).lockHome, isTrue);
      expect(read(false).toJson(), isNot(contains('lockHome')));
      expect(read(null, present: false).toJson(), isNot(contains('lockHome')));
    });
  });

  group('a wrong type in a field that a person edits', () {
    UpdateManifest read(String field, Object? value) => UpdateManifest.fromJson({
          'version': '1.0.0', 'versionCode': 1, 'downloadUrl': 'filestore:file-1', 'sha256': 'abc123', field: value,
        });

    test('size, releaseNotes and mandatory count as "not set"', () {
      for (final wrong in ['12', 12.5, true, <int>[1], 0, -1]) {
        expect(read('size', wrong).size, isNull, reason: '$wrong');
      }
      expect(read('size', 12).size, 12);
      expect(read('releaseNotes', 12).releaseNotes, isNull);
      expect(read('mandatory', 'true').mandatory, isFalse);
      expect(read('mandatory', 1).mandatory, isFalse);
      expect(read('mandatory', true).mandatory, isTrue);
    });

    test('a field that a check needs still makes the record unreadable', () {
      for (final field in ['version', 'versionCode', 'downloadUrl', 'sha256', 'signingCertSha256', 'baseUrl', 'tenantId']) {
        expect(() => read(field, <int>[1]), throwsA(isA<TypeError>()), reason: field);
      }
    });

    test('a checksum has only letters, digits and "-"', () {
      for (final wrong in ['', ' ', 'x/../y', r'x\y', '..', 'abc123 ', 'abc%2F', 'abc\n']) {
        expect(() => read('sha256', wrong), throwsFormatException, reason: wrong);
      }
      expect(read('sha256', 'sha-116').sha256, 'sha-116'); // the tests of today use such texts
    });
  });
}
