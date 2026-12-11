import 'dart:async';
import 'dart:convert';

import 'package:digit_data_model/data_model.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/data/local_store/app_shared_preferences.dart';
import 'package:health_campaign_field_worker_app/data/local_store/secure_store/secure_store.dart';
import 'package:health_campaign_field_worker_app/data/repositories/remote/mdms.dart';
import 'package:health_campaign_field_worker_app/models/app_config/app_config_model.dart';
import 'package:health_campaign_field_worker_app/utils/environment_config.dart';
import 'package:health_campaign_field_worker_app/utils/project_config_refresh.dart';
import 'package:isar/isar.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockMdms extends Mock implements MdmsRepository {}

class _MockStore extends Mock implements LocalSecureStore {}

class _MockIsar extends Mock implements Isar {}

class _FakeIsar extends Fake implements Isar {}

Map<String, dynamic> _formConfig(String name, {String schemaCode = 'common-masters.GenderType'}) => {
      'name': name,
      'flows': [
        {
          'screenType': 'FORM',
          'pages': [
            {
              // Typed as decoded JSON is.
              'properties': [
                <String, dynamic>{'fieldName': 'gender', 'schemaCode': schemaCode},
                <String, dynamic>{'fieldName': 'note'},
              ],
            },
          ],
        },
        {'screenType': 'TEMPLATE', 'pages': []},
      ],
    };

ProjectType _projectType(String id, List<int> cycleIds) => ProjectType(
      id: id,
      code: id,
      name: id,
      group: 'g',
      beneficiaryType: 'INDIVIDUAL',
      cycles: [for (final c in cycleIds) Cycle(id: c)],
    );

final _project = ProjectModel(id: 'p1', name: 'P1', referenceID: 'camp-1', projectTypeId: 'pt-a');

void main() {
  setUpAll(() async {
    registerFallbackValue(<String, dynamic>{});
    registerFallbackValue(const ProjectTypePrimaryWrapper());
    registerFallbackValue(_FakeIsar());
    // No .env in tests: the fallback values are used.
    await envConfig.initialize();
  });

  group('configRefreshDue', () {
    test('an update or a downgrade is due', () {
      expect(configRefreshDue(firstLaunch: false, lastRunBuild: '2.2.113+113', currentBuild: '2.2.114+114'), isTrue);
      expect(configRefreshDue(firstLaunch: false, lastRunBuild: '2.2.114+114', currentBuild: '2.2.113+113'), isTrue);
    });

    test('the same build is not due', () {
      expect(configRefreshDue(firstLaunch: false, lastRunBuild: '2.2.114+114', currentBuild: '2.2.114+114'), isFalse);
    });

    test('a first launch is not due: its login downloads everything', () {
      expect(configRefreshDue(firstLaunch: true, lastRunBuild: null, currentBuild: '2.2.114+114'), isFalse);
    });

    test('an update from a build without this check is due', () {
      expect(configRefreshDue(firstLaunch: false, lastRunBuild: null, currentBuild: '2.2.114+114'), isTrue);
    });
  });

  group('campaignIdFor', () {
    test('uses the project reference, or the .env campaign for SMC-RI and ORS-Zinc', () {
      final ri = ProjectModel(id: 'p', name: 'p', referenceID: 'camp', projectType: 'SMC-RI');
      final ors = ProjectModel(id: 'p', name: 'p', referenceID: 'camp', projectType: 'ORS-Zinc');
      expect(campaignIdFor(_project, smcRiCampaignId: 'ri', orsZincCampaignId: 'ors'), 'camp-1');
      expect(campaignIdFor(ri, smcRiCampaignId: 'ri', orsZincCampaignId: 'ors'), 'ri');
      expect(campaignIdFor(ors, smcRiCampaignId: 'ri', orsZincCampaignId: 'ors'), 'ors');
      expect(campaignIdFor(ri, smcRiCampaignId: '', orsZincCampaignId: ''), 'camp');
    });
  });

  group('enrichWithEnums', () {
    test('fills FORM properties that name a master, and nothing else', () async {
      final config = _formConfig('REGISTRATION');
      List<MdmsModuleDetailModel>? asked;
      await enrichWithEnums(config, (modules) async {
        asked = modules;
        return {
          'common-masters': {
            'GenderType': [
              {'code': 'MALE', 'name': 'Male'},
              {'code': 'FEMALE'},
            ],
          },
        };
      });
      final props = config['flows'][0]['pages'][0]['properties'] as List;
      expect(props[0]['enums'], [
        {'code': 'MALE', 'name': 'Male'},
        {'code': 'FEMALE', 'name': 'FEMALE'},
      ]);
      expect(props[1].containsKey('enums'), isFalse);
      expect(asked!.single.moduleName, 'common-masters');
    });

    test('makes no call when no property names a master', () async {
      var calls = 0;
      await enrichWithEnums(_formConfig('X', schemaCode: ''), (_) async {
        calls++;
        return {};
      });
      expect(calls, 0);
    });

    test('a failed master fetch fails the enrichment', () {
      expect(
        enrichWithEnums(_formConfig('X'), (_) async => throw Exception('offline')),
        throwsException,
      );
    });
  });

  group('storeFormConfigs', () {
    test('puts configs by name in one write and keeps the others', () async {
      SharedPreferences.setMockInitialValues({
        appConfigSchemasKey: jsonEncode({
          'REGISTRATION': {'data': {'name': 'REGISTRATION', 'v': 1}},
          'STOCK': {'data': {'name': 'STOCK', 'v': 1}},
        }),
      });
      await storeFormConfigs([
        {'name': 'REGISTRATION', 'v': 2},
        {'name': 'COMPLAINTS', 'v': 2},
      ]);
      final prefs = await SharedPreferences.getInstance();
      final schemas = jsonDecode(prefs.getString(appConfigSchemasKey)!) as Map;
      expect(schemas['REGISTRATION']['data']['v'], 2);
      expect(schemas['COMPLAINTS']['data']['v'], 2);
      expect(schemas['STOCK']['data']['v'], 1);
    });
  });

  group('projectTypeFor / withCyclesSorted', () {
    test('matches the additional-details type first, then projectTypeId', () {
      final types = [_projectType('pt-a', []), _projectType('pt-b', [])];
      expect(projectTypeFor(_project, types)?.id, 'pt-a');
      final withAdditional = ProjectModel(
        id: 'p',
        name: 'p',
        projectTypeId: 'pt-a',
        additionalDetails: ProjectAdditionalDetails(projectType: ProjectTypeModel(id: 'pt-b')),
      );
      expect(projectTypeFor(withAdditional, types)?.id, 'pt-b');
      expect(projectTypeFor(_project, null), isNull);
    });

    test('sorts cycles by id', () {
      expect(withCyclesSorted(_projectType('pt-a', [3, 1, 2]))!.cycles!.map((c) => c.id), [1, 2, 3]);
      expect(withCyclesSorted(null), isNull);
    });
  });

  group('ProjectConfigRefresher.refreshIfPending', () {
    late _MockMdms mdms;
    late _MockStore store;
    late bool online;
    late DateTime clock;
    late ProjectConfigRefresher refresher;
    final oldSchemas = jsonEncode({
      'REGISTRATION': {'data': {'name': 'REGISTRATION', 'old': true}},
    });
    final types = ProjectTypePrimaryWrapper(
      projectTypeWrapper: ProjectTypesSecondaryModel(projectTypes: [_projectType('pt-a', [2, 1])]),
    );

    // The FormConfig search returns [configs]; an enum search returns the
    // gender master, or throws when [enumFails].
    void answerMdms(List<Map<String, dynamic>> configs, {bool enumFails = false}) {
      when(() => mdms.searchMDMS(any(), any())).thenAnswer((call) async {
        final body = call.positionalArguments[1].toString();
        if (body.contains('HCM-ADMIN-CONSOLE')) {
          return {
            'HCM-ADMIN-CONSOLE': {'FormConfig': configs},
          };
        }
        if (enumFails) throw Exception('enum fetch failed');
        return {
          'common-masters': {
            'GenderType': [
              {'code': 'MALE'},
            ],
          },
        };
      });
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({
        appConfigSchemasKey: oldSchemas,
        AppSharedPreferences.configRefreshPendingKey: true,
      });
      await AppSharedPreferences().init();
      mdms = _MockMdms();
      store = _MockStore();
      online = true;
      when(() => store.selectedProject).thenAnswer((_) async => _project);
      when(() => store.isProjectSetUpComplete(any())).thenAnswer((_) async => true);
      when(() => store.setSelectedProjectType(any())).thenAnswer((_) async {});
      when(() => store.setAllProjectTypes(any())).thenAnswer((_) async {});
      // This phone's login stored the list of all project types.
      when(() => store.getAllProjectTypes).thenAnswer((_) async => [_projectType('pt-a', [])]);
      clock = DateTime(2026, 12, 8, 10);
      when(() => mdms.searchProjectType(any(), any())).thenAnswer((_) async => types);
      when(() => mdms.writeToProjectTypeDB(any(), any())).thenAnswer((_) async {});
      answerMdms([_formConfig('REGISTRATION'), _formConfig('STOCK')]);
      refresher = ProjectConfigRefresher(
        mdmsRepository: mdms,
        isar: _MockIsar(),
        localSecureStore: store,
        isOnline: () async => online,
        now: () => clock,
      );
    });

    Future<String?> cachedSchemas() async => (await SharedPreferences.getInstance()).getString(appConfigSchemasKey);

    test('refreshes configs and project types, then clears the flag', () async {
      expect(await refresher.refreshIfPending(), isTrue);

      final schemas = jsonDecode((await cachedSchemas())!) as Map;
      expect(schemas.keys, containsAll(['REGISTRATION', 'STOCK']));
      expect(schemas['REGISTRATION']['data']['old'], isNull);
      expect(schemas['REGISTRATION']['data']['flows'][0]['pages'][0]['properties'][0]['enums'], [
        {'code': 'MALE', 'name': 'MALE'},
      ]);
      verify(() => mdms.writeToProjectTypeDB(types, any())).called(1);
      final selected = verify(() => store.setSelectedProjectType(captureAny())).captured.single as ProjectType;
      expect(selected.cycles!.map((c) => c.id), [1, 2]);
      verify(() => store.setAllProjectTypes(types.projectTypeWrapper!.projectTypes)).called(1);
      expect(AppSharedPreferences().configRefreshPending, isFalse);
    });

    test('asks MDMS for the saved project\'s campaign', () async {
      await refresher.refreshIfPending();
      final bodies = verify(() => mdms.searchMDMS(any(), captureAny())).captured.map((b) => b.toString());
      expect(bodies.where((b) => b.contains("@.project=='camp-1'")), hasLength(1));
    });

    test('does nothing when no refresh is pending', () async {
      await AppSharedPreferences().setConfigRefreshPending(false);
      expect(await refresher.refreshIfPending(), isFalse);
      verifyZeroInteractions(mdms);
    });

    test('waits while logged out, and keeps the flag', () async {
      when(() => store.selectedProject).thenAnswer((_) async => null);
      expect(await refresher.refreshIfPending(), isFalse);
      verifyZeroInteractions(mdms);
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('leaves a project that is still being set up to login', () async {
      when(() => store.isProjectSetUpComplete(any())).thenAnswer((_) async => false);
      expect(await refresher.refreshIfPending(), isFalse);
      verifyZeroInteractions(mdms);
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('offline: keeps the old configs and the flag', () async {
      online = false;
      expect(await refresher.refreshIfPending(), isFalse);
      verifyZeroInteractions(mdms);
      expect(await cachedSchemas(), oldSchemas);
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('a failed config fetch keeps the old configs and the flag', () async {
      when(() => mdms.searchMDMS(any(), any())).thenThrow(Exception('timeout'));
      expect(await refresher.refreshIfPending(), isFalse);
      expect(await cachedSchemas(), oldSchemas);
      verifyNever(() => mdms.writeToProjectTypeDB(any(), any()));
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('an enum fetch failing halfway writes no config at all', () async {
      answerMdms([_formConfig('REGISTRATION', schemaCode: ''), _formConfig('STOCK')], enumFails: true);
      expect(await refresher.refreshIfPending(), isFalse);
      expect(await cachedSchemas(), oldSchemas, reason: 'REGISTRATION needed no enums but must not be written alone');
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('a failed project type fetch writes no config either', () async {
      when(() => mdms.searchProjectType(any(), any())).thenThrow(Exception('timeout'));
      expect(await refresher.refreshIfPending(), isFalse);
      expect(await cachedSchemas(), oldSchemas);
      verifyNever(() => store.setSelectedProjectType(any()));
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('a retry after a failure succeeds', () async {
      online = false;
      await refresher.refreshIfPending();
      online = true;
      expect(await refresher.refreshIfPending(), isTrue);
      expect(AppSharedPreferences().configRefreshPending, isFalse);
    });

    test("an answer without the project's type writes nothing and keeps the flag", () async {
      when(() => mdms.searchProjectType(any(), any())).thenAnswer(
        (_) async => const ProjectTypePrimaryWrapper(),
      );
      expect(await refresher.refreshIfPending(), isFalse);
      expect(await cachedSchemas(), oldSchemas);
      verifyNever(() => store.setSelectedProjectType(any()));
      verifyNever(() => store.setAllProjectTypes(any()));
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('leaves the list of all project types alone where login never stored it', () async {
      when(() => store.getAllProjectTypes).thenAnswer((_) async => null);
      expect(await refresher.refreshIfPending(), isTrue);
      verifyNever(() => store.setAllProjectTypes(any()));
      verify(() => store.setSelectedProjectType(any())).called(1);
    });

    test('a logout during the fetch writes nothing', () async {
      var reads = 0;
      when(() => store.selectedProject).thenAnswer((_) async => reads++ == 0 ? _project : null);
      expect(await refresher.refreshIfPending(), isFalse);
      expect(await cachedSchemas(), oldSchemas);
      verifyNever(() => store.setSelectedProjectType(any()));
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('after a failed online attempt, waits ${ProjectConfigRefresher.retryAfter.inMinutes} minutes', () async {
      when(() => mdms.searchMDMS(any(), any())).thenThrow(Exception('timeout'));
      await refresher.refreshIfPending();
      clearInteractions(mdms);

      clock = clock.add(const Duration(minutes: 14));
      expect(await refresher.refreshIfPending(), isFalse);
      verifyZeroInteractions(mdms);

      answerMdms([_formConfig('REGISTRATION')]);
      clock = clock.add(const Duration(minutes: 2));
      expect(await refresher.refreshIfPending(), isTrue);
    });

    test('a dropped connection (no answer) tries again after 1 minute, not 15', () async {
      when(() => mdms.searchMDMS(any(), any())).thenThrow(
        DioException(requestOptions: RequestOptions(path: '/mdms'), type: DioExceptionType.connectionError),
      );
      await refresher.refreshIfPending();
      clearInteractions(mdms);

      clock = clock.add(const Duration(seconds: 30));
      expect(await refresher.refreshIfPending(), isFalse);
      verifyZeroInteractions(mdms);

      answerMdms([_formConfig('REGISTRATION')]);
      clock = clock.add(const Duration(seconds: 31));
      expect(await refresher.refreshIfPending(), isTrue);
    });

    test('a timeout counts as a dropped connection too', () {
      expect(ProjectConfigRefresher.retryDelayAfter(TimeoutException('slow')),
          ProjectConfigRefresher.connectionRetryAfter);
    });

    test('a server error answer still waits 15 minutes', () {
      final serverError = DioException(
        requestOptions: RequestOptions(path: '/mdms'),
        response: Response(requestOptions: RequestOptions(path: '/mdms'), statusCode: 500),
        type: DioExceptionType.badResponse,
      );
      expect(ProjectConfigRefresher.retryDelayAfter(serverError), ProjectConfigRefresher.retryAfter);
      expect(ProjectConfigRefresher.retryDelayAfter(StateError('no project type')), ProjectConfigRefresher.retryAfter);
    });

    test('an empty FormConfig answer keeps the old configs and the flag', () async {
      answerMdms([]);
      expect(await refresher.refreshIfPending(), isFalse);
      expect(await cachedSchemas(), oldSchemas);
      verifyNever(() => store.setSelectedProjectType(any()));
      expect(AppSharedPreferences().configRefreshPending, isTrue);
    });

    test('an empty answer is fine when the phone had no flow configs either', () async {
      SharedPreferences.setMockInitialValues({AppSharedPreferences.configRefreshPendingKey: true});
      await AppSharedPreferences().init();
      answerMdms([]);
      expect(await refresher.refreshIfPending(), isTrue);
      expect(AppSharedPreferences().configRefreshPending, isFalse);
    });

    test('being offline does not start the wait', () async {
      online = false;
      await refresher.refreshIfPending();
      online = true;
      expect(await refresher.refreshIfPending(), isTrue);
    });

    test('calls made while one runs share it', () async {
      final results = await Future.wait([refresher.refreshIfPending(), refresher.refreshIfPending()]);
      expect(results, [isTrue, isTrue]);
      verify(() => mdms.searchProjectType(any(), any())).called(1);
    });
  });
}
