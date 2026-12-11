import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:digit_data_model/data_model.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:isar/isar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/local_store/app_shared_preferences.dart';
import '../data/local_store/secure_store/secure_store.dart';
import '../data/repositories/remote/mdms.dart';
import '../models/app_config/app_config_model.dart';
import 'environment_config.dart';

/// SharedPreferences key of the cached flow configs, by config name.
const appConfigSchemasKey = 'app_config_schemas';

/// Whether this start must refresh the project configs: the build changed
/// since the last start (an update or a downgrade). A first launch (fresh
/// install or cleared storage) needs none: its login downloads everything.
/// No stored build on a later launch means an update from a build without
/// this check.
bool configRefreshDue({
  required bool firstLaunch,
  required String? lastRunBuild,
  required String currentBuild,
}) =>
    !firstLaunch && lastRunBuild != currentBuild;

/// The campaign whose flow configs (HCM-ADMIN-CONSOLE FormConfig) serve
/// [project]: its referenceID, or the campaign id set in .env for SMC-RI and
/// ORS-Zinc projects.
String? campaignIdFor(
  ProjectModel project, {
  required String smcRiCampaignId,
  required String orsZincCampaignId,
}) {
  if (project.projectType == 'SMC-RI' && smcRiCampaignId != '') {
    return smcRiCampaignId;
  }
  if (project.projectType == 'ORS-Zinc' && orsZincCampaignId != '') {
    return orsZincCampaignId;
  }
  return project.referenceID;
}

/// [config] with the enums of every FORM property that names an MDMS master
/// (`schemaCode: module.master`) filled from [fetchMasters]. Changes
/// [config] in place and returns it. Throws when the masters cannot be
/// fetched.
Future<dynamic> enrichWithEnums(
  dynamic config,
  Future<dynamic> Function(List<MdmsModuleDetailModel> modules) fetchMasters,
) async {
  final forms = (config['flows'] as List? ?? const [])
      .where((flow) => flow['screenType'] == 'FORM')
      .toList();

  Iterable<(dynamic, String, String)> schemaProperties() sync* {
    for (final form in forms) {
      for (final page in (form['pages'] ?? const []) as List) {
        for (final property in (page['properties'] ?? const []) as List) {
          final parts = '${property['schemaCode'] ?? ''}'.split('.');
          if (parts.length == 2 && parts[0].isNotEmpty) {
            yield (property, parts[0], parts[1]);
          }
        }
      }
    }
  }

  final moduleToMasters = <String, Set<String>>{};
  for (final (_, module, master) in schemaProperties()) {
    moduleToMasters.putIfAbsent(module, () => <String>{}).add(master);
  }
  if (moduleToMasters.isEmpty) return config;

  final response = await fetchMasters([
    for (final entry in moduleToMasters.entries)
      MdmsModuleDetailModel(
        moduleName: entry.key,
        masterDetails: [for (final master in entry.value) MdmsMasterDetailModel(master)],
      ),
  ]);

  for (final (property, module, master) in schemaProperties()) {
    final values = response[module]?[master];
    if (values != null) {
      property['enums'] = [
        for (final value in values)
          {'code': value['code'], 'name': value['name'] ?? value['code']},
      ];
    }
  }
  return config;
}

/// Puts [configs] into the cached flow configs by name, in one write, so a
/// failure never leaves some configs new and some old. Configs not in
/// [configs] stay as they were.
Future<void> storeFormConfigs(List<dynamic> configs) async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(appConfigSchemasKey);
  final schemas =
      raw == null ? <String, dynamic>{} : json.decode(raw) as Map<String, dynamic>;
  for (final config in configs) {
    schemas[config['name']] = {'data': config};
  }
  await prefs.setString(appConfigSchemasKey, json.encode(schemas));
}

/// The project type [project] uses, among [projectTypes].
ProjectType? projectTypeFor(
  ProjectModel project,
  List<ProjectType>? projectTypes,
) {
  final id = project.additionalDetails?.projectType?.id ?? project.projectTypeId;
  return projectTypes?.where((type) => type.id == id).firstOrNull;
}

/// [projectType] with its cycles sorted by id, as the app stores it.
ProjectType? withCyclesSorted(ProjectType? projectType) {
  if (projectType == null) return null;
  final cycles = List<Cycle>.from(projectType.cycles ?? const [])
    ..sort((a, b) => a.id.compareTo(b.id));
  return projectType.copyWith(cycles: cycles);
}

/// After an app update, fetches the saved project's flow configs and project
/// types again, the ones login fetches, without a logout and login. Runs
/// only while [AppSharedPreferences.configRefreshPending] is set, and keeps
/// it set until a refresh succeeds: offline or on failure the old configs
/// stay in use and the next call tries again.
///
/// Row versions are left alone: they mark which boundaries are downloaded,
/// and only a boundary download may advance them.
class ProjectConfigRefresher {
  ProjectConfigRefresher({
    required this.mdmsRepository,
    required this.isar,
    required this.localSecureStore,
    required this.isOnline,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final MdmsRepository mdmsRepository;
  final Isar isar;
  final LocalSecureStore localSecureStore;
  final Future<bool> Function() isOnline;
  final DateTime Function() _now;

  /// After a failed online attempt, the wait before the next one. Sync ticks
  /// come several times a minute; each attempt downloads every flow config.
  static const retryAfter = Duration(minutes: 15);

  /// The wait after the connection dropped or timed out: the network, not
  /// the server, failed, so try again soon once it is back.
  static const connectionRetryAfter = Duration(minutes: 1);

  /// How long to wait after [error] before trying again.
  static Duration retryDelayAfter(Object error) =>
      (error is DioException && error.response == null) ||
              error is SocketException ||
              error is TimeoutException
          ? connectionRetryAfter
          : retryAfter;

  Future<bool>? _running;
  DateTime? _lastFailedAttempt;
  Duration _retryDelay = retryAfter;

  /// Refreshes when due. True when configs were refreshed. Calls made while
  /// one runs share it.
  Future<bool> refreshIfPending() => _running ??= _refreshIfPending().whenComplete(() => _running = null);

  Future<bool> _refreshIfPending() async {
    try {
      if (!AppSharedPreferences().configRefreshPending) return false;
      final project = await localSecureStore.selectedProject;
      // Logged out, or the project is still being set up (login fetches it all).
      if (project == null || !await localSecureStore.isProjectSetUpComplete(project.id)) {
        return false;
      }
      final lastFailed = _lastFailedAttempt;
      if (lastFailed != null && _now().difference(lastFailed) < _retryDelay) {
        return false;
      }
      if (!await isOnline()) return false;
      // Set now, cleared on success; a failure below sets how long to wait.
      _lastFailedAttempt = _now();
      _retryDelay = retryAfter;

      final variables = envConfig.variables;
      final campaignId = campaignIdFor(
        project,
        smcRiCampaignId: variables.smcRiCampaignId,
        orsZincCampaignId: variables.orsZincCampaignId,
      );

      // Fetch everything before writing anything.
      final configs = await fetchFormConfigs(campaignId);
      // An empty answer would clear the flag without changing anything.
      if (configs.isEmpty && await _hasCachedFormConfigs()) {
        throw StateError('No flow configs in the MDMS answer');
      }
      final projectTypes = await mdmsRepository.searchProjectType(
        variables.mdmsApiPath,
        MdmsRequestModel(
          mdmsCriteria: MdmsCriteriaModel(
            tenantId: variables.tenantId,
            moduleDetails: [
              const MdmsModuleDetailModel(
                moduleName: 'HCM-PROJECT-TYPES',
                masterDetails: [MdmsMasterDetailModel('projectTypes')],
              ),
            ],
          ),
        ).toJson(),
      );

      final types = projectTypes.projectTypeWrapper?.projectTypes;
      final selectedType = projectTypeFor(project, types);
      // An answer without this project's type would erase the saved one.
      if (selectedType == null) {
        throw StateError('No project type ${project.projectTypeId} in the MDMS answer');
      }

      // Logged out or another project chosen while fetching: write nothing.
      if ((await localSecureStore.selectedProject)?.id != project.id) return false;

      await storeFormConfigs(configs);
      await mdmsRepository.writeToProjectTypeDB(projectTypes, isar);
      await localSecureStore.setSelectedProjectType(withCyclesSorted(selectedType));
      // Only where login stored them: most logins do not, and readers of
      // the list (VAS, ORS types) must not start seeing it after an update.
      if (await localSecureStore.getAllProjectTypes != null) {
        await localSecureStore.setAllProjectTypes(types);
      }
      await AppSharedPreferences().setConfigRefreshPending(false);
      _lastFailedAttempt = null;
      return true;
    } catch (e) {
      // Keep the old configs and the pending flag: the next call retries.
      _retryDelay = retryDelayAfter(e);
      debugPrint('Config refresh after update failed: $e');
      return false;
    }
  }

  Future<bool> _hasCachedFormConfigs() async {
    final raw = (await SharedPreferences.getInstance()).getString(appConfigSchemasKey);
    if (raw == null) return false;
    final Object? schemas = json.decode(raw);
    return schemas is Map && schemas.isNotEmpty;
  }

  /// The campaign's selected flow configs, enriched with their enums.
  Future<List<dynamic>> fetchFormConfigs(String? campaignId) async {
    final variables = envConfig.variables;
    final result = await mdmsRepository.searchMDMS(
      variables.mdmsApiPath,
      MdmsRequestModel(
        mdmsCriteria: MdmsCriteriaModel(
          tenantId: variables.tenantId,
          moduleDetails: [
            MdmsModuleDetailModel(
              moduleName: 'HCM-ADMIN-CONSOLE',
              masterDetails: [
                MdmsMasterDetailModel(
                  'FormConfig',
                  filter: "[?(@.project=='$campaignId' && @.isSelected==true)]",
                ),
              ],
            ),
          ],
        ),
      ).toJson(),
    );
    final configs = result['HCM-ADMIN-CONSOLE']['FormConfig'] as List;
    return [
      for (final config in configs) await enrichWithEnums(config, fetchEnumMasters),
    ];
  }

  Future<dynamic> fetchEnumMasters(List<MdmsModuleDetailModel> modules) {
    final variables = envConfig.variables;
    return mdmsRepository.searchMDMS(
      variables.mdmsApiPath,
      MdmsRequestModel(
        mdmsCriteria: MdmsCriteriaModel(
          tenantId: variables.tenantId,
          moduleDetails: modules,
        ),
      ).toJson(),
    );
  }
}
