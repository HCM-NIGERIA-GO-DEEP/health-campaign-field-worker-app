import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';
import 'package:health_campaign_field_worker_app/utils/daily_target_config.dart';

void main() {
  double? read(dynamic config, {bool isDistributor = false}) =>
      dailyTargetFromFlowConfig(config, isDistributor: isDistributor);

  group('dailyTargetFromFlowConfig - role', () {
    const config = {
      'dailyTarget': {'registrar': 40, 'distributor': 90},
    };

    test('a non-distributor gets the registrar target, because the bar '
        'counts households registered for them', () {
      expect(read(config), 40);
    });

    test('a distributor (or combined user) gets the distributor target', () {
      expect(read(config, isDistributor: true), 90);
    });

    test('a missing role entry does not borrow the other role\'s value', () {
      const onlyDistributor = {
        'dailyTarget': {'distributor': 90},
      };
      expect(read(onlyDistributor), isNull);
      expect(read(onlyDistributor, isDistributor: true), 90);
    });
  });

  group('dailyTargetFromFlowConfig - value', () {
    Map<String, dynamic> withValue(dynamic value) => {
          'dailyTarget': {'registrar': value},
        };

    test('accepts an int, a double and a numeric string', () {
      expect(read(withValue(35)), 35);
      expect(read(withValue(35.0)), 35);
      expect(read(withValue(' 35 ')), 35);
    });

    test('returns null for zero, negative, non-numeric and non-finite', () {
      for (final bad in [
        0,
        -5,
        '0',
        'abc',
        '',
        null,
        true,
        [35],
        {'value': 35},
        double.nan,
        double.infinity,
        'Infinity',
      ]) {
        expect(read(withValue(bad)), isNull, reason: 'value: $bad');
      }
    });

    test('returns null when the config or the key is missing or mis-shaped',
        () {
      for (final config in [
        null,
        'REGISTRATION',
        <dynamic>[],
        <String, dynamic>{},
        {'dailyTarget': null},
        {'dailyTarget': 35},
        {
          'dailyTarget': [35, 35]
        },
      ]) {
        expect(read(config), isNull, reason: 'config: $config');
      }
    });
  });

  group('registrationFlowFromSchemas', () {
    test('prefers REGISTRATIONFLOW over REGISTRATION, like home.dart', () {
      final schemas = {
        'REGISTRATION': {'data': 'legacy'},
        'REGISTRATIONFLOW': {'data': 'current'},
      };
      expect(registrationFlowFromSchemas(schemas), 'current');
    });

    test('falls back to the legacy REGISTRATION entry', () {
      expect(
        registrationFlowFromSchemas({
          'REGISTRATION': {'data': 'legacy'},
        }),
        'legacy',
      );
    });

    test('returns null when no registration entry is cached', () {
      for (final schemas in [
        null,
        'x',
        <String, dynamic>{},
        {'INVENTORY': {'data': 'inv'}},
      ]) {
        expect(registrationFlowFromSchemas(schemas), isNull,
            reason: 'schemas: $schemas');
      }
    });
  });

  group('shipped REGISTRATION config', () {
    final sources = <String, dynamic>{
      'Dart copy (sampleFlows)': sampleFlows,
    };
    final jsonFile = File('assets/configs/json/REGISTRATION.json');
    if (jsonFile.existsSync()) {
      sources['REGISTRATION.json'] =
          jsonDecode(utf8.decode(jsonFile.readAsBytesSync()));
    }

    sources.forEach((name, config) {
      test('$name sets 35 for the registrar and 35 for the distributor', () {
        expect(read(config), 35);
        expect(read(config, isDistributor: true), 35);
        expect(((config as Map)['dailyTarget'] as Map).keys.toSet(),
            {'registrar', 'distributor'});
      });
    });
  });
}
