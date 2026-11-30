import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/utils/user_facility_mapping.dart';

void main() {
  // The national project: the national and the regional warehouse are both
  // project facilities, so both arrive tagged 'current'. IDA Foundation is
  // the supplier above them and DIST-1 a warehouse below.
  const national = 'F-NATIONAL';
  const regional = 'F-2026-11-20-000002';
  const rows = [
    MapEntry<String, String?>(national, 'current'),
    MapEntry<String, String?>(regional, 'current'),
    MapEntry<String, String?>('F-IDA', 'parent'),
    MapEntry<String, String?>('DIST-1', 'child'),
  ];
  const master = {
    regional: ['RG-WHM-730'],
  };
  const central = {regional: 'CENTRAL FACILITY'};

  UserFacilityScope scope(
    String? userName, {
    Map<String, List<String>> userFacilities = master,
    bool isWarehouseManager = true,
    Map<String, String?> facilityUsages = central,
  }) {
    return UserFacilityScope.resolve(
      userFacilities: userFacilities,
      userName: userName,
      isWarehouseManager: isWarehouseManager,
      facilityUsages: facilityUsages,
    );
  }

  group('the regional warehouse manager', () {
    test('owns the mapped facility and nothing else', () {
      expect(scope('RG-WHM-730').ownIds(rows), [regional]);
    });

    test('does not own the national warehouse of the shared project', () {
      final s = scope('RG-WHM-730');
      expect(s.hides(national, 'current'), isTrue);
      expect(s.hides(national, null), isTrue);
      expect(s.hides(regional, 'current'), isFalse);
    });

    test('keeps IDA Foundation above and the warehouses below', () {
      final s = scope('RG-WHM-730');
      expect(s.hides('F-IDA', 'parent'), isFalse);
      expect(s.hides('DIST-1', 'child'), isFalse);
    });

    test('owns the mapped facility when the project does not list it', () {
      const withoutRegional = [
        MapEntry<String, String?>(national, 'current'),
      ];
      expect(scope('RG-WHM-730').ownIds(withoutRegional), [regional]);
    });

    test('is matched after trimming, and by exact case', () {
      expect(scope('  RG-WHM-730 ').ownIds(rows), [regional]);
      expect(scope('rg-whm-730').mine, isEmpty);
      expect(
        scope('RG-WHM-730', userFacilities: {
          regional: [' RG-WHM-730 ']
        }).ownIds(rows),
        [regional],
      );
    });

    test('owns every facility that names them, once, in master order', () {
      final s = scope(
        'U1',
        userFacilities: {
          'F-B': ['U1', 'U2'],
          'F-A': ['U1'],
          ' F-B ': ['U1'],
        },
        facilityUsages: const {},
      );
      expect(s.mine, ['F-B', 'F-A']);
    });
  });

  group('the three checks', () {
    test('a user who is not a warehouse manager is not mapped', () {
      final s = scope('RG-WHM-730', isWarehouseManager: false);
      expect(s.mine, isEmpty);
      expect(s.ownIds(rows), [national, regional]);
    });

    test('a user the master does not name is not mapped', () {
      for (final userName in ['NAT-WHM-1', null, '', '  ']) {
        final s = scope(userName);
        expect(s.mine, isEmpty, reason: '$userName');
        expect(s.ownIds(rows), [national, regional]);
        for (final row in rows) {
          expect(s.hides(row.key, row.value), isFalse);
        }
      }
    });

    test('a facility with another usage is not given to the user', () {
      for (final usage in ['Warehouse', 'DISTRICT', '', null]) {
        final s = scope('RG-WHM-730', facilityUsages: {regional: usage});
        expect(s.mine, isEmpty, reason: '$usage');
        expect(s.ownIds(rows), [national, regional]);
      }
    });

    test('the usage is read whatever its case and separator', () {
      for (final usage in [
        'CENTRAL FACILITY',
        'Central Facility',
        'CENTRAL_FACILITY',
        ' central-facility ',
      ]) {
        expect(
          scope('RG-WHM-730', facilityUsages: {regional: usage}).mine,
          [regional],
          reason: usage,
        );
      }
    });

    test('a facility whose usage could not be read is given to the user', () {
      expect(scope('RG-WHM-730', facilityUsages: const {}).mine, [regional]);
    });

    test('only the facilities with the right usage are given', () {
      final s = scope(
        'U1',
        userFacilities: {
          'F-A': ['U1'],
          'F-B': ['U1'],
        },
        facilityUsages: {'F-A': 'Warehouse', 'F-B': 'CENTRAL FACILITY'},
      );
      expect(s.mine, ['F-B']);
    });
  });

  group('no usable master', () {
    test('an empty master changes nothing', () {
      final s = scope('RG-WHM-730', userFacilities: const {});
      expect(s.mine, isEmpty);
      expect(s.ownIds(rows), [national, regional]);
    });

    test('an entry without usernames or without a facility id is absent', () {
      final s = scope('RG-WHM-730', userFacilities: {
        regional: ['', '  '],
        ' ': ['RG-WHM-730'],
      });
      expect(s.mine, isEmpty);
    });
  });

  group('ownIds', () {
    const mixed = [
      MapEntry<String, String?>('F-1', null),
      MapEntry<String, String?>('F-2', 'current'),
      MapEntry<String, String?>('F-2', 'current'),
      MapEntry<String, String?>('F-3', 'parent'),
    ];

    test('counts a row without a tag as own by default', () {
      expect(UserFacilityScope.none.ownIds(mixed), ['F-1', 'F-2']);
    });

    test('can leave out rows without a tag', () {
      expect(
        UserFacilityScope.none.ownIds(mixed, nullLevelIsOwn: false),
        ['F-2'],
      );
    });

    test('the mapped user does not own an untagged facility of the project',
        () {
      expect(scope('RG-WHM-730').ownIds(mixed), [regional]);
    });
  });
}
