// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_crud_bloc/service/crud_service.dart';
import 'package:digit_crud_bloc/utils/utils.dart';
import 'package:digit_data_converter/utils/utils.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart' as data_model_init;
import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/action_handler.dart';
import 'package:digit_flow_builder/action_handler/executors/action_executor.dart';
import 'package:digit_flow_builder/action_handler/executors/crud_executor.dart';
import 'package:digit_flow_builder/data/digit_crud_service.dart';
import 'package:digit_flow_builder/data/digit_data_converter.dart';
import 'package:digit_flow_builder/utils/function_registry.dart';
import 'package:digit_flow_builder/utils/interpolation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';
import 'package:health_campaign_field_worker_app/utils/function_registries.dart';

/// SL 2026-12-02: a household with no saved caregiver consent is sent to the
/// consent page by the search card's Open button (isEdit=true,
/// isClosedHousehold=false). Answering "No" matched no edit branch and fell
/// to the new-registration consent-"No" branch, which CREATED a second
/// household. A new branch in front of it now saves only the answer on the
/// stored household (Amit's call): no new records, nothing else changed.
class _Recorder extends ActionExecutor {
  _Recorder(this.log);
  final List<Map<String, dynamic>> log;
  @override
  bool canHandle(String actionType) => true;
  @override
  Future<Map<String, dynamic>> execute(ActionConfig action,
      BuildContext context, Map<String, dynamic> contextData) async {
    log.add({...action.properties, '_action': action.actionType});
    return contextData;
  }
}

class _CapturingCrudService extends CrudService {
  final updated = <EntityModel>[];
  @override
  Future<void> updateEntities(List<EntityModel> entities) async =>
      updated.addAll(entities);
}

const _newBranch =
    'isEdit==true && caregiverConsent.consentToParticipate==FALSE';
const _actionTypes = [
  'LOAD_UNIQUE_ID_POOL',
  'FETCH_TRANSFORMER_CONFIG',
  'CREATE_EVENT',
  'UPDATE_EVENT',
  'UPDATE_IDENTIFIER_STATUS',
  'NAVIGATION',
  'SHOW_TOAST',
];

List<Map<String, dynamic>> _onAction(Map<String, dynamic> flows) =>
    (((flows['flows'] as List)
                .cast<Map<String, dynamic>>()
                .singleWhere((f) => f['name'] == 'HOUSEHOLD'))['onAction']
            as List)
        .cast<Map<String, dynamic>>();

String _expr(Map<String, dynamic> branch) =>
    (branch['condition'] as Map)['expression'] as String;

Map<String, dynamic> _update(Map<String, dynamic> flows) =>
    ((_onAction(flows).singleWhere((b) => _expr(b) == _newBranch)['actions']
                as List)
            .cast<Map<String, dynamic>>())
        .singleWhere((a) => a['actionType'] == 'UPDATE_EVENT');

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

  group('branch order', () {
    for (final entry in copies.entries) {
      test('${entry.key}: the revisit-No branch comes before the create branch',
          () {
        final order = _onAction(entry.value).map(_expr).toList();
        final mine = order.indexOf(_newBranch);
        expect(mine, isNot(-1));
        expect(
            mine,
            lessThan(
                order.indexOf('caregiverConsent.consentToParticipate==FALSE')));
        expect(
            mine,
            greaterThan(order.indexOf(
                'isEdit==true && isClosedHousehold==true && caregiverConsent.consentToParticipate==FALSE')),
            reason: 'a closed household keeps its own consent-No branch');
        expect(mine,
            greaterThan(order.indexOf('isEdit==true && isClosedHousehold==true')));
      });

      test('${entry.key}: it writes only the consent answer, on the stored row',
          () {
        expect(_update(entry.value)['properties'], {
          'stopOnError': true,
          'source': 'existingModels',
          'entity': 'HouseholdModel',
          'modify': [
            {
              'key': 'HouseholdModel.additionalFields.fields.caregiverConsent',
              'value': 'FALSE'
            }
          ],
          'onError': [
            {
              'actionType': 'SHOW_TOAST',
              'properties': {'message': 'Failed to update household.'}
            }
          ],
        });
      });
    }

    test('the HOUSEHOLD save branches are the same in both copies', () {
      expect(_onAction(copies['Dart fallback']!),
          _onAction(copies['bundled JSON']!));
    });
  });

  for (final entry in copies.entries) {
    group('${entry.key}: which save branch runs', () {
      /// Runs the HOUSEHOLD flow's onAction through the real
      /// ActionHandler.executeActions, with every executor recording instead
      /// of acting. Returns what ran.
      Future<List<Map<String, dynamic>>> submit(WidgetTester tester,
          {required String consent,
          Map<String, dynamic> navigation = const {}}) async {
        final log = <Map<String, dynamic>>[];
        for (final type in _actionTypes) {
          ActionHandler.registry.register(type, _Recorder(log));
        }
        addTearDown(() {
          for (final type in _actionTypes) {
            ActionHandler.registry.unregister(type);
          }
        });
        late BuildContext context;
        await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        })));
        await ActionHandler.executeActions(_onAction(entry.value), context, {
          'formData': {
            'caregiverConsent': {
              'consentToParticipate': consent,
              'nameOfIndividual': 'Given',
              'familyname': 'Family',
            },
          },
          'navigation': navigation,
        });
        return log;
      }

      List<String> types(List<Map<String, dynamic>> log) =>
          log.map((a) => a['_action'] as String).toList();

      testWidgets('no saved consent, answered No: updates, creates nothing',
          (tester) async {
        final log = await submit(tester, consent: 'FALSE', navigation: {
          'HouseholdClientReferenceId': 'hh-1',
          'isEdit': 'true',
          'isClosedHousehold': 'false',
          'startPage': 'caregiverConsent',
        });
        expect(types(log),
            ['FETCH_TRANSFORMER_CONFIG', 'UPDATE_EVENT', 'NAVIGATION']);
        expect(log[1]['source'], 'existingModels');
        expect(log[2]['name'], 'caregiverAcknowledgement');
      });

      testWidgets('closed household, answered No: its own branch, unchanged',
          (tester) async {
        final log = await submit(tester, consent: 'FALSE', navigation: {
          'isEdit': 'true',
          'isClosedHousehold': 'true',
        });
        expect(types(log),
            ['FETCH_TRANSFORMER_CONFIG', 'UPDATE_EVENT', 'NAVIGATION']);
        expect(log[1]['entity'], 'HouseholdModel, IndividualModel, TaskModel');
      });

      testWidgets('new registration, answered No: still creates the household',
          (tester) async {
        final log = await submit(tester, consent: 'FALSE');
        expect(types(log),
            ['FETCH_TRANSFORMER_CONFIG', 'CREATE_EVENT', 'NAVIGATION']);
      });

      testWidgets('no saved consent, answered Yes: the plain edit branch',
          (tester) async {
        final log = await submit(tester, consent: 'TRUE', navigation: {
          'isEdit': 'true',
          'isClosedHousehold': 'false',
        });
        expect(types(log), [
          'LOAD_UNIQUE_ID_POOL',
          'FETCH_TRANSFORMER_CONFIG',
          'UPDATE_EVENT',
          'UPDATE_IDENTIFIER_STATUS',
          'NAVIGATION',
        ]);
      });
    });
  }

  group('the update on a registered household', () {
    final household = HouseholdModel(
      clientReferenceId: 'hh-1',
      tenantId: 'si',
      memberCount: 4,
      rowVersion: 2,
      additionalFields: HouseholdAdditionalFields(version: 1, fields: const [
        AdditionalField('childrenCount', '2'),
        AdditionalField('householdName', 'Head Name'),
      ]),
    );
    final head = IndividualModel(
      clientReferenceId: 'ind-1',
      tenantId: 'si',
      identifiers: [
        IdentifierModel(
            clientReferenceId: 'id-1',
            individualClientReferenceId: 'ind-1',
            identifierType: 'UNIQUE_BENEFICIARY_ID',
            identifierId: '0042_token'),
      ],
    );
    final task = TaskModel(
        clientReferenceId: 'task-1', tenantId: 'si', status: 'DELIVERED');

    Map<String, dynamic> fieldsOf(HouseholdModel h) => {
          for (final f in h.additionalFields?.fields ?? <AdditionalField>[])
            f.key: f.value,
        };

    for (final entry in copies.entries) {
      testWidgets(
          '${entry.key}: caregiverConsent FALSE is added, with the stored '
          'head’s ids; head and task are not written', (tester) async {
        final crud = _CapturingCrudService();
        CrudBlocSingleton().setData(
            crudService: crud,
            dynamicEntityModelListener: EntityModelMapMapper());
        late BuildContext context;
        await tester.pumpWidget(Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }));
        // What the transformer leaves in contextData: the stored rows in
        // existingModels, and its own (not saved here) rows in entities.
        await UpdateExecutor().execute(
            ActionConfig.fromJson(_update(entry.value)), context, {
          'existingModels': [household, head, task],
          'entities': [
            household.copyWith(memberCount: 1),
            head.copyWith(identifiers: const []),
          ],
          'formData': const {},
          'navigation': const {'isEdit': 'true'},
        });

        final saved = crud.updated.single as HouseholdModel;
        expect(fieldsOf(saved), {
          'childrenCount': '2',
          'householdName': 'Head Name',
          'caregiverConsent': 'FALSE',
          // Copied from the stored head, which is read and not saved
          // (withHouseholdHeadDetails): a household that says No on a
          // revisit still shows the ids its head has.
          'headIndividualClientReferenceId': 'ind-1',
          'headBeneficiaryId': '0042_token',
          'headIdentifier_UNIQUE_BENEFICIARY_ID': '0042_token',
        });
        expect(crud.updated, hasLength(1));
        expect(saved.memberCount, 4);
        expect(saved.clientReferenceId, 'hh-1');
      });
    }

    testWidgets(
        'afterwards the household no longer counts as "consent missing", so '
        'Open does not send it back to the consent page', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      })));
      FunctionRegistries(context).registerAll();
      bool missing(String fieldsJson) =>
          FunctionRegistry.call('isCaregiverConsentMissing', [
            {'additionalFields': fieldsJson}
          ], CrudStateData(const {}, const [])) ==
          true;
      expect(missing('{"fields":[{"key":"childrenCount","value":"2"}]}'),
          isTrue);
      expect(
          missing('{"fields":[{"key":"childrenCount","value":"2"},'
              '{"key":"caregiverConsent","value":"FALSE"}]}'),
          isFalse);
    });
  });
}
