// Which facility is "mine", from the MDMS HCM.USER_FACILITY_MAPPING master.
//
// Project facilities are tagged 'current' for everyone on a project. That is
// enough while each warehouse has its own project, which is the case for the
// district warehouses. The regional warehouse shares the national project, so
// the tag cannot tell its manager from the national one. The master names,
// per facility id, the usernames of the users who work there:
//
//   { "facilityId": "F-2026-11-20-000002", "children": ["RG-WHM-730"] }
//
// The master is used only when all three hold:
//   - the logged-in user is a warehouse manager,
//   - an entry names their username,
//   - the facility of that entry has usage "CENTRAL FACILITY".
// Every other user keeps the facility tags as they are.
//
// The answer is worked out when a screen reads its facilities, not written
// into the local project_facility table: that table is shared by every user of
// the phone and its rows are never removed.
//
// Import-free on purpose (like warehouse_mapping.dart) so it can be unit
// tested without Isar or a BuildContext. Nothing here throws.

/// The `usage` a facility must have for the master to apply to it.
const String mappedFacilityUsage = 'CENTRAL FACILITY';

bool _isOwnTag(String? level) => level == null || level == 'current';

String _normalizeUsage(String value) =>
    value.trim().toUpperCase().replaceAll(RegExp(r'[\s_-]+'), '');

/// True when [usage] reads as [mappedFacilityUsage], whatever the case and
/// the separator ("Central Facility", "CENTRAL_FACILITY").
bool isMappedFacilityUsage(String? usage) {
  if (usage == null) return false;
  return _normalizeUsage(usage) == _normalizeUsage(mappedFacilityUsage);
}

class UserFacilityScope {
  /// Facility ids the master gives to the logged-in user, in master order.
  /// Empty when the master does not apply to this user.
  final List<String> mine;

  const UserFacilityScope._(this.mine);

  /// A scope that leaves every tag as it is.
  static const UserFacilityScope none = UserFacilityScope._([]);

  /// [userFacilities] is facility id -> usernames.
  ///
  /// [facilityUsages] is facility id -> usage for the facilities whose usage
  /// is known. A facility whose usage is known and is not
  /// [mappedFacilityUsage] is not given to the user. A facility that is
  /// absent from [facilityUsages] is given: its usage could not be read, and
  /// the master is the only statement of where this user works.
  // shortcut: screens that cannot wait (dropdown, fn:) see an unread usage as
  // "given" until the first balance/downsync read fills it; load it at login
  // if a wrong-usage master entry ever has to be refused from the first frame.
  factory UserFacilityScope.resolve({
    required Map<String, List<String>> userFacilities,
    required String? userName,
    required bool isWarehouseManager,
    Map<String, String?> facilityUsages = const {},
  }) {
    if (!isWarehouseManager) return none;
    final name = userName?.trim() ?? '';
    if (name.isEmpty) return none;

    final mine = <String>[];
    for (final entry in userFacilities.entries) {
      final id = entry.key.trim();
      if (id.isEmpty || mine.contains(id)) continue;
      if (!entry.value.any((user) => user.trim() == name)) continue;
      if (facilityUsages.containsKey(id) &&
          !isMappedFacilityUsage(facilityUsages[id])) {
        continue;
      }
      mine.add(id);
    }

    return mine.isEmpty ? none : UserFacilityScope._(mine);
  }

  /// True for a row of the shared project that is tagged as the user's own
  /// but belongs to someone else (the national warehouse, for the regional
  /// manager). Always false when the master does not apply.
  bool hides(String facilityId, String? taggedLevel) {
    return mine.isNotEmpty &&
        _isOwnTag(taggedLevel) &&
        !mine.contains(facilityId);
  }

  /// The user's own facility ids: the mapped ones when the master applies,
  /// otherwise the tagged ones, without repeats.
  ///
  /// [rows] are (facility id, tagged level) pairs. With [nullLevelIsOwn]
  /// false, a row without a tag is not counted (the home stock card's rule).
  List<String> ownIds(
    Iterable<MapEntry<String, String?>> rows, {
    bool nullLevelIsOwn = true,
  }) {
    if (mine.isNotEmpty) return [...mine];
    final result = <String>[];
    for (final row in rows) {
      final own =
          row.value == 'current' || (row.value == null && nullLevelIsOwn);
      if (own && !result.contains(row.key)) result.add(row.key);
    }
    return result;
  }
}
