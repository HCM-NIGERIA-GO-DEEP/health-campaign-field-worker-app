library app_utils;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart' as data_model_mappers;
import 'package:digit_data_model/models/entities/attendance_log.dart';
import 'package:digit_data_model/models/entities/face_auth_event.dart';
import 'package:digit_data_model/models/entities/hf_referral.dart';
import 'package:digit_dss/digit_dss.dart' as dss_mappers;
import 'package:digit_ui_components/digit_components.dart';
import 'package:digit_ui_components/theme/digit_extended_theme.dart';
import 'package:digit_ui_components/utils/component_utils.dart';
import 'package:digit_ui_components/widgets/atoms/pop_up_card.dart';
import 'package:digit_ui_components/widgets/molecules/show_pop_up.dart';
import 'package:disable_battery_optimization/disable_battery_optimization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:isar/isar.dart';
import 'package:path_provider/path_provider.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:survey_form/models/entities/service.dart';
import 'package:survey_form/survey_form.init.dart' as survey_form_mappers;
import 'package:sync_service/blocs/sync/sync.dart';
import 'package:sync_service/data/sync_service.dart' show SyncLock;
import 'package:transit_post/data/repositories/local/user_action.dart';
import 'package:transit_post/data/repositories/remote/user_action.dart';

import '../blocs/app_initialization/app_initialization.dart';
import '../blocs/auth/auth.dart';
import '../blocs/localization/app_localization.dart';
import '../blocs/localization/localization.dart';
import '../blocs/projects_beneficiary_downsync/project_beneficiaries_downsync.dart';
import '../blocs/push_notification/push_notification.dart';
import '../data/local_store/app_shared_preferences.dart';
import '../data/local_store/no_sql/schema/localization.dart';
import '../data/local_store/no_sql/schema/service_registry.dart';
import '../data/local_store/secure_store/secure_store.dart';
import '../models/app_config/app_config_model.dart';
import '../router/app_router.dart';
import '../widgets/progress_indicator/progress_indicator.dart';
import 'constants.dart';
import 'environment_config.dart';
import 'extensions/extensions.dart';
import 'i18_key_constants.dart' as i18;

export 'app_exception.dart';
export 'constants.dart';
export 'extensions/extensions.dart';

class CustomValidator {
  /// Validates that control's value must be `true`
  static Map<String, dynamic>? requiredMin(
    AbstractControl<dynamic> control,
  ) {
    return control.value == null ||
            control.value.toString().length >= 2 ||
            control.value.toString().trim().isEmpty
        ? null
        : {'required': true};
  }

  static Map<String, dynamic>? validMobileNumber(
    AbstractControl<dynamic> control,
  ) {
    if (control.value == null || control.value.toString().isEmpty) {
      return null;
    }

    const pattern = r'^[+]*[(]{0,1}[0-9]{1,4}[)]{0,1}[-\s\./0-9]*$';

    if (RegExp(pattern).hasMatch(control.value.toString())) return null;

    if (control.value.toString().length < 10) return {'mobileNumber': true};

    return {'mobileNumber': true};
  }
}

Future<void> requestDisableBatteryOptimization() async {
  bool isIgnoringBatteryOptimizations =
      await DisableBatteryOptimization.isBatteryOptimizationDisabled ?? false;

  if (!isIgnoringBatteryOptimizations) {
    await DisableBatteryOptimization.showDisableBatteryOptimizationSettings();
  }
}

setBgRunning(bool isBgRunning) async {
  final localSecureStore = LocalSecureStore.instance;
  await localSecureStore.setBackgroundService(isBgRunning);
}

/// Returns true if online. If offline, shows an alert and returns false —
/// used to block logout while offline instead of logging out locally.
Future<bool> ensureOnlineOrAlert(BuildContext context) async {
  final connectivityResult = await Connectivity().checkConnectivity();
  final hasNetwork = !connectivityResult.contains(ConnectivityResult.none);
  final hasActiveInternet = hasNetwork ? await getIsConnected() : false;

  if (!hasActiveInternet && context.mounted) {
    Toast.showToast(
      context,
      message: AppLocalizations.of(context)
          .translate(i18.syncDialog.noInternetConnection),
      type: ToastType.error,
    );
  }

  return hasActiveInternet;
}

/// Runs the full app logout flow so all logout buttons behave consistently.
///
/// Flow:
/// 1. Optional confirmation popup
/// 2. Online check
/// 3. Push token unregister (best effort)
/// 4. Boundary/localization reset
/// 5. Auth logout
Future<void> performAppLogout(
  BuildContext context, {
  bool requireConfirmation = true,
}) async {
  if (!context.mounted) return;

  if (requireConfirmation) {
    await showCustomPopup(
      context: context,
      builder: (dialogContext) => Popup(
        title: AppLocalizations.of(context).translate(
          i18.common.coreCommonWarning,
        ),
        description: AppLocalizations.of(context).translate(
          i18.common.logOutWarningMsg,
        ),
        onOutsideTap: () {
          Navigator.of(dialogContext).pop();
        },
        type: PopUpType.simple,
        actions: [
          DigitButton(
            label: AppLocalizations.of(context).translate(
              i18.common.coreCommonOk,
            ),
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await _executeLogout(context);
            },
            type: DigitButtonType.secondary,
            size: DigitButtonSize.large,
          ),
          DigitButton(
            label: AppLocalizations.of(context).translate(
              i18.common.coreCommonNo,
            ),
            onPressed: () {
              Navigator.of(dialogContext).pop();
            },
            type: DigitButtonType.primary,
            size: DigitButtonSize.large,
          ),
        ],
      ),
    );
    return;
  }

  await _executeLogout(context);
}

Future<void> _executeLogout(BuildContext context) async {
  if (!await ensureOnlineOrAlert(context)) return;
  if (!context.mounted) return;

  final authBloc = _readOrNull<AuthBloc>(context);
  if (authBloc == null) return;

  final pushBloc = _readOrNull<PushNotificationBloc>(context);
  final boundaryBloc = _readOrNull<BoundaryBloc>(context);
  final localizationBloc = _readOrNull<LocalizationBloc>(context);

  if (pushBloc != null) {
    try {
      final isar = context.read<Isar>();
      final serviceRegistry = await isar.serviceRegistrys.where().findAll();
      final apiEndPoint = Constants.getNotificationEndPoint(
        serviceRegistry: serviceRegistry,
        service: 'NOTIFICATION',
        action: ApiOperation.unRegister.toValue(),
        entityName: 'NotificationToken',
      );

      if (apiEndPoint.isNotEmpty) {
        pushBloc.add(PushNotificationEvent.logout(apiEndPoint: apiEndPoint));
      }
    } catch (_) {
      // Best effort: logout should continue even if token unregister fails.
    }
  }

  boundaryBloc?.add(const BoundaryResetEvent());

  localizationBloc?.add(
    LocalizationEvent.onLoadLocalization(
      module: Constants.homeLocalizationModules.join(','),
      tenantId: envConfig.variables.tenantId,
      locale: AppSharedPreferences().getSelectedLocale ?? '',
      path: Constants.localizationApiPath,
    ),
  );

  authBloc.add(const AuthLogoutEvent());
}

T? _readOrNull<T>(BuildContext context) {
  try {
    return context.read<T>();
  } catch (_) {
    return null;
  }
}

performBackgroundService({
  BuildContext? context,
  required bool stopService,
  required bool isBackground,
}) async {
  final connectivityResult = await (Connectivity().checkConnectivity());

  final isOnline = connectivityResult.contains(ConnectivityResult.wifi) ||
      connectivityResult.contains(ConnectivityResult.mobile);
  final service = FlutterBackgroundService();
  var isRunning = await service.isRunning();

  if (stopService) {
    if (isRunning) {
      if (!isBackground && context != null && context.mounted) {
        if (context.mounted) {
          Toast.showToast(
            context,
            message: 'Background Service Stopped',
            type: ToastType.error,
          );
        }
      }
    }
  } else {
    if (!isRunning && isOnline) {
      service.startService();
      if (context != null && context.mounted) {
        requestDisableBatteryOptimization();
        Toast.showToast(
          context,
          message: 'Background Service Started',
          type: ToastType.success,
        );
      }
    } else if (context != null && context.mounted) {
      debugPrint(
          'Background service not started: isRunning=$isRunning, isOnline=$isOnline');
    }
  }
}

String maskString(String input) {
  // Define the character to use for masking (e.g., "*")
  const maskingChar = '*';

  // Create a new string with the same length as the input string
  final maskedString =
      List<String>.generate(input.length, (index) => maskingChar).join();

  return maskedString;
}

/// A [DropdownItem] equal to any other with the same code.
///
/// MultiSelectDropDown checks its initialOptions against its options with
/// `contains`, and a plain DropdownItem only equals itself. So preselected
/// items built apart from the options list - or on an earlier build, since
/// the dropdown keeps its first build's options - throw "Cannot select
/// options that are not in the options list" and show unticked. Build both
/// a MultiSelectDropDown's options and its initialOptions from this.
class ValueDropdownItem extends DropdownItem {
  const ValueDropdownItem({required super.name, required super.code});

  @override
  bool operator ==(Object other) =>
      other is ValueDropdownItem && other.code == code;

  @override
  int get hashCode => code.hashCode;
}

/// The stock keeping unit a role counts in: a warehouse manager moves ITNs
/// in bales, a distributor hands out loose pieces.
///
/// Kept pure so one rule serves all three consumers - the `stockUnitForRole`
/// and `unitLabel` registry functions, and the navigation param set at flow
/// entry. Returns '' for any other role so callers fall back to the
/// unit-less label rather than mislabelling the field.
String stockUnitForRoles(Iterable<String> roleCodes) {
  final roles = roleCodes.map((code) => code.toUpperCase()).toSet();
  // Warehouse manager wins for a dual-role user: stock they handle is still
  // baled until it is broken down at the distribution point.
  if (roles.contains('WAREHOUSE_MANAGER')) return 'BALES';
  if (roles.contains('DISTRIBUTOR')) return 'PIECES';
  return '';
}

/// Stock report and reconciliation units give Distributor precedence.
String stockDisplayUnitForRoles(Iterable<String> roleCodes) {
  final roles = roleCodes.map((code) => code.toUpperCase()).toSet();
  return roles.contains('DISTRIBUTOR') ? 'PIECES' : stockUnitForRoles(roles);
}

/// Converts stored pieces for display while keeping fractional bales.
num stockDisplayQuantity(num pieces, String unit) {
  final quantity = unit == 'BALES' ? pieces / itnPiecesPerBale : pieces;
  return quantity == quantity.roundToDouble() ? quantity.toInt() : quantity;
}

/// ITN nets in one bale. The stock forms carry the same number in config
/// (computedValue multiplyBy / divideBy 50).
const itnPiecesPerBale = 50;

/// Whether the user counts stock in pieces: yes for a registrar or a
/// distributor, who hand out loose nets, even alongside another role. They
/// see the home stock balance in pieces and type the pieces they receive on
/// the stock receipt screen; everyone else sees bales on both. Stock is
/// stored in pieces either way.
bool countsStockInPieces(Iterable<String> roleCodes) {
  final roles = roleCodes.map((code) => code.toUpperCase()).toSet();
  return roles.contains('REGISTRAR') || roles.contains('DISTRIBUTOR');
}

/// How the user takes in stock on the stock receipt (Accept) screen: 'PIECES'
/// for a registrar or distributor ([countsStockInPieces]), who type the
/// pieces received, which is what is saved; 'BALES' for everyone else, who
/// accept the dispatched quantity as sent and see it in bales.
String stockReceiptUnit(Iterable<String> roleCodes) =>
    countsStockInPieces(roleCodes) ? 'PIECES' : 'BALES';

/// The unit a stock quantity is typed in on the stock product details page:
/// 'BALES' when the role counts in bales ([roleUnit], from
/// [stockUnitForRoles]) and neither side of the movement is a delivery team;
/// 'PIECES' otherwise. Stock going to or coming from a delivery team moves as
/// loose nets, and a distributor - or a role with no unit - types pieces.
///
/// The product details page shows its bales input and read-only pieces row
/// on exactly this rule, and the "stock" transformer saves that pieces row as
/// the quantity when this is 'BALES', so stock is always stored in pieces.
/// Also saved on the stock as additionalFields "stockUnit". A return is the
/// exception: the user picks Bales or Pieces for each product on the page
/// (returnUnit), and that decides instead.
String stockEntryUnit(
  Object? roleUnit,
  Object? facilityToWhich,
  Object? facilityFromWhich,
) {
  bool isDeliveryTeam(Object? facility) =>
      facility?.toString().trim() == 'DELIVERY_TEAM';

  final countsInBales = roleUnit?.toString().trim().toUpperCase() == 'BALES';
  return countsInBales &&
          !isDeliveryTeam(facilityToWhich) &&
          !isDeliveryTeam(facilityFromWhich)
      ? 'BALES'
      : 'PIECES';
}

/// The maximum ITN units a household may be offered, read from the project
/// type's dose criteria.
///
/// There is deliberately no app-side constant here. The per-household maximum
/// is a campaign-configuration decision that varies by district - 2 nets in
/// the four urban Monrovia districts, 4 elsewhere - and each district is its
/// own project with its own project type, so the only place that number can
/// correctly live is the backend config. An app-side cap silently overrode it
/// and made every district behave the same.
///
/// [eligibleProductVariants] is the resolved `doseCriteria` list the flow
/// builder puts in context (see `eligibleProductVariants` in
/// REGISTRATION.json), i.e. a list of maps each holding a `ProductVariants`
/// list whose entries carry the configured `quantity`.
///
/// Returns the largest configured quantity across the eligible variants, or
/// null when nothing is configured - so callers can render a blank rather
/// than a misleading zero.
int? maxDeliveryQuantityFromDoseCriteria(dynamic eligibleProductVariants) {
  final criteria = eligibleProductVariants is List
      ? eligibleProductVariants
      : (eligibleProductVariants is Map ? [eligibleProductVariants] : const []);

  int? max;
  for (final criterion in criteria) {
    if (criterion is! Map) continue;
    final variants = criterion['ProductVariants'];
    if (variants is! List) continue;
    for (final variant in variants) {
      if (variant is! Map) continue;
      final raw = variant['quantity'];
      final quantity =
          raw is num ? raw.toInt() : int.tryParse(raw?.toString() ?? '');
      if (quantity == null || quantity <= 0) continue;
      max = max == null ? quantity : math.max(max, quantity);
    }
  }

  return max;
}

/// Groups ProjectBeneficiaryModel clientReferenceIds by the household they
/// belong to, for resolving a household's own task chain
/// (household -> projectBeneficiary -> task).
///
/// A ProjectBeneficiary does NOT always point at the household. Every
/// registration transformer maps it as
/// `__switch:__context:beneficiaryType:{INDIVIDUAL:__ref:IndividualModel...,
/// HOUSEHOLD:__ref:HouseholdModel...}`, so on an INDIVIDUAL-beneficiary
/// project the row points at the head individual instead. Keying this map on
/// beneficiaryClientReferenceId alone therefore produced NO entry for the
/// household, [isHouseholdStillClosed] found no pbRefs and returned false
/// ("not closed"), so a Mark Closed Household placeholder counted as a real
/// registration.
///
/// [householdClientRefByIndividualClientRef] maps a member's individual
/// clientReferenceId to its household clientReferenceId (built from
/// HouseholdMemberModel via [householdClientRefByIndividualClientRef]),
/// letting this resolve the INDIVIDUAL case too. Pass an empty map to get
/// the old household-only behaviour.
Map<String, List<String>> groupProjectBeneficiaryClientRefsByHousehold(
  Iterable<ProjectBeneficiaryModel> projectBeneficiaries, {
  Map<String, String> householdClientRefByIndividualClientRef = const {},
}) {
  final result = <String, List<String>>{};
  for (final pb in projectBeneficiaries) {
    final beneficiaryRef = pb.beneficiaryClientReferenceId;
    if (beneficiaryRef == null || beneficiaryRef.isEmpty) continue;
    // Either the ref already IS a household, or it is an individual we can
    // trace back to one.
    final householdRef =
        householdClientRefByIndividualClientRef[beneficiaryRef] ??
            beneficiaryRef;
    (result[householdRef] ??= []).add(pb.clientReferenceId);
  }
  return result;
}

/// Maps each household member's individual clientReferenceId to its household
/// clientReferenceId, so a ProjectBeneficiary pointing at an individual can
/// still be traced back to the household it belongs to. See
/// [groupProjectBeneficiaryClientRefsByHousehold].
Map<String, String> householdClientRefByIndividualClientRef(
    Iterable<HouseholdMemberModel> members) {
  final result = <String, String>{};
  for (final member in members) {
    final individualRef = member.individualClientReferenceId;
    final householdRef = member.householdClientReferenceId;
    if (individualRef == null || individualRef.isEmpty) continue;
    if (householdRef == null || householdRef.isEmpty) continue;
    result[individualRef] = householdRef;
  }
  return result;
}

/// Groups tasks by their projectBeneficiaryClientReferenceId, for resolving
/// a household's own task chain alongside
/// [groupProjectBeneficiaryClientRefsByHousehold].
Map<String, List<TaskModel>> groupTasksByProjectBeneficiaryClientRef(
    Iterable<TaskModel> tasks) {
  final result = <String, List<TaskModel>>{};
  for (final task in tasks) {
    final pbRef = task.projectBeneficiaryClientReferenceId;
    if (pbRef == null || pbRef.isEmpty) continue;
    (result[pbRef] ??= []).add(task);
  }
  return result;
}

/// The tasks of [projectBeneficiaries], grouped for [isHouseholdStillClosed].
///
/// Looked up by beneficiary and never by project: a Registrar's
/// CLOSED_HOUSEHOLD task is saved under the distribution point project
/// (`__context:beneficiaryProjectId`), not the selected one, so a
/// project-filtered search would miss it and count the closed household as a
/// real registration.
Future<Map<String, List<TaskModel>>> tasksForClosedHouseholdCheck(
  LocalRepository<TaskModel, TaskSearchModel> taskRepository,
  Iterable<ProjectBeneficiaryModel> projectBeneficiaries,
) async {
  final pbRefs =
      projectBeneficiaries.map((pb) => pb.clientReferenceId).toSet().toList();
  if (pbRefs.isEmpty) return {};
  return groupTasksByProjectBeneficiaryClientRef(await taskRepository.search(
    TaskSearchModel(projectBeneficiaryClientReferenceId: pbRefs),
  ));
}

/// A household that declined caregiver consent is still a placeholder, even
/// if its linked task status is missing or has already changed locally.
bool isHouseholdConsentDeclined(HouseholdModel household) {
  for (final field in
      household.additionalFields?.fields ?? const <AdditionalField>[]) {
    if (field.key == 'caregiverConsent') {
      return field.value?.toString().toUpperCase() == 'FALSE';
    }
  }

  return false;
}

/// Number of children under 5 captured for a household at registration
/// (householdDetails.childrenCount, stored as a HouseholdModel additional
/// field). Reported as its own Summary Report metric, separate from the
/// household's total member count, so the two can't be confused for one
/// another.
int householdChildrenUnder5Count(HouseholdModel household) {
  for (final field in
      household.additionalFields?.fields ?? const <AdditionalField>[]) {
    if (field.key == 'childrenCount') {
      return int.tryParse(field.value?.toString() ?? '') ?? 0;
    }
  }

  return 0;
}

/// Whether a household is still marked closed (via Mark Closed Household or
/// a declined consent) - i.e. its own last task is still CLOSED_HOUSEHOLD
/// status - meaning it's just a placeholder, not a real registration yet,
/// and shouldn't count toward registration-progress metrics (Summary
/// Report, the home page's Beneficiary Progress bar) until it's reopened
/// and completed. Completing it moves the task off CLOSED_HOUSEHOLD status
/// (see the HOUSEHOLD flow's isEdit && isClosedHousehold branch in
/// REGISTRATION.json), so it naturally starts counting from then on.
bool isHouseholdStillClosed({
  required String householdClientReferenceId,
  required Map<String, List<String>> projectBeneficiaryClientRefsByHousehold,
  required Map<String, List<TaskModel>> tasksByProjectBeneficiaryClientRef,
}) {
  final pbRefs =
      projectBeneficiaryClientRefsByHousehold[householdClientReferenceId];
  if (pbRefs == null || pbRefs.isEmpty) return false;

  final householdTasks = pbRefs
      .expand((pbRef) => tasksByProjectBeneficiaryClientRef[pbRef] ?? [])
      .toList();
  if (householdTasks.isEmpty) return false;

  householdTasks.sort((a, b) {
    final aTime =
        a.clientAuditDetails?.createdTime ?? a.auditDetails?.createdTime ?? 0;
    final bTime =
        b.clientAuditDetails?.createdTime ?? b.auditDetails?.createdTime ?? 0;
    return aTime.compareTo(bTime);
  });

  return householdTasks.last.status == 'CLOSED_HOUSEHOLD';
}

/// Counts how many entries in [epochMillis] fall on each calendar date, per
/// [epochToDateString]. Used for the Summary Report's "Tokens Used" column:
/// one count per Beneficiary ID pool token actually assigned that day.
/// Callers are expected to have already filtered out null timestamps.
Map<String, int> countByDate(
  Iterable<int> epochMillis,
  String Function(int) epochToDateString,
) {
  final result = <String, int>{};
  for (final epochMs in epochMillis) {
    final date = epochToDateString(epochMs);
    result[date] = (result[date] ?? 0) + 1;
  }
  return result;
}

/// Groups [keyedByEpoch] (a key, e.g. a beneficiary reference, paired with
/// its epoch millis) by the calendar date derived from each entry's epoch,
/// collecting the distinct set of keys seen per date. Used for the Summary
/// Report's "Tokens Redeemed" column: distinct households/beneficiaries
/// delivered to on each day, as opposed to total units distributed.
Map<String, Set<String>> groupDistinctKeysByDate(
  List<MapEntry<String, int>> keyedByEpoch,
  String Function(int) epochToDateString,
) {
  final result = <String, Set<String>>{};
  for (final entry in keyedByEpoch) {
    final date = epochToDateString(entry.value);
    (result[date] ??= <String>{}).add(entry.key);
  }
  return result;
}

List<MdmsMasterDetailModel> getMasterDetailsModel(List<String> masterNames) {
  return masterNames.map((e) => MdmsMasterDetailModel(e)).toList();
}

Timer makePeriodicTimer(
  Duration duration,
  void Function(Timer timer) callback, {
  bool fireNow = false,
}) {
  var timer = Timer.periodic(duration, callback);
  if (fireNow) {
    callback(timer);
  }

  return timer;
}

final requestData = {
  "data": [
    {
      "id": 1,
      "name": "John Doe",
      "age": 30,
      "email": "johndoe@example.com",
      "address": {
        "street": "123 Main Street",
        "city": "New York",
        "state": "NY",
        "zipcode": "10001",
      },
      "orders": [
        {
          "id": 101,
          "product": "Widget A",
          "quantity": 2,
          "price": 10.99,
        },
        {
          "id": 102,
          "product": "Widget B",
          "quantity": 1,
          "price": 19.99,
        },
      ],
    },
    {
      "id": 2,
      "name": "Jane Smith",
      "age": 25,
      "email": "janesmith@example.com",
      "address": {
        "street": "456 Elm Street",
        "city": "Los Angeles",
        "state": "CA",
        "zipcode": "90001",
      },
      "orders": [
        {
          "id": 201,
          "product": "Widget C",
          "quantity": 3,
          "price": 15.99,
        },
        {
          "id": 202,
          "product": "Widget D",
          "quantity": 2,
          "price": 12.99,
        },
      ],
    },
    // ... Repeat the above structure to reach approximately 100KB in size
  ],
};

Future<bool> getIsConnected() async {
  try {
    final result = await InternetAddress.lookup('google.com');
    if (result.isNotEmpty && result[0].rawAddress.isNotEmpty) {
      return true;
    }

    return false;
  } on SocketException catch (_) {
    return false;
  }
}

void showDownloadDialog(
  BuildContext context, {
  required DownloadBeneficiary model,
  required DigitProgressDialogType dialogType,
  bool isPop = true,
  StreamController<DownloadProgressData>? downloadProgressController,
  DownloadProgressData? initialProgressData,
}) {
  if (isPop) {
    Navigator.of(context, rootNavigator: true).pop();
  }

  switch (dialogType) {
    case DigitProgressDialogType.failed:
    case DigitProgressDialogType.checkFailed:
      DigitSyncDialog.show(
        context,
        type: DialogType.failed,
        label: model.title,
        primaryAction: DigitDialogActions(
          label: model.primaryButtonLabel ?? '',
          action: (ctx) {
            if (dialogType == DigitProgressDialogType.failed ||
                dialogType == DigitProgressDialogType.checkFailed) {
              Navigator.of(context, rootNavigator: true).pop();
              context.read<BeneficiaryDownSyncBloc>().add(
                    DownSyncGetBatchSizeEvent(
                      appConfiguration: [model.appConfiguartion!],
                      projectModel: model.projectModel,
                      boundaries: model.boundaries,
                      pendingSyncCount: model.pendingSyncCount ?? 0,
                    ),
                  );
            } else {
              Navigator.of(context, rootNavigator: true).pop();
              context.router.replaceAll([HomeRoute()]);
            }
          },
        ),
        secondaryAction: DigitDialogActions(
          label: model.secondaryButtonLabel ?? '',
          action: (ctx) {
            Navigator.of(context, rootNavigator: true).pop();
            context.router.replaceAll([HomeRoute()]);
          },
        ),
      );
    case DigitProgressDialogType.dataFound:
    case DigitProgressDialogType.pendingSync:
    case DigitProgressDialogType.insufficientStorage:
      showCustomPopup(
        barrierDismissible: false,
        context: context,
        builder: (ctx) => Popup(
          title: model.title,
          titleIcon: Icon(
            dialogType == DigitProgressDialogType.insufficientStorage
                ? Icons.warning
                : Icons.info_outline_rounded,
            color: dialogType == DigitProgressDialogType.insufficientStorage
                ? Theme.of(context).colorTheme.alert.error
                : Theme.of(context).colorTheme.text.primary,
          ),
          description: model.content,
          actions: [
            DigitButton(
                label: model.primaryButtonLabel ?? '',
                onPressed: () {
                  if (dialogType == DigitProgressDialogType.pendingSync) {
                    Navigator.of(context, rootNavigator: true).pop();
                    context.router.replaceAll([HomeRoute()]);
                  } else {
                    if ((model.totalCount ?? 0) > 0) {
                      context.read<BeneficiaryDownSyncBloc>().add(
                            DownSyncDownloadAllEvent(
                              projectModel: model.projectModel,
                              boundaries: model.boundaries,
                              batchSize: model.batchSize ?? 1,
                              boundaryCounts: model.boundaryCounts,
                            ),
                          );
                    } else {
                      Navigator.of(context, rootNavigator: true).pop();
                      context.read<BeneficiaryDownSyncBloc>().add(
                            const DownSyncResetStateEvent(),
                          );
                    }
                  }
                },
                type: DigitButtonType.primary,
                size: DigitButtonSize.medium),
            if (model.secondaryButtonLabel != null)
              DigitButton(
                  label: model.secondaryButtonLabel ?? '',
                  onPressed: () async {
                    await LocalSecureStore.instance.setManualSyncTrigger(false);
                    if (context.mounted) {
                      Navigator.of(context, rootNavigator: true).pop();
                      context.router.replaceAll([HomeRoute()]);
                    }
                  },
                  type: DigitButtonType.secondary,
                  size: DigitButtonSize.medium),
          ],
        ),
      );
    case DigitProgressDialogType.inProgress:
      showCustomPopup(
        barrierDismissible: false,
        context: context,
        builder: (ctx) => Popup(title: "", additionalWidgets: [
          StreamBuilder<DownloadProgressData>(
            stream: downloadProgressController?.stream,
            initialData: initialProgressData,
            builder: (context, snapshot) {
              final data = snapshot.data;
              final progress = data?.progress ?? 0;
              final totalCount = data?.totalCount ?? model.totalCount ?? 0;
              final syncedCount = data?.syncedCount ?? 0;
              final boundaryName = data?.boundaryName ?? '';
              final currentIndex = data?.currentIndex ?? 0;
              final totalBoundaries = data?.totalBoundaries ?? 1;

              return ProgressIndicatorContainer(
                label: boundaryName.isNotEmpty
                    ? '$boundaryName (${currentIndex + 1}/$totalBoundaries)'
                    : '',
                prefixLabel: '$syncedCount',
                suffixLabel: '$totalCount',
                value: progress,
                valueColor: AlwaysStoppedAnimation<Color>(
                  Theme.of(context).colorTheme.primary.primary1,
                ),
                subLabel: model.title,
              );
            },
          ),
        ]),
      );
    default:
      return;
  }
}

void showHFReferralProgressDialog(
  BuildContext context, {
  required String title,
  required StreamController<HFReferralProgressData> progressController,
  required HFReferralProgressData initialData,
}) {
  Navigator.of(context, rootNavigator: true)
      .popUntil((route) => route is! PopupRoute);

  showCustomPopup(
    barrierDismissible: false,
    context: context,
    builder: (ctx) => Popup(title: "", additionalWidgets: [
      StreamBuilder<HFReferralProgressData>(
        stream: progressController.stream,
        initialData: initialData,
        builder: (context, snapshot) {
          final data = snapshot.data;
          final progress = data?.progress ?? 0;
          final totalCount = data?.totalCount ?? 0;
          final syncedCount = data?.syncedCount ?? 0;

          return ProgressIndicatorContainer(
            label: '',
            prefixLabel: '$syncedCount',
            suffixLabel: '$totalCount',
            value: progress,
            valueColor: AlwaysStoppedAnimation<Color>(
              Theme.of(context).colorTheme.primary.primary1,
            ),
            subLabel: title,
          );
        },
      ),
    ]),
  );
}

class HFReferralProgressData {
  final double progress;
  final int syncedCount;
  final int totalCount;

  const HFReferralProgressData({
    required this.progress,
    required this.syncedCount,
    required this.totalCount,
  });
}

// Existing _findLeastLevelBoundaryCode method remains unchanged
String _findLeastLevelBoundaryCode(List<BoundaryModel> boundaries) {
  BoundaryModel? highestBoundary;

  // Find the boundary with the highest boundaryNum
  for (var boundary in boundaries) {
    if (highestBoundary == null ||
        (boundary.boundaryNum ?? 0) > (highestBoundary.boundaryNum ?? 0)) {
      highestBoundary = boundary;
    }
  }

  // If the highest boundary is a leaf node (no children), it is the least-level boundary
  if (highestBoundary?.children.isEmpty ?? true) {
    // Return the boundary type if available, otherwise fallback to the label or an empty string
    return highestBoundary?.boundaryType ?? highestBoundary?.label ?? "";
  }

  // If the highest boundary has children, recursively search in them
  if (highestBoundary?.children != null) {
    for (var child in highestBoundary!.children) {
      String leastCode = _findLeastLevelBoundaryCode(
          [child]); // Recursively find the least level
      if (leastCode.isNotEmpty) {
        return leastCode;
      }
    }
  }

  // If no boundary found
  return "";
}

// Recursive function to find the least level boundary codes
List<String> findLeastLevelBoundaries(List<BoundaryModel> boundaries) {
  // Find the least level boundary type
  String leastLevelType = _findLeastLevelBoundaryCode(boundaries);

  // Initialize a list to store the matching boundary codes with lowest level boundary type
  List<String> leastLevelBoundaryCodes = [];

  // Iterate through the boundaries to find matching codes
  if (leastLevelType.isNotEmpty) {
    for (var boundary in boundaries) {
      // Check if the boundary matches the least-level type and has no children (leaf node)
      if ((boundary.boundaryType == leastLevelType ||
              boundary.label == leastLevelType) &&
          boundary.children.isEmpty) {
        // Found a least level boundary with no children (leaf node), add its code
        leastLevelBoundaryCodes.add(boundary.code!);
      } else if (boundary.children.isNotEmpty) {
        // Recursively search in the children
        List<String> childVillageCodes =
            findLeastLevelBoundaries(boundary.children);
        leastLevelBoundaryCodes.addAll(childVillageCodes);
      }
    }
  }

  // Return the list of matching boundary codes
  return leastLevelBoundaryCodes;
}

//Function to read the localizations from ISAR,
getLocalizationString(Isar isar, String selectedLocale) async {
  List<dynamic> localizationValues = [];

  final List<LocalizationWrapper> localizationList =
      await isar.localizationWrappers
          .filter()
          .localeEqualTo(
            selectedLocale.toString(),
          )
          .findAll();
  if (localizationList.isNotEmpty) {
    localizationValues.addAll(localizationList.first.localization!);
  }

  return localizationValues;
}

List<dss_mappers.DashboardConfigSchema?> filterDashboardConfig(
    List<dss_mappers.DashboardConfigSchema?>? dashboardConfig,
    String projectTypeCode) {
  return dashboardConfig
          ?.where((element) =>
              element != null && element.projectTypeCode == projectTypeCode)
          .toList() ??
      [];
}

getSelectedLanguage(AppInitialized state, int index) {
  if (AppSharedPreferences().getSelectedLocale == null) {
    AppSharedPreferences()
        .setSelectedLocale(state.appConfiguration.languages!.last.value);
  }
  final selectedLanguage = AppSharedPreferences().getSelectedLocale;
  final isSelected =
      state.appConfiguration.languages![index].value == selectedLanguage;

  return isSelected;
}

initializeAllMappers() async {
  List<Future> initializations = [
    Future(() => data_model_mappers.initializeMappers()),
    // Future(() => attendance_mappers.initializeMappers()),
    Future(() => data_model_mappers.initializeMappers()),
    Future(() => dss_mappers.initializeMappers()),
    Future(() => survey_form_mappers.initializeMappers())
  ];
  await Future.wait(initializations);
}

void attemptSyncUp(BuildContext context) async {
  // Check for internet connectivity first
  final connectivityResult = await Connectivity().checkConnectivity();
  final isOnline = connectivityResult.contains(ConnectivityResult.wifi) ||
      connectivityResult.contains(ConnectivityResult.mobile);

  if (!isOnline) {
    if (context.mounted) {
      showCustomPopup(
        context: context,
        builder: (ctx) => Popup(
          title: AppLocalizations.of(context).translate(
            i18.common.connectionLabel,
          ),
          description: AppLocalizations.of(context).translate(
            i18.common.connectionContent,
          ),
          actions: [
            DigitButton(
              label: AppLocalizations.of(context).translate(
                i18.common.coreCommonOk,
              ),
              onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
              type: DigitButtonType.primary,
              size: DigitButtonSize.large,
            ),
          ],
        ),
      );
    }
    return;
  }

  final isSyncLocked = await SyncLock.isLocked();
  if (isSyncLocked) {
    if (context.mounted) {
      Toast.showToast(
        context,
        message: AppLocalizations.of(context).translate(
          i18.common.coreCommonSyncInProgress,
        ),
        type: ToastType.success,
      );
    }
    return;
  }

  if (context.mounted) {
    // The FaceAuthEvent remote repository is only provided when the service
    // registry exposes the FaceAuthEvent entity, so read both sides optionally
    // and pass them only as a pair — the sync service throws if a local
    // repository has pending entries but no matching remote repository.
    final faceAuthLocalRepository = _readOrNull<
        LocalRepository<FaceAuthEventModel, FaceAuthEventSearchModel>>(context);
    final faceAuthRemoteRepository = _readOrNull<
            RemoteRepository<FaceAuthEventModel, FaceAuthEventSearchModel>>(
        context);

    context.read<SyncBloc>().add(
          SyncSyncUpEvent(
            userId: context.loggedInUserUuid,
            localRepositories: [
              // INFO : Need to add local repo of package Here
              context.read<
                  LocalRepository<IndividualModel, IndividualSearchModel>>(),
              context.read<
                  LocalRepository<HouseholdModel, HouseholdSearchModel>>(),
              context.read<
                  LocalRepository<ProjectBeneficiaryModel,
                      ProjectBeneficiarySearchModel>>(),
              context.read<
                  LocalRepository<HouseholdMemberModel,
                      HouseholdMemberSearchModel>>(),
              context.read<LocalRepository<TaskModel, TaskSearchModel>>(),
              context.read<
                  LocalRepository<SideEffectModel, SideEffectSearchModel>>(),
              context
                  .read<LocalRepository<ReferralModel, ReferralSearchModel>>(),
              context.read<LocalRepository<ServiceModel, ServiceSearchModel>>(),
              context.read<LocalRepository<StockModel, StockSearchModel>>(),
              context.read<
                  LocalRepository<StockReconciliationModel,
                      StockReconciliationSearchModel>>(),
              context.read<
                  LocalRepository<PgrServiceModel, PgrServiceSearchModel>>(),
              context.read<
                  LocalRepository<HFReferralModel, HFReferralSearchModel>>(),
              context.read<
                  LocalRepository<AttendanceLogModel,
                      AttendanceLogSearchModel>>(),
              context.read<UserActionLocalRepository>(),
              if (faceAuthLocalRepository != null &&
                  faceAuthRemoteRepository != null)
                faceAuthLocalRepository,
            ],
            remoteRepositories: [
              // INFO : Need to add repo repo of package Here
              context.read<
                  RemoteRepository<IndividualModel, IndividualSearchModel>>(),
              context.read<
                  RemoteRepository<HouseholdModel, HouseholdSearchModel>>(),
              context.read<
                  RemoteRepository<ProjectBeneficiaryModel,
                      ProjectBeneficiarySearchModel>>(),
              context.read<
                  RemoteRepository<HouseholdMemberModel,
                      HouseholdMemberSearchModel>>(),
              context.read<RemoteRepository<TaskModel, TaskSearchModel>>(),
              context.read<
                  RemoteRepository<SideEffectModel, SideEffectSearchModel>>(),
              context
                  .read<RemoteRepository<ReferralModel, ReferralSearchModel>>(),
              context
                  .read<RemoteRepository<ServiceModel, ServiceSearchModel>>(),
              context.read<RemoteRepository<StockModel, StockSearchModel>>(),
              context.read<
                  RemoteRepository<StockReconciliationModel,
                      StockReconciliationSearchModel>>(),
              context.read<
                  RemoteRepository<PgrServiceModel, PgrServiceSearchModel>>(),
              context.read<
                  RemoteRepository<HFReferralModel, HFReferralSearchModel>>(),
              context.read<
                  RemoteRepository<AttendanceLogModel,
                      AttendanceLogSearchModel>>(),
              context.read<UserActionRemoteRepository>(),
              if (faceAuthLocalRepository != null &&
                  faceAuthRemoteRepository != null)
                faceAuthRemoteRepository,
            ],
          ),
        );
  }
}

Future<File> getDownSyncFilePath() async {
  final downloadsDirectory = await getDownloadsDirectory();
  final file = File('${downloadsDirectory!.path}/down_sync_data.json');

  return file;
}

class LocalizationParams {
  static final LocalizationParams _singleton = LocalizationParams._internal();

  factory LocalizationParams() {
    return _singleton;
  }

  LocalizationParams._internal();

  List<String>? _code;
  String? _module;
  Locale? _locale;
  bool? _exclude = true;

  void setCode(List<String>? code) {
    _code = code;
  }

  void setModule(String? module, bool? exclude) {
    _module = module;
    _exclude = exclude;
  }

  void setLocale(Locale locale) {
    _locale = locale;
  }

  void clear() {
    _code = null;
    _module = null;
  }

  List<String>? get code => _code;

  String? get module => _module;

  Locale? get locale => _locale;

  bool? get exclude => _exclude;
}

// Transforms the input JSON into a new structure where each page's properties
// are keyed by their fieldName and the main structure is flattened for use.
Map<String, dynamic> transformJson(Map<String, dynamic> inputJson) {
  try {
    final transformed = <String, dynamic>{
      'name': inputJson['name'],
      'version': inputJson['version'],
      'pages': <String, dynamic>{},
      'summary': inputJson['summary'],
      'summaryDetails': inputJson['summaryDetails'],
      'showAlertPopUp': inputJson['showAlertPopUp'],
      'templates': <String, dynamic>{},
    };

    for (final page in inputJson['pages'] as List<dynamic>) {
      final pageMap = page as Map<String, dynamic>;
      final pageKey = pageMap['page'];
      final type = pageMap['type'];

      final Map<String, dynamic> properties = {};

      for (final prop in pageMap['properties'] as List<dynamic>) {
        final property = prop as Map<String, dynamic>;
        final fieldName = property['fieldName'];
        if (fieldName != null) {
          properties[fieldName] = Map<String, dynamic>.from(property);
        }
      }

      final transformedPage = <String, dynamic>{
        'label': pageMap['label'],
        'order': pageMap['order'],
        'type': pageMap['type'],
        'format': pageMap['format'],
        'description': pageMap['description'],
        'actionLabel': pageMap['actionLabel'],
        'properties': properties,
        'value': pageMap['value'],
        'required': pageMap['required'],
        'hidden': pageMap['hidden'],
        'helpText': pageMap['helpText'],
        'innerLabel': pageMap['innerLabel'],
        'validations': pageMap['validations'],
        'tooltip': pageMap['tooltip'],
        'startDate': pageMap['startDate'],
        'endDate': pageMap['endDate'],
        'readOnly': pageMap['readOnly'],
        'charCount': pageMap['charCount'],
        'systemDate': pageMap['systemDate'],
        'isMultiSelect': pageMap['isMultiSelect'],
        'includeInForm': pageMap['includeInForm'],
        'includeInSummary': pageMap['includeInSummary'],
        'autoEnable': pageMap['autoEnable'],
        'prefixText': pageMap['prefixText'],
        'suffixText': pageMap['suffixText'],
        'navigateTo': pageMap['navigateTo'] is Map<String, dynamic>
            ? pageMap['navigateTo']
            : null,
        'visibilityCondition': pageMap['visibilityCondition'],
        'conditionalNavigateTo': pageMap['conditionalNavigateTo']
      };

      if (type == 'template') {
        (transformed['templates'] as Map<String, dynamic>)[pageKey] =
            transformedPage;
      } else {
        (transformed['pages'] as Map<String, dynamic>)[pageKey] =
            transformedPage;
      }
    }

    return transformed;
  } catch (e, stackTrace) {
    // Log and rethrow to propagate error to the outer try-catch
    debugPrint('Error inside transformJson: $e');
    debugPrint('$stackTrace');
    rethrow;
  }
}

Future<void> triggerLocalizationIfUpdated({
  required BuildContext context,
  required String moduleKey, // e.g., 'REGISTRATIONFLOW,DELIVERYFLOW'
  required String projectReferenceId,
  required String locale,
}) async {
  final keys = moduleKey.split(',').map((e) => e.trim()).toList();

  final moduleNames = keys
      .map((key) => 'hcm-${key.toLowerCase()}-$projectReferenceId')
      .toList();

  final fullModuleString = moduleNames.join(',');

  context
      .read<LocalizationBloc>()
      .add(LocalizationEvent.onRemoteLoadLocalization(
        module: fullModuleString,
        tenantId: envConfig.variables.tenantId,
        locale: AppSharedPreferences().getSelectedLocale!,
        path: Constants.localizationApiPath,
      ));
}

Future<Set<String>> generateUniqueMaterialNoteNumber({
  required String loggedInUserId,
  required bool returnCombinedIds,
}) async {
  DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
  AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;

  String androidId = androidInfo.serialNumber == 'unknown'
      ? androidInfo.id.replaceAll('.', '')
      : androidInfo.serialNumber;

  int timestamp = DateTime.now().millisecondsSinceEpoch;

  String combinedId = '$loggedInUserId$androidId$timestamp';

  // Generate SHA-256 hash
  List<int> bytes = utf8.encode(combinedId);
  Digest sha256Hash = sha256.convert(bytes);

  // Convert the hash to a 12-character string and make it uppercase
  String hashString = sha256Hash.toString();
  String uniqueId = hashString.substring(0, 12).toUpperCase();

  // Add a hyphen every 4 characters
  String formattedUniqueId = uniqueId.replaceAllMapped(
    RegExp(r'.{1,4}'),
    (match) => '${match.group(0)}-',
  );

  // Remove the last hyphen
  formattedUniqueId =
      formattedUniqueId.substring(0, formattedUniqueId.length - 1);

  if (kDebugMode) {
    print('uniqueId : $formattedUniqueId');
  }

  return returnCombinedIds
      ? {formattedUniqueId, combinedId}
      : {formattedUniqueId};
}
