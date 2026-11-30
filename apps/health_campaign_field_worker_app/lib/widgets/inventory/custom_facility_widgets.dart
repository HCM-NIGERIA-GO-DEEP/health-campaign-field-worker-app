import 'package:digit_data_model/data_model.dart';
import 'package:digit_flow_builder/blocs/flow_crud_bloc.dart';
import 'package:digit_forms_engine/blocs/forms/forms.dart';
import 'package:digit_forms_engine/models/property_schema/property_schema.dart';
import 'package:digit_forms_engine/widgets/base_reactive_field_wrapper.dart';
import 'package:digit_ui_components/digit_components.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:reactive_forms/reactive_forms.dart';

import '../../blocs/app_initialization/app_initialization.dart';
import '../../models/entities/roles_type.dart';
import '../../sampleJsonConfigs/manage_stock.dart';
import '../../utils/extensions/extensions.dart';
import '../../utils/own_facilities.dart';
import '../../utils/parent_facility_resolver.dart';
import '../../utils/warehouse_mapping.dart';
import '../localized.dart';

class FacilityCard extends LocalizedStatefulWidget {
  final String formKey;
  final String dependantFormKey;
  final dynamic stateData;
  final String schemaName;

  const FacilityCard(
      {super.key,
      super.appLocalizations,
      required this.formKey,
      required this.dependantFormKey,
      required this.stateData,
      required this.schemaName});

  @override
  State<FacilityCard> createState() => _FacilityCardState();
}

class _FacilityCardState extends LocalizedState<FacilityCard> {
  String? _facilityProjectId;
  Future<Set<String>>? _hiddenFacilityIds;

  Future<Set<String>> _loadRootSupplierIds(String tenantId) async {
    // Use the same usage mapping that gives the Country warehouse its supplier.
    final rootUsages = parentFacilityUsages(
      inventoryConfig: sampleInventoryFlows,
      boundaryType: 'Country',
    );
    final repository =
        context.read<LocalRepository<FacilityModel, FacilitySearchModel>>();
    final facilities =
        await repository.search(FacilitySearchModel(tenantId: tenantId));
    return {
      for (final facility in facilities)
        if (facility.tenantId == tenantId && rootUsages.contains(facility.usage))
          facility.id,
    };
  }

  @override
  Widget build(BuildContext context) {
    final pages =
        context.read<FormsBloc>().state.cachedSchemas[widget.schemaName]?.pages;

    if (pages == null) {
      return const SizedBox.shrink();
    }

    PropertySchema? fieldSchema;
    void findSchema(Map<String, PropertySchema> node) {
      for (final entry in node.entries) {
        if (entry.key == widget.formKey) {
          fieldSchema = entry.value;
          return;
        }
        if (entry.value.properties != null &&
            entry.value.properties!.isNotEmpty) {
          findSchema(entry.value.properties!);
        }
      }
    }

    findSchema(pages);

    if (fieldSchema == null) {
      return const SizedBox.shrink();
    }

    Widget buildField(Set<String> hiddenFacilityIds) {
      return ValueListenableBuilder<FlowCrudState?>(
        valueListenable:
            FlowCrudStateRegistry().listen('FORM::${widget.schemaName}'),
        builder: (context, flowState, _) {
          return _FacilityCardContent(
            formKey: widget.formKey,
            dependantFormKey: widget.dependantFormKey,
            fieldSchema: fieldSchema!,
            stateData: widget.stateData,
            pageSchema: widget.schemaName,
            localizations: localizations,
            hiddenFacilityIds: hiddenFacilityIds,
          );
        },
      );
    }

    final project = context.selectedProject;
    // Country is the root of the Liberia stock hierarchy. For other levels,
    // a supplier may still arrive as a regular parent in FacilityMap.
    if (project.tenantId != 'liberia' ||
        project.address?.boundaryType == 'Country') {
      return buildField(const {});
    }

    if (_hiddenFacilityIds == null || _facilityProjectId != project.id) {
      _facilityProjectId = project.id;
      _hiddenFacilityIds = _loadRootSupplierIds('liberia');
    }
    return FutureBuilder<Set<String>>(
      future: _hiddenFacilityIds,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.shrink();
        }
        if (snapshot.hasError) {
          return Text(localizations.translate('NO_FACILITIES_FOUND'));
        }
        if (!snapshot.hasData) return const SizedBox.shrink();
        return buildField(snapshot.requireData);
      },
    );
  }
}

class _FacilityCardContent extends StatelessWidget {
  final String formKey;
  final String dependantFormKey;
  final PropertySchema fieldSchema;
  final String pageSchema;
  final dynamic stateData;
  final dynamic localizations;
  final Set<String> hiddenFacilityIds;

  const _FacilityCardContent({
    required this.formKey,
    required this.dependantFormKey,
    required this.fieldSchema,
    required this.pageSchema,
    required this.stateData,
    required this.localizations,
    required this.hiddenFacilityIds,
  });

  String _normalizeHierarchyValue(String? value) {
    if (value == null) return '';

    return value.trim().toUpperCase().replaceAll(RegExp(r'[\s_-]+'), '');
  }

  bool _allowsDeliveryTeamFromValidation({
    required String transactionType,
    String? currentUserBoundaryType,
  }) {
    final validations = fieldSchema.validations;
    if (validations == null || validations.isEmpty) return false;

    final mode =
        (transactionType == 'DISPATCHED' || transactionType == 'ISSUED')
            ? 'forIssue'
            : 'forReceipt';
    final normalizedBoundaryType =
        _normalizeHierarchyValue(currentUserBoundaryType);

    for (final validation in validations) {
      if (validation.type != 'facilityHierarchy') continue;

      final rawValue = validation.value;
      if (rawValue is! Map) continue;

      final rawHierarchy = rawValue['hierarchyMapping'];
      if (rawHierarchy is! Map) continue;

      for (final mappingEntry in rawHierarchy.entries) {
        final levelConfig = mappingEntry.value;
        if (levelConfig is! Map) continue;

        final hierarchyLevel = _normalizeHierarchyValue(
          mappingEntry.key?.toString(),
        );
        final shouldCheckEntry = normalizedBoundaryType.isEmpty ||
            hierarchyLevel == normalizedBoundaryType;
        if (!shouldCheckEntry) continue;

        final options = levelConfig[mode];
        if (options is! List) continue;

        final hasDeliveryTeam = options
            .map((e) => e?.toString())
            .whereType<String>()
            .any((entry) => entry.toUpperCase() == 'DELIVERY_TEAM');

        if (hasDeliveryTeam) {
          return true;
        }
      }
    }

    return false;
  }

  /// Read current selected value from form data or form control
  String? _getCurrentValue(AbstractControl<dynamic>? control) {
    // First try form control (most up-to-date after user interaction)
    final controlValue = control?.value?.toString();
    if (controlValue != null && controlValue.isNotEmpty) {
      return controlValue;
    }

    // Fallback to stateData.formData (for prefilled values)
    final formData = stateData?.formData as Map<String, dynamic>?;
    if (formData == null) return null;

    final value = formData['warehouseDetails.$formKey'] ??
        formData[formKey] ??
        (formData['warehouseDetails'] as Map<String, dynamic>?)?[formKey] ??
        (formData['stockDetails'] as Map<String, dynamic>?)?[formKey];

    return (value != null && value.toString().isNotEmpty)
        ? value.toString()
        : null;
  }

  /// Current value of the dependent field (teamCode), read the same way
  /// _getCurrentValue reads this field's own value.
  ///
  /// The receive-flow prefill has to key off THIS being empty, not off the
  /// facility field: on a distributor receipt DELIVERY_TEAM is the only
  /// destination on offer and is already selected, so a guard on the facility
  /// field never fires and teamCode stays empty.
  String? _getDependantValue(AbstractControl<dynamic>? control) {
    final siblingValue =
        control?.parent is FormGroup && (control!.parent as FormGroup).contains(dependantFormKey)
            ? (control.parent as FormGroup).control(dependantFormKey).value?.toString()
            : null;
    if (siblingValue != null && siblingValue.isNotEmpty) return siblingValue;

    final formData = stateData?.formData as Map<String, dynamic>?;
    if (formData == null) return null;

    final value = formData['warehouseDetails.$dependantFormKey'] ??
        formData[dependantFormKey] ??
        (formData['warehouseDetails'] as Map<String, dynamic>?)?[dependantFormKey] ??
        (formData['stockDetails'] as Map<String, dynamic>?)?[dependantFormKey];

    return (value != null && value.toString().isNotEmpty)
        ? value.toString()
        : null;
  }

  String _getDisplayName(String facilityId, String? deliveryTeamCode) {
    if (facilityId == deliveryTeamCode) {
      return localizations.translate('DELIVERY_TEAM');
    }
    final isUuid = facilityId.contains('-') && !facilityId.startsWith('F-');
    return isUuid ? facilityId : localizations.translate('FAC_$facilityId');
  }

  /// Options from the WAREHOUSE_MAPPING master (see [warehouseOptions]), or
  /// null when it has no entry for this user. Never throws: a missing bloc or
  /// odd data must leave the dropdown as it was.
  List<String>? _mappedFacilityIds(
    BuildContext context, {
    required bool Function(String level) offersLevel,
    required List<String> mappedUserFacilityIds,
    required List<String> ownFacilityIds,
  }) {
    try {
      final entries = context.read<AppInitializationBloc>().state.maybeWhen(
            initialized: (appConfiguration, _, __) =>
                appConfiguration.warehouseMapping,
            orElse: () => null,
          );
      if (entries == null || entries.isEmpty) return null;

      final mapping = <String, List<String>>{};
      for (final entry in entries) {
        final id = entry.facilityId;
        if (id == null || id.isEmpty) continue;
        (mapping[id] ??= []).addAll(entry.children ?? const []);
      }

      return warehouseOptions(
        mapping: mapping,
        offersLevel: offersLevel,
        mappedUserFacilityIds: mappedUserFacilityIds,
        ownFacilityIds: ownFacilityIds,
      )?.where((id) => !hiddenFacilityIds.contains(id)).toList();
    } catch (e) {
      debugPrint('warehouse mapping lookup failed: $e');
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final navigationParams =
        FlowCrudStateRegistry().getNavigationParams('FORM::$pageSchema') ??
            FlowCrudStateRegistry().getNavigationParams(pageSchema) ??
            {};
    final transactionType =
        navigationParams['transactionType']?.toString() ?? '';
    final stockEntryType = navigationParams['stockEntryType']?.toString() ?? '';
    final isReturnFlow = stockEntryType == 'RETURNED' ||
        stockEntryType == 'LOSS' ||
        stockEntryType == 'DAMAGED';
    final isLessExcessFlow = stockEntryType == 'LESS_EXCESS';
    // Every stockEntryType in INVENTORY.json spells the receive flow
    // 'RECEIPT'; 'RECEIVED' is only ever a transactionType. Comparing against
    // 'RECEIVED' here made this flag permanently false.
    final isReceivedFlow =
        stockEntryType == 'RECEIPT' || transactionType == 'RECEIVED';
    final currentUserBoundaryType =
        context.selectedProject.address?.boundaryType?.toString();

    const deliveryTeamCode = 'DELIVERY_TEAM';

    final hasDeliveryTeamInConfig = context.loggedInUserRoles
            .any((role) => role.code == RolesType.distributor.toValue()) ||
        context.loggedInUserRoles.any(
            (role) => role.code == RolesType.communityDistributor.toValue());
    final hasDeliveryTeamInValidation = _allowsDeliveryTeamFromValidation(
      transactionType: transactionType,
      currentUserBoundaryType: currentUserBoundaryType,
    );

    final isWareHouseMgr = context.loggedInUserRoles
        .any((role) => role.code == RolesType.warehouseManager.toValue());
    final isDistributor = context.loggedInUserRoles.any((role) =>
        role.code == RolesType.distributor.toValue() ||
        role.code == RolesType.communityDistributor.toValue());

    // Get wrapper data for project facilities
    var wrapperData = stateData?.stateWrapper;
    if (wrapperData == null) {
      final formState = FlowCrudStateRegistry().get('FORM::$pageSchema') ??
          FlowCrudStateRegistry().get(pageSchema);
      wrapperData = formState?.stateWrapper;
    }

    List<dynamic>? projectFacilities;
    if (wrapperData != null && wrapperData is List && wrapperData.isNotEmpty) {
      final firstItem = wrapperData.first;
      if (firstItem is Map) {
        final wrapperList = wrapperData as List<Map<String, List<dynamic>>>;
        projectFacilities = wrapperList.firstWhere(
            (m) => m.containsKey('ProjectFacilityModel'),
            orElse: () => {'ProjectFacilityModel': []})['ProjectFacilityModel'];
      } else if (firstItem is ProjectFacilityModel) {
        projectFacilities = wrapperData;
      } else {
        projectFacilities =
            wrapperData.whereType<ProjectFacilityModel>().toList();
      }
    }
    projectFacilities ??= [];

    final labelFromSchema = fieldSchema.label ?? fieldSchema.innerLabel;

    final isToField = formKey == 'facilityToWhich';
    final isFromField = formKey == 'facilityFromWhich';

    // Which facilityLevel counts as "the facility I answer to" - the one a
    // receipt comes from and a return/loss/damage goes to.
    //
    // For a warehouse user that is the level above them ('parent'): a DP
    // warehouse (WAREHOUSE_MANAGER + DISTRIBUTOR, double phase) receives
    // from and returns to the District warehouse.
    //
    // A distributor WITHOUT the warehouse role (CDD: REGISTRAR +
    // DISTRIBUTOR, single phase) is not a node in the facility hierarchy at
    // all - it is a delivery team hanging off a warehouse on its OWN
    // boundary. Per the flows doc its receipt, return, loss and damage all
    // face the PPS/DP warehouse, which is tagged 'current', not 'parent'.
    // Resolving it as 'parent' walked one level too far up and offered the
    // District warehouse instead.
    final upwardLevel =
        (isDistributor && !isWareHouseMgr) ? 'current' : 'parent';

    // On a project shared by several warehouses (the regional warehouse is
    // on the national project) the 'current' tag covers every one of them.
    // The USER_FACILITY_MAPPING master says which one the logged-in user
    // works at. Without an entry the scope leaves every tag as it is.
    final userFacilityScope = context.userFacilityScope();

    // Whether this field lists facilities of [facilityLevel].
    bool offersLevel(String? facilityLevel) {
      if (facilityLevel == null) return true;

      if (isLessExcessFlow) {
        // Deliver To is always the facility just above the user (their
        // parent warehouse) for Loss/Excess, regardless of role - there is
        // no sense in which a Distributor would "deliver to" themselves or
        // to DELIVERY_TEAM when reporting loss/excess upward.
        if (isToField) return facilityLevel == upwardLevel;
        if (isFromField) return facilityLevel == 'current';
      } else if (isReturnFlow) {
        // Same reasoning as isLessExcessFlow above: a return always goes up
        // to the parent facility, never to DELIVERY_TEAM or the user's own
        // (nonexistent) facility.
        if (isToField) return facilityLevel == upwardLevel;
        if (isFromField) return facilityLevel == 'current';
      } else if (transactionType == 'DISPATCHED' ||
          transactionType == 'ISSUED') {
        if (isToField) return facilityLevel == 'child';
        if (isFromField) return facilityLevel == 'current';
      } else if (transactionType == 'RECEIVED' ||
          transactionType == 'RECEIPT') {
        // A distributor receives stock into their delivery team. Showing the
        // mapped community warehouse here makes it look like a second valid
        // destination even though the receipt belongs to the distributor.
        //
        // Excludes anyone who is ALSO a warehouse manager. A double-phase
        // DP user (WAREHOUSE_MANAGER + DISTRIBUTOR) receives stock INTO
        // their own DP warehouse, so 'current' is the correct destination.
        // Suppressing it on the strength of the distributor role alone
        // emptied their "Deliver to" entirely: the real facilities were
        // filtered out here, and DELIVERY_TEAM is not offered either
        // because showDeliveryTeam gates a warehouse manager behind
        // hasNoChildFacilities, which is only ever true on DISPATCHED/
        // ISSUED. A distributor without the warehouse role (CDD:
        // REGISTRAR + DISTRIBUTOR) is unaffected.
        if (isToField && isDistributor && !isWareHouseMgr && isReceivedFlow) {
          return false;
        }
        if (isToField) return facilityLevel == 'current';
        if (isFromField) return facilityLevel == upwardLevel;
      } else if (stockEntryType == 'LOSS' || stockEntryType == 'DAMAGED') {
        // For loss and damaged, to field should show the facility the user
        // answers to - parent for a warehouse, same-level for a CDD.
        if (isToField) return facilityLevel == upwardLevel;
        if (isFromField) return facilityLevel == 'current';
      }

      return true;
    }

    // Filter facilities
    final filteredFacilities = projectFacilities.where((e) {
      final model = e as ProjectFacilityModel;
      if (hiddenFacilityIds.contains(model.facilityId)) return false;
      final level = taggedFacilityLevel(model);
      // The national warehouse, for the regional manager.
      if (userFacilityScope.hides(model.facilityId, level)) return false;
      return offersLevel(
        userFacilityScope.mine.contains(model.facilityId) ? 'current' : level,
      );
    }).toList();

    final listedFacilityIds = filteredFacilities
        .map((e) => (e as ProjectFacilityModel).facilityId)
        .toList();
    // A facility the master gives to the user is theirs even when the
    // project has no row for it.
    if (offersLevel('current')) {
      for (final id in userFacilityScope.mine) {
        if (!listedFacilityIds.contains(id) &&
            !hiddenFacilityIds.contains(id)) {
          listedFacilityIds.add(id);
        }
      }
    }

    // The regional warehouse and its districts are not a boundary level, so
    // their options come from the WAREHOUSE_MAPPING master. Null for everyone
    // else, who keep the list filtered above.
    final mappedIds = _mappedFacilityIds(
      context,
      offersLevel: offersLevel,
      mappedUserFacilityIds: userFacilityScope.mine,
      ownFacilityIds: userFacilityScope.ownIds(
        facilityLevelRows(projectFacilities.whereType<ProjectFacilityModel>()),
      ),
    );
    final facilityIds = mappedIds ?? listedFacilityIds;

    // Check if there are child facilities (for warehouse managers at lowest level)
    final hasNoChildFacilities = isToField &&
        (transactionType == 'DISPATCHED' || transactionType == 'ISSUED') &&
        facilityIds.isEmpty;

    // Build facility dropdown items
    var facilities = <DropdownItem>[];

    // A distributor receiving stock takes delivery into their own team, so the
    // destination facility has to offer DELIVERY_TEAM - that is what reveals
    // the teamCode field, whose visibilityCondition is
    // `warehouseDetails.facilityToWhich==DELIVERY_TEAM`. Without the receive
    // flow here the option never appeared and the team could not be captured.
    //
    // Warehouse managers are unaffected: hasNoChildFacilities is only ever true
    // for a DISPATCHED/ISSUED transaction, so `!isWareHouseMgr ||
    // hasNoChildFacilities` stays false for them on a receipt, exactly as
    // before. Roles that are neither distributor nor warehouse manager are
    // still excluded by hasDeliveryTeamInConfig, since no hierarchy level lists
    // DELIVERY_TEAM under forReceipt.
    //
    // isReceivedFlow is deliberately NOT added to the isFromField branch: it
    // was a no-op term there while the flag was permanently false, and dropping
    // it keeps the source-facility dropdown behaving exactly as it does today.
    final showDeliveryTeam = (hasDeliveryTeamInConfig ||
            (isToField && hasDeliveryTeamInValidation)) &&
        ((isToField &&
                !isReturnFlow &&
                (transactionType == 'DISPATCHED' ||
                    transactionType == 'ISSUED' ||
                    isReceivedFlow) &&
                (!isWareHouseMgr || hasNoChildFacilities)) ||
            (isFromField &&
                !isWareHouseMgr &&
                (isReturnFlow || isLessExcessFlow)));
    if (showDeliveryTeam) {
      facilities.add(DropdownItem(
        code: deliveryTeamCode,
        name: localizations.translate('DELIVERY_TEAM'),
      ));
    }

    facilities.addAll(facilityIds.map((facilityId) {
      final isUuid = facilityId.contains('-') && !facilityId.startsWith('F-');
      return DropdownItem(
        code: facilityId,
        name: isUuid ? facilityId : localizations.translate('FAC_$facilityId'),
      );
    }).toList());

    return BaseReactiveFieldWrapper(
      formControlName: formKey,
      schema: fieldSchema,
      builder: (field) {
        // Read selected value from the form control (source of truth)
        var selectedValue = _getCurrentValue(field.control);
        final currentTeamCode = _getDependantValue(field.control);

        if (hiddenFacilityIds.contains(selectedValue)) {
          selectedValue = null;
          if (hiddenFacilityIds.contains(field.control.value)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted ||
                  !hiddenFacilityIds.contains(field.control.value)) {
                return;
              }
              field.control.value = null;
              context.read<FormsBloc>().add(
                    FormsEvent.updateField(
                      schemaKey: pageSchema,
                      context: context,
                      key: formKey,
                      value: null,
                    ),
                  );
            });
          }
        }

        // For the receive flow, a distributor takes delivery into their OWN
        // team, so prefill it the same way the return and loss/excess
        // branches below already do.
        //
        // Offering DELIVERY_TEAM as a receipt destination (see showDeliveryTeam
        // above) is what reveals the teamCode field, whose visibilityCondition
        // is `warehouseDetails.facilityToWhich==DELIVERY_TEAM`. That option was
        // added without the matching prefill, and teamCode is a mandatory
        // SCANNER field - but a distributor receiving into their own team has
        // no QR to scan, so it stayed empty. getStockTeamCode reads exactly
        // that field for receiverId, so every such receipt was rejected by the
        // server with
        //   Size.stockBulkRequest.stock[0].receiverId
        //   "size must be between 2 and 2147483647"
        // and the stock was never recorded.
        //
        // Guarded by showDeliveryTeam so this only fires where DELIVERY_TEAM is
        // genuinely on offer - warehouse managers and non-distributor roles are
        // already excluded by it.
        // Guarded on the DEPENDENT field being empty, not this one. On a
        // distributor receipt DELIVERY_TEAM is the only destination offered
        // (facilityToWhich filters to zero project facilities) so it is
        // already selected by the time this runs - a guard on selectedValue
        // never fires and teamCode is never written. Keying off teamCode also
        // means a genuinely scanned team code is never clobbered.
        if (isReceivedFlow &&
            isToField &&
            showDeliveryTeam &&
            (selectedValue == null ||
                selectedValue.isEmpty ||
                selectedValue == deliveryTeamCode) &&
            (currentTeamCode == null || currentTeamCode.isEmpty)) {
          selectedValue = deliveryTeamCode;
          // "userName||userUuid", the same shape a scanned team QR produces,
          // so getTeamName can show a label while getStockTeamCode strips the
          // prefix and persists the bare uuid as receiverId.
          final loggedInUserId = context.loggedInUserTeamCode;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            field.control.value = deliveryTeamCode;
            field.control.markAsTouched();
            field.control.markAsDirty();
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: formKey,
                    value: deliveryTeamCode,
                  ),
                );
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: dependantFormKey,
                    value: loggedInUserId,
                  ),
                );
          });
        }

        // For return flow, auto-prefill delivery team if no value yet (distributors only)
        if (isReturnFlow &&
            isFromField &&
            hasDeliveryTeamInConfig &&
            !isWareHouseMgr &&
            (selectedValue == null || selectedValue.isEmpty)) {
          selectedValue = deliveryTeamCode;
          // Match the shape a scanned team QR produces
          // ("userName||userUuid", falling back to the user's name, then
          // to the bare uuid) so getTeamName can show a human label
          // instead of a raw uuid. getStockTeamCode strips the prefix,
          // so senderId/receiverId still persist the bare uuid.
          final loggedInUserId = context.loggedInUserTeamCode;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            field.control.value = deliveryTeamCode;
            field.control.markAsTouched();
            field.control.markAsDirty();
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: formKey,
                    value: deliveryTeamCode,
                  ),
                );
            // Auto-fill team code with logged-in user ID
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: dependantFormKey,
                    value: loggedInUserId,
                  ),
                );
          });
        }

        // For LESS_EXCESS, auto-prefill from field with delivery team for distributors
        if (isLessExcessFlow &&
            isFromField &&
            hasDeliveryTeamInConfig &&
            !isWareHouseMgr &&
            (selectedValue == null || selectedValue.isEmpty)) {
          selectedValue = deliveryTeamCode;
          // Match the shape a scanned team QR produces
          // ("userName||userUuid", falling back to the user's name, then
          // to the bare uuid) so getTeamName can show a human label
          // instead of a raw uuid. getStockTeamCode strips the prefix,
          // so senderId/receiverId still persist the bare uuid.
          final loggedInUserId = context.loggedInUserTeamCode;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            field.control.value = deliveryTeamCode;
            field.control.markAsTouched();
            field.control.markAsDirty();
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: formKey,
                    value: deliveryTeamCode,
                  ),
                );
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: dependantFormKey,
                    value: loggedInUserId,
                  ),
                );
          });
        }

        // For ISSUED/DISPATCHED, auto-prefill the from field with current facility
        if (isFromField &&
            (transactionType == 'DISPATCHED' || transactionType == 'ISSUED') &&
            (selectedValue == null || selectedValue.isEmpty) &&
            facilities.isNotEmpty) {
          final currentFacility = facilities.first.code;
          selectedValue = currentFacility;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            field.control.value = currentFacility;
            field.control.markAsTouched();
            field.control.markAsDirty();
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: formKey,
                    value: currentFacility,
                  ),
                );
          });
        }

        // For Received, auto-prefill the from field with current facility
        if (isFromField &&
            (transactionType == 'RECEIVED' || transactionType == 'RECEIPT') &&
            (selectedValue == null || selectedValue.isEmpty) &&
            facilities.isNotEmpty) {
          final currentFacility = facilities.first.code;
          selectedValue = currentFacility;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            field.control.value = currentFacility;
            field.control.markAsTouched();
            field.control.markAsDirty();
            context.read<FormsBloc>().add(
                  FormsEvent.updateField(
                    schemaKey: pageSchema,
                    context: context,
                    key: formKey,
                    value: currentFacility,
                  ),
                );
          });
        }

        final selectedOption =
            (selectedValue != null && selectedValue.isNotEmpty)
                ? DropdownItem(
                    code: selectedValue,
                    name: _getDisplayName(selectedValue, deliveryTeamCode),
                  )
                : null;

        // From field is always read-only
        final isReadOnlyFrom = isFromField;

        return LabeledField(
          label: labelFromSchema != null
              ? localizations.translate(labelFromSchema)
              : localizations.translate("SELECT_FACILITY"),
          capitalizedFirstLetter: false,
          isRequired: true,
          child: DigitDropdown(
            key: ValueKey('dropdown_${formKey}_$selectedValue'),
            errorMessage: field.errorText,
            emptyItemText: localizations.translate('NOT_FOUND'),
            items: facilities,
            selectedOption: selectedOption,
            readOnly: isReadOnlyFrom,
            onSelect: (value) {
              field.control.value = value.code;

              context.read<FormsBloc>().add(
                    FormsEvent.updateField(
                      schemaKey: pageSchema,
                      context: context,
                      key: formKey,
                      value: value.code,
                    ),
                  );

              // Picking DELIVERY_TEAM reveals teamCode, whose value becomes
              // receiverId (the stock transformer maps receiverId to teamCode
              // whenever receiverPartyType is STAFF).
              //
              // Who that team is depends on which side the user is on:
              //
              // - A distributor receiving stock takes delivery into their own
              //   team, so the team is the logged-in user and is derived here.
              //   teamCode is mandatory once visible, and there is nothing for
              //   them to scan.
              // - A warehouse manager issuing stock is sending it to someone
              //   else's team, which has to come from scanning that team's QR.
              //   Deriving it here addressed every issue to the issuer's own
              //   uuid, so the receiving distributor never saw the stock - and
              //   because the field came up pre-filled, there was no prompt to
              //   scan. Leave it empty and let the scanner fill it.
              //
              // Clearing on any other selection keeps a stale team from
              // surviving a change of destination, and the field goes back to
              // being hidden and unvalidated.
              if (isToField) {
                final receivesIntoOwnTeam =
                    hasDeliveryTeamInConfig && !isWareHouseMgr;
                context.read<FormsBloc>().add(
                      FormsEvent.updateField(
                        schemaKey: pageSchema,
                        context: context,
                        key: dependantFormKey,
                        // Same "<label>||<uuid>" shape as the auto-prefill
                        // paths above - this writes the SAME team code
                        // field, so a bare uuid here would have displayed a
                        // raw uuid whenever the user picked Delivery Team
                        // manually instead of being auto-prefilled.
                        value: value.code == deliveryTeamCode &&
                                receivesIntoOwnTeam
                            ? context.loggedInUserTeamCode
                            : null,
                      ),
                    );
              }
            },
          ),
        );
      },
    );
  }
}
