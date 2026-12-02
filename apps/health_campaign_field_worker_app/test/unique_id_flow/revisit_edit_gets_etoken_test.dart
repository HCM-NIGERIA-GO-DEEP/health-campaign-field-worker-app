import 'dart:convert';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:digit_data_converter/src/transformer_service.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/models/entities/id_status.dart';
import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/executors/transformer_executor.dart';
import 'package:digit_flow_builder/utils/utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/blocs/auth/auth.dart';
import 'package:health_campaign_field_worker_app/blocs/localization/app_localization.dart';
import 'package:health_campaign_field_worker_app/data/local_store/app_shared_preferences.dart';
import 'package:health_campaign_field_worker_app/executors/load_unique_id_pool_executor.dart';
import 'package:health_campaign_field_worker_app/executors/update_identifier_status_executor.dart';
import 'package:health_campaign_field_worker_app/models/auth/auth_model.dart';
import 'package:health_campaign_field_worker_app/models/entities/roles_type.dart';
import 'package:health_campaign_field_worker_app/models/role_actions/role_actions_model.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';
import 'package:health_campaign_field_worker_app/services/beneficiary_id_service.dart';
import 'package:health_campaign_field_worker_app/utils/environment_config.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A household revisited through the HOUSEHOLD form (Open on a household
/// whose caregiverConsent was never saved) is saved by the flow's plain
/// `isEdit==true` branch. Before this change that branch never took an
/// e-token, so a head that had none (a closed or consent-"No" household,
/// which only ever gets a DEFAULT uuid) was saved with just the picked
/// National ID / Voter ID - and because an Individual update replaces every
/// identifier row, the DEFAULT row went too and the search card showed "--".
///
/// The branch now runs LOAD_UNIQUE_ID_POOL {allocate: true} first, as new
/// registration and reopen do: a head that already has an e-token keeps it,
/// a head without one gets one next to the picked ID, and with no ID on the
/// phone (or a non-Registrar) the save is refused.
class _MockAuthBloc extends MockBloc<AuthEvent, AuthState>
    implements AuthBloc {}

class _Sql extends Mock implements LocalSqlDataStore {}

/// The refusal message is shown through AppLocalizations, as in the app.
class _AppTexts extends LocalizationsDelegate<AppLocalizations> {
  const _AppTexts();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale, _Sql()));
  @override
  bool shouldReload(_AppTexts old) => false;
}

class _MemoryPool extends Fake
    implements LocalRepository<UniqueIdPoolModel, UniqueIdPoolSearchModel> {
  final rows = <String, UniqueIdPoolModel>{};

  @override
  Future<List<UniqueIdPoolModel>> search(UniqueIdPoolSearchModel query) async =>
      rows.values
          .where((r) =>
              (query.id == null || r.id == query.id) &&
              (query.userUuid == null || r.userUuid == query.userUuid) &&
              (query.status == null || r.status == query.status))
          .toList();

  @override
  Future<void> update(UniqueIdPoolModel entity,
      {bool createOpLog = true,
      DataOperation dataOperation = DataOperation.update}) async {
    rows[entity.id] = entity;
  }
}

class _MemoryBoundaries extends Fake
    implements LocalRepository<BoundaryModel, BoundarySearchModel> {
  final rows = [
    BoundaryModel(
        code: 'COMMUNITY',
        name: 'Community',
        label: 'Community',
        materializedPath: 'COUNTRY.DP.COMMUNITY'),
    BoundaryModel(
        code: 'DP',
        name: 'Yebaya MCHP',
        label: 'Distribution Point',
        materializedPath: 'COUNTRY.DP'),
  ];

  @override
  Future<List<BoundaryModel>> search(BoundarySearchModel query) async =>
      rows.where((r) => r.code == query.codes).toList();
}

const _user = 'registrar';
const _project = 'campaign';
const _prefix = '0042';
const _form = 'HOUSEHOLD::HOUSEHOLD_1733120000001';

/// The navigation params the consent-missing Open branch passes for a
/// household that is not marked closed (REGISTRATION.json searchBeneficiary).
const _revisit = <String, dynamic>{
  'HouseholdClientReferenceId': 'household-1',
  'isEdit': 'true',
  'isClosedHousehold': 'false',
  'startPage': 'caregiverConsent',
  'deferFormRoutePop': 'true',
};

/// The flow-level HOUSEHOLD save branch picked by [expression].
List<Map<String, dynamic>> _branch(Map<String, dynamic> flows, String expr) {
  final household = (flows['flows'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((f) => f['name'] == 'HOUSEHOLD');
  final branch = (household['onAction'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((b) => (b['condition'] as Map)['expression'] == expr);
  return (branch['actions'] as List).cast<Map<String, dynamic>>();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemoryPool pool;
  late _MemoryBoundaries boundaries;
  late String tenant;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSharedPreferences().init();
    await envConfig.initialize();
    tenant = envConfig.variables.tenantId;
  });

  setUp(() async {
    pool = _MemoryPool();
    boundaries = _MemoryBoundaries();
    FlowBuilderSingleton().setInitialData(
        loggedInUserUuid: _user,
        maxRadius: 0,
        projectId: _project,
        selectedBeneficiaryType: BeneficiaryType.household,
        projectType: null,
        selectedProject:
            ProjectModel(id: _project, name: 'Campaign', tenantId: tenant),
        loggedInUser: null);
    FlowBuilderSingleton().setBoundary(boundary: boundaries.rows.first);
    // A cached numeric prefix means prepare() never calls the prefix API.
    await AppSharedPreferences().setBoundaryNumericId(
        '${envConfig.variables.baseUrl}|$tenant|$_project', 'DP', _prefix);
    for (var i = 1; i <= 3; i++) {
      final row = UniqueIdPoolModel(
          id: 'raw$i',
          status: IdStatus.unAssigned.toValue(),
          deviceUuid: 'device',
          userUuid: _user,
          tenantId: tenant,
          auditDetails: AuditDetails(createdBy: _user, createdTime: i));
      pool.rows[row.id] = row.copyWith(
          additionalFields: BeneficiaryIdService.metadata(
              row, {'beneficiaryIdSource': BeneficiaryIdService.serverSource}));
    }
  });

  Future<BuildContext> pumpApp(WidgetTester tester,
      {RolesType role = RolesType.registrar}) async {
    final auth = _MockAuthBloc();
    when(() => auth.state).thenReturn(AuthState.authenticated(
      accessToken: 'token',
      refreshToken: 'refresh',
      userModel: UserRequestModel(
          uuid: _user, roles: [UserRoleModel(code: role.toValue())]),
      actionsWrapper: const RoleActionsWrapperModel(),
    ));
    late BuildContext context;
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
      value: auth,
      child: MultiRepositoryProvider(
        providers: [
          RepositoryProvider<
              LocalRepository<UniqueIdPoolModel,
                  UniqueIdPoolSearchModel>>.value(value: pool),
          RepositoryProvider<
                  LocalRepository<BoundaryModel, BoundarySearchModel>>.value(
              value: boundaries),
        ],
        child: MaterialApp(
            localizationsDelegates: const [_AppTexts()],
            home: Scaffold(body: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }))),
      ),
    ));
    return context;
  }

  /// Runs the save branch's first action (LOAD_UNIQUE_ID_POOL, with the
  /// properties the config gives it) on the submitted form.
  Future<Map<String, dynamic>> submitRevisit(
      WidgetTester tester, BuildContext context,
      {String? identifiers,
      String identificationType = 'VOTER_ID',
      String identificationNumber = 'V123'}) async {
    final step = _branch(jsonDecode(jsonEncode(sampleFlows)), 'isEdit==true')
        .first;
    expect(step['actionType'], 'LOAD_UNIQUE_ID_POOL');
    return (await tester.runAsync(() => LoadUniqueIdPoolExecutor().execute(
            ActionConfig(
                action: 'LOAD_UNIQUE_ID_POOL',
                actionType: 'LOAD_UNIQUE_ID_POOL',
                properties: Map<String, dynamic>.from(step['properties'])),
            context, {
          'formData': {
            'caregiverConsent': {'consentToParticipate': 'TRUE'},
            'householdDetails': {
              'memberCount': 3,
              if (identifiers != null) 'identifiers': identifiers,
              'identificationType': identificationType,
              'identificationNumber': identificationNumber,
            },
          },
          'navigation': _revisit,
          '_compositeKey': _form,
        })))!;
  }

  /// What FETCH_TRANSFORMER_CONFIG maps into the head's identifiers.
  List<Map<String, dynamic>> savedIdentifiers(Map<String, dynamic> result) =>
      TransformerExecutor.buildIdentifierEntries(
          Map<String, dynamic>.from(result['formData'] as Map),
          FormEntityMapper(config: {}));

  String composed(String rawId) =>
      BeneficiaryIdService.field(pool.rows[rawId]!, 'composedBeneficiaryId') ??
      '';

  bool anyReserved() => pool.rows.values
      .any((r) => BeneficiaryIdService.field(r, 'reservedFor') != null);

  group('the revisit save branch', () {
    for (final entry in <String, Map<String, dynamic>>{
      'Dart fallback': jsonDecode(jsonEncode(sampleFlows)),
      'bundled JSON': jsonDecode(
          File('assets/configs/json/REGISTRATION.json').readAsStringSync()),
    }.entries) {
      test('${entry.key}: takes an e-token before saving and marks it used',
          () {
        final types = _branch(entry.value, 'isEdit==true')
            .map((a) => a['actionType'])
            .toList();
        expect(types, [
          'LOAD_UNIQUE_ID_POOL',
          'FETCH_TRANSFORMER_CONFIG',
          'UPDATE_EVENT',
          'UPDATE_IDENTIFIER_STATUS',
          'NAVIGATION',
        ]);
        final actions = _branch(entry.value, 'isEdit==true');
        expect(actions.first['properties'],
            {'allocate': true, 'stopOnError': true});
        expect((actions[3]['properties'] as Map)['identifierType'],
            'UNIQUE_BENEFICIARY_ID');
      });
    }

    test('is the same in the Dart fallback and the bundled JSON', () {
      final json = jsonDecode(
          File('assets/configs/json/REGISTRATION.json').readAsStringSync());
      expect(_branch(jsonDecode(jsonEncode(sampleFlows)), 'isEdit==true'),
          _branch(json, 'isEdit==true'));
    });
  });

  test(
      'the search card Open rule (evaluated in search_closed_household_status_config_test) '
      'is the same in the Dart fallback and the bundled JSON', () {
    Map<String, dynamic>? openButton(dynamic node) {
      if (node is Map) {
        if (node['fieldName'] == 'openMemberCard') {
          return Map<String, dynamic>.from(node);
        }
        for (final v in node.values) {
          final found = openButton(v);
          if (found != null) return found;
        }
      } else if (node is List) {
        for (final v in node) {
          final found = openButton(v);
          if (found != null) return found;
        }
      }
      return null;
    }

    Map<String, dynamic> search(Map<String, dynamic> flows) =>
        (flows['flows'] as List)
            .cast<Map<String, dynamic>>()
            .singleWhere((f) => f['name'] == 'searchBeneficiary');
    final dart = openButton(search(jsonDecode(jsonEncode(sampleFlows))))!;
    final json = openButton(search(jsonDecode(
        File('assets/configs/json/REGISTRATION.json').readAsStringSync())))!;
    expect(dart['disabled'], json['disabled']);
    final rules = (dart['disabled'] as Map)['@condition'] as List;
    expect((rules.last as Map)['when'], contains('isCaregiverConsentMissing'));
  });

  testWidgets(
      'a head with no e-token gets one next to the picked ID, and it is marked used',
      (tester) async {
    final context = await pumpApp(tester);
    final result = await submitRevisit(tester, context);

    expect(result['haltActionChain'], isNot(true));
    final token = result['latestBeneficiaryId'] as String;
    expect(token, startsWith('${_prefix}_raw'));
    final saved = savedIdentifiers(result);
    expect(saved, [
      {'identifierType': 'UNIQUE_BENEFICIARY_ID', 'identifierId': token},
      {'identifierType': 'VOTER_ID', 'identifierId': 'V123'},
    ]);

    final rawId =
        pool.rows.keys.singleWhere((id) => composed(id) == token);
    final head = IndividualModel(
        clientReferenceId: 'head-1',
        tenantId: tenant,
        identifiers: [
          for (final e in saved)
            IdentifierModel(
                clientReferenceId: 'id-${e['identifierType']}',
                individualClientReferenceId: 'head-1',
                identifierType: e['identifierType'] as String?,
                identifierId: e['identifierId'] as String?),
        ]);
    await tester.runAsync(() => UpdateIdentifierStatusExecutor().execute(
            ActionConfig(
                action: 'UPDATE_IDENTIFIER_STATUS',
                actionType: 'UPDATE_IDENTIFIER_STATUS',
                properties: {'identifierType': 'UNIQUE_BENEFICIARY_ID'}),
            context, {
          'entities': [head]
        }));
    expect(pool.rows[rawId]!.status, IdStatus.assigned.toValue());
  });

  testWidgets('a DEFAULT placeholder in the form is replaced by an e-token',
      (tester) async {
    final context = await pumpApp(tester);
    final result = await submitRevisit(tester, context,
        identifiers: 'DEFAULT,7c7f6a0e-uuid',
        identificationType: 'NATIONAL_ID',
        identificationNumber: 'N1');

    final saved = savedIdentifiers(result);
    expect(saved.map((e) => e['identifierType']),
        ['UNIQUE_BENEFICIARY_ID', 'NATIONAL_ID']);
    expect(saved.first['identifierId'], startsWith('${_prefix}_raw'));
  });

  testWidgets('a head that already has an e-token keeps it; no ID is taken',
      (tester) async {
    final context = await pumpApp(tester);
    final result = await submitRevisit(tester, context,
        identifiers: 'UNIQUE_BENEFICIARY_ID, 0042_old7',
        identificationType: 'PASSPORT',
        identificationNumber: 'P9');

    expect(result['haltActionChain'], isNot(true));
    expect(result['latestBeneficiaryId'], '0042_old7');
    expect(savedIdentifiers(result), [
      {'identifierType': 'UNIQUE_BENEFICIARY_ID', 'identifierId': '0042_old7'},
      {'identifierType': 'PASSPORT', 'identifierId': 'P9'},
    ]);
    expect(anyReserved(), isFalse);
  });

  testWidgets('with no ID on the phone the save is refused', (tester) async {
    final context = await pumpApp(tester);
    pool.rows.clear();
    final result = await submitRevisit(tester, context);

    expect(result['haltActionChain'], isTrue);
    expect(result['beneficiaryIdError'], 'BENEFICIARY_IDS_DOWNLOAD_REQUIRED');
    await tester.pump();
    expect(find.text('BENEFICIARY_IDS_DOWNLOAD_REQUIRED'), findsOneWidget);
  });

  testWidgets('a Distributor cannot save a head without an e-token',
      (tester) async {
    final context = await pumpApp(tester, role: RolesType.distributor);
    final result = await submitRevisit(tester, context);

    expect(result['haltActionChain'], isTrue);
    expect(result['beneficiaryIdError'], 'BENEFICIARY_IDS_REGISTRAR_ONLY');
    expect(anyReserved(), isFalse);
    await tester.pump();
  });

  testWidgets('a Distributor still saves a head that already has an e-token',
      (tester) async {
    final context = await pumpApp(tester, role: RolesType.distributor);
    final result = await submitRevisit(tester, context,
        identifiers: 'UNIQUE_BENEFICIARY_ID,0042_old7');

    expect(result['haltActionChain'], isNot(true));
    expect(savedIdentifiers(result).first,
        {'identifierType': 'UNIQUE_BENEFICIARY_ID', 'identifierId': '0042_old7'});
  });
}
