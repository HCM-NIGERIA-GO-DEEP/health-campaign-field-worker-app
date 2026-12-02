import 'package:digit_crud_bloc/bloc/crud_bloc.dart';
import 'package:digit_crud_bloc/utils/utils.dart';
import 'package:digit_data_converter/utils/utils.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../utils/additional_fields_guard.dart';
import '../../utils/context_utility.dart';
import '../../utils/household_head_details.dart';
import '../../utils/numbered_scans.dart';
import '../../utils/utils.dart';
import '../action_config.dart';
import 'action_executor.dart';

/// [entity] without the additional fields whose value is null or empty (see
/// additional_fields_guard.dart). CREATE_EVENT and UPDATE_EVENT pass every
/// record through this before it reaches a repository. A record with nothing
/// to drop is returned as it is.
EntityModel _withoutEmptyAdditionalFields(EntityModel entity) {
  try {
    final cleaned =
        dropEmptyAdditionalFields(Map<String, dynamic>.from(entity.toMap()));
    if (cleaned == null) return entity;

    final factory = DataConverterSingleton()
        .dynamicEntityModelListener
        ?.modelFactoryRegistry[getEntityTypeName(entity)];
    return factory == null ? entity : factory(cleaned);
  } catch (e) {
    // Saving the record matters more than cleaning it.
    debugPrint('Could not drop empty additional fields: $e');
    return entity;
  }
}

/// Executor for CREATE_EVENT action type
class CrudExecutor extends ActionExecutor {
  @override
  bool canHandle(String actionType) => actionType == 'CREATE_EVENT';

  @override
  Future<Map<String, dynamic>> execute(
    ActionConfig action,
    BuildContext context,
    Map<String, dynamic> contextData,
  ) async {
    debugPrint('CREATE_EVENT: ========== STARTING ==========');
    debugPrint('CREATE_EVENT: contextData keys: ${contextData.keys.toList()}');

    final applyIf = action.properties['applyIf'] as String?;
    debugPrint('CREATE_EVENT: applyIf condition: $applyIf');

    if (applyIf != null) {
      final navigation =
          contextData['navigation'] as Map<String, dynamic>? ?? {};
      debugPrint('CREATE_EVENT: navigation params: $navigation');

      final resolveContext = {'navigation': navigation, ...contextData};

      if (!_evaluateCondition(applyIf, resolveContext)) {
        debugPrint('CREATE_EVENT: Skipping - condition not met: $applyIf');
        return contextData;
      }
      debugPrint('CREATE_EVENT: Condition met, proceeding with create');
    }

    final entities = contextData['entities'];

    if (entities == null || entities is! List || entities.isEmpty) {
      debugPrint('CREATE_EVENT: No entities found in contextData');
      return contextData;
    }

    var entityList = entities
        .whereType<EntityModel>()
        .map(_sanitizeStockComments)
        .map(_withoutEmptyAdditionalFields)
        .toList();

    final entityFilter = action.properties['entity'] as String?;
    if (entityFilter != null && entityFilter.isNotEmpty) {
      final allowedTypes = entityFilter
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet();

      entityList = entityList
          .where((e) => allowedTypes.contains(getEntityTypeName(e)))
          .toList();

      debugPrint(
          'CREATE_EVENT: Filtered to ${entityList.length} entities of types: $allowedTypes');
    }

    if (entityList.isEmpty) {
      debugPrint('CREATE_EVENT: No entities after filtering');
      return contextData;
    }

    // The household carries a copy of its head's details.
    entityList = withHouseholdHeadDetails(entityList);

    if (action.properties['awaitPersistence'] == true) {
      await context.read<CrudBloc>().service.createEntities(entityList);
    } else {
      context.read<CrudBloc>().add(CrudEventCreate(entities: entityList));
    }

    return contextData;
  }

  EntityModel _sanitizeStockComments(EntityModel entity) {
    final entityType = getEntityTypeName(entity);
    if (entityType != 'StockModel') {
      return entity;
    }

    final entityMap = Map<String, dynamic>.from(entity.toMap());
    final additionalFields = entityMap['additionalFields'];
    if (additionalFields is! Map<String, dynamic>) {
      return entity;
    }

    final fieldsRaw = additionalFields['fields'];
    final updatedFields = <Map<String, dynamic>>[];
    var wasNormalized = false;

    if (fieldsRaw is List) {
      for (final item in fieldsRaw) {
        if (item is! Map) continue;

        final field = Map<String, dynamic>.from(item);
        if (field['key'] == 'comments') {
          final oldString = field['value']?.toString() ?? '';
          if (oldString.trim().isEmpty) {
            wasNormalized = true;
            // Omit empty comments from payload.
            continue;
          }
        }
        updatedFields.add(field);
      }
    }

    if (!wasNormalized) {
      return entity;
    }

    additionalFields['fields'] = updatedFields;
    entityMap['additionalFields'] = additionalFields;

    final factory = DataConverterSingleton()
        .dynamicEntityModelListener
        ?.modelFactoryRegistry[entityType];

    if (factory != null) {
      return factory(entityMap) as EntityModel;
    }

    return entity;
  }

  bool _evaluateCondition(String condition, Map<String, dynamic> context) {
    try {
      final isNotEqual = condition.contains('!=');
      final isEqual = condition.contains('==');

      if (!isEqual && !isNotEqual) return false;

      final separator = isNotEqual ? '!=' : '==';
      final parts = condition.split(separator);

      if (parts.length != 2) return false;

      final leftPath = parts[0].trim();
      final rightValue = parts[1].trim().toLowerCase();

      final pathParts = leftPath.split('.');
      dynamic value = context;

      for (final part in pathParts) {
        if (value is Map && value.containsKey(part)) {
          value = value[part];
        } else {
          value = null;
          break;
        }
      }

      final leftValue = value?.toString().toLowerCase() ?? '';

      debugPrint(
          'CREATE_EVENT: Condition check - "$leftValue" ${isNotEqual ? '!=' : '=='} "$rightValue"');

      return isNotEqual ? leftValue != rightValue : leftValue == rightValue;
    } catch (e) {
      debugPrint('CREATE_EVENT: Error evaluating condition: $e');
      return false;
    }
  }
}

/// Executor for UPDATE_EVENT action type
///
/// Supports:
/// 1. Basic update: updates all entities in contextData['entities']
/// 2. Filtered update with field overrides:
///    ```json
///    {
///      "actionType": "UPDATE_EVENT",
///      "properties": {
///        "entity": "HouseholdModel, TaskModel",
///        "modify": [
///          {"key": "TaskModel.status", "value": "NOT_ADMINISTERED"}
///        ]
///      }
///    }
///    ```
/// 3. Change detection: compares entities with existingModels and only updates changed ones
class UpdateExecutor extends ActionExecutor {
  @override
  bool canHandle(String actionType) => actionType == 'UPDATE_EVENT';

  @override
  Future<Map<String, dynamic>> execute(
    ActionConfig action,
    BuildContext context,
    Map<String, dynamic> contextData,
  ) async {
    // Support 'source' property to pick which entities to update
    // Default: 'entities' (the transformed entities)
    // 'existingModels': use the original entities (e.g., to mark original stock as accepted)
    final source = action.properties['source'] as String? ?? 'entities';
    var entities = contextData[source];

    if (entities == null || (entities is List && entities.isEmpty)) {
      // Fallback 1: check navigation['existingModels']
      final navParams = contextData['navigation'] as Map<String, dynamic>?;
      if (navParams != null &&
          navParams['existingModels'] is List &&
          (navParams['existingModels'] as List).isNotEmpty) {
        entities = navParams['existingModels'];
      }
      // Fallback 2: check if clientReferenceId is in navigation or formData
      if (entities == null || (entities is List && entities.isEmpty)) {
        final clientRefId = (contextData['navigation'] as Map?)?['clientReferenceId']?.toString() ??
            (contextData['formData'] as Map?)?['clientReferenceId']?.toString();
        final entityType = action.properties['entity'] as String? ?? 'StockModel';
        if (clientRefId != null && clientRefId.isNotEmpty && entityType == 'StockModel') {
          try {
            final repo = context.repository<StockModel, StockSearchModel>(context);
            final results = await repo.search(StockSearchModel(clientReferenceId: [clientRefId]));
            if (results.isNotEmpty) {
              entities = results;
            }
          } catch (e) {
            // Ignore error fetching by clientRefId
          }
        }
      }
    }

    if (entities == null || entities is! List || entities.isEmpty) {
      return contextData;
    }

    // Get existing models for change comparison
    final existingModels = contextData['existingModels'] as List<dynamic>?;
    final existingModelsList =
        existingModels?.whereType<EntityModel>().toList() ?? [];

    // Cast List<dynamic> to List<EntityModel>
    var entityList =
        entities.whereType<EntityModel>().map(_sanitizeStockComments).toList();
    if (entityList.isEmpty) {
      debugPrint('UPDATE_EVENT: No valid EntityModel instances found');
      return contextData;
    }

    // Check if entity filter is specified
    final entityFilter = action.properties['entity'] as String?;
    if (entityFilter != null && entityFilter.isNotEmpty) {
      final allowedTypes = entityFilter
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet();

      entityList = entityList
          .where((e) => allowedTypes.contains(getEntityTypeName(e)))
          .toList();

      debugPrint(
          'UPDATE_EVENT: Filtered to ${entityList.length} entities of types: $allowedTypes');
    }

    if (entityList.isEmpty) {
      debugPrint('UPDATE_EVENT: No entities after filtering');
      return contextData;
    }

    // Filter entities by field match if specified
    // e.g., "matchField": {"entityField": "productVariantId", "contextKey": "navigation.productVariantId"}
    final matchField = action.properties['matchField'] as Map<String, dynamic>?;
    if (matchField != null) {
      final entityField = matchField['entityField'] as String?;
      final contextKey = matchField['contextKey'] as String?;

      if (entityField != null && contextKey != null) {
        // Resolve value from contextData using dot-notation path
        dynamic matchValue = contextData;
        for (final part in contextKey.split('.')) {
          if (matchValue is Map) {
            matchValue = matchValue[part];
          } else {
            matchValue = null;
            break;
          }
        }

        if (matchValue != null) {
          final matchStr = matchValue.toString();
          entityList = entityList.where((e) {
            final entityMap = e.toMap();
            return entityMap[entityField]?.toString() == matchStr;
          }).toList();

          debugPrint(
              'UPDATE_EVENT: matchField filter on $entityField=$matchStr, remaining: ${entityList.length}');
        }
      }
    }

    if (entityList.isEmpty) {
      debugPrint('UPDATE_EVENT: No entities after matchField filtering');
      return contextData;
    }

    // Parse modify array: [{"key": "EntityType.fieldName", "value": "..."}]
    // Also supports deeper paths for additionalFields:
    //   "EntityType.additionalFields.fields.fieldKey" adds/updates a field in additionalFields
    final modifyList = action.properties['modify'] as List<dynamic>?;
    final modifyMap = <String, dynamic>{};
    if (modifyList != null) {
      for (final modify in modifyList) {
        if (modify is Map<String, dynamic>) {
          final key = modify['key'] as String?;
          var value = modify['value'];
          if (key != null) {
            // Resolve template expressions like {{navigation.mrnNumber}}.
            // resolveValue can fail closed in two different ways: returning
            // null, or returning the raw template string unchanged (when the
            // referenced path isn't found in contextData) - guard both, or
            // an unresolved "{{navigation.x}}" literal gets written straight
            // into the persisted field instead of a real value.
            if (value is String && value.contains('{{')) {
              final resolved = resolveValue(value, contextData);
              if (resolved != null && resolved != value) {
                value = resolved;
              } else {
                debugPrint(
                  'UPDATE_EVENT: could not resolve "$value" for key '
                  '"$key" - leaving this field out of the update rather '
                  'than persisting the unresolved template',
                );
                continue;
              }
            }
            modifyMap[key] = value;
          }
        }
      }
    }

    // Update audit fields and apply field updates for each entity
    final processedEntities = <EntityModel>[];
    final updatedEntities = <EntityModel>[];

    for (final entity in entityList) {
      final entityType = getEntityTypeName(entity);
      final clientAudit = entity.clientAuditDetails;
      final now = DateTime.now().millisecondsSinceEpoch;
      final currentUserUuid = FlowBuilderSingleton().loggedInUserUuid ?? '';

      final updatedClientAudit = clientAudit != null
          ? clientAudit.copyWith(
              lastModifiedBy: currentUserUuid,
              lastModifiedTime: now,
            )
          : ClientAuditDetails(
              createdBy: entity.auditDetails?.createdBy ?? currentUserUuid,
              createdTime: entity.auditDetails?.createdTime ?? now,
              lastModifiedBy: currentUserUuid,
              lastModifiedTime: now,
            );

      EntityModel updatedEntity = entity;

      // Check if there are field updates for this entity type
      if (modifyMap.isNotEmpty) {
        final entityUpdates = <String, dynamic>{};
        final additionalFieldUpdates = <String, dynamic>{};

        for (final entry in modifyMap.entries) {
          final parts = entry.key.split('.');
          if (parts.length == 2 && parts[0] == entityType) {
            // Simple: "EntityType.fieldName"
            entityUpdates[parts[1]] = entry.value;
          } else if (parts.length == 4 &&
              parts[0] == entityType &&
              parts[1] == 'additionalFields' &&
              parts[2] == 'fields') {
            // Deep: "EntityType.additionalFields.fields.fieldKey"
            // A value that is empty, or a template that resolved to nothing
            // (it is still the template text here), is not written: the
            // stored value stays. It used to replace the stored value with
            // the empty value or with the template text itself.
            if (isEmptyAdditionalValue(entry.value) ||
                isUnresolvedTemplate(entry.value)) {
              continue;
            }
            additionalFieldUpdates[parts[3]] = entry.value;
          } else if (parts.length == 3 &&
              parts[0] == entityType &&
              parts[1] == 'additionalFields' &&
              parts[2] == numberedScansModifyField) {
            // "EntityType.additionalFields.numberedScans": one field per
            // scanned code (baleScannedStock1, piecesScannedStock1, …).
            additionalFieldUpdates.addAll(numberedScanFields(entry.value));
          }
        }

        if (entityUpdates.isNotEmpty || additionalFieldUpdates.isNotEmpty) {
          debugPrint(
              'UPDATE_EVENT: Applying updates to $entityType: $entityUpdates, additionalFields: $additionalFieldUpdates');

          // Convert entity to map, apply updates, recreate entity
          final entityMap = entity.toMap();
          entityUpdates.forEach((key, value) {
            entityMap[key] = value;
          });

          // Merge additional field updates into existing additionalFields
          if (additionalFieldUpdates.isNotEmpty) {
            final existingAF = entityMap['additionalFields'];
            if (existingAF is Map<String, dynamic>) {
              final existingFields = (existingAF['fields'] as List<dynamic>?)
                      ?.cast<Map<String, dynamic>>() ??
                  [];
              final updatedFields = <Map<String, dynamic>>[];

              // Keep existing fields, replacing any with matching keys
              final updatedKeys = additionalFieldUpdates.keys.toSet();
              for (final field in existingFields) {
                if (!updatedKeys.contains(field['key'])) {
                  updatedFields.add(field);
                }
              }
              // Add new/updated fields
              for (final entry in additionalFieldUpdates.entries) {
                updatedFields.add({'key': entry.key, 'value': entry.value});
              }

              entityMap['additionalFields'] = {
                ...existingAF,
                'fields': updatedFields,
              };
            } else {
              // No existing additionalFields, create new
              entityMap['additionalFields'] = {
                'schema': entityType.replaceAll('Model', ''),
                'version': 1,
                'fields': additionalFieldUpdates.entries
                    .map((e) => {'key': e.key, 'value': e.value})
                    .toList(),
              };
            }
          }

          // Update clientAuditDetails in map
          entityMap['clientAuditDetails'] = {
            'createdBy': updatedClientAudit.createdBy,
            'createdTime': updatedClientAudit.createdTime,
            'lastModifiedBy': updatedClientAudit.lastModifiedBy,
            'lastModifiedTime': updatedClientAudit.lastModifiedTime,
          };

          // Recreate entity using model factory
          final factory = DataConverterSingleton()
              .dynamicEntityModelListener
              ?.modelFactoryRegistry[entityType];

          if (factory != null) {
            updatedEntity = factory(entityMap);
          }
        } else {
          // No field updates, just update audit
          updatedEntity =
              entity.copyWith(clientAuditDetails: updatedClientAudit);
        }
      } else {
        // No field updates, just update audit
        updatedEntity = entity.copyWith(clientAuditDetails: updatedClientAudit);
      }

      // Ensure stock comments satisfy backend min length validation.
      updatedEntity = _sanitizeStockComments(updatedEntity);
      updatedEntity = _withoutEmptyAdditionalFields(updatedEntity);
      updatedEntities.add(updatedEntity);
    }

    // The household carries a copy of its head's details, read from the
    // head's Individual as it is saved here (after `modify`), so an edit of
    // the head keeps the copy right.
    //
    // A save that takes the stored rows and keeps only the Household (the
    // revisit that saves just a consent "No") has no Individual in it; the
    // stored head is then read from those rows.
    final storedRecords =
        source == 'existingModels' ? existingModelsList : const <EntityModel>[];
    for (final updatedEntity in withHouseholdHeadDetails(
      updatedEntities,
      storedRecords: storedRecords,
    )) {
      final entityType = getEntityTypeName(updatedEntity);

      // Find the original entity of the same type for comparison
      final originalEntity = existingModelsList.isEmpty
          ? null
          : existingModelsList.cast<EntityModel?>().firstWhere(
                (e) => getEntityTypeName(e!) == entityType,
                orElse: () => null,
              );

      // If no original found, treat as changed (always update)
      if (originalEntity == null ||
          _hasEntityChanged(originalEntity, updatedEntity)) {
        processedEntities.add(updatedEntity);
        debugPrint('UPDATE_EVENT: $entityType has changes - will be updated');
      } else {
        debugPrint(
            'UPDATE_EVENT: $entityType has NO changes - skipping update');
      }
    }

    if (processedEntities.isEmpty) {
      debugPrint('UPDATE_EVENT: No entities have changes, skipping update');
      return contextData;
    }

    // Use CrudService directly to await the update, ensuring DB is updated
    // before subsequent actions (e.g., UPDATE_STOCK_BALANCE) query it.
    await CrudBlocSingleton().crudService.updateEntities(processedEntities);
    return contextData;
  }

  EntityModel _sanitizeStockComments(EntityModel entity) {
    final entityType = getEntityTypeName(entity);
    if (entityType != 'StockModel') {
      return entity;
    }

    final entityMap = Map<String, dynamic>.from(entity.toMap());
    final additionalFields = entityMap['additionalFields'];
    if (additionalFields is! Map<String, dynamic>) {
      return entity;
    }

    final fieldsRaw = additionalFields['fields'];
    final updatedFields = <Map<String, dynamic>>[];
    var wasNormalized = false;

    if (fieldsRaw is List) {
      for (final item in fieldsRaw) {
        if (item is! Map) continue;

        final field = Map<String, dynamic>.from(item);
        if (field['key'] == 'comments') {
          final oldString = field['value']?.toString() ?? '';
          if (oldString.trim().isEmpty) {
            wasNormalized = true;
            // Omit empty comments from payload.
            continue;
          }
        }
        updatedFields.add(field);
      }
    }

    if (!wasNormalized) {
      return entity;
    }

    additionalFields['fields'] = updatedFields;
    entityMap['additionalFields'] = additionalFields;

    final factory = DataConverterSingleton()
        .dynamicEntityModelListener
        ?.modelFactoryRegistry[entityType];

    if (factory != null) {
      return factory(entityMap) as EntityModel;
    }

    return entity;
  }

  /// Compares two entities to check if actual data has changed.
  /// Excludes audit fields and rowVersion from comparison.
  bool _hasEntityChanged(EntityModel original, EntityModel updated) {
    final originalMap = original.toMap();
    final updatedMap = updated.toMap();

    // Fields to exclude from comparison (metadata that changes on every update)
    const excludeFields = {
      'clientAuditDetails',
      'auditDetails',
      'rowVersion',
      'lastModifiedBy',
      'lastModifiedTime',
      'createdBy',
      'createdTime',
    };

    // Compare all fields except excluded ones
    final allKeys = <String>{
      ...originalMap.keys,
      ...updatedMap.keys,
    }..removeAll(excludeFields);

    for (final key in allKeys) {
      final originalValue = originalMap[key];
      final updatedValue = updatedMap[key];

      if (!_deepEquals(originalValue, updatedValue)) {
        debugPrint(
            'UPDATE_EVENT: Field "$key" changed: $originalValue -> $updatedValue');
        return true;
      }
    }

    return false;
  }

  /// Deep equality check for nested maps and lists
  bool _deepEquals(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    if (a.runtimeType != b.runtimeType) return false;

    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final key in a.keys) {
        if (!b.containsKey(key)) return false;
        if (!_deepEquals(a[key], b[key])) return false;
      }
      return true;
    }

    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (int i = 0; i < a.length; i++) {
        if (!_deepEquals(a[i], b[i])) return false;
      }
      return true;
    }

    return a == b;
  }
}
