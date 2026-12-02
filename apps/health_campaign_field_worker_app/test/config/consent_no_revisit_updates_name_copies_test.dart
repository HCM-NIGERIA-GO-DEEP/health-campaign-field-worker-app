// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_crud_bloc/service/crud_service.dart';
import 'package:digit_crud_bloc/utils/utils.dart';
import 'package:digit_data_converter/src/reverse_transformer_service.dart';
import 'package:digit_data_converter/src/transformer_service.dart';
import 'package:digit_data_converter/utils/utils.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart' as data_model_init;
import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/executors/crud_executor.dart';
import 'package:digit_flow_builder/data/digit_crud_service.dart';
import 'package:digit_flow_builder/data/digit_data_converter.dart';
import 'package:digit_flow_builder/data/transformer_config.dart';
import 'package:digit_flow_builder/utils/household_head_details.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';

/// SL QA 2026-12-02: a household saved with caregiver consent "No" was
/// opened again, consent "No" again with a different head name, and the new
/// name reached neither the household (`householdName`) nor the
/// CLOSED_HOUSEHOLD task (`headName`).
///
/// The first save copies the name onto both rows. The revisit save branch
/// (isEdit && isClosedHousehold && consent FALSE) ran the same transformer in
/// edit mode, which did build both rows with the new name, but its
/// UPDATE_EVENT kept only IndividualModel. It now keeps Household and Task
/// too, and the replay below shows the update changes nothing else on them.
class _CapturingCrudService extends CrudService {
  final updated = <EntityModel>[];

  @override
  Future<void> updateEntities(List<EntityModel> entities) async =>
      updated.addAll(entities);
}

const _declinedEdit =
    'isEdit==true && isClosedHousehold==true && caregiverConsent.consentToParticipate==FALSE';

Map<String, dynamic> _householdFlow(Map<String, dynamic> flows) =>
    (flows['flows'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((f) => f['name'] == 'HOUSEHOLD');

/// The flow-level save branch (the one `_handleFormSubmission` reads).
List<Map<String, dynamic>> _branch(Map<String, dynamic> flows) =>
    ((_householdFlow(flows)['onAction'] as List)
            .cast<Map<String, dynamic>>()
            .singleWhere(
                (b) => (b['condition'] as Map)['expression'] == _declinedEdit)[
            'actions'] as List)
        .cast<Map<String, dynamic>>();

Map<String, dynamic> _action(Map<String, dynamic> flows, String type) =>
    _branch(flows).singleWhere((a) => a['actionType'] == type);

/// Every page of the HOUSEHOLD form with its config default, overlaid with
/// [values] by field name - what FormsBloc hands over on submit, including
/// the pages the user never opened.
Map<String, dynamic> _pages(
    Map<String, dynamic> flows, Map<String, dynamic> values) {
  return {
    for (final p in (_householdFlow(flows)['pages'] as List).cast<Map>())
      p['page'] as String: {
        for (final prop in (p['properties'] as List? ?? const []).cast<Map>())
          prop['fieldName'] as String: values.containsKey(prop['fieldName'])
              ? values[prop['fieldName']]
              : prop['value'],
      },
  };
}

Map<String, dynamic> _fields(EntityModel m) => {
      for (final f in ((m.toMap()['additionalFields'] as Map?)?['fields']
              as List? ??
          const []))
        (f as Map)['key'] as String: f['value'],
    };

/// The row with audit data and the given additional fields left out.
String _without(EntityModel m, Set<String> keys) {
  final map = jsonDecode(jsonEncode(m.toMap())) as Map<String, dynamic>
    ..remove('clientAuditDetails')
    ..remove('auditDetails')
    ..remove('rowVersion');
  final af = map['additionalFields'] as Map<String, dynamic>?;
  if (af != null) {
    af['fields'] =
        (af['fields'] as List)
        .where((f) => !keys.contains((f as Map)['key']))
        .toList();
  }
  return jsonEncode(map);
}

void main() {
  final copies = <String, Map<String, dynamic>>{
    'Dart fallback': jsonDecode(jsonEncode(sampleFlows)),
    'bundled JSON': jsonDecode(
        File('assets/configs/json/REGISTRATION.json').readAsStringSync()),
  };

  setUpAll(() {
    data_model_init.initializeMappers();
    DataConverterSingleton()
        .setData(dynamicEntityModelListener: EntityModelJsonMapper());
  });

  group('the consent-No revisit save branch', () {
    for (final entry in copies.entries) {
      test('${entry.key}: updates the household, head and task', () {
        final update = _action(entry.value, 'UPDATE_EVENT');
        final types = ((update['properties'] as Map)['entity'] as String)
            .split(',')
            .map((e) => e.trim())
            .toSet();
        expect(types, {'HouseholdModel', 'IndividualModel', 'TaskModel'});
        expect(_branch(entry.value).map((a) => a['actionType']), [
          'FETCH_TRANSFORMER_CONFIG',
          'UPDATE_EVENT',
          'NAVIGATION',
        ], reason: 'still no CREATE_EVENT on a revisit');
      });
    }

    test('is the same in the Dart fallback and the bundled JSON', () {
      expect(_branch(copies['Dart fallback']!),
          _branch(copies['bundled JSON']!));
    });
  });

  for (final entry in copies.entries) {
    group('${entry.key}: revisit with consent No', () {
      final flows = entry.value;
      const ctx = <String, dynamic>{
        'tenantId': 'si',
        'projectId': 'p1',
        'selectedBoundaryCode': 'B1',
        'userUUID': 'user-1',
        'loggedInUserUuid': 'user-1',
        'householdType': 'FAMILY',
        'beneficiaryType': 'HOUSEHOLD',
      };
      final configName = (_action(flows, 'FETCH_TRANSFORMER_CONFIG')[
          'properties'] as Map)['configName'] as String;
      final transformer = jsonConfig[configName] as Map<String, dynamic>;

      /// The rows the first consent-No save stored. CREATE_EVENT copies the
      /// head's details onto the household ([withHouseholdHeadDetails]), so
      /// the stored household holds `headName` beside `householdName`.
      List<EntityModel> firstSave() =>
          withHouseholdHeadDetails(FormEntityMapper(config: jsonConfig)
              .mapFormToEntities(
                formValues: _pages(flows, {
                  'latLng': [8.1, -11.2, 5.0],
                  'addressLine1': 'Street 1',
                  'consentToParticipate': 'FALSE',
                  'nameOfIndividual': 'Old',
                  'familyname': 'Name',
                }),
                modelsConfig: transformer['models'] as Map<String, dynamic>,
                context: ctx,
                fallbackFormDataString: transformer['fallbackModel'] as String,
              ))
              .where((m) =>
                  m is HouseholdModel || m is IndividualModel || m is TaskModel)
              .toList();

      /// Open (REVERSE_TRANSFORM with the search card's config and types),
      /// consent No with [given] [family], then the branch's transformer in
      /// edit mode and its UPDATE_EVENT. Returns the rows sent to the DB.
      Future<List<EntityModel>> revisit(WidgetTester tester,
          List<EntityModel> stored, String given, String family) async {
        final prefill = ReverseFormMapper(
          formConfig:
              jsonConfig['beneficiaryRegistration'] as Map<String, dynamic>,
          modelInstances: stored,
        ).buildFormData();
        final formData = _pages(flows, {
          ...prefill,
          'consentToParticipate': 'FALSE',
          'nameOfIndividual': given,
          'familyname': family,
        });
        // TransformerExecutor's edit path: only the stored types.
        final models = Map<String, dynamic>.from(
            transformer['models'] as Map<String, dynamic>)
          ..removeWhere(
              (k, _) => !stored.any((m) => m.runtimeType.toString() == k));
        final entities = FormEntityMapper(config: jsonConfig)
            .updateEntitiesFromForm(
          existingModels: stored,
          formValues: formData,
          modelsConfig: models,
          context: ctx,
          fallbackFormDataString: transformer['fallbackModel'] as String,
        );

        final crud = _CapturingCrudService();
        CrudBlocSingleton().setData(
            crudService: crud,
            dynamicEntityModelListener: EntityModelMapMapper());
        late BuildContext context;
        await tester.pumpWidget(Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }));
        await UpdateExecutor().execute(
            ActionConfig.fromJson(_action(flows, 'UPDATE_EVENT')), context, {
          'formData': formData,
          'navigation': {
            'isEdit': 'true',
            'isClosedHousehold': 'true',
          },
          'entities': entities,
          'existingModels': stored,
        });
        return crud.updated;
      }

      testWidgets('the new name is saved on the household and the task',
          (tester) async {
        final stored = firstSave();
        final oldHousehold = stored.whereType<HouseholdModel>().single;
        final oldTask = stored.whereType<TaskModel>().single;
        expect(_fields(oldHousehold)['householdName'], 'Old Name');
        expect(_fields(oldHousehold)['headName'], 'Old Name');
        expect(_fields(oldTask)['headName'], 'Old Name');

        final saved = await revisit(tester, stored, 'New', 'Person');

        final household = saved.whereType<HouseholdModel>().single;
        final task = saved.whereType<TaskModel>().single;
        final head = saved.whereType<IndividualModel>().single;
        expect(_fields(household)['householdName'], 'New Person');
        expect(_fields(household)['headName'], 'New Person');
        expect(_fields(task)['headName'], 'New Person');
        expect(head.name?.givenName, 'New');
        expect(head.name?.familyName, 'Person');
        expect(saved, hasLength(3), reason: 'no other row is written');
      });

      testWidgets('nothing else on the household or the task changes',
          (tester) async {
        final stored = firstSave();
        final saved = await revisit(tester, stored, 'New', 'Person');

        // headBeneficiaryId and headIdentifier_DEFAULT follow the head's default id, which this
        // revisit regenerates (see the last test of this group).
        const names = {
          'householdName',
          'headName',
          'headBeneficiaryId',
          'headIdentifier_DEFAULT',
        };
        expect(_without(saved.whereType<HouseholdModel>().single, names),
            _without(stored.whereType<HouseholdModel>().single, names));
        expect(_without(saved.whereType<TaskModel>().single, names),
            _without(stored.whereType<TaskModel>().single, names));
      });

      testWidgets(
          'an unchanged name writes no task row; the household row changes '
          'only in the head’s default id', (tester) async {
        final stored = firstSave();
        final saved = await revisit(tester, stored, 'Old', 'Name');

        expect(saved.whereType<TaskModel>(), isEmpty);

        // Known, older behaviour: the consent-No transformer gives the head
        // a new DEFAULT identifier id on every revisit. The household shows
        // the head's current id, so it is written with that one change.
        final head = saved.whereType<IndividualModel>().single;
        final oldHead = stored.whereType<IndividualModel>().single;
        final household = saved.whereType<HouseholdModel>().single;
        expect(head.identifiers!.single.identifierId,
            isNot(oldHead.identifiers!.single.identifierId));
        expect(_fields(household)['headBeneficiaryId'],
            head.identifiers!.single.identifierId);
        const id = {'headBeneficiaryId', 'headIdentifier_DEFAULT'};
        expect(_without(household, id),
            _without(stored.whereType<HouseholdModel>().single, id));
      });
    });
  }
}
