// Glue between the stored HCM.USER_FACILITY_MAPPING master and the screens
// that ask "which facility is mine". The rule itself is in
// user_facility_mapping.dart.
//
// Nothing here throws: these helpers run inside flow-builder functions and
// while a project is being selected. On any failure the facility tags are
// used as they are.

import 'package:digit_data_model/data_model.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../blocs/app_initialization/app_initialization.dart';
import '../data/local_store/no_sql/schema/app_configuration.dart';
import '../models/entities/roles_type.dart';
import 'extensions/extensions.dart';
import 'user_facility_mapping.dart';

/// The facilityLevel tag stored on a project-facility row.
String? taggedFacilityLevel(ProjectFacilityModel projectFacility) {
  return projectFacility.additionalFields?.fields
      .where((f) => f.key == 'facilityLevel')
      .firstOrNull
      ?.value
      ?.toString();
}

/// (facility id, tagged level) pairs, the shape [UserFacilityScope.ownIds]
/// reads.
Iterable<MapEntry<String, String?>> facilityLevelRows(
  Iterable<ProjectFacilityModel> projectFacilities,
) {
  return projectFacilities
      .map((pf) => MapEntry(pf.facilityId, taggedFacilityLevel(pf)));
}

/// Usage of the facilities named in the master, by facility id, as last read
/// from the local facility table by [OwnFacilitiesContext.loadMappedFacilityUsages].
/// Screens that cannot wait for the table (flow-builder functions, the stock
/// facility dropdown) read it from here.
final Map<String, String?> mappedFacilityUsages = {};

/// The scope for [userName]: the master applies only to a warehouse manager
/// it names, for a facility whose usage is "CENTRAL FACILITY".
UserFacilityScope userFacilityScopeFor({
  required List<UserFacilityMappingConfig>? entries,
  required String? userName,
  required bool isWarehouseManager,
  Map<String, String?> facilityUsages = const {},
}) {
  try {
    if (entries == null || entries.isEmpty) return UserFacilityScope.none;

    final userFacilities = <String, List<String>>{};
    for (final entry in entries) {
      final id = entry.facilityId;
      if (id == null || id.isEmpty) continue;
      (userFacilities[id] ??= []).addAll(entry.children ?? const []);
    }

    return UserFacilityScope.resolve(
      userFacilities: userFacilities,
      userName: userName,
      isWarehouseManager: isWarehouseManager,
      facilityUsages: facilityUsages,
    );
  } catch (e) {
    debugPrint('user facility mapping lookup failed: $e');
    return UserFacilityScope.none;
  }
}

extension OwnFacilitiesContext on BuildContext {
  List<UserFacilityMappingConfig>? get _userFacilityMappingEntries {
    return read<AppInitializationBloc>().state.maybeWhen(
          initialized: (appConfiguration, _, __) =>
              appConfiguration.userFacilityMapping,
          orElse: () => null,
        );
  }

  /// Reads the usage of the facilities the master gives to the logged-in
  /// user into [mappedFacilityUsages]. Does nothing when the master has no
  /// entry for them. Call it before [ownFacilityIds] wherever the caller can
  /// wait; never throws.
  Future<void> loadMappedFacilityUsages() async {
    try {
      final userName = loggedInUser.userName?.trim() ?? '';
      if (userName.isEmpty) return;
      final ids = <String>{
        for (final entry in _userFacilityMappingEntries ?? const [])
          if ((entry.facilityId ?? '').isNotEmpty &&
              (entry.children ?? const []).any((u) => u.trim() == userName))
            entry.facilityId!,
      };
      if (ids.isEmpty) return;

      final facilities =
          await read<LocalRepository<FacilityModel, FacilitySearchModel>>()
              .search(FacilitySearchModel(id: ids.toList()));
      for (final facility in facilities) {
        if (ids.contains(facility.id)) {
          mappedFacilityUsages[facility.id] = facility.usage;
        }
      }
    } catch (e) {
      debugPrint('mapped facility usage lookup failed: $e');
    }
  }

  /// The scope for the logged-in user, from the app configuration in memory.
  UserFacilityScope userFacilityScope() {
    try {
      final entries = _userFacilityMappingEntries;
      if (entries == null || entries.isEmpty) return UserFacilityScope.none;

      return userFacilityScopeFor(
        entries: entries,
        userName: loggedInUser.userName,
        isWarehouseManager: loggedInUserRoles.any(
          (role) => role.code == RolesType.warehouseManager.toValue(),
        ),
        facilityUsages: mappedFacilityUsages,
      );
    } catch (e) {
      debugPrint('user facility mapping lookup failed: $e');
      return UserFacilityScope.none;
    }
  }

  /// The logged-in user's own facility ids among [projectFacilities].
  List<String> ownFacilityIds(
    Iterable<ProjectFacilityModel> projectFacilities, {
    bool nullLevelIsOwn = true,
  }) {
    return userFacilityScope().ownIds(
      facilityLevelRows(projectFacilities),
      nullLevelIsOwn: nullLevelIsOwn,
    );
  }
}
