import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/models/app_config/app_config_model.dart';
import 'package:health_campaign_field_worker_app/utils/warehouse_mapping.dart';

void main() {
  const mapping = {
    'REG-A': ['DIST-1', 'DIST-2'],
    'REG-B': ['DIST-3'],
  };

  group('mappedFacilityIds', () {
    test('a regional warehouse issues to its own districts only', () {
      expect(
        mappedFacilityIds(
          mapping: mapping,
          currentFacilityIds: ['REG-A'],
          side: WarehouseMappingSide.children,
        ),
        ['DIST-1', 'DIST-2'],
      );
    });

    test('a district answers to the regional warehouse that lists it', () {
      expect(
        mappedFacilityIds(
          mapping: mapping,
          currentFacilityIds: ['DIST-3'],
          side: WarehouseMappingSide.parent,
        ),
        ['REG-B'],
      );
    });

    test('a warehouse the master does not name keeps its own list', () {
      for (final side in WarehouseMappingSide.values) {
        expect(
          mappedFacilityIds(
            mapping: mapping,
            currentFacilityIds: ['COUNTY-1'],
            side: side,
          ),
          isNull,
        );
        expect(
          mappedFacilityIds(
            mapping: const {},
            currentFacilityIds: ['REG-A'],
            side: side,
          ),
          isNull,
        );
      }
    });

    test('the two sides do not leak into each other', () {
      // A district has no children entry, a region has no parent entry.
      expect(
        mappedFacilityIds(
          mapping: mapping,
          currentFacilityIds: ['DIST-1'],
          side: WarehouseMappingSide.children,
        ),
        isNull,
      );
      expect(
        mappedFacilityIds(
          mapping: mapping,
          currentFacilityIds: ['REG-A'],
          side: WarehouseMappingSide.parent,
        ),
        isNull,
      );
    });

    test('an empty or blank children list counts as no entry', () {
      expect(
        mappedFacilityIds(
          mapping: const {
            'REG-A': <String>[],
            'REG-B': [' ', ''],
          },
          currentFacilityIds: ['REG-A', 'REG-B'],
          side: WarehouseMappingSide.children,
        ),
        isNull,
      );
    });

    test('a district listed under two regions is offered both, once each', () {
      expect(
        mappedFacilityIds(
          mapping: const {
            'REG-A': ['DIST-1', 'DIST-1'],
            'REG-B': ['DIST-1'],
          },
          currentFacilityIds: ['DIST-1'],
          side: WarehouseMappingSide.parent,
        ),
        ['REG-A', 'REG-B'],
      );
    });
  });

  group('warehouseOptions', () {
    // What a field lists, as the dropdown's own filter answers it.
    bool Function(String) lists(String level) => (asked) => asked == level;

    List<String>? options(
      bool Function(String) offersLevel, {
      List<String> mapped = const [],
      List<String> own = const [],
    }) {
      return warehouseOptions(
        mapping: mapping,
        offersLevel: offersLevel,
        mappedUserFacilityIds: mapped,
        ownFacilityIds: own,
      );
    }

    test('the regional manager issues to the districts of the mapped facility',
        () {
      expect(
        options(lists('child'), mapped: ['REG-A'], own: ['REG-A']),
        ['DIST-1', 'DIST-2'],
      );
    });

    test(
        'the national manager, with the regional warehouse tagged as own on '
        'the shared project, keeps the Issue list', () {
      expect(options(lists('child'), own: ['NATIONAL', 'REG-A']), isNull);
    });

    test('a district receives from and returns to its regional warehouse', () {
      expect(options(lists('parent'), own: ['DIST-3']), ['REG-B']);
    });

    test('a field that lists the own facility is never mapped', () {
      expect(
        options(lists('current'), mapped: ['REG-A'], own: ['DIST-1']),
        isNull,
      );
      // A field outside the known flows lists every level.
      expect(options((_) => true, mapped: ['REG-A'], own: ['DIST-1']), isNull);
    });

    test('a field that lists nothing is not mapped', () {
      expect(options((_) => false, mapped: ['REG-A'], own: ['DIST-1']), isNull);
    });
  });

  group('WAREHOUSE_MAPPING master parsing', () {
    test('reads the shared example entry', () {
      final entry = WarehouseMapping.fromJson(const {
        'facilityId': 'REG-A',
        'children': ['DIST-1', 'DIST-2'],
      });
      expect(entry.facilityId, 'REG-A');
      expect(entry.children, ['DIST-1', 'DIST-2']);
    });

    test('an entry with missing fields parses instead of failing start-up', () {
      final entry = WarehouseMapping.fromJson(const {});
      expect(entry.facilityId, isNull);
      expect(entry.children, isNull);
    });
  });
}
