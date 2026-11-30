// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_crud_bloc/service/crud_service.dart';
import 'package:digit_crud_bloc/utils/utils.dart';
import 'package:digit_data_converter/utils/utils.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart';
import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/action_handler.dart';
import 'package:digit_flow_builder/action_handler/executors/action_executor.dart';
import 'package:digit_flow_builder/action_handler/executors/reverse_transformer_executor.dart';
import 'package:digit_flow_builder/data/digit_crud_service.dart';
import 'package:digit_flow_builder/data/digit_data_converter.dart';
import 'package:digit_flow_builder/utils/conditional_evaluator.dart';
import 'package:digit_flow_builder/utils/function_registry.dart';
import 'package:digit_flow_builder/utils/utils.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';
import 'package:health_campaign_field_worker_app/utils/function_registries.dart';

/// Liberia (Amit, 2026-11-30): a Distributor must not see a closed household
/// on the search screen, and must see it again once a Registrar reopened it
/// (task NOT_ADMINISTERED).
///
/// `isHouseholdMarkedClosed` reads the household's stored `caregiverConsent`
/// first, so the reopen has to write consent TRUE back onto the household, or
/// the card stays hidden whatever the task says.
///
/// Registers a household with consent "No" through the HOUSEHOLD form's real
/// flow-level onAction, presses the search card's real OPEN (REVERSE_TRANSFORM)
/// and submits the form again, then evaluates the card's real `visible` rule
/// with the real function over the records that reached the repositories.
class _Capture extends CrudService {
  final updated = <EntityModel>[];
  final created = <EntityModel>[];

  @override
  bool get isInitialized => true;

  @override
  Future<void> createEntities(List<EntityModel> entities) async =>
      created.addAll(entities);

  @override
  Future<void> updateEntities(List<EntityModel> entities) async =>
      updated.addAll(entities);
}

class _NoOp extends ActionExecutor {
  @override
  bool canHandle(String actionType) => true;

  @override
  Future<Map<String, dynamic>> execute(
    ActionConfig action,
    BuildContext context,
    Map<String, dynamic> contextData,
  ) async =>
      contextData;
}

/// CREATE_EVENT hands its records to a CrudBloc; here they are kept as the
/// stored records the reopen starts from.
class _CaptureCreate extends ActionExecutor {
  _CaptureCreate(this.created);

  final List<EntityModel> Function() created;

  @override
  bool canHandle(String actionType) => actionType == 'CREATE_EVENT';

  @override
  Future<Map<String, dynamic>> execute(
    ActionConfig action,
    BuildContext context,
    Map<String, dynamic> contextData,
  ) async {
    created().addAll(
        (contextData['entities'] as List? ?? const []).whereType<EntityModel>());
    return contextData;
  }
}

class _EmptyPool extends Fake
    implements LocalRepository<UniqueIdPoolModel, UniqueIdPoolSearchModel> {
  @override
  Future<List<UniqueIdPoolModel>> search(UniqueIdPoolSearchModel query) async =>
      const [];
}

Map<String, dynamic>? _searchCard(dynamic node) {
  if (node is Map) {
    if (node['fieldName'] == 'memberCard' &&
        jsonEncode(node['children']).contains('statusClosedHousehold')) {
      return node.cast<String, dynamic>();
    }
    for (final v in node.values) {
      final hit = _searchCard(v);
      if (hit != null) return hit;
    }
  } else if (node is List) {
    for (final v in node) {
      final hit = _searchCard(v);
      if (hit != null) return hit;
    }
  }
  return null;
}

Map<String, dynamic>? _byLabel(dynamic node, String label) {
  if (node is Map) {
    if (node['label'] == label && node['format'] == 'button') {
      return node.cast<String, dynamic>();
    }
    for (final v in node.values) {
      final hit = _byLabel(v, label);
      if (hit != null) return hit;
    }
  } else if (node is List) {
    for (final v in node) {
      final hit = _byLabel(v, label);
      if (hit != null) return hit;
    }
  }
  return null;
}

Map<String, dynamic> _fields(EntityModel model) => {
      for (final f
          in ((model.toMap()['additionalFields'] as Map?)?['fields'] as List?) ??
              const [])
        (f as Map)['key'] as String: f['value'],
    };

/// What the forms bloc hands over on submit: one map per page with every
/// field of the page. A field is prefilled by its own name only
/// (form_builder_helper.dart), else it holds the config default.
Map<String, dynamic> _pages(
  Map<String, dynamic> form, {
  Map<String, dynamic> prefill = const {},
  Map<String, Map<String, dynamic>> typed = const {},
}) =>
    {
      for (final page in (form['pages'] as List).cast<Map>())
        page['page'] as String: <String, dynamic>{
          for (final p in (page['properties'] as List).cast<Map>())
            p['fieldName'] as String: prefill[p['fieldName']] ??
                ((p['value']?.toString().isNotEmpty ?? false)
                    ? p['value']
                    : null),
          ...?typed[page['page']],
        },
    };

void main() {
  final copies = <String, List<Map<String, dynamic>> Function()>{
    'Dart copy': () =>
        ((sampleFlows as Map)['flows'] as List).cast<Map<String, dynamic>>(),
    'REGISTRATION.json': () => ((jsonDecode(
          File('assets/configs/json/REGISTRATION.json')
              .readAsStringSync()
              .replaceFirst('﻿', ''),
        ) as Map)['flows'] as List)
            .cast<Map<String, dynamic>>(),
  };

  late _Capture service;
  var roles = <String>{};

  setUpAll(() {
    initializeMappers();
    DataConverterSingleton()
        .setData(dynamicEntityModelListener: EntityModelJsonMapper());
    FlowBuilderSingleton().setInitialData(
      loggedInUserUuid: 'user',
      maxRadius: 10,
      projectId: 'project',
      selectedBeneficiaryType: BeneficiaryType.household,
      projectType: null,
      selectedProject:
          ProjectModel(id: 'project', name: 'Project', tenantId: 'lr'),
      loggedInUser: UserModel(uuid: 'user'),
      userRoles: const [
        {'code': 'REGISTRAR', 'name': 'REGISTRAR'}
      ],
    );
    FlowBuilderSingleton().setBoundary(
      boundary: BoundaryModel(code: 'COMM_1', name: 'COMM_1'),
    );
  });

  setUp(() {
    service = _Capture();
    CrudBlocSingleton().setData(
      crudService: service,
      dynamicEntityModelListener: EntityModelMapMapper(),
    );
    for (final type in ['NAVIGATION', 'SHOW_TOAST', 'UPDATE_IDENTIFIER_STATUS']) {
      ActionHandler.registry.register(type, _NoOp());
    }
    ActionHandler.registry
        .register('CREATE_EVENT', _CaptureCreate(() => service.created));
  });

  tearDown(() {
    ActionHandler.registry.unregister('UPDATE_IDENTIFIER_STATUS');
    ActionHandler.registry.registerDefaultExecutors();
  });

  /// Registers a consent-"No" household, reopens it from the search card with
  /// [reopenConsent] and returns, for a user with [viewerRoles], whether the
  /// card shows before and after, plus the records the reopen updated.
  Future<({bool before, bool after, List<EntityModel> updated})> reopen(
    WidgetTester tester,
    List<Map<String, dynamic>> flows, {
    required String reopenConsent,
    required Set<String> viewerRoles,
    bool markedClosedWithoutConsentField = false,
  }) async {
    late BuildContext context;
    await tester.pumpWidget(
      RepositoryProvider<
          LocalRepository<UniqueIdPoolModel, UniqueIdPoolSearchModel>>.value(
        value: _EmptyPool(),
        child: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }),
      ),
    );
    FunctionRegistries(context).registerAll();
    FunctionRegistry.register(
      'hasRole',
      (args, _) => roles.contains(args.first?.toString()),
    );

    final form = flows.firstWhere(
        (f) => f['name'] == 'HOUSEHOLD' && f['screenType'] == 'FORM');
    final search = flows.firstWhere((f) => f['name'] == 'searchBeneficiary');
    final card = _searchCard(search)!;
    final open = _byLabel(card, 'OPEN')!;

    // 1. Registrar registers the household, caregiver says No.
    await tester.runAsync(() => ActionHandler.executeActions(
          form['onAction'] as List<dynamic>,
          context,
          {
            'formData': _pages(form, typed: {
              'beneficiaryLocation': {'administrativeArea': 'COMM_1'},
              'caregiverConsent': {
                'consentToParticipate': 'FALSE',
                'firstName': 'Mary',
                'lastName': 'Doe',
              },
            }),
            'navigation': {'startPage': 'beneficiaryLocation'},
            '_compositeKey': 'HOUSEHOLD::create',
          },
        ));
    var household = service.created.whereType<HouseholdModel>().single;
    final head = service.created.whereType<IndividualModel>().single;
    final member = service.created.whereType<HouseholdMemberModel>().single;
    final beneficiary =
        service.created.whereType<ProjectBeneficiaryModel>().single;
    final task = service.created.whereType<TaskModel>().single;
    expect(task.status, 'CLOSED_HOUSEHOLD');
    expect(_fields(household)['caregiverConsent'], 'FALSE');

    if (markedClosedWithoutConsentField) {
      // A household closed through "Mark closed household" has no answer.
      household = household.copyWith(
        additionalFields: household.additionalFields!.copyWith(
          fields: household.additionalFields!.fields
              .where((f) => f.key != 'caregiverConsent')
              .toList(),
        ),
      );
    }

    bool cardShown(HouseholdModel h, List<TaskModel> tasks) {
      roles = viewerRoles;
      return ConditionalEvaluator.evaluate(card['visible'], <String, dynamic>{
            'item': {'HouseholdModel': h, 'tasks': tasks},
            'contextData': const [],
            'widgetData': const <String, dynamic>{},
          }) !=
          false;
    }

    final before = cardShown(household, [task]);

    // 2. Registrar presses OPEN on the closed card.
    roles = {'REGISTRAR'};
    final item = <String, dynamic>{
      'HouseholdModel': household,
      'headIndividual': [head],
      'headOfHousehold': [member],
      'projectBeneficiaries': [beneficiary],
      'tasks': [task],
    };
    final evalContext = <String, dynamic>{'item': item, 'itemData': item};
    final closedBranch = (open['onAction'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((b) =>
            (b['condition'] as Map)['expression'] ==
            '{{fn:isHouseholdMarkedClosed(item.tasks, item.HouseholdModel)}} == true');
    expect(
        ConditionalEvaluator.evaluate(
            (closedBranch['condition'] as Map)['expression'], evalContext),
        isTrue,
        reason: 'OPEN takes the closed-household route');
    final actions =
        (closedBranch['actions'] as List).cast<Map<String, dynamic>>();
    final reverse =
        actions.firstWhere((a) => a['actionType'] == 'REVERSE_TRANSFORM');
    final navigation =
        actions.firstWhere((a) => a['actionType'] == 'NAVIGATION');

    final properties = Map<String, dynamic>.from(reverse['properties'] as Map);
    properties['data'] = [
      for (final entry in properties['data'] as List)
        {
          ...(entry as Map).cast<String, dynamic>(),
          'value': resolveValue(entry['value'], evalContext),
        },
    ];
    final opened = await ReverseTransformerExecutor().execute(
      ActionConfig.fromJson({...reverse, 'properties': properties}),
      context,
      {},
    );
    final prefill = opened['formData'] as Map<String, dynamic>;
    final existing = (opened['existingModels'] as List).cast<EntityModel>();
    expect(existing.whereType<HouseholdModel>(), hasLength(1));
    expect(existing.whereType<TaskModel>(), hasLength(1));
    expect(existing.whereType<IndividualModel>(), hasLength(1));

    final navigationParams = <String, dynamic>{
      for (final entry
          in ((navigation['properties'] as Map)['data'] as List).cast<Map>())
        if (!entry['value'].toString().contains('latestBeneficiaryId'))
          entry['key'] as String: resolveValue(entry['value'], evalContext),
    };
    expect(navigationParams['isEdit'], 'true');
    expect(navigationParams['isClosedHousehold'], 'true');

    // 3. The caregiver answers again and the form is submitted.
    service.created.clear();
    await tester.runAsync(() => ActionHandler.executeActions(
          form['onAction'] as List<dynamic>,
          context,
          {
            'formData': _pages(form, prefill: prefill, typed: {
              'beneficiaryLocation': {'administrativeArea': 'COMM_1'},
              'caregiverConsent': {
                'consentToParticipate': reopenConsent,
                'firstName': reopenConsent == 'FALSE' ? 'Mary' : null,
                'lastName': reopenConsent == 'FALSE' ? 'Doe' : null,
              },
              'householdDetails': {
                'nameOfIndividual': 'Mary',
                'familyname': 'Doe',
                'phone': '0777777777',
                'gender': 'FEMALE',
                'memberCount': 4,
                'childrenCount': 2,
                'pregnantWomenCount': 0,
                'isHeadOfFamily': true,
                'identifiers': 'UNIQUE_BENEFICIARY_ID, TOKEN-1',
              },
            }),
            'navigation': navigationParams,
            'existingModels': existing,
            '_compositeKey': 'HOUSEHOLD::reopen',
          },
        ));
    expect(service.created, isEmpty, reason: 'a reopen creates nothing');

    final updated = List.of(service.updated);
    final savedHousehold = updated.whereType<HouseholdModel>().isEmpty
        ? household
        : updated.whereType<HouseholdModel>().single;
    final savedTask = updated.whereType<TaskModel>().isEmpty
        ? task
        : updated.whereType<TaskModel>().single;
    expect(savedHousehold.clientReferenceId, household.clientReferenceId);
    expect(savedTask.clientReferenceId, task.clientReferenceId);

    return (
      before: before,
      after: cardShown(savedHousehold, [savedTask]),
      updated: updated,
    );
  }

  for (final copy in copies.entries) {
    group(copy.key, () {
      testWidgets(
          'consent No household: hidden for a Distributor, shown again after '
          'the Registrar reopens it with consent Yes', (tester) async {
        final result = await reopen(
          tester,
          copy.value(),
          reopenConsent: 'TRUE',
          viewerRoles: {'DISTRIBUTOR'},
        );

        expect(result.before, isFalse, reason: 'closed: hidden');

        final household = result.updated.whereType<HouseholdModel>().single;
        expect(_fields(household)['caregiverConsent'], 'TRUE',
            reason: 'the reopen must store the new answer on the household');
        expect(_fields(household).values.where((v) => v == null), isEmpty);
        expect(result.updated.whereType<TaskModel>().single.status,
            'NOT_ADMINISTERED');

        expect(result.after, isTrue, reason: 'reopened: shown');
      });

      testWidgets(
          'household marked closed without a consent answer: hidden, then '
          'shown after the reopen', (tester) async {
        final result = await reopen(
          tester,
          copy.value(),
          reopenConsent: 'TRUE',
          viewerRoles: {'DISTRIBUTOR'},
          markedClosedWithoutConsentField: true,
        );

        expect(result.before, isFalse);
        expect(result.updated.whereType<TaskModel>().single.status,
            'NOT_ADMINISTERED');
        expect(result.after, isTrue);
      });

      testWidgets('reopened with consent No again: stays hidden',
          (tester) async {
        final result = await reopen(
          tester,
          copy.value(),
          reopenConsent: 'FALSE',
          viewerRoles: {'DISTRIBUTOR'},
        );

        expect(result.before, isFalse);
        expect(result.after, isFalse);
      });

      testWidgets('a Registrar sees the household before and after',
          (tester) async {
        for (final viewer in [
          {'REGISTRAR'},
          {'REGISTRAR', 'DISTRIBUTOR'},
        ]) {
          service = _Capture();
          CrudBlocSingleton().setData(
            crudService: service,
            dynamicEntityModelListener: EntityModelMapMapper(),
          );
          final result = await reopen(
            tester,
            copy.value(),
            reopenConsent: 'TRUE',
            viewerRoles: viewer,
          );
          expect(result.before, isTrue, reason: '$viewer');
          expect(result.after, isTrue, reason: '$viewer');
        }
      });
    });
  }
}
