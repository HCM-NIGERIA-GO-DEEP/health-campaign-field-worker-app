import 'dart:convert';
import 'dart:io';

import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart';
import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/action_handler.dart';
import 'package:digit_flow_builder/action_handler/executors/action_executor.dart';
import 'package:digit_flow_builder/blocs/flow_crud_bloc.dart';
import 'package:digit_flow_builder/utils/function_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';

/// Liberia QA (2026-11-30): while auto sync ran, a registrar could keep adding
/// children past the number entered for the household.
///
/// The Add Member cap is `length(members) > childrenCount`. When the household
/// on the screen has no `childrenCount` (the local copy can lose it while sync
/// runs), that rule cannot be evaluated, counts as "not over the cap" and the
/// ADD_MEMBER form opens. The config now has a branch in front of the cap that
/// stops Add Member when the count is missing, with its own message.
///
/// These tests run the shipped `onAction` lists of both config copies through
/// the real `ActionHandler.executeActions` with recording executors.

const _capRule = 'fn:length(contextData.0.members)';
const _overCap =
    'SHOW_TOAST:REGISTRATION_SEARCH_BENEFICIARY_CHILDREN_COUNT_EXCEEDED';
const _countMissing =
    'SHOW_TOAST:REGISTRATION_SEARCH_BENEFICIARY_CHILDREN_COUNT_MISSING';
const _open = 'NAVIGATION:ADD_MEMBER';
const _key = 'householdOverview::add-member-cap-test';

class _Recorder extends ActionExecutor {
  _Recorder(this.log);

  final List<String> log;

  @override
  bool canHandle(String actionType) => true;

  @override
  Future<Map<String, dynamic>> execute(
    ActionConfig action,
    BuildContext context,
    Map<String, dynamic> contextData,
  ) async {
    final detail = action.properties['message'] ?? action.properties['name'];
    log.add(detail == null ? action.actionType : '${action.actionType}:$detail');
    return contextData;
  }
}

/// Every action list of [config] that holds the children cap.
List<List<dynamic>> _capLists(dynamic config) {
  final found = <List<dynamic>>[];
  void walk(dynamic node) {
    if (node is List) {
      final holdsCap = node.any((e) =>
          e is Map &&
          e['condition'] is Map &&
          '${(e['condition'] as Map)['expression']}'.contains(_capRule));
      if (holdsCap) found.add(node);
      node.forEach(walk);
    } else if (node is Map) {
      node.values.forEach(walk);
    }
  }

  walk(config);
  return found;
}

Set<String> _actionTypes(dynamic node) {
  final types = <String>{};
  void walk(dynamic n) {
    if (n is Map) {
      if (n['actionType'] is String) types.add(n['actionType'] as String);
      n.values.forEach(walk);
    } else if (n is List) {
      n.forEach(walk);
    }
  }

  walk(node);
  return types;
}

/// The household row of Household Overview with [members] members (the head
/// included) and the given household additional fields.
List<dynamic> _state(int members, HouseholdAdditionalFields? additionalFields) =>
    [
      {
        'household': {
          'HouseholdModel': HouseholdModel(
            clientReferenceId: 'household',
            memberCount: 6,
            additionalFields: additionalFields,
          ),
        },
        'members': [
          for (var i = 0; i < members; i++)
            {'member': const [], 'individual': const []},
        ],
      },
    ];

HouseholdAdditionalFields _fields(List<AdditionalField> fields) =>
    HouseholdAdditionalFields(version: 1, fields: fields);

void main() {
  final copies = <String, dynamic>{};
  final log = <String>[];
  final registered = <String>{};

  setUpAll(() {
    initializeMappers();
    initializeFunctionRegistry();
    copies['Dart copy'] = sampleFlows;
    copies['bundled JSON'] = jsonDecode(utf8
        .decode(File('assets/configs/json/REGISTRATION.json').readAsBytesSync())
        .replaceFirst('﻿', ''));
  });

  setUp(log.clear);

  tearDown(() {
    registered.forEach(ActionHandler.registry.unregister);
    registered.clear();
    ActionHandler.registry.registerDefaultExecutors();
    FlowCrudStateRegistry().disposeByCompositeKey(_key);
  });

  /// What tapping Add Member runs, for each action list that holds the cap.
  Future<List<List<String>>> tapAddMember(
    WidgetTester tester,
    dynamic config,
    List<dynamic> state,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(Builder(builder: (c) {
      context = c;
      return const SizedBox();
    }));
    FlowCrudStateRegistry()
        .updateByCompositeKey(_key, FlowCrudState(stateWrapper: state));

    final runs = <List<String>>[];
    for (final actions in _capLists(config)) {
      for (final type in _actionTypes(actions)) {
        ActionHandler.registry.register(type, _Recorder(log));
        registered.add(type);
      }
      log.clear();
      await ActionHandler.executeActions(
          actions, context, {'_compositeKey': _key});
      runs.add(List.of(log));
    }
    return runs;
  }

  final missing = <String, HouseholdAdditionalFields?>{
    'no additional fields at all': null,
    'an empty field list': _fields(const []),
    'other fields only': _fields(const [AdditionalField('headName', 'Joe')]),
    'a null children count': _fields(const [AdditionalField('childrenCount', null)]),
    'a blank children count': _fields(const [AdditionalField('childrenCount', '')]),
  };

  for (final copy in ['Dart copy', 'bundled JSON']) {
    group(copy, () {
      testWidgets('the cap sits on both Add Member routes', (tester) async {
        expect(_capLists(copies[copy]), hasLength(2),
            reason: 'the Add Member button and the low-id popup Continue');
      });

      for (final entry in missing.entries) {
        testWidgets('Add Member is stopped for a household with ${entry.key}',
            (tester) async {
          final runs =
              await tapAddMember(tester, copies[copy], _state(2, entry.value));

          expect(runs, hasLength(2));
          for (final ran in runs) {
            expect(ran, contains(_countMissing));
            expect(ran, isNot(contains(_overCap)));
            expect(ran, isNot(contains(_open)));
          }
        });
      }

      // members counts the head too: 3 children allowed = up to 4 members.
      final known = <(Object, int, bool)>[
        (3, 1, true),
        (3, 3, true),
        (3, 4, false),
        ('3', 3, true),
        ('3', 4, false),
        (0, 0, true),
        (0, 1, false),
      ];
      for (final (count, members, opens) in known) {
        final shown = count is String ? '"$count"' : '$count';
        testWidgets(
            'children count $shown with $members members: Add Member '
            '${opens ? 'opens' : 'is stopped'}', (tester) async {
          final runs = await tapAddMember(
            tester,
            copies[copy],
            _state(members, _fields([AdditionalField('childrenCount', count)])),
          );

          expect(runs, hasLength(2));
          for (final ran in runs) {
            expect(ran.contains(_open), opens);
            expect(ran.contains(_overCap), !opens);
            expect(ran, isNot(contains(_countMissing)));
          }
        });
      }
    });
  }
}
