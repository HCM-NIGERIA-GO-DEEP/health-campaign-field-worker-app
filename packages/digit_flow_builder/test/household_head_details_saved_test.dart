import 'package:digit_crud_bloc/bloc/crud_bloc.dart';
import 'package:digit_crud_bloc/service/crud_service.dart';
import 'package:digit_crud_bloc/utils/utils.dart';
import 'package:digit_data_converter/utils/utils.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart';
import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/executors/crud_executor.dart';
import 'package:digit_flow_builder/data/digit_crud_service.dart';
import 'package:digit_flow_builder/data/digit_data_converter.dart';
import 'package:digit_flow_builder/utils/household_head_details.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records what CREATE_EVENT and UPDATE_EVENT hand to the repositories.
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

/// The household record must carry its head's details, and an edit must keep
/// them right (Liberia CR 2026-11-27; SL QA 2026-12-02: "mobile number is not
/// passing in the household and task").
///
/// CREATE_EVENT and UPDATE_EVENT copy them from the head's Individual in the
/// same save: headName, headMobileNumber, headGender,
/// headIndividualClientReferenceId. They are read from the record that is
/// being saved, so they cannot disagree with it, whichever form or config
/// built the records.
///
/// A task saved together with the head (the closed-household tasks) carries
/// the head's mobile number under the same key the delivery task uses.
void main() {
  late _Capture service;

  setUpAll(() {
    initializeMappers();
    DataConverterSingleton()
        .setData(dynamicEntityModelListener: EntityModelJsonMapper());
  });

  setUp(() {
    service = _Capture();
    CrudBlocSingleton().setData(
      crudService: service,
      dynamicEntityModelListener: EntityModelMapMapper(),
    );
  });

  HouseholdModel household([List<AdditionalField> fields = const []]) =>
      HouseholdModel(
        clientReferenceId: 'household',
        id: 'server-household',
        tenantId: 'sl',
        rowVersion: 1,
        memberCount: 3,
        additionalFields: HouseholdAdditionalFields(version: 1, fields: fields),
      );

  IndividualModel individual({
    String ref = 'head',
    String given = 'Given',
    String? family = 'Family',
    String? mobile = '0770000001',
    Gender? gender = Gender.female,
    Map<String, String>? ids,
  }) =>
      IndividualModel(
        identifiers: ids == null
            ? null
            : [
                for (final id in ids.entries)
                  IdentifierModel(
                    clientReferenceId: 'identifier-${id.key}',
                    individualClientReferenceId: ref,
                    identifierType: id.key,
                    identifierId: id.value,
                  ),
              ],
        clientReferenceId: ref,
        id: 'server-$ref',
        tenantId: 'sl',
        rowVersion: 1,
        mobileNumber: mobile,
        gender: gender,
        name: NameModel(
          individualClientReferenceId: ref,
          givenName: given,
          familyName: family,
        ),
      );

  HouseholdMemberModel member({
    String individualRef = 'head',
    String householdRef = 'household',
    required bool head,
  }) =>
      HouseholdMemberModel(
        clientReferenceId: 'member-$individualRef',
        tenantId: 'sl',
        rowVersion: 1,
        householdClientReferenceId: householdRef,
        individualClientReferenceId: individualRef,
        isHeadOfHousehold: head,
      );

  TaskModel task([
    List<AdditionalField> fields = const [
      AdditionalField('headName', 'Given Family'),
      AdditionalField('householdClientReferenceId', 'household'),
    ],
  ]) =>
      TaskModel(
        clientReferenceId: 'task',
        id: 'server-task',
        tenantId: 'sl',
        rowVersion: 1,
        status: 'CLOSED_HOUSEHOLD',
        additionalFields: TaskAdditionalFields(version: 1, fields: fields),
      );

  Map<String, dynamic> fieldsOf(EntityModel model) => {
        for (final f
            in ((model.toMap()['additionalFields'] as Map?)?['fields'] as List?) ??
                const [])
          (f as Map)['key'] as String: f['value'],
      };

  List<String> keysOf(EntityModel model) => [
        for (final f
            in ((model.toMap()['additionalFields'] as Map?)?['fields'] as List?) ??
                const [])
          (f as Map)['key'] as String,
      ];

  Future<BuildContext> pumpContext(WidgetTester tester) async {
    late BuildContext context;
    final bloc = await tester.runAsync(() async => CrudBloc(service: service));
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

  ActionConfig action(String type, [Map<String, dynamic> properties = const {}]) =>
      ActionConfig.fromJson({'actionType': type, 'properties': properties});

  Future<List<EntityModel>> create(
    WidgetTester tester,
    List<EntityModel> entities, [
    Map<String, dynamic> properties = const {},
  ]) async {
    final context = await pumpContext(tester);
    await tester.runAsync(() async {
      await CrudExecutor().execute(
          action('CREATE_EVENT', properties), context, {'entities': entities});
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    return service.created;
  }

  Future<List<EntityModel>> update(
    WidgetTester tester,
    List<EntityModel> entities, {
    List<EntityModel> existing = const [],
    Map<String, dynamic> properties = const {},
    Map<String, dynamic> extra = const {},
  }) async {
    final context = await pumpContext(tester);
    await tester.runAsync(() => UpdateExecutor().execute(
          action('UPDATE_EVENT', properties),
          context,
          {'entities': entities, 'existingModels': existing, ...extra},
        ));
    return service.updated;
  }

  const headDetails = {
    'headName': 'Given Family',
    'headMobileNumber': '0770000001',
    'headGender': 'FEMALE',
    'headIndividualClientReferenceId': 'head',
  };

  group('CREATE_EVENT', () {
    testWidgets('a new household carries its head\'s details', (tester) async {
      final saved = await create(tester, [
        household(const [AdditionalField('childrenCount', 2)]),
        individual(),
        member(head: true),
      ]);

      final record = saved.whereType<HouseholdModel>().single;
      expect(fieldsOf(record), {'childrenCount': 2, ...headDetails});
      expect(record.clientReferenceId, 'household');
      expect(record.id, 'server-household');
      expect(record.memberCount, 3);
      expect(saved, hasLength(3), reason: 'the other records are still saved');
      expect(saved.whereType<IndividualModel>().single.mobileNumber,
          '0770000001');
    });

    testWidgets('a head without phone or gender gets no empty field',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(mobile: null, gender: null, family: null),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), {
        'headName': 'Given',
        'headIndividualClientReferenceId': 'head',
      });
    });

    testWidgets('spaces around the phone are not copied', (tester) async {
      final saved = await create(tester, [
        household(),
        individual(mobile: ' 0770000001 '),
        task(),
      ]);

      expect(
          fieldsOf(saved.whereType<HouseholdModel>().single)['headMobileNumber'],
          '0770000001');
      expect(fieldsOf(saved.whereType<TaskModel>().single)['headMobileNumber'],
          '0770000001');
    });

    testWidgets('a household saved without its head is left as it is',
        (tester) async {
      final record = household(const [AdditionalField('childrenCount', 2)]);
      final saved = await create(tester, [record]);

      expect(saved.single, same(record));
    });

    testWidgets('a member who is not the head is not copied', (tester) async {
      final saved = await create(tester, [
        household(const [AdditionalField('childrenCount', 2)]),
        individual(ref: 'child'),
        member(individualRef: 'child', head: false),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single),
          {'childrenCount': 2});
    });

    testWidgets('another person\'s member record does not stop the copy',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(),
        member(head: true),
        member(individualRef: 'child', head: false),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), headDetails);
    });

    testWidgets('the head of another household is not copied', (tester) async {
      final saved = await create(tester, [
        household(),
        individual(),
        member(householdRef: 'another-household', head: true),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), isEmpty);
    });

    testWidgets('two individuals in one save: nothing is guessed',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(),
        individual(ref: 'second'),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), isEmpty);
    });

    testWidgets('an individual left out by the entity filter is not used',
        (tester) async {
      final saved = await create(
        tester,
        [household(), individual()],
        {'entity': 'HouseholdModel'},
      );

      expect(fieldsOf(saved.single), isEmpty);
    });
  });

  test('a batch that is already right is returned as it is', () {
    final batch = <EntityModel>[
      household(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('headMobileNumber', '0770000001'),
        AdditionalField('headGender', 'FEMALE'),
        AdditionalField('headIndividualClientReferenceId', 'head'),
      ]),
      individual(),
    ];

    expect(withHouseholdHeadDetails(batch), same(batch));
  });

  group('UPDATE_EVENT', () {
    testWidgets('an edit of the head replaces the old details on the household',
        (tester) async {
      final stored = household(const [
        AdditionalField('headName', 'Old Name'),
        AdditionalField('childrenCount', 2),
        AdditionalField('headMobileNumber', '0770000009'),
        AdditionalField('headGender', 'MALE'),
        AdditionalField('headIndividualClientReferenceId', 'head'),
      ]);
      final saved = await update(
        tester,
        [stored, individual()],
        existing: [stored, individual(given: 'Old', family: 'Name')],
      );

      final record = saved.whereType<HouseholdModel>().single;
      expect(fieldsOf(record), {'childrenCount': 2, ...headDetails});
      expect(keysOf(record), [
        'headName',
        'childrenCount',
        'headMobileNumber',
        'headGender',
        'headIndividualClientReferenceId',
      ], reason: 'a changed value stays where it was');
      expect(record.id, 'server-household');
    });

    testWidgets('a household registered before this change gets the details',
        (tester) async {
      final stored = household(const [AdditionalField('childrenCount', 2)]);
      final saved = await update(
        tester,
        [stored, individual()],
        existing: [stored, individual()],
      );

      expect(fieldsOf(saved.whereType<HouseholdModel>().single),
          {'childrenCount': 2, ...headDetails});
    });

    testWidgets('a phone removed from the head is removed from the household',
        (tester) async {
      final stored = household(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('headMobileNumber', '0770000001'),
        AdditionalField('headGender', 'FEMALE'),
        AdditionalField('headIndividualClientReferenceId', 'head'),
      ]);
      final saved = await update(
        tester,
        [stored, individual(mobile: null)],
        existing: [stored, individual()],
      );

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), {
        'headName': 'Given Family',
        'headGender': 'FEMALE',
        'headIndividualClientReferenceId': 'head',
      });
    });

    testWidgets('nothing changed: the household is not written again',
        (tester) async {
      final stored = household(const [
        AdditionalField('childrenCount', 2),
        AdditionalField('headName', 'Given Family'),
        AdditionalField('headMobileNumber', '0770000001'),
        AdditionalField('headGender', 'FEMALE'),
        AdditionalField('headIndividualClientReferenceId', 'head'),
      ]);
      final saved = await update(
        tester,
        [stored, individual()],
        existing: [stored, individual()],
      );

      expect(saved, isEmpty);
    });

    testWidgets('the details follow a `modify` on the individual',
        (tester) async {
      final stored = household();
      final saved = await update(
        tester,
        [stored, individual()],
        existing: [stored, individual()],
        properties: {
          'modify': [
            {'key': 'IndividualModel.mobileNumber', 'value': '0880000002'},
          ],
        },
      );

      expect(saved.whereType<IndividualModel>().single.mobileNumber,
          '0880000002');
      expect(
          fieldsOf(saved.whereType<HouseholdModel>().single)['headMobileNumber'],
          '0880000002');
    });

    testWidgets('editing a child leaves the household alone', (tester) async {
      final stored = household(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('headIndividualClientReferenceId', 'head'),
      ]);
      final child = individual(ref: 'child', given: 'New child');
      final saved = await update(
        tester,
        [stored, child, member(individualRef: 'child', head: false)],
        existing: [
          stored,
          individual(ref: 'child', given: 'Child'),
          member(individualRef: 'child', head: false),
        ],
      );

      expect(saved.whereType<HouseholdModel>(), isEmpty);
      expect(saved.whereType<IndividualModel>().single.name?.givenName,
          'New child');
    });

    testWidgets('a household updated without its head keeps what it has',
        (tester) async {
      final stored = household(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('childrenCount', 2),
      ]);
      final saved = await update(
        tester,
        [stored, individual(given: 'Other')],
        existing: [stored],
        properties: {
          'entity': 'HouseholdModel',
          'modify': [
            {
              'key': 'HouseholdModel.additionalFields.fields.childrenCount',
              'value': 3,
            },
          ],
        },
      );

      expect(fieldsOf(saved.single),
          {'headName': 'Given Family', 'childrenCount': 3});
    });
  });

  group("the head's beneficiary id on the household", () {
    testWidgets('a head with an e-token: the e-token is copied',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {
          'DEFAULT': 'default-id',
          'NATIONAL_ID': 'national-id',
          'UNIQUE_BENEFICIARY_ID': '0042_token',
        }),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), {
        ...headDetails,
        'headBeneficiaryId': '0042_token',
        // One field per id.
        'headIdentifier_DEFAULT': 'default-id',
        'headIdentifier_NATIONAL_ID': 'national-id',
        'headIdentifier_UNIQUE_BENEFICIARY_ID': '0042_token',
      });
    });

    testWidgets('the id fields are added in type order, whatever the order '
        'on the head', (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {
          'UNIQUE_BENEFICIARY_ID': '0042_token',
          'DEFAULT': 'default-id',
        }),
      ]);

      expect(
          keysOf(saved.whereType<HouseholdModel>().single)
              .where((key) => key.startsWith('headIdentifier_')),
          ['headIdentifier_DEFAULT', 'headIdentifier_UNIQUE_BENEFICIARY_ID']);
    });

    testWidgets('two ids of one type share the field', (tester) async {
      final head = individual().copyWith(identifiers: [
        for (final id in ['voter-2', 'voter-1'])
          IdentifierModel(
            clientReferenceId: 'identifier-$id',
            individualClientReferenceId: 'head',
            identifierType: 'VOTER_ID',
            identifierId: id,
          ),
      ]);
      final saved = await create(tester, [household(), head]);

      expect(
          fieldsOf(saved.whereType<HouseholdModel>().single)[
              'headIdentifier_VOTER_ID'],
          'voter-1, voter-2');
    });

    testWidgets('an id without a type or a value is left out', (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {
          'DEFAULT': 'default-id',
          'NATIONAL_ID': ' ',
          '': 'no-type',
        }),
      ]);

      final fields = fieldsOf(saved.whereType<HouseholdModel>().single);
      expect(fields.keys.where((key) => key.startsWith('headIdentifier_')),
          ['headIdentifier_DEFAULT']);
      expect(fields['headIdentifier_DEFAULT'], 'default-id');
    });

    testWidgets('a head with a default id only: the default id is copied',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {'DEFAULT': 'default-id'}),
      ]);

      final fields = fieldsOf(saved.whereType<HouseholdModel>().single);
      expect(fields['headBeneficiaryId'], 'default-id');
      expect(fields.containsKey('identifiers'), isFalse,
          reason: 'the edit form reads `identifiers` as an e-token');
    });

    testWidgets(
        'a national id gets its own field, and is never used as the '
        'beneficiary id', (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {'NATIONAL_ID': 'national-id'}),
      ]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), {
        ...headDetails,
        'headIdentifier_NATIONAL_ID': 'national-id',
      });
    });

    testWidgets('a head with no ids adds neither field', (tester) async {
      final saved = await create(tester, [household(), individual()]);

      expect(fieldsOf(saved.whereType<HouseholdModel>().single), headDetails);
    });

    testWidgets('an empty e-token falls back to the default id',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {
          'UNIQUE_BENEFICIARY_ID': ' ',
          'DEFAULT': 'default-id',
        }),
      ]);

      expect(
          fieldsOf(saved.whereType<HouseholdModel>().single)[
              'headBeneficiaryId'],
          'default-id');
    });

    testWidgets('an e-token given on a revisit replaces the default id',
        (tester) async {
      final stored = household(const [
        AdditionalField('headBeneficiaryId', 'default-id'),
        AdditionalField('childrenCount', 2),
      ]);
      final saved = await update(
        tester,
        [
          stored,
          individual(ids: const {
            'DEFAULT': 'default-id',
            'UNIQUE_BENEFICIARY_ID': '0042_token',
          }),
        ],
        existing: [
          stored,
          individual(ids: const {'DEFAULT': 'default-id'}),
        ],
      );

      final record = saved.whereType<HouseholdModel>().single;
      expect(fieldsOf(record)['headBeneficiaryId'], '0042_token');
      expect(keysOf(record).first, 'headBeneficiaryId',
          reason: 'a changed value stays where it was');
    });

    testWidgets('a save that carries no identifiers keeps the stored id',
        (tester) async {
      final stored = household(const [
        AdditionalField('headBeneficiaryId', '0042_token'),
      ]);
      final saved = await update(
        tester,
        [stored, individual(given: 'New')],
        existing: [stored, individual()],
      );

      expect(
          fieldsOf(saved.whereType<HouseholdModel>().single)[
              'headBeneficiaryId'],
          '0042_token');
    });

    testWidgets('a save that carries no identifiers keeps the stored id fields',
        (tester) async {
      final stored = household(const [
        AdditionalField('headIdentifier_NATIONAL_ID', 'national-id'),
      ]);
      final saved = await update(
        tester,
        [stored, individual(given: 'New')],
        existing: [stored, individual()],
      );

      expect(
          fieldsOf(saved.whereType<HouseholdModel>().single)[
              'headIdentifier_NATIONAL_ID'],
          'national-id');
    });

    testWidgets('an id the head no longer has loses its field', (tester) async {
      final stored = household(const [
        AdditionalField('headIdentifier_DEFAULT', 'default-id'),
        AdditionalField('childrenCount', 2),
        AdditionalField('headIdentifier_NATIONAL_ID', 'old-national-id'),
      ]);
      final saved = await update(
        tester,
        [
          stored,
          individual(ids: const {
            'UNIQUE_BENEFICIARY_ID': '0042_token',
            'NATIONAL_ID': 'new-national-id',
          }),
        ],
        existing: [
          stored,
          individual(ids: const {
            'DEFAULT': 'default-id',
            'NATIONAL_ID': 'old-national-id',
          }),
        ],
      );

      final record = saved.whereType<HouseholdModel>().single;
      final fields = fieldsOf(record);
      expect(fields.containsKey('headIdentifier_DEFAULT'), isFalse);
      expect(fields['headIdentifier_NATIONAL_ID'], 'new-national-id');
      expect(fields['headIdentifier_UNIQUE_BENEFICIARY_ID'], '0042_token');
      expect(fields['childrenCount'], 2);
      expect(keysOf(record).take(2), ['childrenCount', 'headIdentifier_NATIONAL_ID'],
          reason: 'a changed value stays where it was');
    });

    group('a revisit that saves only the household (consent No)', () {
      const consentNo = {
        'source': 'existingModels',
        'entity': 'HouseholdModel',
        'modify': [
          {
            'key': 'HouseholdModel.additionalFields.fields.caregiverConsent',
            'value': 'FALSE',
          },
        ],
      };
      const ids = {
        'UNIQUE_BENEFICIARY_ID': '0042_token',
        'NATIONAL_ID': 'national-id',
      };

      testWidgets('the stored head’s details and ids are shown',
          (tester) async {
        final stored = household(const [AdditionalField('childrenCount', 2)]);
        final storedHead = individual(ids: ids);
        final saved = await update(
          tester,
          const [],
          existing: [stored, storedHead, member(head: true), task()],
          properties: consentNo,
        );

        expect(saved, hasLength(1), reason: 'the head and task are not saved');
        expect(fieldsOf(saved.single), {
          'childrenCount': 2,
          'caregiverConsent': 'FALSE',
          ...headDetails,
          'headBeneficiaryId': '0042_token',
          'headIdentifier_NATIONAL_ID': 'national-id',
          'headIdentifier_UNIQUE_BENEFICIARY_ID': '0042_token',
        });
      });

      testWidgets('a stored member who is not the head is not used',
          (tester) async {
        final stored = household();
        final saved = await update(
          tester,
          const [],
          existing: [
            stored,
            individual(ref: 'child', ids: ids),
            member(individualRef: 'child', head: false),
          ],
          properties: consentNo,
        );

        expect(fieldsOf(saved.single), {'caregiverConsent': 'FALSE'});
      });

      testWidgets('two stored individuals: nothing is guessed', (tester) async {
        final stored = household();
        final saved = await update(
          tester,
          const [],
          existing: [stored, individual(ids: ids), individual(ref: 'second')],
          properties: consentNo,
        );

        expect(fieldsOf(saved.single), {'caregiverConsent': 'FALSE'});
      });

      testWidgets(
          'without `source: existingModels` the stored rows are not read',
          (tester) async {
        final stored = household();
        final saved = await update(
          tester,
          [stored],
          existing: [stored, individual(ids: ids)],
          properties: {
            'entity': 'HouseholdModel',
            'modify': consentNo['modify'],
          },
        );

        expect(fieldsOf(saved.single), {'caregiverConsent': 'FALSE'});
      });
    });

    test('stored rows of another household are not used', () {
      final batch = <EntityModel>[household()];
      final other = HouseholdModel(
          clientReferenceId: 'another-household', tenantId: 'sl');

      expect(
        withHouseholdHeadDetails(batch, storedRecords: [other, individual()]),
        same(batch),
      );
    });

    test('a head in the save wins over the stored rows', () {
      final saved = withHouseholdHeadDetails(
        [household(), individual(given: 'Saved', family: null)],
        storedRecords: [household(), individual(given: 'Stored')],
      );

      expect(fieldsOf(saved.whereType<HouseholdModel>().single)['headName'],
          'Saved');
    });

    testWidgets('the task does not get the id', (tester) async {
      final saved = await create(tester, [
        household(),
        individual(ids: const {'DEFAULT': 'default-id'}),
        task(),
      ]);

      expect(
          fieldsOf(saved.whereType<TaskModel>().single)
              .containsKey('headBeneficiaryId'),
          isFalse);
    });
  });

  group('a task saved with the head', () {
    const taskFields = {
      'headName': 'Given Family',
      'householdClientReferenceId': 'household',
    };

    testWidgets("a closed-household task carries the head's mobile number",
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(),
        member(head: true),
        task(),
      ]);

      final record = saved.whereType<TaskModel>().single;
      expect(fieldsOf(record),
          {...taskFields, 'headMobileNumber': '0770000001'});
      expect(record.clientReferenceId, 'task');
      expect(record.id, 'server-task');
      expect(record.status, 'CLOSED_HOUSEHOLD');
      expect(fieldsOf(saved.whereType<HouseholdModel>().single), headDetails);
    });

    testWidgets('a head without a phone gives the task no empty field',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(mobile: null),
        task(),
      ]);

      expect(fieldsOf(saved.whereType<TaskModel>().single), taskFields);
    });

    testWidgets('a task without a head name gets the number too',
        (tester) async {
      final saved = await create(tester, [
        household(),
        individual(),
        task(const [AdditionalField('cycleIndex', '01')]),
      ]);

      expect(fieldsOf(saved.whereType<TaskModel>().single),
          {'cycleIndex': '01', 'headMobileNumber': '0770000001'});
    });

    testWidgets('a task with no additional fields gets the number',
        (tester) async {
      final bare = TaskModel(
          clientReferenceId: 'task', tenantId: 'sl', status: 'NOT_ADMINISTERED');
      final saved = await create(tester, [household(), individual(), bare]);

      final record = saved.whereType<TaskModel>().single;
      expect(fieldsOf(record), {'headMobileNumber': '0770000001'});
      expect(record.status, 'NOT_ADMINISTERED');
    });

    testWidgets('a task with no additional fields and a head without a phone '
        'is left as it is', (tester) async {
      final bare = TaskModel(
          clientReferenceId: 'task', tenantId: 'sl', status: 'NOT_ADMINISTERED');
      final saved =
          await create(tester, [household(), individual(mobile: null), bare]);

      expect(saved.whereType<TaskModel>().single, same(bare));
    });

    testWidgets('a task of another household is left as it is', (tester) async {
      final record = task(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('householdClientReferenceId', 'another-household'),
      ]);
      final saved = await create(tester, [household(), individual(), record]);

      expect(saved.whereType<TaskModel>().single, same(record));
    });

    testWidgets('a task saved without the head is left as it is',
        (tester) async {
      final record = task();
      final saved = await create(tester, [record]);

      expect(saved.single, same(record));
    });

    testWidgets('a member who is not the head gives the task nothing',
        (tester) async {
      final record = task();
      final saved = await create(tester, [
        household(),
        individual(ref: 'child'),
        member(individualRef: 'child', head: false),
        record,
      ]);

      expect(saved.whereType<TaskModel>().single, same(record));
    });

    testWidgets('an edit of the head replaces the old number on the task',
        (tester) async {
      final storedHousehold = household();
      final storedTask = task(const [
        AdditionalField('headMobileNumber', '0770000009'),
        AdditionalField('headName', 'Given Family'),
        AdditionalField('householdClientReferenceId', 'household'),
      ]);
      final saved = await update(
        tester,
        [storedHousehold, individual(), storedTask],
        existing: [storedHousehold, individual(mobile: '0770000009'), storedTask],
      );

      final record = saved.whereType<TaskModel>().single;
      expect(fieldsOf(record),
          {...taskFields, 'headMobileNumber': '0770000001'});
      expect(
        keysOf(record),
        ['headMobileNumber', 'headName', 'householdClientReferenceId'],
        reason: 'a changed value stays where it was',
      );
    });

    testWidgets('a phone removed from the head is removed from the task',
        (tester) async {
      final storedHousehold = household();
      final storedTask = task(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('householdClientReferenceId', 'household'),
        AdditionalField('headMobileNumber', '0770000001'),
      ]);
      final saved = await update(
        tester,
        [storedHousehold, individual(mobile: null), storedTask],
        existing: [storedHousehold, individual(), storedTask],
      );

      expect(fieldsOf(saved.whereType<TaskModel>().single), taskFields);
    });

    testWidgets('nothing changed: the task is not written again',
        (tester) async {
      final storedHousehold = household(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('headMobileNumber', '0770000001'),
        AdditionalField('headGender', 'FEMALE'),
        AdditionalField('headIndividualClientReferenceId', 'head'),
      ]);
      final storedTask = task(const [
        AdditionalField('headName', 'Given Family'),
        AdditionalField('householdClientReferenceId', 'household'),
        AdditionalField('headMobileNumber', '0770000001'),
      ]);
      final saved = await update(
        tester,
        [storedHousehold, individual(), storedTask],
        existing: [storedHousehold, individual(), storedTask],
      );

      expect(saved, isEmpty);
    });
  });
}
