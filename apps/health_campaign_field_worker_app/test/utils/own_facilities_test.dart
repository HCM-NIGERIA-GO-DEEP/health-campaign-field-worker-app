import 'dart:io';

import 'package:digit_data_model/data_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/data/local_store/no_sql/schema/app_configuration.dart';
import 'package:health_campaign_field_worker_app/models/app_config/app_config_model.dart';
import 'package:health_campaign_field_worker_app/utils/own_facilities.dart';
import 'package:health_campaign_field_worker_app/utils/user_facility_mapping.dart';

ProjectFacilityModel _pf(String facilityId, [String? level]) {
  return ProjectFacilityModel(
    id: 'row-$facilityId',
    facilityId: facilityId,
    projectId: 'P-NATIONAL',
    additionalFields: level == null
        ? null
        : ProjectFacilityAdditionalFields(
            version: 1,
            fields: [AdditionalField('facilityLevel', level)],
          ),
  );
}

UserFacilityMappingConfig _entry(String? facilityId, List<String>? children) {
  return UserFacilityMappingConfig()
    ..facilityId = facilityId
    ..children = children;
}

void main() {
  const national = 'F-NATIONAL';
  const regional = 'F-2026-11-20-000002';

  final projectFacilities = [
    _pf(national, 'current'),
    _pf(regional, 'current'),
    _pf('F-IDA', 'parent'),
    _pf('DIST-1', 'child'),
  ];
  final rows = facilityLevelRows(projectFacilities).toList();

  UserFacilityScope scopeFor(
    String userName, {
    required List<UserFacilityMappingConfig>? entries,
    bool isWarehouseManager = true,
    Map<String, String?> facilityUsages = const {
      regional: 'CENTRAL FACILITY',
    },
  }) {
    return userFacilityScopeFor(
      entries: entries,
      userName: userName,
      isWarehouseManager: isWarehouseManager,
      facilityUsages: facilityUsages,
    );
  }

  group('USER_FACILITY_MAPPING master parsing', () {
    test('reads the record shared by the team', () {
      final entry = UserFacilityMapping.fromJson(const {
        'children': ['RG-WHM-730'],
        'facilityId': 'F-2026-11-20-000002',
      });
      expect(entry.facilityId, regional);
      expect(entry.children, ['RG-WHM-730']);
    });

    test('the app config reads it under its master name, as optional', () {
      // HCMWrapperModel has many required masters, so the generated parser
      // is checked as text instead of being fed a full app config.
      final parser = File('lib/models/app_config/app_config_model.g.dart')
          .readAsStringSync()
          .replaceAll(RegExp(r'\s+'), ' ');
      expect(
        parser,
        contains("(json['USER_FACILITY_MAPPING'] as List<dynamic>?) ?.map("),
      );
    });

    test('an entry with missing fields parses instead of failing start-up', () {
      final entry = UserFacilityMapping.fromJson(const {});
      expect(entry.facilityId, isNull);
      expect(entry.children, isNull);
    });
  });

  group('userFacilityScopeFor', () {
    final master = [
      _entry(regional, ['RG-WHM-730'])
    ];

    test('the regional manager owns the regional warehouse only', () {
      final scope = scopeFor('RG-WHM-730', entries: master);
      expect(scope.ownIds(rows), [regional]);
    });

    test('the national manager, not named, keeps the tagged facilities', () {
      final scope = scopeFor('NAT-WHM-1', entries: master);
      expect(scope.mine, isEmpty);
      expect(scope.ownIds(rows), [national, regional]);
    });

    test('the role and the usage are passed on to the rule', () {
      expect(
        scopeFor('RG-WHM-730', entries: master, isWarehouseManager: false).mine,
        isEmpty,
      );
      expect(
        scopeFor(
          'RG-WHM-730',
          entries: master,
          facilityUsages: const {regional: 'Warehouse'},
        ).mine,
        isEmpty,
      );
    });

    test('no master, an empty master or a broken entry changes nothing', () {
      for (final entries in [
        null,
        <UserFacilityMappingConfig>[],
        [
          _entry(null, ['RG-WHM-730']),
          _entry('', ['RG-WHM-730'])
        ],
        [_entry(regional, null)],
      ]) {
        final scope = scopeFor('RG-WHM-730', entries: entries);
        expect(scope.mine, isEmpty);
        expect(scope.ownIds(rows), [national, regional]);
      }
    });

    test('two entries for one facility are read together', () {
      for (final userName in ['RG-WHM-1', 'RG-WHM-730']) {
        final scope = scopeFor(userName, entries: [
          _entry(regional, ['RG-WHM-1']),
          _entry(regional, ['RG-WHM-730']),
        ]);
        expect(scope.ownIds(rows), [regional], reason: userName);
      }
    });
  });

  group('facility level of rows', () {
    test('a model without the tag has no level', () {
      expect(taggedFacilityLevel(_pf('F-1')), isNull);
      expect(taggedFacilityLevel(_pf('F-1', 'parent')), 'parent');
    });
  });
}
