// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_crud_bloc/bloc/crud_bloc.dart';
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
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/closed_household.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';

/// SL QA 2026-12-02: "mobile number is not passing in the household and task
/// for all flows, in additional details".
///
/// The household record now carries its head's details (headName,
/// headMobileNumber, headGender, headIndividualClientReferenceId), and a
/// closed-household task carries headMobileNumber. They are copied where the
/// records are saved (CREATE_EVENT / UPDATE_EVENT), so no save path needs its
/// own mapping.
///
/// Each test replays one real save path: the flow's own save branch, its
/// transformer config, and the real CREATE_EVENT / UPDATE_EVENT executor, over
/// the Dart copy and the bundled JSON of the flow.
class _Capture extends CrudService {
  final created = <EntityModel>[];
  final updated = <EntityModel>[];

  @override
  bool get isInitialized => true;

  @override
  Future<void> createEntities(List<EntityModel> entities) async =>
      created.addAll(entities);

  @override
  Future<void> updateEntities(List<EntityModel> entities) async =>
      updated.addAll(entities);
}

const _ctx = <String, dynamic>{
  'tenantId': 'si',
  'projectId': 'p1',
  'selectedBoundaryCode': 'B1',
  'userUUID': 'user-1',
  'userId': 'user-1',
  'loggedInUserUuid': 'user-1',
  'householdType': 'FAMILY',
  'beneficiaryType': 'HOUSEHOLD',
};

const _headKeys = [
  'headName',
  'headMobileNumber',
  'headGender',
  'headIndividualClientReferenceId',
];

Map<String, dynamic> _flow(Map<String, dynamic> flows, String name) =>
    (flows['flows'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((f) => f['name'] == name);

/// The actions of the flow-level save branch with [expression].
List<Map<String, dynamic>> _branch(
        Map<String, dynamic> flow, String expression) =>
    ((flow['onAction'] as List).cast<Map<String, dynamic>>().singleWhere(
                (b) => (b['condition'] as Map?)?['expression'] == expression)[
            'actions'] as List)
        .cast<Map<String, dynamic>>();

Map<String, dynamic> _action(List<Map<String, dynamic>> branch, String type) =>
    branch.singleWhere((a) => a['actionType'] == type);

Map<String, dynamic> _transformer(List<Map<String, dynamic>> branch) =>
    jsonConfig[(_action(branch, 'FETCH_TRANSFORMER_CONFIG')['properties']
        as Map)['configName']] as Map<String, dynamic>;

/// Every page of the form with its config default, overlaid with [values] by
/// field name: what FormsBloc hands over on submit, including the pages the
/// user never opened.
Map<String, dynamic> _pages(
        Map<String, dynamic> flow, Map<String, dynamic> values) =>
    {
      for (final p in (flow['pages'] as List).cast<Map>())
        p['page'] as String: {
          for (final prop in (p['properties'] as List? ?? const []).cast<Map>())
            prop['fieldName'] as String: values.containsKey(prop['fieldName'])
                ? values[prop['fieldName']]
                : prop['value'],
        },
    };

Map<String, dynamic> _fields(EntityModel m) => {
      for (final f in ((m.toMap()['additionalFields'] as Map?)?['fields']
              as List? ??
          const []))
        (f as Map)['key'] as String: f['value'],
    };

void main() {
  final registration = <String, Map<String, dynamic>>{
    'Dart fallback': jsonDecode(jsonEncode(sampleFlows)),
    'bundled JSON': jsonDecode(
        File('assets/configs/json/REGISTRATION.json').readAsStringSync()),
  };
  final closeHousehold = <String, Map<String, dynamic>>{
    'Dart fallback': jsonDecode(jsonEncode(sampleCloseHouseholdFlows)),
    'bundled JSON': jsonDecode(
        File('assets/configs/json/CLOSEHOUSEHOLD.json').readAsStringSync()),
  };

  late _Capture crud;

  setUpAll(() {
    data_model_init.initializeMappers();
    DataConverterSingleton()
        .setData(dynamicEntityModelListener: EntityModelJsonMapper());
  });

  setUp(() {
    crud = _Capture();
    CrudBlocSingleton().setData(
        crudService: crud, dynamicEntityModelListener: EntityModelMapMapper());
  });

  Future<BuildContext> pumpContext(WidgetTester tester) async {
    late BuildContext context;
    final bloc = await tester.runAsync(() async => CrudBloc(service: crud));
    addTearDown(bloc!.close);
    await tester.pumpWidget(BlocProvider<CrudBloc>.value(
      value: bloc,
      child: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      }),
    ));
    return context;
  }

  /// A first save: the branch's transformer, then its CREATE_EVENT. Returns
  /// the rows sent to the DB.
  Future<List<EntityModel>> create(
    WidgetTester tester,
    Map<String, dynamic> flow,
    String expression,
    Map<String, dynamic> values,
  ) async {
    final branch = _branch(flow, expression);
    final transformer = _transformer(branch);
    final formData = _pages(flow, values);
    final entities = FormEntityMapper(config: jsonConfig).mapFormToEntities(
      formValues: formData,
      modelsConfig: transformer['models'] as Map<String, dynamic>,
      context: _ctx,
      fallbackFormDataString: transformer['fallbackModel'] as String?,
    );
    final context = await pumpContext(tester);
    await tester.runAsync(() async {
      await CrudExecutor().execute(
        ActionConfig.fromJson(_action(branch, 'CREATE_EVENT')),
        context,
        {'formData': formData, 'navigation': const {}, 'entities': entities},
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    return List.of(crud.created);
  }

  /// An edit of [stored]: open (REVERSE_TRANSFORM), type [values], then the
  /// branch's transformer in edit mode and its UPDATE_EVENT. Returns the rows
  /// sent to the DB.
  Future<List<EntityModel>> edit(
    WidgetTester tester,
    Map<String, dynamic> flow,
    String expression,
    List<EntityModel> stored,
    Map<String, dynamic> values, {
    Map<String, dynamic> navigation = const {'isEdit': 'true'},
    String prefillConfig = 'beneficiaryRegistration',
  }) async {
    final branch = _branch(flow, expression);
    final transformer = _transformer(branch);
    final prefill = ReverseFormMapper(
      formConfig: jsonConfig[prefillConfig] as Map<String, dynamic>,
      modelInstances: stored,
    ).buildFormData();
    final formData = _pages(flow, {...prefill, ...values});
    // TransformerExecutor's edit path: only the stored types.
    final models =
        Map<String, dynamic>.from(transformer['models'] as Map<String, dynamic>)
          ..removeWhere(
              (k, _) => !stored.any((m) => m.runtimeType.toString() == k));
    final entities = FormEntityMapper(config: jsonConfig).updateEntitiesFromForm(
      existingModels: stored,
      formValues: formData,
      modelsConfig: models,
      context: _ctx,
      fallbackFormDataString: transformer['fallbackModel'] as String?,
    );
    crud.updated.clear();
    final context = await pumpContext(tester);
    await tester.runAsync(() => UpdateExecutor().execute(
          ActionConfig.fromJson(_action(branch, 'UPDATE_EVENT')),
          context,
          {
            'formData': formData,
            'navigation': navigation,
            'entities': entities,
            'existingModels': stored,
          },
        ));
    return List.of(crud.updated);
  }

  /// [saved] laid over [stored]: the rows as the DB holds them after an
  /// update.
  List<EntityModel> after(List<EntityModel> stored, List<EntityModel> saved) =>
      [
        for (final row in stored)
          saved.firstWhere((s) => s.runtimeType == row.runtimeType,
              orElse: () => row),
      ];

  const registered = <String, dynamic>{
    'latLng': [8.1, -11.2, 5.0],
    'addressLine1': 'Street 1',
    'consentToParticipate': 'TRUE',
    'dateOfRegistration': 1795000000000,
    'nameOfIndividual': 'Mary',
    'familyname': 'Kamara',
    'phone': '077000001',
    'gender': 'FEMALE',
    'memberCount': 4,
    'childrenCount': 2,
    'pregnantWomenCount': 0,
  };
  // What the user types on a revisit; the location comes from the prefill.
  final typed = Map<String, dynamic>.of(registered)
    ..remove('latLng')
    ..remove('addressLine1');
  const declined = <String, dynamic>{
    'latLng': [8.1, -11.2, 5.0],
    'addressLine1': 'Street 1',
    'consentToParticipate': 'FALSE',
    'nameOfIndividual': 'Mary',
    'familyname': 'Kamara',
  };
  const closedEdit =
      'isEdit==true && isClosedHousehold==true && caregiverConsent.consentToParticipate==FALSE';
  const reopen = 'isEdit==true && isClosedHousehold==true';

  for (final copy in registration.entries) {
    group('${copy.key}, registration:', () {
      final flow = _flow(copy.value, 'HOUSEHOLD');

      testWidgets('a new household carries its head’s details',
          (tester) async {
        final saved = await create(tester, flow, 'DEFAULT', registered);

        final head = saved.whereType<IndividualModel>().single;
        final fields = _fields(saved.whereType<HouseholdModel>().single);
        expect(head.mobileNumber, '077000001');
        expect(fields['headName'], 'Mary Kamara');
        expect(fields['headMobileNumber'], '077000001');
        expect(fields['headGender'], 'FEMALE');
        expect(
            fields['headIndividualClientReferenceId'], head.clientReferenceId);
        // What the household held before this change is still there.
        expect(fields['householdName'], 'Mary Kamara');
        expect(fields['caregiverConsent'], 'TRUE');
        expect(fields['childrenCount'], 2);
        expect(fields.values.where((v) => v == null || v == ''), isEmpty);
      });

      testWidgets(
          'consent No: the household carries the name and the head’s '
          'record id; no phone was asked, so none is saved', (tester) async {
        final saved = await create(
            tester,
            flow,
            'caregiverConsent.consentToParticipate==FALSE',
            declined);

        final head = saved.whereType<IndividualModel>().single;
        final household = _fields(saved.whereType<HouseholdModel>().single);
        final task = saved.whereType<TaskModel>().single;
        expect(household['headName'], 'Mary Kamara');
        expect(household['headIndividualClientReferenceId'],
            head.clientReferenceId);
        expect(household.containsKey('headMobileNumber'), isFalse);
        expect(task.status, 'CLOSED_HOUSEHOLD');
        expect(_fields(task)['headName'], 'Mary Kamara');
        expect(_fields(task).containsKey('headMobileNumber'), isFalse);
        for (final fields in [household, _fields(task)]) {
          expect(fields.values.where((v) => v == null || v == ''), isEmpty);
          expect(fields.values.where((v) => '$v'.contains('{{')), isEmpty);
        }
        // The head has a default id only: a consent-No household gets no
        // e-token. The household shows that default id (QA sheet row 3).
        expect(head.identifiers?.map((i) => i.identifierType), ['DEFAULT']);
        expect(household['headBeneficiaryId'],
            head.identifiers!.single.identifierId);
        expect(household['headBeneficiaryId'], isNotEmpty);
        expect(household['headIdentifier_DEFAULT'],
            head.identifiers!.single.identifierId);
        expect(
            household.keys.where((key) => key.startsWith('headIdentifier_')),
            ['headIdentifier_DEFAULT']);

        // It must not reach the hidden `identifiers` field of the edit form:
        // a value there is read as an e-token, and the revisit would then
        // give the head no real one.
        expect(household.containsKey('identifiers'), isFalse);
        final prefill = ReverseFormMapper(
          formConfig:
              jsonConfig['beneficiaryRegistration'] as Map<String, dynamic>,
          modelInstances: saved
              .where((m) =>
                  m is HouseholdModel || m is IndividualModel || m is TaskModel)
              .toList(),
        ).buildFormData();
        expect(prefill['identifiers'] ?? '', isEmpty);
      });

      testWidgets('an edit of the phone updates the copy on the household',
          (tester) async {
        final stored = (await create(tester, flow, 'DEFAULT', registered))
            .where((m) => m is HouseholdModel || m is IndividualModel)
            .toList();

        final saved = await edit(
            tester, flow, 'isEdit==true', stored, {'phone': '088000002'});

        expect(saved.whereType<IndividualModel>().single.mobileNumber,
            '088000002');
        final fields = _fields(saved.whereType<HouseholdModel>().single);
        expect(fields['headMobileNumber'], '088000002');
        expect(fields['headName'], 'Mary Kamara');
        expect(fields['householdName'], 'Mary Kamara');
      });

      testWidgets(
          'an edit that changes nothing keeps the details as they are, in '
          'the same place', (tester) async {
        final stored = (await create(tester, flow, 'DEFAULT', registered))
            .where((m) => m is HouseholdModel || m is IndividualModel)
            .toList();
        final before = _fields(stored.whereType<HouseholdModel>().single);

        final saved = await edit(tester, flow, 'isEdit==true', stored, {});

        // The edit form itself adds a key (isHeadOfFamily), so the row is
        // written; the head's details must not move or change with it.
        final after = _fields(saved.whereType<HouseholdModel>().single);
        expect(after.keys.take(before.length), before.keys);
        for (final key in _headKeys) {
          expect(after[key], before[key], reason: key);
          expect(after[key], isNotNull, reason: key);
        }
      });

      testWidgets(
          'a household registered before this build gets the details on its '
          'next edit', (tester) async {
        final transformer = _transformer(_branch(flow, 'DEFAULT'));
        final stored = FormEntityMapper(config: jsonConfig)
            .mapFormToEntities(
              formValues: _pages(flow, registered),
              modelsConfig: transformer['models'] as Map<String, dynamic>,
              context: _ctx,
              fallbackFormDataString: transformer['fallbackModel'] as String?,
            )
            .where((m) => m is HouseholdModel || m is IndividualModel)
            .toList();
        expect(
            _fields(stored.whereType<HouseholdModel>().single)
                .keys
                .where(_headKeys.contains),
            isEmpty,
            reason: 'the transformer itself writes none of the keys');

        final saved = await edit(tester, flow, 'isEdit==true', stored, {});

        final fields = _fields(saved.whereType<HouseholdModel>().single);
        expect(fields['headName'], 'Mary Kamara');
        expect(fields['headMobileNumber'], '077000001');
        expect(fields['headGender'], 'FEMALE');
        expect(fields['headIndividualClientReferenceId'],
            stored.whereType<IndividualModel>().single.clientReferenceId);
      });

      testWidgets(
          'a closed consent-No household reopened with consent Yes: the '
          'household and its closed task get the phone typed now',
          (tester) async {
        final stored = (await create(
                tester,
                flow,
                'caregiverConsent.consentToParticipate==FALSE',
                declined))
            .where((m) =>
                m is HouseholdModel || m is IndividualModel || m is TaskModel)
            .toList();

        final saved = await edit(
          tester,
          flow,
          reopen,
          stored,
          typed,
          navigation: const {'isEdit': 'true', 'isClosedHousehold': 'true'},
        );

        expect(saved.whereType<IndividualModel>().single.mobileNumber,
            '077000001');
        expect(
            _fields(saved.whereType<HouseholdModel>().single)[
                'headMobileNumber'],
            '077000001');
        final task = saved.whereType<TaskModel>().single;
        expect(task.status, 'NOT_ADMINISTERED');
        expect(_fields(task)['headMobileNumber'], '077000001');
        expect(_fields(task)['headName'], 'Mary Kamara');
      });

      testWidgets(
          'a closed consent-No household revisited, still No, new name: the '
          'household copy follows the new name', (tester) async {
        final stored = (await create(
                tester,
                flow,
                'caregiverConsent.consentToParticipate==FALSE',
                declined))
            .where((m) =>
                m is HouseholdModel || m is IndividualModel || m is TaskModel)
            .toList();

        final saved = await edit(
          tester,
          flow,
          closedEdit,
          stored,
          {
            'consentToParticipate': 'FALSE',
            'nameOfIndividual': 'New',
            'familyname': 'Person',
          },
          navigation: const {'isEdit': 'true', 'isClosedHousehold': 'true'},
        );

        final household = _fields(saved.whereType<HouseholdModel>().single);
        expect(household['headName'], 'New Person');
        expect(household['householdName'], 'New Person');
        expect(household.containsKey('headMobileNumber'), isFalse);
        final task = _fields(saved.whereType<TaskModel>().single);
        expect(task['headName'], 'New Person');
        expect(task.containsKey('headMobileNumber'), isFalse);
      });

      testWidgets(
          'a household with a phone, closed again with consent No: the '
          'closed task now carries the phone', (tester) async {
        // Declined first, then reopened and registered with a phone.
        final first = (await create(
                tester,
                flow,
                'caregiverConsent.consentToParticipate==FALSE',
                declined))
            .where((m) =>
                m is HouseholdModel || m is IndividualModel || m is TaskModel)
            .toList();
        final reopened = after(
          first,
          await edit(tester, flow, reopen, first, typed,
              navigation: const {'isEdit': 'true', 'isClosedHousehold': 'true'}),
        );
        expect(reopened.whereType<IndividualModel>().single.mobileNumber,
            '077000001');

        // A stored task that predates this build has no phone on it.
        final oldTask = reopened.whereType<TaskModel>().single;
        final withoutPhone = oldTask.copyWith(
          additionalFields: TaskAdditionalFields(
            version: 1,
            fields: [
              for (final f in oldTask.additionalFields?.fields ??
                  const <AdditionalField>[])
                if (f.key != 'headMobileNumber') f,
            ],
          ),
        );
        final stored = [
          for (final row in reopened) row is TaskModel ? withoutPhone : row,
        ];

        final saved = await edit(
          tester,
          flow,
          closedEdit,
          stored,
          {'consentToParticipate': 'FALSE'},
          navigation: const {'isEdit': 'true', 'isClosedHousehold': 'true'},
        );

        expect(
            _fields(saved.whereType<TaskModel>().single)['headMobileNumber'],
            '077000001');
      });
    });
  }

  for (final copy in closeHousehold.entries) {
    group('${copy.key}, close household:', () {
      final flow = _flow(copy.value, 'closeHouseholdRegistration');
      const values = <String, dynamic>{
        'latLng': [8.1, -11.2, 5.0],
        'headName': 'Mary',
      };

      testWidgets(
          'a closed household carries the name and the head’s record '
          'id; the form asks no phone, so none is saved', (tester) async {
        final saved = await create(tester, flow, 'DEFAULT', values);

        final head = saved.whereType<IndividualModel>().single;
        final household = _fields(saved.whereType<HouseholdModel>().single);
        final task = _fields(saved.whereType<TaskModel>().single);
        expect(household['headName'], 'Mary');
        expect(household['headIndividualClientReferenceId'],
            head.clientReferenceId);
        expect(household.containsKey('headMobileNumber'), isFalse);
        expect(head.identifiers?.map((i) => i.identifierType), ['DEFAULT']);
        expect(household['headBeneficiaryId'],
            head.identifiers!.single.identifierId);
        expect(household.containsKey('identifiers'), isFalse);
        expect(task['headName'], 'Mary');
        expect(task.containsKey('headMobileNumber'), isFalse);
        for (final fields in [household, task]) {
          expect(fields.values.where((v) => v == null || v == ''), isEmpty);
        }
      });

      testWidgets('a review with a new name updates the household copy',
          (tester) async {
        final stored = (await create(tester, flow, 'DEFAULT', values))
            .where((m) =>
                m is HouseholdModel || m is IndividualModel || m is TaskModel)
            .toList();

        final saved = await edit(
          tester,
          flow,
          'isEdit==true',
          stored,
          {'headName': 'Aminata'},
          prefillConfig: 'closeHouseholdRegistration',
        );

        final household = _fields(saved.whereType<HouseholdModel>().single);
        expect(household['headName'], 'Aminata');
        expect(household['householdName'], 'Aminata');
        expect(_fields(saved.whereType<TaskModel>().single)['headName'],
            'Aminata');
      });
    });
  }
}
