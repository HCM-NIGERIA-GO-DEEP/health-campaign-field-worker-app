// Facility options from the MDMS HCM.WAREHOUSE_MAPPING master.
//
// A regional warehouse serves a group of district warehouses that is not a
// boundary level, so the parent/child tags derived from the boundary tree
// cannot describe it. The master lists, per warehouse facility id, the
// facility ids it issues to.
//
// Import-free on purpose (like parent_facility_resolver.dart) so it can be
// unit tested without Isar or a BuildContext. Nothing here throws.

/// Which side of the mapping a facility dropdown shows.
enum WarehouseMappingSide {
  /// The warehouses the user issues to.
  children,

  /// The warehouse the user receives from and returns to.
  parent,
}

/// Options from the master for one stock-form facility field, or null when
/// the field keeps its own list.
///
/// [offersLevel] says which facility level the field lists
/// ('current' / 'child' / 'parent'):
/// - a field that lists the user's own facility is never mapped;
/// - a field that lists the warehouses below (Issue "Deliver to") gets the
///   children of [mappedUserFacilityIds] - the facility the
///   USER_FACILITY_MAPPING master gives the user (the regional warehouse).
///   The tagged facilities are not used here: on the shared national project
///   they include the regional warehouse for the national manager too;
/// - a field that lists the warehouse above (Receipt "Receive from",
///   Return/Loss "Deliver to") gets the warehouse that lists one of
///   [ownFacilityIds] (a district, on its own project).
List<String>? warehouseOptions({
  required Map<String, List<String>> mapping,
  required bool Function(String level) offersLevel,
  required Iterable<String> mappedUserFacilityIds,
  required Iterable<String> ownFacilityIds,
}) {
  if (offersLevel('current')) return null;
  if (offersLevel('child')) {
    return mappedFacilityIds(
      mapping: mapping,
      currentFacilityIds: mappedUserFacilityIds,
      side: WarehouseMappingSide.children,
    );
  }
  if (offersLevel('parent')) {
    return mappedFacilityIds(
      mapping: mapping,
      currentFacilityIds: ownFacilityIds,
      side: WarehouseMappingSide.parent,
    );
  }
  return null;
}

/// Facility ids to offer for [side], or null when no mapping entry names any
/// of [currentFacilityIds] - the caller then keeps its existing list.
///
/// [mapping] is warehouse facility id -> the facility ids it issues to.
List<String>? mappedFacilityIds({
  required Map<String, List<String>> mapping,
  required Iterable<String> currentFacilityIds,
  required WarehouseMappingSide side,
}) {
  final current = currentFacilityIds.toSet();
  final result = <String>{};

  for (final entry in mapping.entries) {
    if (side == WarehouseMappingSide.children) {
      if (current.contains(entry.key)) result.addAll(entry.value);
    } else if (entry.value.any(current.contains)) {
      result.add(entry.key);
    }
  }

  result.removeWhere((id) => id.trim().isEmpty);
  // An entry with an empty list counts as no entry: an empty "Deliver to"
  // would otherwise read as "lowest level" and offer the delivery team.
  return result.isEmpty ? null : result.toList();
}
