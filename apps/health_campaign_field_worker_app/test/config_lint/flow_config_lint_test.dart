// Unit tests for flow_config_lint.dart on small hand-written configs.
import 'package:flutter_test/flutter_test.dart';

import 'flow_config_lint.dart';

Map<String, Object?> _fetch(String configName, List<String> keys) => {
      'actionType': 'FETCH_TRANSFORMER_CONFIG',
      'properties': {
        'configName': configName,
        'data': [
          for (final k in keys) {'key': k, 'value': '{{navigation.$k}}'}
        ],
      },
    };

Map<String, Object?> _form(
  String name, {
  List<Object?> onAction = const [],
  List<Map<String, Object?>> pages = const [],
}) =>
    {'screenType': 'FORM', 'name': name, 'onAction': onAction, 'pages': pages};

const _mappings = {
  'save': {
    'models': {
      'TaskModel': {
        'mappings': {
          'cycleIndex': '__context:cycleIndex',
          'code': '__pad:2,0:__context:padded',
          'projectId': '__context:projectId',
          'name': 'page.name',
        },
      },
    },
  },
  'listed': {
    'models': {
      'TaskModel': {'listSource': 'resources.items', 'mappings': {}},
    },
  },
  'checklist': {
    'models': {
      'TaskModel': {
        'mappings': {'ec1': '__context:ec1'},
      },
    },
  },
};

/// Runs the lint; every key of [configs] is also a file in the folder.
List<LintFinding> _lint(
  Map<String, Object?> configs, {
  Iterable<String>? files,
  Set<String> engine = const {'projectId'},
  Set<String>? functions,
}) =>
    lintFlowConfigs(
      files: files ?? configs.keys,
      configs: configs,
      transformerConfigs: _mappings,
      engineContextKeys: engine,
      registeredFunctions: functions,
    );

List<String> _ids(List<LintFinding> f, [String? rule]) =>
    f.where((x) => rule == null || x.rule == rule).map((x) => x.id).toList();

Map<String, Object?> _flows(List<Object?> flows) => {'flows': flows};

void main() {
  group('config-file-name and config-json-invalid', () {
    test('flags a copy of a module file and does not read it', () {
      final f = _lint({
        'REGISTRATION copy.json': _flows([
          _form('X', pages: [
            {'page': 'p', 'onAction': []}
          ])
        ]),
      });
      expect(_ids(f), [
        'config-file-name | REGISTRATION copy.json | - | not a module config file name'
      ]);
    });

    test('flags non-JSON leftovers in the folder', () {
      final f = _lint({}, files: ['REGISTRATION.json.bak', 'notes.txt']);
      expect(_ids(f, LintRules.configFileName), hasLength(2));
    });

    test('accepts upper-case module names with digits and underscores', () {
      expect(_lint({'STOCK_REPORTS2.json': _flows([])}), isEmpty);
    });

    test('flags lower-case and spaced names', () {
      expect(
          _ids(_lint({'registration.json': {}, 'A B.json': {}}),
              LintRules.configFileName),
          hasLength(2));
    });

    test('a module file that could not be decoded is reported', () {
      final f = _lint({}, files: ['REGISTRATION.json']);
      expect(_ids(f), [
        'config-json-invalid | REGISTRATION.json | - | could not be decoded'
      ]);
    });
  });

  group('form-page-action', () {
    test('flags page onAction, page footer and field-level actions', () {
      final f = _lint({
        'R.json': _flows([
          _form('HOUSEHOLD', pages: [
            {
              'page': 'details',
              'onAction': [
                {'actionType': 'NAVIGATION'}
              ],
              'footer': [
                {
                  'format': 'button',
                  'onAction': [
                    {'actionType': 'NAVIGATION'}
                  ]
                }
              ],
              'properties': [
                {
                  'fieldName': 'x',
                  'onAction': [
                    _fetch('save', ['cycleIndex', 'padded', 'zz'])
                  ]
                }
              ],
            },
            {'page': 'other', 'label': 'L'},
          ])
        ])
      });
      expect(_ids(f), [
        'form-page-action | R.json | HOUSEHOLD/details | footer holds actions that never run',
        'form-page-action | R.json | HOUSEHOLD/details | onAction holds actions that never run',
        'form-page-action | R.json | HOUSEHOLD/details | properties holds actions that never run',
      ]);
    });

    test('an empty page onAction list is not reported', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', pages: [
            {'page': 'p', 'onAction': []}
          ])
        ])
      });
      expect(f, isEmpty);
    });

    test('does not flag actions on a TEMPLATE flow page', () {
      final f = _lint({
        'R.json': _flows([
          {
            'screenType': 'TEMPLATE',
            'name': 'T',
            'pages': [
              {
                'page': 'p',
                'onAction': [
                  {'actionType': 'NAVIGATION'}
                ]
              }
            ],
          }
        ])
      });
      expect(f, isEmpty);
    });

    test('actions under FORM pages neither supply nor are checked', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex'])
          ], pages: [
            {
              'page': 'p',
              'onAction': [
                _fetch('save', ['padded', 'unread'])
              ]
            }
          ])
        ])
      });
      expect(_ids(f), [
        // The live action lacks 'padded'; the dead block does not hide it.
        'context-key-not-supplied | R.json | F:save | padded',
        // 'unread' sits in the dead block only and is not checked.
        'form-page-action | R.json | F/p | onAction holds actions that never run',
      ]);
    });

    test('falls back to the screen type and "?" for unnamed flows and pages',
        () {
      final f = _lint({
        'R.json': _flows([
          {
            'screenType': 'FORM',
            'pages': [
              {
                'onAction': [
                  {'actionType': 'NAVIGATION'}
                ]
              }
            ]
          }
        ])
      });
      expect(_ids(f), [
        'form-page-action | R.json | FORM/? | onAction holds actions that never run'
      ]);
    });

    test('tolerates FORM pages that are not a list', () {
      expect(
          _lint({
            'R.json': _flows([
              {'screenType': 'FORM', 'name': 'F', 'pages': 'x'}
            ])
          }),
          isEmpty);
    });
  });

  group('unknown-transformer-config', () {
    test('flags a FETCH and a REVERSE_TRANSFORM naming a missing config', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('nope', ['a']),
            {
              'actionType': 'REVERSE_TRANSFORM',
              'properties': {'configName': 'gone'}
            },
            {'actionType': 'FETCH_TRANSFORMER_CONFIG', 'properties': {}},
          ])
        ])
      });
      expect(_ids(f), [
        'unknown-transformer-config | R.json | F:FETCH_TRANSFORMER_CONFIG | (no configName)',
        'unknown-transformer-config | R.json | F:FETCH_TRANSFORMER_CONFIG | nope (not in transformer_config.dart)',
        'unknown-transformer-config | R.json | F:REVERSE_TRANSFORM | gone (not in transformer_config.dart)',
      ]);
    });

    test('REVERSE_TRANSFORM data is not checked like FETCH data', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            {
              'actionType': 'REVERSE_TRANSFORM',
              'properties': {
                'configName': 'save',
                'data': [
                  {'key': 'anything', 'value': 'x'}
                ]
              }
            }
          ])
        ])
      });
      expect(f, isEmpty);
    });
  });

  group('malformed-action-data', () {
    test('flags data that is not a list and entries without a String key', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            {
              'actionType': 'FETCH_TRANSFORMER_CONFIG',
              'properties': {
                'configName': 'save',
                'data': {'key': 'cycleIndex'}
              }
            },
            {
              'actionType': 'FETCH_TRANSFORMER_CONFIG',
              'properties': {
                'configName': 'save',
                'data': [
                  1,
                  {'value': 'no key'},
                  {'key': 'cycleIndex'},
                  {'key': 'padded'}
                ]
              }
            },
          ])
        ])
      });
      expect(_ids(f, LintRules.malformedActionData), [
        'malformed-action-data | R.json | F:save | data is not a list',
        'malformed-action-data | R.json | F:save | entry without a String key',
      ]);
    });
  });

  group('data-key-not-read', () {
    test('a key read through a nested directive counts as read', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex', 'padded'])
          ])
        ])
      });
      expect(f, isEmpty);
    });

    test('keys with digits are matched in full', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('checklist', ['ec1'])
          ])
        ])
      });
      expect(f, isEmpty);
    });

    test('flags a key the mapping never reads', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex', 'padded', 'smcDate'])
          ])
        ])
      });
      expect(_ids(f), ['data-key-not-read | R.json | F:save | smcDate']);
    });

    test('a key that is only a form path in the mapping is not read', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex', 'padded', 'name'])
          ])
        ])
      });
      expect(_ids(f), ['data-key-not-read | R.json | F:save | name']);
    });

    test('the head of a plain listSource path counts as read', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('listed', ['resources'])
          ])
        ])
      });
      expect(f, isEmpty);
    });

    test('actions in TEMPLATE flows and nested actions are checked', () {
      final f = _lint({
        'R.json': _flows([
          {
            'screenType': 'TEMPLATE',
            'name': 'T',
            'body': [
              {
                'format': 'button',
                'onAction': [
                  {
                    'actionType': 'CONDITIONAL',
                    'properties': {
                      'actions': [
                        _fetch('save', ['cycleIndex', 'padded', 'x'])
                      ]
                    }
                  }
                ]
              }
            ]
          }
        ])
      });
      expect(_ids(f), ['data-key-not-read | R.json | T:save | x']);
    });
  });

  group('context-key-not-supplied', () {
    test('flags a read the action does not supply; engine keys are exempt', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex'])
          ])
        ])
      });
      expect(_ids(f), ['context-key-not-supplied | R.json | F:save | padded']);
    });

    test('is checked per action: another action supplying it does not count',
        () {
      // The ORS cycleIndex bug class: one of two save branches forgot a key.
      final f = _lint({
        'A.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex', 'padded'])
          ])
        ]),
        'B.json': _flows([
          _form('G', onAction: [
            _fetch('save', ['padded'])
          ])
        ]),
      });
      expect(
          _ids(f), ['context-key-not-supplied | B.json | G:save | cycleIndex']);
    });

    test('an unsupplied plain listSource head is not reported', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [_fetch('listed', [])])
        ])
      });
      expect(f, isEmpty);
    });

    test('strict reads exclude a plain listSource head', () {
      expect(strictContextReadsOf(_mappings['listed']), isEmpty);
      expect(contextReadsOf(_mappings['listed']), {'resources'});
    });
  });

  group('unknown-fn', () {
    final config = {
      'R.json': _flows([
        {
          'screenType': 'TEMPLATE',
          'name': 'T',
          'body': [
            {'visible': '{{fn:known(a)}} && {{fn:missing(b)}}'},
            {'label': 'fn:missing(c)'},
            {'label': 'not a call: fn:noParen'},
          ]
        }
      ])
    };

    test('flags each unregistered fn once per file', () {
      expect(_ids(_lint(config, functions: {'known'})),
          ['unknown-fn | R.json | - | missing']);
    });

    test('is skipped when no registrations are passed', () {
      expect(_lint(config), isEmpty);
    });
  });

  group('robustness', () {
    test('tolerates non-map configs and flows', () {
      final f = _lint({
        'A.json': [],
        'B.json': {'flows': 'x'},
        'C.json': _flows([1, 'x', null]),
      });
      expect(f, isEmpty);
    });

    test('findings are sorted and de-duplicated', () {
      final f = _lint({
        'R.json': _flows([
          _form('F', onAction: [
            _fetch('save', ['cycleIndex', 'padded', 'z']),
            _fetch('save', ['cycleIndex', 'padded', 'z']),
            _fetch('save', ['cycleIndex', 'padded', 'a']),
          ])
        ])
      });
      expect(_ids(f), [
        'data-key-not-read | R.json | F:save | a',
        'data-key-not-read | R.json | F:save | z',
      ]);
    });
  });

  group('engineContextFromSource', () {
    test('reads keys and spreads of the contextMap literal only', () {
      const src = '''
    final other = {"ignored": 1};
    final contextMap = {
      "selectedProject": a,
      'userUUID': b?.uuid,
      // "commented": c,
      // ...oldContext,
      ...extraContext,
      ...?deliveryContext,
      "beneficiaryType": c ? 'x' : 'y',
    };
    final after = {
      "alsoIgnored": 2,
      ...afterSpread,
    };
''';
      final e = engineContextFromSource(src);
      expect(e.keys, {'selectedProject', 'userUUID', 'beneficiaryType'});
      expect(e.spreads, {'extraContext', 'deliveryContext'});
    });

    test('returns empty when the literal is missing', () {
      final e = engineContextFromSource('final x = {};');
      expect(e.keys, isEmpty);
      expect(e.spreads, isEmpty);
    });
  });

  group('registeredFunctionsFromSources', () {
    test('reads register calls, skips comments, reads forms-engine map keys',
        () {
      const a = '''
  FunctionRegistry.register('alpha', (a, s) => 1);
  FunctionRegistry.register(
    "beta",
    (a, s) => 2,
  );
  // FunctionRegistry.register('commented', (a, s) => 3);
''';
      const b = '''
final functionRegistry = {
  'gamma': (List<dynamic> args) {
    final inner = {
      'notTopLevel': 1,
    };
    return inner;
  },
  "delta": (args) => 0,
};
final other = {
  'outside': 1,
};
''';
      expect(registeredFunctionsFromSources([a, b]),
          {'alpha', 'beta', 'gamma', 'delta'});
    });
  });

  group('parseKnownFindings', () {
    test('parses lines, skips comments and blanks, keeps | inside the reason',
        () {
      final k = parseKnownFindings('''
# comment

data-key-not-read | R.json | F:save | smc | waiting on the Kebbi port | ticket 12
''');
      expect(k.single.id, 'data-key-not-read | R.json | F:save | smc');
      expect(k.single.reason, 'waiting on the Kebbi port | ticket 12');
    });

    test('rejects a missing or too short reason', () {
      expect(
          () => parseKnownFindings('data-key-not-read | R.json | F:save | smc'),
          throwsFormatException);
      expect(
          () => parseKnownFindings(
              'data-key-not-read | R.json | F:save | smc | ok'),
          throwsFormatException);
    });

    test('rejects an empty field', () {
      expect(
          () => parseKnownFindings(
              'data-key-not-read |  | F:save | smc | a reason that is long enough'),
          throwsFormatException);
    });

    test('rejects an unknown rule', () {
      expect(
          () => parseKnownFindings(
              'made-up | a | b | c | a reason that is long enough'),
          throwsFormatException);
    });

    test('rejects rules that must be fixed, not listed', () {
      for (final rule in LintRules.neverKnown) {
        expect(
            () => parseKnownFindings(
                '$rule | X copy.json | - | d | a reason that is long enough'),
            throwsFormatException,
            reason: rule);
      }
    });
  });

  group('compareWithKnown', () {
    const a = LintFinding(
        rule: 'data-key-not-read', file: 'R.json', where: 'F:s', detail: 'a');
    const b = LintFinding(
        rule: 'unknown-fn', file: 'R.json', where: '-', detail: 'b');

    test('reports new findings and stale known lines together', () {
      final r =
          compareWithKnown([b, a], [a.id, 'unknown-fn | R.json | - | gone']);
      expect(r.ok, isFalse);
      expect(r.unexpected, [b]);
      expect(r.stale, ['unknown-fn | R.json | - | gone']);
      final msg = r.describe(knownFile: 'K.txt', context: 'branch x');
      expect(msg, contains('branch x'));
      expect(msg, contains('[unknown-fn] ${LintRules.hints['unknown-fn']}'));
      expect(msg, contains('  ${b.id}'));
      expect(msg, contains('Delete these lines from K.txt'));
      expect(msg, contains('  unknown-fn | R.json | - | gone'));
    });

    test('is ok when findings and known ids match', () {
      final r = compareWithKnown([a], [a.id]);
      expect(r.ok, isTrue);
      expect(r.describe(), isEmpty);
    });

    test('every rule has a fix hint', () {
      for (final rule in LintRules.all) {
        expect(LintRules.hints[rule], isNotEmpty, reason: rule);
      }
    });
  });
}
