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

/// What the small app of these tests knows.
AppNames _names({
  Set<String> modules = const {},
  Set<String> modulesNotFromServer = const {},
}) =>
    AppNames(
      flowFunctions: const {'known'},
      formFunctions: const {'inForms'},
      conditionFunctions: const {'contains'},
      actions: const {
        'NAVIGATION',
        'BACK_NAVIGATION',
        'SEARCH_EVENT',
        'CLEAR_STATE',
        'CREATE_EVENT',
        'UPDATE_EVENT',
      },
      permissionActions: const {'REQUEST_PERMISSION', 'BACK_NAVIGATION'},
      screenTypes: const {'FORM', 'TEMPLATE'},
      fieldFormats: const {'text', 'date'},
      widgetFormats: const {'card', 'button'},
      permissionFormats: const {'card', 'tag'},
      pageKeys: const {
        'label',
        'properties',
        'navigateTo',
        'conditionalNavigateTo',
        'showAlertPopUp',
        'submitCondition',
      },
      validationTypes: const {
        'required',
        'min',
        'max',
        'minValue',
        'maxValue',
        'minLength',
        'maxLength',
        'startDate',
        'endDate',
      },
      entityTypes: const {'TaskModel', 'StockModel'},
      modules: modules,
      modulesNotFromServer: modulesNotFromServer,
    );

/// Runs the lint; every key of [configs] is also a file in the folder.
List<LintFinding> _lint(
  Map<String, Object?> configs, {
  Iterable<String>? files,
  Set<String> engine = const {'projectId'},
  AppNames? names,
  Map<String, String> texts = const {},
}) =>
    lintFlowConfigs(
      files: files ?? configs.keys,
      configs: configs,
      transformerConfigs: _mappings,
      engineContextKeys: engine,
      names: names,
      texts: texts,
    );

List<String> _ids(List<LintFinding> f, [String? rule]) =>
    f.where((x) => rule == null || x.rule == rule).map((x) => x.id).toList();

Map<String, Object?> _flows(List<Object?> flows) => {'flows': flows};

/// The same, for a test that looks at all rules.
Map<String, Object?> _opens(String first, List<Object?> flows) =>
    {'initialPage': first, 'flows': flows};

Map<String, Object?> _screen(Map<String, Object?> content,
        {String name = 'T'}) =>
    {'screenType': 'TEMPLATE', 'name': name, ...content};

/// A file with the form F, which has one field.
Map<String, Object?> _field(Map<String, Object?> field) => {
      'R.json': _flows([
        _form('F', pages: [
          {
            'page': 'p',
            'properties': [
              {'fieldName': 'x', ...field}
            ]
          }
        ])
      ])
    };

/// The findings of one rule, in the small app of these tests.
List<String> _found(String rule, Map<String, Object?> configs) =>
    _ids(_lint(configs, names: _names()), rule);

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

    test('flags each unregistered fn with its screen and its count', () {
      expect(_ids(_lint(config, names: _names()), LintRules.unknownFunction),
          ['unknown-fn | R.json | T | missing x2']);
    });

    test('is skipped when no names of the app are passed', () {
      expect(_lint(config), isEmpty);
    });

    test('one line for each screen; "-" for a call outside of the screens', () {
      expect(
          _found(LintRules.unknownFunction, {
            'R.json': {
              'title': '{{fn:missing(a)}}',
              'flows': [
                _screen({'label': '{{fn:missing(a)}}'}, name: 'A'),
                _screen({'label': '{{fn:missing(a)}} {{fn:missing(b)}}'},
                    name: 'B'),
              ],
            }
          }),
          [
            'unknown-fn | R.json | - | missing x1',
            'unknown-fn | R.json | A | missing x1',
            'unknown-fn | R.json | B | missing x2',
          ]);
    });

    test('the flow builder does not know the functions of the forms engine',
        () {
      expect(
          _found(LintRules.unknownFunction, {
            'R.json': _flows([
              _screen({'visible': '{{fn:inForms(a)}}'}, name: 'T'),
              // Also the actions of a form: the flow builder runs them.
              _form('F', onAction: [
                {
                  'actionType': 'NAVIGATION',
                  'properties': {
                    'data': [
                      {'key': 'k', 'value': '{{fn:inForms(a)}}'}
                    ]
                  }
                }
              ]),
            ])
          }),
          [
            'unknown-fn | R.json | F | inForms x1',
            'unknown-fn | R.json | T | inForms x1',
          ]);
    });

    test('the forms engine fills a field with its own functions only', () {
      List<String> fill(String value) => _found(
          LintRules.unknownFunction,
          _field({
            'autoFillCondition': [
              {'expression': 'DEFAULT', 'value': value}
            ]
          }));
      expect(fill('{{fn:inForms(a)}}'), isEmpty);
      expect(fill('fn: inForms(a)'), isEmpty);
      expect(fill('{{fn:known(a)}}'), ['unknown-fn | R.json | F | known x1']);
      expect(fill('fn: known(a)'), ['unknown-fn | R.json | F | known x1']);
    });

    test('a condition of the forms engine: its functions and the built-in ones',
        () {
      for (final key in ['visibilityCondition', 'submitCondition']) {
        for (final many in [true, false]) {
          List<String> when(String condition) {
            final one = {'condition': condition};
            return _found(
                LintRules.unknownFunction,
                _field({
                  key: {
                    'expression': many ? [one] : one
                  }
                }));
          }

          expect(when('inForms(a.b) >= 3 && contains(a.c, 1)'), isEmpty);
          expect(when('CONTAINS(a.c, 1)'), isEmpty);
          expect(when("a.b == 'text(1)' || a.b == \"text(2)\""), isEmpty);
          expect(
              when('known(a.b) >= 3'), ['unknown-fn | R.json | F | known x1']);
        }
      }
    });

    test('a plain condition of the forms engine: only the built-in ones', () {
      final places = <Map<String, Object?> Function(String)>[
        (c) => {
              'autoFillCondition': [
                {'expression': c, 'value': 'x'}
              ]
            },
        (c) => {
              'conditionalNavigateTo': [
                {'condition': c}
              ]
            },
        (c) => {
              'showAlertPopUp': {
                'conditions': [
                  {'expression': c}
                ]
              }
            },
        (c) => {
              'showSecondaryAlertPopUp': {
                'conditions': [
                  {'expression': c}
                ]
              }
            },
      ];
      for (final place in places) {
        expect(
            _found(LintRules.unknownFunction,
                _field(place('contains(a.b, 1) == true'))),
            isEmpty);
        expect(
            _found(
                LintRules.unknownFunction, _field(place('inForms(a.b) > 1'))),
            ['unknown-fn | R.json | F | inForms x1']);
      }
    });
  });

  group('malformed-fn', () {
    List<String> broken(String text) => [
          for (final id in _found(LintRules.malformedFunction, {
            'R.json': _flows([
              _screen({'label': text})
            ])
          }))
            id.split(' | ').last
        ];

    test('accepts each form that the flow builder runs', () {
      for (final text in [
        '{{fn:known(a)}}',
        '{{ fn:known(a, 1) }} and {{fn:known()}}',
        "{{fn:known(a)}} == 'x' && contains({{a.b}}, 1)",
        '{{a.b}} (a text)',
        'Dfn: a word',
      ]) {
        expect(broken(text), isEmpty, reason: text);
      }
    });

    test('flags a call that stays a text, or gives nothing', () {
      for (final text in [
        'fn:known(a)',
        '{fn:known(a)}',
        '{{fn:known(a)',
        '{{fn:known(a)}',
        '{fn:known(a)}}',
        '{{fn:known(a}}',
        '{{fn:known a)}}',
        '{{fn:known}}',
        '{{fn: known(a)}}',
        '{{fn :known(a)}}',
        '{{Fn:known(a)}}',
        '{{FN:known(a)}}',
        '{{known(a)}}',
        '{{f:known(a)}}',
      ]) {
        expect(broken(text), ['known x1'], reason: text);
      }
    });

    test('flags what stands behind a call or in another one', () {
      expect(broken('{{fn:known(a) == 1}}'), ['known x1']);
      expect(broken('{{fn:known(fn:inner(a))}}'), ['inner x1', 'known x1']);
      expect(broken('{{fn:known(a, inner(b), c)}}'), ['inner x1', 'known x1']);
    });

    test('a call without a name', () {
      expect(broken('{{fn:(a)}}'), ['(no name) x1']);
    });

    test('a dropdown runs a source without braces', () {
      for (final key in ['source', 'enums']) {
        List<String> source(String text) =>
            _found(LintRules.malformedFunction, {
              'R.json': _flows([
                _screen({'format': 'card', key: text})
              ])
            });
        expect(source('fn:known(a)'), isEmpty);
        expect(source('fn:known(a'), ['malformed-fn | R.json | T | known x1']);
      }
    });

    test('the forms engine: the value that fills a field', () {
      List<String> fill(String value) => _found(
          LintRules.malformedFunction,
          _field({
            'autoFillCondition': [
              {'expression': 'DEFAULT', 'value': value}
            ]
          }));
      for (final value in [
        '{{fn:inForms(a)}}',
        ' {{fn:inForms(a, b)}} ',
        'fn:inForms(a)',
        '{{page.field}}',
        'a text (old)',
      ]) {
        expect(fill(value), isEmpty, reason: value);
      }
      for (final value in [
        '{{ fn:inForms(a) }}',
        '{{fn:inForms(a)',
        '{fn:inForms(a)}',
        '{{fn:inForms(a) + 1}}',
        '{{Fn:inForms(a)}}',
        '{{inForms(a)}}',
      ]) {
        expect(fill(value), ['malformed-fn | R.json | F | inForms x1'],
            reason: value);
      }
      expect(fill('{{fn:inForms(inner(a))}}'),
          ['malformed-fn | R.json | F | inner x1']);
    });

    test('the forms engine: a condition has no "fn:"', () {
      expect(
          _found(
              LintRules.malformedFunction,
              _field({
                'visibilityCondition': {
                  'expression': [
                    {'condition': 'fn:inForms(a.b) > 1'},
                    {'condition': 'inForms(a.b) > 1'},
                  ]
                },
                'conditionalNavigateTo': [
                  {'condition': 'fn:contains(a.b, 1)'}
                ],
              })),
          [
            'malformed-fn | R.json | F | contains x1',
            'malformed-fn | R.json | F | inForms x1',
          ]);
    });
  });

  group('fn-in-form-text', () {
    List<String> of(Map<String, Object?> page) => _ids(_lint({
          'R.json': _opens('F', [
            _form('F', pages: [
              {'page': 'p', ...page}
            ])
          ])
        }, names: _names()));

    test('nothing runs a function in a normal text of a form', () {
      for (final page in <Map<String, Object?> Function(String)>[
        (t) => {'label': t},
        (t) => {
              'properties': [
                {'fieldName': 'x', 'value': t}
              ]
            },
        (t) => {
              'properties': [
                {
                  'fieldName': 'x',
                  'validations': [
                    {'type': 'min', 'value': 1, 'message': t}
                  ]
                }
              ]
            },
        (t) => {
              'showAlertPopUp': {
                'title': 'a',
                'description': t,
                'conditions': [
                  {'expression': 'DEFAULT', 'value': 'b'}
                ]
              }
            },
        (t) => {
              'showAlertPopUp': {
                'conditions': [
                  {'expression': 'DEFAULT', 'value': t}
                ]
              }
            },
      ]) {
        // It does not matter which engine has the function, or how it is written.
        for (final (text, name) in [
          ('{{fn:known(a)}}', 'known'),
          ('Age: {{ fn:inForms(a) }} months', 'inForms'),
          ('{{fn:made(a)}}', 'made'),
          ('Fn: known(a', 'known'),
        ]) {
          expect(of(page(text)), ['fn-in-form-text | R.json | F | $name x1'],
              reason: '${page(text)}');
        }
        expect(of(page('{{page.field}} (old)')), isEmpty);
      }
    });

    test('counts them, and the actions of the form are not a text', () {
      final form = _form('F', onAction: [
        {
          'actionType': 'CLEAR_STATE',
          'properties': {'a': '{{fn:known(a)}}'}
        }
      ], pages: [
        {'page': 'p', 'label': '{{fn:known(a)}} {{fn:known(b)}}'},
      ]);
      expect(
          _ids(_lint({
            'R.json': _opens('F', [form])
          }, names: _names())),
          ['fn-in-form-text | R.json | F | known x2']);
    });

    test('nothing reads the data of navigateTo', () {
      const to = {
        'type': 'form',
        'name': 'p',
        'data': [
          {'key': 'k', 'value': '{{fn:known(a)}}'}
        ]
      };
      expect(of({'navigateTo': to}), isEmpty);
      expect(
          of({
            'conditionalNavigateTo': [
              {'condition': 'a == 1', 'navigateTo': to}
            ]
          }),
          isEmpty);
    });
  });

  group('condition-field-missing', () {
    /// A form with the pages p (fields x and dob) and q (field y). [onField],
    /// [onPage] and [onForm] go to the field x, the page p and the form.
    List<String> missing({
      Map<String, Object?> onField = const {},
      Map<String, Object?> onPage = const {},
      Map<String, Object?> onForm = const {},
    }) =>
        _found(LintRules.conditionFieldMissing, {
          'R.json': _flows([
            {
              ..._form('F', pages: [
                {
                  'page': 'p',
                  'properties': [
                    {'fieldName': 'x', ...onField},
                    {'fieldName': 'dob'},
                  ],
                  ...onPage,
                },
                {
                  'page': 'q',
                  'properties': [
                    {'fieldName': 'y'}
                  ]
                },
                // The app does not keep it with the pages.
                {
                  'page': 't',
                  'type': 'template',
                  'properties': [
                    {'fieldName': 'z'}
                  ]
                },
              ]),
              ...onForm,
            },
            _form('G', pages: [
              {
                'page': 'r',
                'properties': [
                  {'fieldName': 'x'}
                ]
              }
            ]),
          ])
        });

    List<String> shown(String condition) => missing(onField: {
          'visibilityCondition': {
            'expression': [
              {'condition': condition}
            ]
          }
        });
    List<String> filled(String condition) => missing(onField: {
          'autoFillCondition': [
            {'expression': condition, 'value': 'a'}
          ]
        });
    List<String> onSubmit(String condition) => missing(onForm: {
          'onAction': [
            {
              'condition': {'expression': condition},
              'actions': []
            }
          ]
        });
    String line(String name, [int count = 1]) =>
        'condition-field-missing | R.json | F | $name x$count';

    test('a condition can name each field of each page of its form', () {
      expect(shown('p.x == YES && q.y != p.dob'), isEmpty);
    });

    test('flags a field, or a page, that the form does not have', () {
      expect(shown('p.X1 == YES || p.y == NO'), [line('p.X1'), line('p.y')]);
      expect(shown('s.x == 1'), [line('s.x')]);
      // A page of another form, and one that the app does not keep.
      expect(shown('r.x == 1 && t.z == 1'), [line('r.x'), line('t.z')]);
      // The value of a field has no parts.
      expect(shown('p.x.code == 1'), [line('p.x.code')]);
      expect(shown('p.a == 1 || p.a == 2'), [line('p.a', 2)]);
    });

    test('reads each condition of a form that an engine reads', () {
      const bad = 'p.x == 1 && p.a == 1';
      final found = {
        'visibilityCondition': shown(bad),
        'autoFillCondition': filled(bad),
        'submitCondition': missing(onPage: {
          'submitCondition': {
            'expression': {'condition': bad}
          }
        }),
        'conditionalNavigateTo': missing(onPage: {
          'conditionalNavigateTo': [
            {
              'condition': bad,
              'navigateTo': {'type': 'submit'}
            }
          ]
        }),
        'showAlertPopUp': missing(onPage: {
          'showAlertPopUp': {
            'conditions': [
              {'expression': bad, 'value': 'v'}
            ]
          }
        }),
        'onAction': onSubmit(bad),
        'onSecondaryAction': missing(onForm: {
          'onSecondaryAction': [
            {
              'condition': {'expression': bad},
              'actions': []
            }
          ]
        }),
      };
      for (final MapEntry(key: place, value: lines) in found.entries) {
        expect(lines, [line('p.a')], reason: place);
      }
    });

    test('leaves out what is no field', () {
      for (final check in [shown, filled, onSubmit]) {
        expect(check('navigation.isEdit == true'), isEmpty);
        expect(check('isEdit == true'), isEmpty);
        expect(check("p.x == 'a.b' || p.x == \"a.b\""), isEmpty);
        expect(check('p.x > 1.5'), isEmpty);
        expect(check('DEFAULT'), isEmpty);
      }
      // The flow builder fills in the braces before it reads the condition.
      expect(onSubmit('{{item.count}} > 1 && p.a == 1'), [line('p.a')]);
    });

    test('a page with tabs has each field once for each tab', () {
      expect(shown('p.x_item_0 == 1'), isEmpty);
      expect(shown('p.a_item_0 == 1'), [line('p.a_item_0')]);
      // Only here the engine puts in the number of the tab.
      for (final name in ['tabIndex', 'entityIndex', 'index']) {
        expect(filled('p.x_\$$name == 1'), isEmpty);
      }
      expect(filled(r'p.a_$tabIndex == 1'), [line('p.a_item_0')]);
      expect(shown(r'p.x_$tabIndex == 1'), [line(r'p.x_$tabIndex')]);
    });

    test('a field that has the name of a tab', () {
      final f = _found(LintRules.conditionFieldMissing, {
        'R.json': _flows([
          _form('F', pages: [
            {
              'page': 'p',
              'properties': [
                {
                  'fieldName': 'x_item_0',
                  'visibilityCondition': {
                    'expression': {'condition': 'p.x_item_0 == 1'}
                  }
                }
              ]
            }
          ])
        ])
      });
      expect(f, isEmpty);
    });

    test('only a function of the forms engine looks at the case', () {
      expect(shown('P.X == 1 && Navigation.isEdit == true'), isEmpty);
      expect(shown('contains(P.X, 1)'), isEmpty);
      expect(shown('inForms(p.dob) >= 3 && inForms(q.y) < 5'), isEmpty);
      expect(shown('inForms(p.DOB) >= 3'), [line('p.DOB')]);
      expect(shown('inForms(p.a) >= 3'), [line('p.a')]);
      expect(shown('inForms(p.dob) >= 3 && P.A == 1'), [line('P.A')]);
      expect(shown('inForms(navigation.dob) >= 3'), isEmpty);
    });

    test('reads neither other texts of a form nor other screens', () {
      expect(missing(onField: {'label': 'p.a == 1', 'value': 'p.a'}), isEmpty);
      expect(
          _found(LintRules.conditionFieldMissing, {
            'R.json': _flows([
              _screen({
                'onAction': [
                  {
                    'condition': {'expression': 'p.a == 1'},
                    'actions': []
                  }
                ]
              })
            ])
          }),
          isEmpty);
    });
  });

  group('validation-not-read', () {
    List<String> of(List<Object?> validations) =>
        _found(LintRules.validationNotRead, {
          'R.json': _flows([
            _form('F', pages: [
              {
                'page': 'p',
                'properties': [
                  {'fieldName': 'x', 'validations': validations}
                ]
              }
            ])
          ])
        });
    String line(String detail, [int count = 1]) =>
        'validation-not-read | R.json | F | $detail x$count';

    test('flags a type that the app does not know', () {
      expect(
          of([
            {'type': 'required', 'value': true},
            {'type': 'requird', 'value': true},
            {'type': 'requird', 'value': true},
            {'type': '', 'value': true},
            {'value': true},
          ]),
          [line('type (empty)', 2), line('type requird', 2)]);
    });

    test('flags what is no number where the forms engine needs one', () {
      for (final type in [
        'min', 'max', 'minValue', 'maxValue', 'minLength', 'maxLength' //
      ]) {
        List<String> value(Object? value) => of([
              {'type': type, 'value': value}
            ]);
        expect([...value(0), ...value('5'), ...value('-1')], isEmpty,
            reason: type);
        expect(value('ten'), [line('$type ten')]);
        expect(value(1.5), [line('$type 1.5')]);
        expect(value(''), [line('$type (empty)')]);
        expect(value(null), [line('$type (empty)')]);
      }
    });

    test('required needs true or false without quotes', () {
      List<String> value(Object? value) => of([
            {'type': 'required', 'value': value}
          ]);
      expect([...value(true), ...value(false)], isEmpty);
      expect(value('true'), [line('required true')]);
      expect(value(null), [line('required (empty)')]);
    });

    test('only min and max take a number that the screen before gives', () {
      List<String> given(String type) => of([
            {'type': type, 'value': 'navigation.count'}
          ]);
      for (final type in ['min', 'max', 'minValue', 'maxValue']) {
        expect(given(type), isEmpty, reason: type);
      }
      expect(given('minLength'), [line('minLength navigation.count')]);
      expect(given('maxLength'), [line('maxLength navigation.count')]);
    });

    test('a date must be a number without quotes', () {
      for (final type in ['startDate', 'endDate']) {
        List<String> value(Object? value) => of([
              {'type': type, 'value': value}
            ]);
        expect(value(1767225600000), isEmpty, reason: type);
        expect(value('1767225600000'), [line('$type 1767225600000')]);
        expect(value('today'), [line('$type today')]);
      }
    });

    test('a widget of another screen has its own validations', () {
      expect(
          _found(LintRules.validationNotRead, {
            'R.json': _flows([
              _screen({
                'body': [
                  {
                    'format': 'card',
                    'validations': [
                      {'type': 'minSearchChars', 'value': 'ten'}
                    ]
                  }
                ]
              })
            ])
          }),
          isEmpty);
    });
  });

  group('blocks of a form page that never run', () {
    final dead = {
      'format': 'button',
      'label': '{{fn:made(a)}}',
      'visible': '{{fn:made(a)',
      'onAction': [
        {
          'actionType': 'NAVIGATE',
          'properties': {'value': '{{fn:made(a)}}', 'format': 'made'}
        }
      ],
    };

    test('only form-page-action reports them', () {
      expect(
          _ids(_lint({
            'R.json': _opens('F', [
              _form('F', pages: [
                {
                  'page': 'p',
                  'footer': [dead],
                  'onAction': [dead],
                  'properties': [
                    {
                      'fieldName': 'x',
                      'onAction': [
                        {
                          'condition': {'expression': '{{fn:made(a)}} == 1'},
                          'actions': dead['onAction']
                        }
                      ]
                    },
                    {'fieldName': 'y', 'other': dead['onAction']},
                  ]
                }
              ])
            ])
          }, names: _names())),
          [
            'form-page-action | R.json | F/p | footer holds actions that never run',
            'form-page-action | R.json | F/p | onAction holds actions that never run',
            'form-page-action | R.json | F/p | properties holds actions that never run',
          ]);
    });

    test('the app drops a key of a page that it does not know', () {
      final f = _lint({
        'R.json': _opens('F', [
          _form('F', pages: [
            {
              'page': 'p',
              'other': {
                'popup': {
                  'body': [
                    {'format': 'made', 'label': '{{fn:made(a)}}'}
                  ]
                }
              }
            }
          ])
        ])
      }, names: _names());
      expect(f, isEmpty);
    });

    test('the same block is checked where it runs', () {
      final ids = _ids(_lint({
        'R.json': _opens('T', [
          _screen({
            'footer': [dead]
          })
        ])
      }, names: _names()));
      expect(ids, [
        'malformed-fn | R.json | T | made x1',
        'unknown-action | R.json | T | NAVIGATE x1',
        'unknown-fn | R.json | T | made x3',
        'unknown-format | R.json | T | made x1',
      ]);
    });
  });

  group('unknown-action', () {
    List<String> of(List<Object?> actions, {String file = 'R.json'}) =>
        _found(LintRules.unknownAction, {
          file: _flows([
            _screen({'onAction': actions})
          ])
        });

    test('flags an action that nothing registers, also in another action', () {
      expect(
          of([
            {'actionType': 'NAVIGATION'},
            {
              'condition': {'expression': 'DEFAULT'},
              'actions': [
                {'actionType': 'NAVIGATE'},
                {'actionType': 'NAVIGATE'},
              ]
            },
            {'actionType': ''},
          ]),
          [
            'unknown-action | R.json | T | (empty) x1',
            'unknown-action | R.json | T | NAVIGATE x2',
          ]);
    });

    test('checks both names of "condition ? A : B"', () {
      expect(
          of([
            {'actionType': 'field.value==true ? SEARCH_EVENT : CLEAR_STATE'}
          ]),
          isEmpty);
      expect(
          of([
            {'actionType': 'field.value==true ? SEARCH : CLEAR'}
          ]),
          [
            'unknown-action | R.json | T | CLEAR x1',
            'unknown-action | R.json | T | SEARCH x1',
          ]);
    });

    test('cannot check an expression', () {
      expect(
          of([
            {'actionType': '{{item.action}}'}
          ]),
          isEmpty);
    });

    test('the permission page runs its own actions only', () {
      final actions = [
        {'actionType': 'REQUEST_PERMISSION'},
        {'actionType': 'SEARCH_EVENT'},
      ];
      expect(of(actions, file: 'PERMISSION_HANDLER.json'), [
        'unknown-action | PERMISSION_HANDLER.json | T | SEARCH_EVENT x1',
      ]);
      expect(
          of(actions), ['unknown-action | R.json | T | REQUEST_PERMISSION x1']);
    });
  });

  group('unknown-entity', () {
    List<String> saves(Object? entity, [String type = 'CREATE_EVENT']) =>
        _found(LintRules.unknownEntity, {
          'R.json': _flows([
            _screen({
              'onAction': [
                {
                  'actionType': type,
                  'properties': {'entity': entity}
                }
              ]
            })
          ])
        });
    String line(String name) => 'unknown-entity | R.json | T | $name x1';

    test('flags a name that is no type of a record', () {
      for (final type in ['CREATE_EVENT', 'UPDATE_EVENT']) {
        expect(saves('TaskModel', type), isEmpty);
        expect(saves('TaskModel, StockModel', type), isEmpty);
        expect(saves('TASK,StockModel, stockModel', type),
            [line('TASK'), line('stockModel')]);
      }
      // Here the text is not the name of a class.
      expect(saves('STOCK', 'CLEAR_STATE'), isEmpty);
    });

    test('without a text the app saves each record', () {
      expect(saves(null), isEmpty);
      expect(saves(''), isEmpty);
      expect(saves('TaskModel,,'), isEmpty);
      // But this names no record, so it saves none.
      expect(saves(' , '), [line('(empty)')]);
    });

    test('a list is no text', () {
      expect(saves(['TaskModel']), [line('[TaskModel]')]);
    });
  });

  group('unknown-screen', () {
    /// The findings for one action on the screen A. The file has A and B.
    List<String> to(String actionType, Map<String, Object?>? properties) => [
          for (final id in _found(LintRules.unknownScreen, {
            'R.json': {
              'initialPage': 'A',
              'flows': [
                _screen({
                  'onAction': [
                    {'actionType': actionType, 'properties': properties}
                  ]
                }, name: 'A'),
                _screen({}, name: 'B'),
              ]
            }
          }))
            id.split(' | ').skip(2).join(' | ')
        ];

    test('NAVIGATION needs a screen of this file, or HOME', () {
      expect(to('NAVIGATION', {'name': 'B'}), isEmpty);
      expect(to('NAVIGATION', {'name': 'HOME'}), isEmpty);
      expect(to('NAVIGATION', {'type': 'HOME'}), isEmpty);
      expect(to('NAVIGATION', {'name': 'C'}), ['A | NAVIGATION to C x1']);
      expect(to('NAVIGATION', {'name': ''}), ['A | NAVIGATION to (empty) x1']);
      expect(to('NAVIGATION', {}), ['A | NAVIGATION to (empty) x1']);
      expect(to('NAVIGATION', null), ['A | NAVIGATION to (empty) x1']);
    });

    test('BACK_NAVIGATION without a name goes back one screen', () {
      expect(to('BACK_NAVIGATION', {'name': 'B'}), isEmpty);
      expect(to('BACK_NAVIGATION', {'name': 'HOME'}), isEmpty);
      expect(to('BACK_NAVIGATION', {'name': ''}), isEmpty);
      expect(to('BACK_NAVIGATION', {}), isEmpty);
      expect(to('BACK_NAVIGATION', {'name': 'C'}),
          ['A | BACK_NAVIGATION to C x1']);
    });

    test('popUntilPageName', () {
      expect(to('NAVIGATION', {'name': 'B', 'popUntilPageName': 'A'}), isEmpty);
      expect(
          to('NAVIGATION', {'name': 'B', 'popUntilPageName': 'HOME'}), isEmpty);
      expect(to('NAVIGATION', {'name': 'B', 'popUntilPageName': 'C'}),
          ['A | popUntilPageName C x1']);
    });

    test('of an expression it checks the names that stand in it', () {
      expect(to('NAVIGATION', {'name': '{{navigation.next}}'}), isEmpty);
      expect(to('NAVIGATION', {'name': '{{navigation.x}} ? B : C'}),
          ['A | NAVIGATION to C x1']);
      expect(to('NAVIGATION', {'name': '{{navigation.x}} ? {{y}} : C'}),
          ['A | NAVIGATION to C x1']);
    });

    test('other actions have no target', () {
      expect(to('SEARCH_EVENT', {'name': 'C'}), isEmpty);
    });

    test('initialPage must be a screen of this file', () {
      List<String> start(Map<String, Object?> config,
              {String file = 'R.json'}) =>
          _found(LintRules.unknownScreen, {
            file: {
              'flows': [_screen({}, name: 'A')],
              ...config,
            }
          });
      expect(start({'initialPage': 'A'}), isEmpty);
      expect(start({'initialPage': 'B'}),
          ['unknown-screen | R.json | - | initialPage B x1']);
      expect(start({'initialPage': 'HOME'}),
          ['unknown-screen | R.json | - | initialPage HOME x1']);
      expect(
          start({}), ['unknown-screen | R.json | - | initialPage (empty) x1']);
      // The permission page always shows its first screen.
      expect(start({}, file: 'PERMISSION_HANDLER.json'), isEmpty);
    });

    test('conditionalNavigateTo opens a page of the same form', () {
      List<String> to(Map<String, Object?> target,
              {String key = 'conditionalNavigateTo'}) =>
          _found(LintRules.unknownScreen, {
            'R.json': {
              'initialPage': 'F',
              'flows': [
                _form('F', pages: [
                  {
                    'page': 'p',
                    key: [
                      {'condition': 'a == 1', 'navigateTo': target}
                    ]
                  },
                  {'page': 'q'},
                  // The app does not keep it with the pages.
                  {'page': 't', 'type': 'template'},
                ]),
                _form('G', pages: [
                  {'page': 'r'}
                ]),
              ]
            }
          });
      expect(to({'type': 'form', 'name': 'q'}), isEmpty);
      for (final name in ['x', 'r', 'F', 't']) {
        expect(to({'type': 'form', 'name': name}),
            ['unknown-screen | R.json | F | conditionalNavigateTo $name x1']);
      }
      expect(to({'type': 'form'}),
          ['unknown-screen | R.json | F | conditionalNavigateTo (empty) x1']);
      // "submit" sends the form and opens no page.
      expect(to({'type': 'submit', 'name': 'x'}), isEmpty);
      // Nothing reads the navigateTo of a page.
      expect(to({'type': 'form', 'name': 'x'}, key: 'other'), isEmpty);
      expect(
          _found(LintRules.unknownScreen, {
            'R.json': {
              'initialPage': 'F',
              'flows': [
                _form('F', pages: [
                  {
                    'page': 'p',
                    'navigateTo': {'type': 'form', 'name': 'x'}
                  }
                ])
              ]
            }
          }),
          isEmpty);
    });

    test('screenType must be one that the app draws', () {
      expect(
          _found(LintRules.unknownScreen, {
            'R.json': {
              'initialPage': 'A',
              'flows': [
                {'name': 'A', 'screenType': 'TEMPLATE'},
                {'name': 'B', 'screenType': 'FORM'},
                {'name': 'C', 'screenType': 'LIST'},
                {'name': 'D'},
              ],
            }
          }),
          [
            'unknown-screen | R.json | C | screenType LIST x1',
            'unknown-screen | R.json | D | screenType (empty) x1',
          ]);
    });
  });

  group('unknown-format', () {
    test('a form field and a widget have different formats', () {
      expect(
          _found(LintRules.unknownFormat, {
            'R.json': _flows([
              _form('F', pages: [
                {
                  'page': 'p',
                  'format': null,
                  'properties': [
                    {'fieldName': 'a', 'format': 'text'},
                    {'fieldName': 'b', 'format': 'number'},
                    {'fieldName': 'c', 'format': 'number'},
                    {'fieldName': 'd', 'format': 'card'},
                  ]
                }
              ])
                ..['header'] = [
                  {'format': 'button'},
                  {'format': 'text'},
                ],
              _screen({
                'body': [
                  {
                    'format': 'card',
                    'children': [
                      {'format': 'button'},
                      {'format': 'date'},
                      {'format': '{{item.format}}'},
                    ]
                  }
                ]
              }),
            ])
          }),
          [
            'unknown-format | R.json | F | card x1',
            'unknown-format | R.json | F | number x2',
            'unknown-format | R.json | F | text x1',
            'unknown-format | R.json | T | date x1',
          ]);
    });

    List<String> of(Map<String, Object?> content, {String file = 'R.json'}) =>
        _found(LintRules.unknownFormat, {
          file: _flows([_screen(content)])
        });

    test('a widget without a format', () {
      const none = {'label': 'a'};
      for (final content in <Map<String, Object?>>[
        for (final key in ['header', 'body', 'footer'])
          {
            key: [none]
          },
        for (final key in ['children', 'footerActions'])
          {
            'body': [
              {
                'format': 'card',
                key: [none]
              }
            ]
          },
        {
          'body': [
            {'format': 'card', 'child': none}
          ]
        },
      ]) {
        expect(of(content), ['unknown-format | R.json | T | (empty) x1'],
            reason: '$content');
      }
      // Not a widget: a column of a table, and the actions and data of a button.
      expect(
          of({
            'body': [
              {
                'format': 'button',
                'columns': [
                  {'header': 'a'}
                ],
                'onAction': [
                  {
                    'actionType': 'CLEAR_STATE',
                    'properties': {
                      'data': [none]
                    }
                  }
                ]
              }
            ]
          }),
          isEmpty);
    });

    test('of a value that is changed it is the format of a date', () {
      expect(
          of({
            'wrapperConfig': {
              'transformations': {
                'day': {
                  'type': 'dateString',
                  'source': 'a',
                  'format': 'dd/MM/yyyy'
                }
              }
            }
          }),
          isEmpty);
    });

    test('the permission page draws only its own widgets', () {
      final body = {
        // It does not draw the header.
        'header': [
          {'format': 'button'}
        ],
        'body': [
          {
            'format': 'card',
            'children': [
              {'format': 'tag'},
              {'format': 'button'},
              {'label': 'a'},
            ]
          }
        ]
      };
      expect(of(body, file: 'PERMISSION_HANDLER.json'), [
        'unknown-format | PERMISSION_HANDLER.json | T | (empty) x1',
        'unknown-format | PERMISSION_HANDLER.json | T | button x1',
      ]);
      expect(of(body), [
        'unknown-format | R.json | T | (empty) x1',
        'unknown-format | R.json | T | tag x1',
      ]);
    });
  });

  group('module-missing and module-name', () {
    AppNames opens(Set<String> modules, {Set<String> local = const {}}) =>
        _names(modules: modules, modulesNotFromServer: local);
    Map<String, Object?> module(String name) => {
          'name': name,
          'initialPage': 'T',
          'flows': [_screen({})],
        };

    test('each module that the app opens needs a file with a screen', () {
      expect(
          _ids(_lint({
            'A.json': module('A'),
            'B.json': {'name': 'B', 'flows': []},
            'C.json': {'name': 'C'},
          }, names: opens({'A', 'B', 'C', 'D'}))),
          [
            'module-missing | B.json | - | no screens',
            'module-missing | C.json | - | no screens',
            'module-missing | D.json | - | no file',
          ]);
    });

    test('the file of the permission page has another name than its module',
        () {
      expect(
          _lint({'PERMISSION_HANDLER.json': module('PERMISSIONHANDLER')},
              names: opens({'PERMISSIONHANDLER'})),
          isEmpty);
    });

    test('the permission page can be switched off, and does not read its file',
        () {
      List<String> of(Map<String, Object?>? config) =>
          _ids(_lint({if (config != null) 'PERMISSION_HANDLER.json': config},
              names: opens({'PERMISSIONHANDLER'})));
      const noScreens = {'name': 'PERMISSIONHANDLER', 'flows': []};
      expect(of(noScreens), [
        'module-missing | PERMISSION_HANDLER.json | - | no screens',
      ]);
      expect(of({...noScreens, 'disabled': false}), hasLength(1));
      // The app compares with true.
      expect(of({...noScreens, 'disabled': 'true'}), hasLength(1));
      expect(of({...noScreens, 'disabled': true}), isEmpty);
      expect(of({'name': 'PERMISSIONHANDLER', 'disabled': true}), isEmpty);
      expect(of(null), isEmpty);
      // Other modules cannot be switched off.
      expect(
          _ids(_lint({
            'A.json': {'name': 'A', 'flows': [], 'disabled': true}
          }, names: opens({'A'}))),
          ['module-missing | A.json | - | no screens']);
    });

    test('a file that is not valid JSON is not "missing", too', () {
      expect(_ids(_lint({}, files: ['A.json'], names: opens({'A'}))),
          ['config-json-invalid | A.json | - | could not be decoded']);
    });

    test('the name in the file must be the one that the app reads', () {
      final configs = {
        'A.json': module('A'),
        'B.json': module('BB'),
        'C.json': {...module('C')}..remove('name'),
        // The app does not open it.
        'D.json': module('DD'),
      };
      expect(_ids(_lint(configs, names: opens({'A', 'B', 'C'}))), [
        'module-name | B.json | - | BB, the app reads B',
        'module-name | C.json | - | (empty), the app reads C',
      ]);
      // Never read from the server: then the name in the file says nothing.
      expect(
          _ids(
              _lint(configs, names: opens({'A', 'B', 'C'}, local: {'B', 'C'}))),
          isEmpty);
    });
  });

  group('duplicate-key', () {
    test('finds a key that stands twice in one object, and its line', () {
      expect(duplicateKeys('''
{
  "a": 1,
  "b": {"a": 2, "c": [{"a": 3}, {"a": 4}]},
  "a" : 5,
  "c": {
    "d": 1,
    "e": [],
    "d": 2,
    "d": 3
  }
}
'''), [
        (4, 'a'),
        (8, 'd'),
        (9, 'd'),
      ]);
    });

    test('reads texts and escapes as JSON does', () {
      // Braces, brackets and quotes in a text.
      expect(duplicateKeys(r'{"a": "}{][ \" \\", "b": "\"a\": 1", "c": ":"}'),
          isEmpty);
      expect(duplicateKeys(r'{"a": "\\", "a": 1}'), [(1, 'a')]);
      expect(duplicateKeys(r'{"a\"b": 1, "a\"b": 2}'), [(1, 'a"b')]);
      // Two ways to write one key.
      expect(duplicateKeys(r'{"a": 1, "\u0061": 2}'), [(1, 'a')]);
      // The same text as a key and as a value.
      expect(duplicateKeys('{"a": "b", "b": "a", "c": ["a", "a"]}'), isEmpty);
      expect(duplicateKeys('{"a":\n"x",\r\n"a"\n:\n1}'), [(3, 'a')]);
      expect(duplicateKeys('[]'), isEmpty);
      expect(duplicateKeys('"a"'), isEmpty);
    });

    test('is a finding with the file and the line', () {
      expect(
          _ids(_lint({
            'R.json': {'a': 2},
          }, texts: {
            'R.json': '{\n"a": 1,\n"a": 2}',
          })),
          ['duplicate-key | R.json | line 3 | a']);
    });

    test('can never be a known finding', () {
      expect(
          () => parseKnownFindings('duplicate-key | R.json | line 3 | a | '
              'a reason that is long enough'),
          throwsFormatException);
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

  group('AppNames.fromSources', () {
    test('reads the functions of each engine, and skips comments', () {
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
      final names = AppNames.fromSources([a, b]);
      expect(names.flowFunctions, {'alpha', 'beta'});
      expect(names.formFunctions, {'gamma', 'delta'});
    });

    test('reads the built-in functions of a condition', () {
      expect(
          AppNames.fromSources([
            '''
final Map<String, bool Function(dynamic, dynamic)> comparisonFunctions = {
  'lt': (a, b) {
    final inner = {
      'notTopLevel': 1,
    };
    return true;
  },
  'gT': (a, b) => false,
};
final Map<String, String> texts = {
  'aText': 'x',
};
''',
            '''
final Map<String, num Function(num)> functionsWithOneNumberArg = {
  'abs': (num a) => a.abs(),
};
'''
          ]).conditionFunctions,
          {'lt', 'gt', 'abs'});
    });

    test(
        'reads the actions of the flow builder, the app and the permission page',
        () {
      final names = AppNames.fromSources([
        '''
  void registerDefaultExecutors() {
    register('NAVIGATION', NavigationExecutor());
    // register('OLD', OldExecutor());
    FunctionRegistry.register('NOT_AN_ACTION', f);
  }
''',
        '''
    ActionHandler.registry.register(
      'UPDATE_STOCK_BALANCE',
      StockBalanceExecutor(),
    );
''',
        '''
    switch (actionType) {
      case 'REQUEST_PERMISSION':
        break;
      case 'OPEN_APP_SETTINGS':
        openAppSettings();
        break;
    }
  }

  void other() {
    switch (x) {
      case 'OTHER':
    }
  }

  Widget _buildWidget(
    Map<String, dynamic> config,
  ) {
    final format = config['format'] as String?;
    switch (format) {
      case 'card':
        return _buildCard(config);
      case 'tag':
        return _buildTag(config);
      default:
        return const SizedBox.shrink();
    }
  }
''',
        '''
    switch (format) {
      case 'iso':
        return date;
    }
''',
      ]);
      expect(names.actions, {'NAVIGATION', 'UPDATE_STOCK_BALANCE'});
      expect(
          names.permissionActions, {'REQUEST_PERMISSION', 'OPEN_APP_SETTINGS'});
      expect(names.permissionFormats, {'card', 'tag'});
    });

    test('reads the formats: of fields, and of the widgets that are registered',
        () {
      final names = AppNames.fromSources([
        '''
enum PropertySchemaFormat {
  date,
  latLng,
  text;
}
''',
        '''
enum Other { date, elsewhere }
class CardWidget implements FlowWidget {
  @override
  String get format => 'card';
}
class TextWidget extends ResolvedFlowWidget {
  String get format =>
      'textTemplate';
}
class ForgottenWidget extends ResolvedFlowWidget {
  String get format => 'forgotten';
}
''',
        '''
    FlowWidgetFactory.register(CardWidget());
    FlowWidgetFactory.register(TextWidget());
    // FlowWidgetFactory.register(ForgottenWidget());
''',
      ]);
      expect(names.fieldFormats, {'date', 'latLng', 'text'});
      expect(names.widgetFormats, {'card', 'textTemplate'});
    });

    test('reads the screen types and the modules', () {
      final names = AppNames.fromSources([
        '''
    if (screenType == 'FORM') {
    } else if (screenType == 'TEMPLATE') {
    }
''',
        '''
      schemaKey: 'REGISTRATION',
      schemaKey: "ATTENDANCE",
      schemaKey: widget.pageSchema,
      final data = allSchemas['PERMISSIONHANDLER'];
      // allSchemas['DELIVERYFLOW']
      if (raw != null && config.schemaKey != "ATTENDANCE") {}
''',
      ]);
      expect(names.screenTypes, {'FORM', 'TEMPLATE'});
      expect(
          names.modules, {'REGISTRATION', 'ATTENDANCE', 'PERMISSIONHANDLER'});
      expect(names.modulesNotFromServer, {'ATTENDANCE'});
    });

    test('reads the keys of a form page that reach the forms engine', () {
      expect(
          AppNames.fromSources([
            '''
      final transformedPage = <String, dynamic>{
        'label': pageMap['label'],
        // 'old': pageMap['old'],
        'navigateTo': pageMap['navigateTo'] is Map<String, dynamic>
            ? pageMap['navigateTo']
            : null,
        'other': otherMap['other'],
      };
'''
          ]).pageKeys,
          {'label', 'navigateTo'});
    });

    test('reads the types of a validation', () {
      expect(
          AppNames.fromSources([
            '''
      switch (rule.type) {
        case 'min':
        case "minValue":
          if (parsed != null) {
            break;
          }
        // case 'old':
        case 'regex':
          break;
      }
  return validators;
}
      switch (field.type) {
        case 'integer':
      }
}
''',
            '''
    (v) => v.type == 'relativeMin',
    if (item.type != "facilityHierarchy") return null;
    if (rule.type == 'max' || rule.type == type) return null;
    ?.any((e) => e.type == 'required')
    ?.any((validation) => validation.type == 'duplicate')
    if (field.type == 'integer') return null;
    // (v) => v.type == 'old',
    initialDate: _safeTimestamp("startDate") != null
    final minAge = _parseAgeConstraint('minAge', form, navigationParams);
''',
          ]).validationTypes,
          {
            'min',
            'minValue',
            'regex',
            'relativeMin',
            'facilityHierarchy',
            'max',
            'required',
            'duplicate',
            'startDate',
            'minAge',
            'minAgeHead',
          });
    });

    test('reads the types of the records', () {
      expect(
          AppNames.fromSources([
            '''
class TaskModel extends EntityModel with TaskModelMappable {
class TaskSearchModel extends EntitySearchModel {
class TaskPage extends StatelessWidget {
// class OldModel extends EntityModel {
'''
          ]).entityTypes,
          {'TaskModel'});
    });

    test('says what it could not read', () {
      expect(AppNames.fromSources([]).missing, [
        'functions',
        'functions of the forms engine',
        'functions for conditions',
        'actions',
        'actions of the permission page',
        'screen types',
        'field formats',
        'widget formats',
        'widget formats of the permission page',
        'keys of a form page',
        'validation types',
        'types of records',
        'modules',
      ]);
      expect(_names(modules: {'A'}).missing, isEmpty);
      expect(_names().missing, ['modules']);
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
