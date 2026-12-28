// @dart=3.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'check.dart';
import 'compare.dart';
import 'git_read.dart';
import 'history.dart';
import 'rules.dart';
import 'test_tools.dart';

const app_ = 'apps/health_campaign_field_worker_app';
const executorFile = 'packages/digit_flow_builder/lib/action_handler/executors/transformer_executor.dart';
const mappingFile = 'packages/digit_flow_builder/lib/data/transformer_config.dart';

/// Code of a small app, with one place for each kind of name that the config rules look for.
const namesFile = 'packages/names/lib/names.dart';
const namesOfTheApp = '''
final functionRegistry = {
  'inTheForms': f,
};
final Map<String, num Function(num)> functionsWithOneNumberArg = {
  'abs': f,
};
enum PropertySchemaFormat { text, date }
class TaskModel extends EntityModel {}
class CardWidget implements FlowWidget {
  String get format => 'card';
}
void all() {
  FlowWidgetFactory.register(CardWidget());
  register('NAVIGATION', NavigationExecutor());
  register('FETCH_TRANSFORMER_CONFIG', TransformerExecutor());
  if (screenType == 'FORM' || screenType == 'TEMPLATE') open(schemaKey: 'REGISTRATION');
    switch (actionType) {
      case 'REQUEST_PERMISSION':
    }
  final page = {'label': pageMap['label'], 'properties': pageMap['properties']};
  if (rule.type == 'required') check();
}
  Widget _buildWidget(Map config) {
    switch (format) {
      case 'card':
    }
}
''';

/// Below "Partly there". A removal by hand and a commit that is not there yet can look the same.
const lookFirst = 'Look before you paste: what is "not there" may have been removed on purpose';

/// Pieces of made-up private values. After every case the report is searched for them.
const private = [
  'zainabu', 'madeupson', '08099912345', '80999123456', 'private.example', 'user-4711', 'xx.nowhere', 'cmp-2099',
  'state of nowhere', //
];

void nothingPrivate(String report) {
  final text = report.toLowerCase();
  equal([
    for (final p in private)
      if (text.contains(p)) p,
  ], <String>[], 'private texts in the report:');
}

/// One commit for [makeCommits]: it holds exactly [files], and comes after the commit with the name [after].
typedef NewCommit = ({String name, String branch, String? after, String title, String date, Map<String, String> files});

/// Makes all commits of a repo with one call of git, and gives the ID of each name. [TestRepo.commit] needs three
/// calls, and on Windows each takes 50 ms or more.
Future<Map<String, String>> makeCommits(TestRepo repo, List<NewCommit> commits) async {
  final input = BytesBuilder();
  void line(String text) => input.add(utf8.encode('$text\n'));
  void data(String text) {
    line('data ${utf8.encode(text).length}');
    line(text);
  }

  final marks = {for (final (i, c) in commits.indexed) c.name: ':${i + 1}'};
  for (final c in commits) {
    line('commit refs/heads/${c.branch}');
    line('mark ${marks[c.name]}');
    final seconds = DateTime.parse('${c.date}T12:00:00Z').millisecondsSinceEpoch ~/ 1000;
    line('committer Test <test@example.com> $seconds +0000');
    data(c.title);
    if (c.after != null) line('from ${marks[c.after]}');
    line('deleteall');
    c.files.forEach((path, text) {
      line('M 100644 inline $path');
      data(text);
    });
  }
  final git = await Process.start('git', ['-C', repo.dir, 'fast-import', '--quiet', '--export-marks=.git/marks'],
      environment: Git.env, includeParentEnvironment: false);
  final errors = git.stderr.transform(utf8.decoder).join();
  git.stdin.add(input.takeBytes());
  await git.stdin.close();
  if (await git.exitCode != 0) throw TestFailure('git fast-import: ${await errors}');
  final ids = {
    for (final line in File('${repo.dir}/.git/marks').readAsLinesSync()) line.split(' ').first: line.split(' ').last,
  };
  return {for (final e in marks.entries) e.key: ids[e.value]!};
}

/// One commit for each of [versions], all of them after the first one.
List<NewCommit> commitsOf(Map<String, Map<String, String>> versions) => [
      for (final MapEntry(key: name, value: files) in versions.entries)
        (
          name: name,
          branch: 'main',
          after: name == versions.keys.first ? null : versions.keys.first,
          title: name,
          date: '2026-06-01',
          files: files,
        ),
    ];

Future<void> main() async {
  // Now: Dart looks for a short path of the program in the current folder, and `runTests` goes to another one.
  final tool = Directory.fromUri(Platform.script.resolve('.'));
  // The space is there on purpose: every case runs with one in each path.
  final temp = Directory.systemTemp.createTempSync('server config ');
  try {
    await mappingTests();
    await appCodeTests(await TestRepo.create('${temp.path}/code of the app'));
    await newFindingsTests();
    await reportTests();
    await moduleTests(tool);
    await runTests(await Small.create('${temp.path}/with a run'), tool);
  } finally {
    temp.deleteSync(recursive: true);
  }
  await finish();
}

Future<void> mappingTests() async {
  Map<String, Object?> read(String map) => mappingsFromSource('final jsonConfig = $map;');

  await test('mappings: maps, lists, texts, numbers, true, false and null', () {
    equal(read('''{"a": {'b': [1, -2, 3.5, true, false, null, "x"]}, "c": {}, "d": []}'''), {
      'a': {
        'b': [1, -2, 3.5, true, false, null, 'x'],
      },
      'c': <String, Object?>{},
      'd': <Object?>[],
    });
  });

  await test('mappings: comments and last commas', () {
    equal(
        read('''{
  // a comment with "a": { and }
  "a": [1, /* one, */ 2,], // at the end
  /* two
     lines, */
  "b": {"c": "d",},
}'''),
        {
          'a': [1, 2],
          'b': {'c': 'd'},
        });
  });

  await test('mappings: two texts side by side are one text', () {
    equal(
        read('''{"a": "one "
      'two' // a comment
      " three", "b": ["x" "y", "z"]}'''),
        {
          'a': 'one two three',
          'b': ['xy', 'z'],
        });
  });

  await test('mappings: what looks like a comment or an end inside of a text', () {
    equal(read(r'''{"a": "https://x.example//y", "b": "/* no */", "c": ",}", "d": ',]', "e": "it's", "f": '"'}'''), {
      'a': 'https://x.example//y',
      'b': '/* no */',
      'c': ',}',
      'd': ',]',
      'e': "it's",
      'f': '"',
    });
  });

  await test('mappings: escapes', () {
    equal(read(r'''{"a": "1\n2\t3\r4\b5\f6", "b": "\"\\\/\$x", "c": '\'', "": ""}'''), {
      'a': '1\n2\t3\r4\b5\f6',
      'b': r'"\/$x',
      'c': "'",
      '': '',
    });
  });

  await test('mappings: other code before the map, a comment after it, Windows line ends', () {
    const windows = 'import "x.dart";\r\nfinal x = {};\r\n\r\nfinal jsonConfig = {\r\n  "a": 1,\r\n};\r\n// end\r\n';
    equal(mappingsFromSource(windows), {'a': 1});
    equal(mappingsFromSource('// final jsonConfig = {"old": 1};\nfinal jsonConfig = {"a": 1};\n'), {'a': 1});
  });

  await test('mappings: a file without the map gives nothing', () {
    equal(mappingsFromSource(''), <String, Object?>{});
    equal(mappingsFromSource('final jsonConfig = buildConfig();'), <String, Object?>{});
  });

  // Each of these is on line 3. The error names the line, and no text of the file.
  const notPlain = {
    'a function call as a value': '"b": secret(),',
    'a name as a value': '"b": secret,',
    'a name as a key': 'secret: 1,',
    'a number as a key': '1: "secret",',
    r'a $ in a text': r'"b": "secret $x",',
    r'a $ in a second text': r'"b": "secret" "$x",',
    'a raw text': r'"b": r"secret",',
    'a text with three quotes': '"b": """secret""",',
    'a text without an end': '"b": "secret',
    'an escape with a number': r'"b": "secret \u0041",',
    'a type': '"b": <String>["secret"],',
    'const': '"b": const ["secret"],',
    'other entries': '...secret,',
    'an if': 'if (secret) "b": 1,',
    'a set': '"b": {"secret", "c"},',
    'no comma': '"b": 1 "secret": 2,',
    'no comma in a list': '"b": [1 "secret"],',
    'two commas': '"b": 1,, "secret": 2,',
    'no colon': '"b" 1, "secret": 2,',
    'no value': '"b": , "secret": 2,',
    'a wrong end': '"b": [1}, "secret": 2,',
    'a sum': '"b": 1 + secret,',
    'a number that is not a plain one': '"b": 0x10, "secret": 2,',
    'a number with a zero in front': '"b": 010, "secret": 2,',
    'more code after the map': '}..addAll(secret',
    'a comment without an end': '/* secret',
  };
  for (final entry in notPlain.entries) {
    await test('mappings: stops at ${entry.key}', () async {
      final source = 'final jsonConfig = {\n  "a": 1,\n${entry.value}\n};\n';
      final stop = await throwsA<Stop>(() => mappingsFromSource(source));
      equal(stop.message, 'The mappings of the app commit are not plain data, line 3');
    });
  }

  await test('mappings: stops at code after the map, and at a map without an end', () async {
    for (final end in ['}; void secret() {}', '', '}']) {
      final source = 'final jsonConfig = {"a": 1$end';
      final stop = await throwsA<Stop>(() => mappingsFromSource(source));
      equal(stop.message, 'The mappings of the app commit are not plain data, line 1', source);
    }
  });
}

Future<void> appCodeTests(TestRepo repo) async {
  const executor = '''
    final contextMap = {
      "projectId": 1,
      // "notThere": 1,
      'tenantId': 2,
      ...extraContext,
    };
''';
  final good = {
    '$app_/lib/a/b.dart': "FunctionRegistry.register('inTheApp', f);",
    '$app_/lib/a/b.g.dart': "FunctionRegistry.register('generated', f);",
    '$app_/lib/a/b.freezed.dart': "FunctionRegistry.register('frozen', f);",
    '$app_/lib/a/b.txt': "FunctionRegistry.register('noDart', f);",
    '$app_/test/a.dart': "FunctionRegistry.register('inATest', f);",
    'packages/one/lib/src/ä b.dart': "FunctionRegistry.register(\n  'inAPackage', f);",
    'packages/one/sub/lib/c.dart': "FunctionRegistry.register('deeper', f);",
    'packages/one/test/d.dart': "FunctionRegistry.register('inATestOfAPackage', f);",
    'packages/forms/lib/e.dart': "final functionRegistry = {\n  'inTheMap': f,\n};\n",
    'other/lib/f.dart': "FunctionRegistry.register('elsewhere', f);",
    namesFile: namesOfTheApp,
    executorFile: executor,
    mappingFile: 'final jsonConfig = {"delivery": {"models": {}}};',
  };
  const noFunctions = {
    '$app_/lib/a/b.dart': '// nothing',
    'packages/one/lib/src/ä b.dart': '',
    'packages/one/sub/lib/c.dart': '',
    'packages/forms/lib/e.dart': '',
    namesFile: '',
  };
  final versions = {
    'good': good,
    'functions, empty': {...good, ...noFunctions},
    'actions, empty': {...good, namesFile: namesOfTheApp.replaceAll("  register(", '  forget(')},
    'context keys, empty': {...good, executorFile: 'final contextMap = buildMap();'},
    'context keys, no file': {...good}..remove(executorFile),
    'mappings, empty': {...good, mappingFile: 'final jsonConfig = {};'},
    'mappings, no file': {...good}..remove(mappingFile),
  };
  final ids = await makeCommits(repo, commitsOf(versions));

  // Only in the folder. The check reads the commit.
  repo.write('$app_/lib/g.dart', "FunctionRegistry.register('onlyInTheFolder', f);");
  repo.write(mappingFile, 'final jsonConfig = {"onlyInTheFolder": {}};');

  await test('app code: functions of the app and of all packages, as in the test of the config rules', () async {
    final code = await AppCode.read(Git(repo.dir), ids['good']!);
    equal(code.known.flowFunctions, {'inTheApp', 'inAPackage', 'deeper'});
    equal(code.known.formFunctions, {'inTheMap', 'inTheForms'});
    equal(code.contextKeys, {'projectId', 'tenantId'});
    equal(code.mappings, {
      'delivery': {'models': <String, Object?>{}},
    });
  });

  for (final name in versions.keys.skip(1)) {
    await test('app code: $name', () async {
      final stop = await throwsA<Stop>(() => AppCode.read(Git(repo.dir), ids[name]!));
      equal(stop.message, 'The app commit has no ${name.split(',').first} that this check can read');
    });
  }

  await test('app code: a damaged clone does not have one of the files', () async {
    await repo.git(['read-tree', ids['good']!]);
    await repo.git(['update-index', '--add', '--cacheinfo', '100644,${'1234567890' * 4},$app_/lib/gone.dart']);
    final commit = await repo.git(['commit-tree', '-m', 'x', await repo.git(['write-tree', '--missing-ok'])]);
    // Not silently: the functions in that file would be false lines in part 4.
    equal((await throwsA<GitError>(() => AppCode.read(Git(repo.dir), commit))).command, 'cat-file');
  });
}

Future<void> newFindingsTests() async {
  const code = AppCode(
    known: AppNames(
      flowFunctions: {'known'},
      formFunctions: {'inForms'},
      conditionFunctions: {'abs'},
      actions: {'NAVIGATION', 'FETCH_TRANSFORMER_CONFIG'},
      permissionActions: {'REQUEST_PERMISSION'},
      screenTypes: {'FORM', 'TEMPLATE'},
      fieldFormats: {'text'},
      widgetFormats: {'card'},
      permissionFormats: {'card'},
      pageKeys: {'label', 'properties'},
      validationTypes: {'required'},
      entityTypes: {'TaskModel'},
      modules: {'A', 'B', 'C'},
      modulesNotFromServer: {},
    ),
    contextKeys: {'projectId'},
    mappings: {
      'delivery': {
        'models': {
          'TaskModel': {
            'projectId': '__context:projectId',
            'childName': '__context:childName',
            'dose': '__context:dose',
          },
        },
      },
    },
  );
  Map<String, Object?> screen(String name, {List<String> keys = const ['childName', 'dose'], String text = ''}) => {
        'name': name,
        'screenType': 'FORM',
        'label': text,
        'pages': [
          {
            'page': 'one',
            'onAction': [
              {'actionType': 'NAVIGATION'},
            ],
          },
        ],
        'onAction': [
          {
            'actionType': 'FETCH_TRANSFORMER_CONFIG',
            'properties': {
              'configName': 'delivery',
              'data': [
                for (final k in keys) {'key': k, 'value': 'x'},
              ],
            },
          },
        ],
      };
  Map<String, Object?> file(List<Object?> flows) => {'initialPage': 'S', 'flows': flows};
  List<String> ids(Map<String, Object?> ours, Map<String, Object?> server) =>
      [for (final f in newFindings(code, ours: ours, server: server)) f.id];

  await test('new findings: only those that our config does not have', () {
    final ours = screen('S', keys: ['childName'], text: '{{fn:both(a)}} {{fn:onlyOurs(a)}} {{fn:known(a)}}');
    final server = screen('S', keys: ['dose', 'madeUp'], text: '{{fn:both(a)}} {{fn:onlyServer(a)}} {{fn:known(a)}}');
    equal(ids({'A.json': file([ours])}, {'A.json': file([server])}), [
      'context-key-not-supplied | A.json | S:delivery | childName',
      'data-key-not-read | A.json | S:delivery | madeUp',
      'unknown-fn | A.json | S | onlyServer x1',
    ]);
  });

  await test('new findings: the same finding in another module is new', () {
    final config = file([screen('S', text: '{{fn:madeUp(a)}}')]);
    equal(
        ids({'A.json': config, 'B.json': file([])}, {'A.json': config, 'B.json': config}),
        ['unknown-fn | B.json | S | madeUp x1']);
  });

  await test('new findings: more of the same is new, less is not', () {
    Map<String, Object?> calls(int n) => {'A.json': file([screen('S', text: '{{fn:both(a)}} ' * n)])};
    equal(ids(calls(2), calls(3)), ['unknown-fn | A.json | S | both x3']);
    equal(ids(calls(2), calls(2)), <String>[]);
    equal(ids(calls(2), calls(1)), <String>[]);
  });

  await test('new findings: names that the app does not know', () {
    final server = {
      'initialPage': 'gone',
      'flows': [
        {
          'name': 'S',
          'screenType': 'LIST',
          'label': '{{fn:known(a)',
          'visible': '{{fn:inForms(a)}}',
          'body': [
            {
              'format': 'text',
              'onAction': [
                {'actionType': 'NAVIGATE'},
                {
                  'actionType': 'NAVIGATION',
                  'properties': {'name': 'gone'},
                },
              ],
            },
          ],
        },
      ],
    };
    equal(ids({'A.json': file([screen('S')])}, {'A.json': server}), [
      'malformed-fn | A.json | S | known x1',
      'unknown-action | A.json | S | NAVIGATE x1',
      'unknown-fn | A.json | S | inForms x1',
      'unknown-format | A.json | S | text x1',
      'unknown-screen | A.json | - | initialPage gone x1',
      'unknown-screen | A.json | S | NAVIGATION to gone x1',
      'unknown-screen | A.json | S | screenType LIST x1',
    ]);
  });

  await test('new findings: nothing about blocks of a form that never run, but about what the form does with a text', () {
    Map<String, Object?> form(Map<String, Object?> page) => file([
          {
            'name': 'S',
            'screenType': 'FORM',
            'pages': [
              {'page': 'p', ...page}
            ],
          },
        ]);
    const dead = {
      'format': 'button',
      'label': '{{fn:made(a)}}',
      'onAction': [
        {'actionType': 'NAVIGATE'}
      ],
    };
    equal(ids({'A.json': form({})}, {'A.json': form({'footer': [dead, dead], 'onAction': [dead]})}), <String>[]);
    equal(ids({'A.json': form({})}, {'A.json': form({'label': '{{fn:known(a)}}'})}),
        ['fn-in-form-text | A.json | S | known x1']);
  });

  await test('new findings: nothing about the files of modules, the report says that itself', () {
    // The app opens A, B and C. The server has one of them, with a name that phones do not read.
    equal(ids({}, {'A.json': {...file([screen('S')]), 'name': 'AA'}}), <String>[]);
    equal(ids({}, {'A.json': {...file([]), 'name': 'A'}}), <String>[]);
  });

  await test('new findings: actions on a page of a form are not among them', () {
    // Control: the rules do report them.
    final all = LintRules.all.contains(LintRules.formPageAction);
    isTrue(all, 'the rule is still there');
    equal(ids({'A.json': file([])}, {'A.json': file([screen('S')])}), <String>[]);
  });

  await test('new findings: only the modules that were compared', () {
    equal(ids({'A.json': file([])}, {}), <String>[]);
  });
}

// The report, made from finished results.

Commit commit(String id, String date, {String title = 'fix: a title', int parents = 1, int hour = 12}) => Commit(
      id: id.padRight(40, '0'),
      time: DateTime.parse('${date}T${'$hour'.padLeft(2, '0')}:00:00Z').millisecondsSinceEpoch ~/ 1000,
      date: date,
      parents: [for (var i = 0; i < parents; i++) '$i' * 40],
      title: title,
    );

/// A screen with a result. The number of places is that of [places], or else [count].
PartResult screen(String module, String name, Group group,
        {Commit? version,
        List<Commit> missing = const [],
        List<Place> places = const [],
        int? count,
        bool partly = false,
        bool newer = false}) =>
    PartResult(
        module: module,
        name: name,
        group: group,
        version: version,
        missing: missing,
        places: places,
        count: count ?? places.length,
        partly: partly,
        newer: newer);

Place change(String key, [Object? server = 'OLD', Object? ours = 'NEW']) =>
    Place([Step.key(key)], PlaceKind.value, server, ours);
const onlyThere = [Place([], PlaceKind.onlyOnServer, {}, notThere)];
const onlyHere = [Place([], PlaceKind.notOnServer, notThere, {})];
LintFinding finding(String rule, String file, String where, String detail) =>
    LintFinding(rule: rule, file: '$file.json', where: where, detail: detail);

final publicTexts = PublicTexts()
  ..add([
    'home', 'search', 'overview', 'DELIVERY', 'stock', 'issue', 'receipt', 'inbox', 'view', 'create', 'other', //
    'heading', 'label', 'value', 'icon', 'OLD', 'NEW', 'delivery', 'childName', 'REVERSE_TRANSFORM',
    '{{fn:publicFunction(x)}}',
  ]);

({String text, int exitCode}) report({
  int? changed,
  Map<String, String> notRun = const {},
  Map<String, String?> unread = const {},
  bool upToDate = true,
  int records = 1,
  List<PartResult> results = const [],
  List<LintFinding> findings = const [],
  Map<String, List<String>> doubleNames = const {},
}) {
  final made = makeReport(
      app: 'a1b2c3d4e5'.padRight(40, '0'),
      pin: 'c0ffee12'.padRight(40, '0'),
      changed: changed,
      notRun: notRun,
      unread: unread,
      upToDate: upToDate,
      records: records,
      results: results,
      findings: findings,
      doubleNames: doubleNames,
      public: publicTexts);
  nothingPrivate(made.text);
  isTrue(!made.text.contains('\r'), 'no Windows line ends');
  return made;
}

/// The lines below the heading that starts with [heading], up to the next one, without empty lines at the ends.
String section(String text, String heading) {
  final parts = text.split('\n## ');
  return parts.skip(1).firstWhere((p) => p.startsWith(heading), orElse: () => '').split('\n').skip(1).join('\n').trim();
}

/// Part [number] of the report, without its heading and without the last line of the report.
String part(int number, List<PartResult> results,
    {List<LintFinding> findings = const [], Map<String, List<String>> doubleNames = const {}}) {
  final text = section(report(results: results, findings: findings, doubleNames: doubleNames).text, '$number. ');
  final last = text.lastIndexOf('\n\nLook at: ');
  return last < 0 ? text : text.substring(0, last);
}

Future<void> reportTests() async {
  final first = commit('0000000', '2026-09-01');
  final one = commit('1111111', '2026-10-01', title: 'fix: a heading');
  final two = commit('2222222', '2026-10-02', title: 'feat: two cards');
  final merge = commit('3333333', '2026-09-30', title: 'Merge branch for the state of nowhere', parents: 2);
  final other = commit('de77445', '2026-06-03', title: 'feat: only for the state of nowhere');
  final later = commit('7654321', '2026-12-20', title: 'feat: later, for the state of nowhere');
  const same = Group.equal, missing = Group.missing, onlyServer = Group.onlyServer, elsewhere = Group.elsewhere;

  await test('report: the whole text, with something in all four parts', () {
    final made = report(
      changed: DateTime.utc(2026, 12, 15, 10).millisecondsSinceEpoch,
      notRun: {
        'STOCKREPORTS': 'our config does not have it',
        'CLOSEHOUSEHOLD': 'not in this file, or cut off',
      },
      upToDate: false,
      records: 10,
      results: [
        screen('REGISTRATION', 'home', same),
        screen('REGISTRATION', 'search', missing, version: first, missing: [two, one]),
        screen('REGISTRATION', 'overview', missing,
            version: one,
            missing: [two],
            partly: true,
            places: [change('heading'), change('label'), change('value'), change('icon')]),
        screen('REGISTRATION', 'DELIVERY', onlyServer,
            version: first,
            missing: [one, merge],
            places: [change('heading', 'zainabu'), change('value', 1, 2)],
            count: 5),
        screen('REGISTRATION', 'Zainabu Madeupson', onlyServer, places: onlyThere),
        screen('INVENTORY', 'stock', missing, version: first, missing: [one], places: onlyHere),
        screen('INVENTORY', 'issue', onlyServer, places: onlyHere),
        screen('INVENTORY', 'receipt', onlyServer, places: [change('heading')]),
        screen('COMPLAINTS', 'view', elsewhere, version: other),
        screen('COMPLAINTS', 'inbox', elsewhere, version: other, places: onlyThere),
        screen('COMPLAINTS', 'create', elsewhere, version: later, newer: true, partly: true, places: [change('label')]),
      ],
      findings: [
        finding('data-key-not-read', 'REGISTRATION', 'DELIVERY:delivery', 'childName'),
        finding('unknown-fn', 'REGISTRATION', '-', 'publicFunction'),
      ],
      doubleNames: {
        'INVENTORY': ['stock'],
      },
    );
    equal(made.text, '''
# Server config check

- App commit: `a1b2c3d4e`. Config commit: `c0ffee1`
- Last change on the server: 2026-12-15
- NOT RUN: STOCKREPORTS, our config does not have it
- NOT RUN: CLOSEHOUSEHOLD, not in this file, or cut off
- Other branches: not up to date, the fetch did not work
- This answer may be cut off: it has 10 records, and 10 is a usual limit
- 11 screens: 1 equal, 3 older than ours, 4 changed on the server, 3 as in another commit
- Not compared: option lists (enums) that phones get from a master

## 1. Not on the server yet. Paste only when phones have an app with this commit

- `2222222` 2026-10-02 feat: two cards
  REGISTRATION: search, overview (partly there)
- `1111111` 2026-10-01 fix: a heading
  REGISTRATION: search, DELIVERY (see part 2). INVENTORY: stock (not on the server)
- `3333333` 2026-09-30 (merge)
  REGISTRATION: DELIVERY (see part 2)

Partly there: some places are as in our config, some are older. $lookFirst

- REGISTRATION / overview, 4 places are not as in our config:
  - heading: server "OLD", ours "NEW"
  - label: server "OLD", ours "NEW"
  - value: server "OLD", ours "NEW"
  - icon: server "OLD", ours "NEW"

## 2. Only on the server. Pasting our file undoes it

- REGISTRATION / DELIVERY, 2 places. The rest is as in `0000000` of 2026-09-01
  - heading: server (text that is not in our repo, 7 characters), ours "NEW"
  - value: server 1, ours 2
- REGISTRATION / (name that is not in our repo, 17 characters): only on the server
- INVENTORY / issue: not on the server
- INVENTORY / receipt, 1 place. The rest is as in our config
  - heading: server "OLD", ours "NEW"

## 3. Same as another commit. Find out which one is right

- `7654321` 2026-12-20, newer than this app: COMPLAINTS: create (partly there)
- `de77445` 2026-06-03: COMPLAINTS: view, inbox (only on the server)

Partly there: some places are as in our config, some are as in the other commit. $lookFirst

- COMPLAINTS / create, 1 place is not as in our config:
  - label: server "OLD", ours "NEW"

## 4. Does not fit the app

- data-key-not-read, REGISTRATION: DELIVERY:delivery, childName
- two screens with one name, INVENTORY: stock
- unknown-fn, REGISTRATION: publicFunction

Look at: 3 screens in part 1, 4 in part 2, 3 in part 3, 3 lines in part 4, 2 modules that were not compared.
''');
    equal(made.exitCode, 1);
  });

  await test('report: nothing to look at', () {
    final made = report(results: [screen('REGISTRATION', 'home', same), screen('REGISTRATION', 'search', same)]);
    equal(made.text, '''
# Server config check

- App commit: `a1b2c3d4e`. Config commit: `c0ffee1`
- 2 screens: 2 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Nothing to look at.
''');
    equal(made.exitCode, 0);
  });

  await test('report: no network and exactly 10 records do not change the exit code', () {
    final results = [screen('REGISTRATION', 'home', same)];
    final made = report(results: results, upToDate: false, records: 10);
    equal(made.text, '''
# Server config check

- App commit: `a1b2c3d4e`. Config commit: `c0ffee1`
- Other branches: not up to date, the fetch did not work
- This answer may be cut off: it has 10 records, and 10 is a usual limit
- 1 screen: 1 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Nothing to look at, if the answer is complete.
''');
    equal(made.exitCode, 0);
    // The search in SETUP.md asks for 100.
    isTrue(
        report(results: results, records: 100)
            .text
            .contains('\n- This answer may be cut off: it has 100 records, and 100 is a usual limit\n'),
        '100 records');
    for (final records in [9, 11, 99, 101]) {
      final text = report(results: results, records: records).text;
      isTrue(!text.contains('cut off'), '$records records');
      isTrue(text.endsWith('\n\nNothing to look at.\n'), '$records records, the last line');
    }
  });

  await test('report: the last change is a day in UTC, the same on each machine', () {
    String day(int? changed) => report(changed: changed).text.split('\n').where((l) => l.startsWith('- Last')).join();
    equal(day(DateTime.utc(2026, 1, 2).millisecondsSinceEpoch), '- Last change on the server: 2026-01-02');
    equal(day(DateTime.utc(2026, 1, 2, 23, 59).millisecondsSinceEpoch), '- Last change on the server: 2026-01-02');
    equal(day(null), '');
    equal(day(9000000000000000), '', 'no date that Dart knows');
    equal(day(-9000000000000000), '', 'no date that Dart knows');
  });

  await test('report: only modules that were not compared', () {
    final made = report(notRun: {'INVENTORY': 'switched off on the server. New phones use the JSON in the APK, others keep the copy that they have'});
    equal(made.text, '''
# Server config check

- App commit: `a1b2c3d4e`. Config commit: `c0ffee1`
- NOT RUN: INVENTORY, switched off on the server. New phones use the JSON in the APK, others keep the copy that they have
- 0 screens: 0 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Look at: 1 module that was not compared.
''');
    equal(made.exitCode, 1);
  });

  await test('report: a record that no phone reads, its name only if it is public', () {
    final made = report(
      notRun: {'INVENTORY': 'not in this file, or cut off'},
      unread: {'stock': null, 'delivery': 'CLOSEHOUSEHOLD', 'Zainabu Madeupson': null, 'Zainabu madeupson': null},
    );
    const line = '- NOT RUN: (name that is not in our repo, 17 characters), phones do not read a module with this name\n';
    equal(made.text, '''
# Server config check

- App commit: `a1b2c3d4e`. Config commit: `c0ffee1`
- NOT RUN: INVENTORY, not in this file, or cut off
- NOT RUN: stock, phones do not read a module with this name
- NOT RUN: delivery, phones do not read a module with this name. They read CLOSEHOUSEHOLD, and "name" in our file is wrong
$line$line- 0 screens: 0 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Look at: 5 modules that were not compared.
''');
    equal(made.exitCode, 1);
    equal(report(unread: {'stock': null}).exitCode, 1);
  });

  await test('report: the last line has only the numbers that are not 0', () {
    String last(List<PartResult> results, {List<LintFinding> findings = const []}) {
      final made = report(results: results, findings: findings);
      equal(made.exitCode, 1);
      return made.text.trim().split('\n').last;
    }

    final p1 = screen('REGISTRATION', 'home', missing, version: first, missing: [one]);
    final p2 = screen('REGISTRATION', 'search', onlyServer, places: onlyThere);
    final p3 = screen('REGISTRATION', 'view', elsewhere, version: other);
    final fine = screen('REGISTRATION', 'other', same);
    final p4 = finding('unknown-fn', 'REGISTRATION', '-', 'publicFunction');
    equal(last([p1]), 'Look at: 1 screen in part 1.');
    equal(last([p2]), 'Look at: 1 screen in part 2.');
    equal(last([p3, p3]), 'Look at: 2 screens in part 3.');
    equal(last([p2, p2, p3]), 'Look at: 2 screens in part 2, 1 in part 3.');
    equal(last([p1, p2, p2]), 'Look at: 1 screen in part 1, 2 in part 2.');
    equal(last([fine], findings: [p4]), 'Look at: 1 line in part 4.');
    equal(last([p1], findings: [p4]), 'Look at: 1 screen in part 1, 1 line in part 4.');
  });

  await test('part 1: newest first, then the smallest ID, and each commit once', () {
    final a = commit('aaaaaaa', '2026-10-01'), b = commit('bbbbbbb', '2026-10-01');
    final evening = commit('ccccccc', '2026-10-01', hour: 20);
    // The same commit again, as another object.
    final again = commit('aaaaaaa', '2026-10-01');
    equal(
        part(1, [
          screen('REGISTRATION', 'home', missing, version: first, missing: [b, a]),
          screen('REGISTRATION', 'search', missing, version: first, missing: [again]),
          screen('INVENTORY', 'stock', missing, version: first, missing: [evening, b]),
        ]),
        '''
- `ccccccc` 2026-10-01 fix: a title
  INVENTORY: stock
- `aaaaaaa` 2026-10-01 fix: a title
  REGISTRATION: home, search
- `bbbbbbb` 2026-10-01 fix: a title
  REGISTRATION: home. INVENTORY: stock''');
  });

  await test('part 1: a title without web addresses, e-mail addresses and campaign IDs', () {
    String title(String text) {
      final c = commit('aaaaaaa', '2026-10-01', title: text);
      final line = part(1, [screen('REGISTRATION', 'home', missing, version: first, missing: [c])]).split('\n').first;
      isTrue(line.startsWith('- `aaaaaaa` 2026-10-01 '), line);
      return line.substring('- `aaaaaaa` 2026-10-01 '.length);
    }

    equal(title('fix: see https://private.example/a?b=c#d, now'), 'fix: see (web address) now');
    equal(title('fix: WWW.private.example and Http://private.example'), 'fix: (web address) and (web address)');
    equal(title('fix: asked by zainabu@private.example in x.json'), 'fix: asked by (e-mail) in x.json');
    equal(title('fix: https://zainabu@private.example/x <zainabu@private.example>'), 'fix: (web address) (e-mail)');
    equal(title('fix: $campaign, https://private.example/$campaign/x'), 'fix: (campaign ID), (web address)');
    equal(title('feat: 50 % @ home, 1/2, a:b, ß 漢 😀'), 'feat: 50 % @ home, 1/2, a:b, ß 漢 😀');
  });

  await test('part 1 and part 3: a screen that one side does not have at all', () {
    List<PartResult> some(Group group, {List<Commit> missing = const []}) => [
          screen('REGISTRATION', 'home', group, version: first, missing: missing, places: onlyHere),
          screen('REGISTRATION', 'search', group, version: first, missing: missing, places: onlyThere),
          screen('REGISTRATION', 'view', group, version: first, missing: missing),
          // Both sides have it, only with another value.
          screen('REGISTRATION', 'initialPage', group,
              version: first,
              missing: missing,
              partly: true,
              places: const [Place([], PlaceKind.value, 'OLD', 'NEW')]),
        ];
    String names(String search) => 'home (not on the server), search ($search), view, initialPage (partly there)';
    // "Only on the server" would be a riddle below "Not on the server yet".
    equal(part(1, some(missing, missing: [one])).split('\n')[1], '  REGISTRATION: ${names('deleted in our config')}');
    equal(part(3, some(elsewhere)).split('\n').first,
        '- `0000000` 2026-09-01: REGISTRATION: ${names('only on the server')}');
  });

  await test('partly there: the number of places, and up to 10 lines', () {
    String block(List<Place> places) {
      final home =
          screen('REGISTRATION', 'home', missing, version: first, missing: [one], partly: true, places: places);
      return part(1, [home]).split('$lookFirst\n\n').last;
    }

    equal(block([change('heading')]), '''
- REGISTRATION / home, 1 place is not as in our config:
  - heading: server "OLD", ours "NEW"''');
    equal(block([change('heading'), change('label'), change('value')]), '''
- REGISTRATION / home, 3 places are not as in our config:
  - heading: server "OLD", ours "NEW"
  - label: server "OLD", ours "NEW"
  - value: server "OLD", ours "NEW"''');
    // Five places, but only two lines.
    equal(block([for (var i = 0; i < 4; i++) change('heading'), change('label')]), '''
- REGISTRATION / home, 5 places are not as in our config:
  - heading: server "OLD", ours "NEW". Same in 3 more places
  - label: server "OLD", ours "NEW"''');
    // Somebody can have removed one of them by hand, so they are not cut after a few.
    final lines = block([for (var i = 0; i < 14; i++) change('heading', i)]).split('\n');
    equal([lines.first, lines.length, lines.last],
        ['- REGISTRATION / home, 14 places are not as in our config:', 12, '  - and 4 more']);
  });

  await test('partly there: only below the part of its screen', () {
    PartResult inPart1({required bool partly}) => screen('REGISTRATION', 'home', missing,
        version: first, missing: [one], partly: partly, places: [if (partly) change('heading')]);
    PartResult inPart3({required bool partly}) => screen('REGISTRATION', 'view', elsewhere,
        version: other, partly: partly, places: [if (partly) change('label')]);
    final both = [inPart1(partly: true), inPart3(partly: true)];
    isTrue(!part(1, both).contains('REGISTRATION / view'), 'not below part 1');
    isTrue(!part(3, both).contains('REGISTRATION / home'), 'not below part 3');
    isTrue(!part(1, [inPart1(partly: false), both.last]).contains('Partly there'), 'none in part 1');
    isTrue(!part(3, [both.first, inPart3(partly: false)]).contains('Partly there'), 'none in part 3');
  });

  await test('part 2: at most 10 lines for a screen', () {
    final text = part(2, [
      screen('REGISTRATION', 'other', same),
      screen('REGISTRATION', 'home', onlyServer, places: [for (var i = 0; i < 14; i++) change('heading', i)]),
    ]);
    equal(text.split('\n').first, '- REGISTRATION / home, 14 places. The rest is as in our config');
    equal(text.split('\n').length, 12, 'the screen, 10 places, and the rest');
    equal(text.split('\n').last, '  - and 4 more');
  });

  await test('part 2: names of the special parts are ours', () {
    equal(
        part(2, [
          screen('REGISTRATION', 'other', same),
          screen('REGISTRATION', 'initialPage', onlyServer, places: onlyThere),
          screen('PERMISSIONHANDLER', 'first screen', onlyServer, places: onlyHere),
          screen('PERMISSIONHANDLER', 'disabled', onlyServer, places: onlyThere),
        ]),
        '''
- REGISTRATION / initialPage: only on the server
- PERMISSIONHANDLER / first screen: not on the server
- PERMISSIONHANDLER / disabled: only on the server''');
  });

  // Without a limit it would have 10 lines, and "and 1 more".
  final far = [for (var i = 0; i < 11; i++) change('heading', i, 99)];
  final fromElsewhere = screen('COMPLAINTS', 'create', onlyServer, version: first, places: far, count: 12);
  const notOurs = 'This config is very different from all versions in our repo. Perhaps it was made in the console. '
      'So here is only the number of places for each screen, and part 1 does not name our commits for them:';

  await test('part 2: a config that was not made from our repo has one line for each screen', () {
    equal(
        part(2, [
          fromElsewhere,
          screen('INVENTORY', 'zainabu', onlyServer, places: onlyThere),
          screen('INVENTORY', 'stock', onlyServer, places: onlyHere),
          screen('INVENTORY', 'issue', missing, version: first, missing: [one]),
          screen('INVENTORY', 'receipt', onlyServer, places: [change('heading')]),
          for (var i = 0; i < 5; i++) fromElsewhere,
        ]),
        '''
$notOurs

- COMPLAINTS / create, 12 places
- INVENTORY / (name that is not in our repo, 7 characters): only on the server
- INVENTORY / stock: not on the server
- INVENTORY / receipt, 1 place
${List.filled(5, '- COMPLAINTS / create, 12 places').join('\n')}''');
  });

  await test('a config that was not made from our repo does not ask for our commits', () {
    // As history.dart gives it: the closest version is an old one of ours, so `missing` has our later commits.
    PartResult own(List<Commit> missing) =>
        screen('INVENTORY', 'stock', onlyServer, version: first, missing: missing, places: far);
    final some = [for (var i = 0; i < 10; i++) own([one])];
    isTrue(part(2, some).startsWith(notOurs), 'the short form');
    equal(part(1, some), '');
    // An older screen of ours is still named, and only with its own commits.
    equal(part(1, [own([one]), ...some, screen('REGISTRATION', 'home', missing, version: one, missing: [two])]),
        '- `2222222` 2026-10-02 feat: two cards\n  REGISTRATION: home');
  });

  await test('one small change in each screen does not make it a config of somebody else', () {
    // For example a key that the console adds. Then each place is shown, and our commits that are missing there too.
    final places = {
      'one place': [change('label')],
      // 40 places, but only one line.
      'the same change in each block': List.filled(40, change('label')),
    };
    places.forEach((what, places) {
      final some = [
        for (var i = 0; i < 16; i++)
          screen('INVENTORY', 'stock', onlyServer, version: first, missing: [one], places: places),
      ];
      final more = places.length == 1 ? '' : '. Same in 39 more places';
      final count = places.length == 1 ? '1 place' : '40 places';
      equal(part(2, some), List.filled(16, '- INVENTORY / stock, $count. The rest is as in `0000000` of 2026-09-01\n'
          '  - label: server "OLD", ours "NEW"$more').join('\n'), what);
      equal(part(1, some), '- `1111111` 2026-10-01 fix: a heading\n'
          '  INVENTORY: ${List.filled(16, 'stock (see part 2)').join(', ')}', what);
    });
  });

  await test('part 2: the name of the first page does not count for the short form', () {
    // Nearly each config has the same one, also a config that has nothing else of ours.
    List<PartResult> some(int firstPages, int screens) => [
          for (var i = 0; i < firstPages; i++) screen('REGISTRATION', initialPagePart, same),
          for (var i = 0; i < screens; i++) fromElsewhere,
        ];
    isTrue(part(2, some(7, 41)).startsWith(notOurs), 'not as equal ones');
    isTrue(!part(2, some(7, 9)).startsWith(notOurs), 'and not as one of the 10 that are needed');
    // Its lines do not count either: 50 in the 10 screens is not enough, but with the first pages it is 127 in 17.
    final firstPages = [for (var i = 0; i < 7; i++) screen('REGISTRATION', initialPagePart, onlyServer, places: far)];
    List<Place> lines(int n) => far.take(n).toList();
    isTrue(
        !part(2, [...firstPages, for (var i = 0; i < 10; i++) screen('INVENTORY', 'stock', onlyServer, places: lines(5))])
            .startsWith(notOurs),
        'nor its lines');
  });

  await test('part 2: the limits of the short form', () {
    bool isShort(int equal, int part2, int others) => part(2, [
          for (var i = 0; i < equal; i++) screen('REGISTRATION', 'home', same),
          for (var i = 0; i < part2; i++) fromElsewhere,
          for (var i = 0; i < others; i++) screen('REGISTRATION', 'view', elsewhere, version: other),
        ]).contains(notOurs);
    isTrue(!isShort(1, 9, 0), 'exactly 1 of 10 is equal');
    isTrue(isShort(1, 10, 0), 'less than 1 of 10 is equal');
    isTrue(!isShort(0, 5, 5), 'exactly half in part 2');
    isTrue(isShort(0, 6, 4), 'more than half in part 2');
    // One changed module of two screens says nothing about where the whole config is from.
    isTrue(!isShort(0, 9, 0), 'only 9 results');
    // Half of the lines that a screen can have. One screen that somebody wrote anew does not count for all.
    bool isShortWith(List<int> lines) => part(2, [
          for (final n in lines) screen('INVENTORY', 'stock', onlyServer, places: far.take(n).toList()),
        ]).contains(notOurs);
    isTrue(!isShortWith(List.filled(10, 5)), '5 lines for each screen');
    isTrue(isShortWith([...List.filled(9, 5), 6]), 'more than 5');
    final anew = [for (var i = 0; i < 500; i++) change('heading', i, 999)];
    isTrue(
        !part(2, [
          screen('INVENTORY', 'issue', onlyServer, places: anew),
          for (var i = 0; i < 9; i++) screen('INVENTORY', 'stock', onlyServer, places: [change('label')]),
        ]).contains(notOurs),
        'one screen with 500 places');
  });

  await test('part 3: a line for each commit, newest first, then the smallest ID. No title', () {
    final a = commit('aaaaaaa', '2026-10-01', title: 'state of nowhere');
    final b = commit('bbbbbbb', '2026-10-01', title: 'state of nowhere');
    equal(
        part(3, [
          screen('REGISTRATION', 'home', elsewhere, version: other),
          screen('REGISTRATION', 'search', elsewhere, version: b),
          screen('INVENTORY', 'stock', elsewhere, version: a),
          screen('INVENTORY', 'issue', elsewhere, version: other),
          screen('COMPLAINTS', 'view', elsewhere, version: later, newer: true),
        ]),
        '''
- `7654321` 2026-12-20, newer than this app: COMPLAINTS: view
- `aaaaaaa` 2026-10-01: INVENTORY: stock
- `bbbbbbb` 2026-10-01: REGISTRATION: search
- `de77445` 2026-06-03: REGISTRATION: home. INVENTORY: issue''');
  });

  await test('part 4: each word of the server only if it is public', () {
    String lines(List<LintFinding> findings) => part(4, [], findings: findings);
    const hidden7 = '(name that is not in our repo, 7 characters)';
    const lost = ' (not in transformer_config.dart)';
    // Names of screens, mappings and keys.
    equal(lines([finding('data-key-not-read', 'REGISTRATION', 'DELIVERY:zainabu', 'childName')]),
        '- data-key-not-read, REGISTRATION: DELIVERY:$hidden7, childName');
    equal(lines([finding('context-key-not-supplied', 'REGISTRATION', 'zainabu:delivery', 'zainabu')]),
        '- context-key-not-supplied, REGISTRATION: $hidden7:delivery, $hidden7');
    // A screen with a colon or a slash in its name.
    equal(lines([finding('data-key-not-read', 'REGISTRATION', 'home:zainabu/x:delivery', 'childName')]),
        '- data-key-not-read, REGISTRATION: (name that is not in our repo, 14 characters):delivery, childName');
    // The words of the rule itself stay.
    equal(lines([finding('unknown-transformer-config', 'REGISTRATION', 'home:REVERSE_TRANSFORM', 'zainabu$lost')]),
        '- unknown-transformer-config, REGISTRATION: home:REVERSE_TRANSFORM, $hidden7$lost');
    equal(lines([finding('unknown-transformer-config', 'REGISTRATION', 'home:REVERSE_TRANSFORM', 'delivery$lost')]),
        '- unknown-transformer-config, REGISTRATION: home:REVERSE_TRANSFORM, delivery$lost');
    equal(lines([finding('unknown-transformer-config', 'REGISTRATION', '?:REVERSE_TRANSFORM', '(no configName)')]),
        '- unknown-transformer-config, REGISTRATION: ?:REVERSE_TRANSFORM, (no configName)');
    equal(lines([finding('malformed-action-data', 'REGISTRATION', 'home:delivery', 'data is not a list')]),
        '- malformed-action-data, REGISTRATION: home:delivery, data is not a list');
    equal(lines([finding('malformed-action-data', 'REGISTRATION', 'home:delivery', 'entry without a String key')]),
        '- malformed-action-data, REGISTRATION: home:delivery, entry without a String key');
    // A rule of a later day: nothing is shown that we do not know.
    equal(lines([finding('new-rule', 'REGISTRATION', 'home/zainabu', 'zainabu holds x')]),
        '- new-rule, REGISTRATION: home/$hidden7, (name that is not in our repo, 15 characters)');
  });

  await test('part 4: a function is shown if a public text has this word, every other name only as a whole text', () {
    const hidden14 = '(name that is not in our repo, 14 characters)';
    equal(
        part(4, [], findings: [
          finding('unknown-fn', 'REGISTRATION', '-', 'publicFunction'),
          finding('unknown-fn', 'REGISTRATION', '-', 'zainabu'),
          finding('data-key-not-read', 'REGISTRATION', 'publicFunction:delivery', 'publicFunction'),
        ]),
        '''
- data-key-not-read, REGISTRATION: $hidden14:delivery, $hidden14
- unknown-fn, REGISTRATION: (name that is not in our repo, 7 characters)
- unknown-fn, REGISTRATION: publicFunction''');
  });

  await test('part 4: the rules for names, each name only if it is public', () {
    const hidden7 = '(name that is not in our repo, 7 characters)';
    LintFinding counted(String rule, String where, String detail, [int count = 1]) =>
        LintFinding(rule: rule, file: 'REGISTRATION.json', where: where, detail: detail, count: count);
    String line(LintFinding f) => part(4, [], findings: [f]);
    equal(line(counted('unknown-fn', 'home', 'publicFunction', 3)),
        '- unknown-fn, REGISTRATION: home, publicFunction x3');
    equal(line(counted('unknown-fn', 'zainabu', 'zainabu')), '- unknown-fn, REGISTRATION: $hidden7, $hidden7');
    equal(line(counted('malformed-fn', 'home', 'publicFunction')), '- malformed-fn, REGISTRATION: home, publicFunction');
    equal(line(counted('malformed-fn', 'home', 'zainabu', 2)), '- malformed-fn, REGISTRATION: home, $hidden7 x2');
    equal(line(counted('malformed-fn', 'home', '(no name)')), '- malformed-fn, REGISTRATION: home, (no name)');
    equal(line(counted('fn-in-form-text', 'home', 'publicFunction')),
        '- fn-in-form-text, REGISTRATION: home, publicFunction');
    equal(line(counted('fn-in-form-text', 'home', 'zainabu')), '- fn-in-form-text, REGISTRATION: home, $hidden7');
    equal(line(counted('unknown-action', 'home', 'zainabu')), '- unknown-action, REGISTRATION: home, $hidden7');
    equal(line(counted('unknown-action', 'home', '(empty)')), '- unknown-action, REGISTRATION: home, (empty)');
    equal(line(counted('unknown-format', 'home', 'icon')), '- unknown-format, REGISTRATION: home, icon');
    equal(line(counted('unknown-format', 'home', 'zainabu')), '- unknown-format, REGISTRATION: home, $hidden7');
    const words = [
      'NAVIGATION to', 'BACK_NAVIGATION to', 'popUntilPageName', 'conditionalNavigateTo', 'initialPage', 'screenType' //
    ];
    for (final what in words) {
      equal(line(counted('unknown-screen', 'home', '$what stock')), '- unknown-screen, REGISTRATION: home, $what stock');
      equal(line(counted('unknown-screen', 'home', '$what zainabu')),
          '- unknown-screen, REGISTRATION: home, $what $hidden7');
      equal(line(counted('unknown-screen', '-', '$what (empty)')), '- unknown-screen, REGISTRATION: $what (empty)');
    }
    // What looks like a word or a count of the rule itself can be from the server.
    equal(line(counted('unknown-action', 'home', 'initialPage zainabu')),
        '- unknown-action, REGISTRATION: home, (name that is not in our repo, 19 characters)');
    equal(line(counted('unknown-format', 'home', 'zain x5')), '- unknown-format, REGISTRATION: home, $hidden7');
  });

  await test('part 4: sorted, no line twice, and our file of the permission page under its module', () {
    equal(
        part(4, [], findings: [
          finding('unknown-fn', 'REGISTRATION', '-', 'zainabu'),
          finding('unknown-fn', 'REGISTRATION', '-', 'Zainabu'),
          finding('unknown-fn', 'PERMISSION_HANDLER', '-', 'publicFunction'),
          finding('data-key-not-read', 'REGISTRATION', 'DELIVERY:delivery', 'childName'),
        ], doubleNames: {
          'INVENTORY': ['zainabu', 'stock'],
          'COMPLAINTS': [],
        }),
        '''
- data-key-not-read, REGISTRATION: DELIVERY:delivery, childName
- two screens with one name, INVENTORY: (name that is not in our repo, 7 characters)
- two screens with one name, INVENTORY: stock
- unknown-fn, PERMISSIONHANDLER: publicFunction
- unknown-fn, REGISTRATION: (name that is not in our repo, 7 characters)''');
    final made = report(findings: [
      finding('unknown-fn', 'REGISTRATION', '-', 'zainabu'),
      finding('unknown-fn', 'REGISTRATION', '-', 'Zainabu'),
    ]);
    isTrue(made.text.endsWith('\nLook at: 1 line in part 4.\n'), 'the number of lines, not of findings');
  });
}

Future<void> moduleTests(Directory tool) async {
  await test('modules: the check reads the same ones as the app of this clone', () {
    final sources = [
      for (final f in Directory.fromUri(tool.uri.resolve('../../$app_/lib')).listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart')) f.readAsStringSync(),
    ];
    final app = AppNames.fromSources(sources);
    equal(app.modulesNotFromServer, notFromServer);
    equal({...modules.keys, ...notFromServer}, app.modules);
    equal(modules.length + notFromServer.length, app.modules.length, 'no module in both');
    modules.forEach((module, path) => equal(path, pathOf(module)));
  });
}

// The whole check, on a small app repo and a small config repo.

const tenant = 'xx.nowhere', campaign = 'CMP-2099-01-02-000042';

Map<String, Object?> page(String name, String heading, List<String> cards) => {
      'screenType': 'TEMPLATE',
      'name': name,
      'heading': heading,
      'body': [
        for (final card in cards) {'format': 'card', 'fieldName': card, 'label': 'label of $card'},
      ],
    };

/// The file of a module in the config repo. Not taken from the tool: a wrong name there must be noticed.
String pathOf(String module) => 'json/${module == 'PERMISSIONHANDLER' ? 'PERMISSION_HANDLER' : module}.json';

/// Our config after the [step]th commit. The pin is step 4. Each call gives a new copy, which a case may change.
Map<String, Map<String, Object?>> configAt(int step) => (jsonDecode(jsonEncode(_configAt(step))) as Map).cast();

Map<String, Object?> _configAt(int step) => {
      'REGISTRATION': {
        'name': 'REGISTRATION',
        'initialPage': 'home',
        'flows': [
          page('home', step < 3 ? 'HOME_OLD' : 'HOME_NEW', ['search', if (step > 1) 'create']),
          page('search', step < 3 ? 'SEARCH_OLD' : 'SEARCH_NEW', ['byName', 'byPhone']),
          page('overview', step < 5 ? 'OVERVIEW' : '{{fn:newFunction(x)}}', ['edit']),
          {
            'screenType': 'FORM',
            'name': 'DELIVERY',
            'pages': [
              {
                'page': 'details',
                'properties': [
                  {'fieldName': 'dose', 'schemaCode': 'HCM.DOSES', 'enums': ['ONE']},
                  if (step > 3) {'fieldName': 'date', 'label': 'DATE'},
                ],
              },
            ],
            'onAction': [
              {
                'actionType': 'FETCH_TRANSFORMER_CONFIG',
                'properties': {
                  'configName': 'delivery',
                  'data': [
                    {'key': 'childName', 'value': '{{child}}'},
                  ],
                },
              },
            ],
          },
        ],
      },
      'INVENTORY': {
        'name': 'INVENTORY',
        'flows': [
          page('stock', 'STOCK', ['sent', 'lost', 'left']),
          page('receipt', '{{fn:unknownOnBothSides(x)}}', ['sent', 'lost', 'left']),
          page('issue', 'ISSUE', ['sent', 'lost', 'left']),
          page('returns', 'RETURNS', ['sent', 'lost', 'left']),
        ],
      },
      'STOCKRECONCILIATION': {'flows': [page('count', 'COUNT', [])]},
      'STOCKREPORTS': {'flows': [page('reports', 'REPORTS', [])]},
      // Twice in our config, too: that is not a line for each check.
      'HFREFERRAL': {'flows': [page('referral', 'the app keeps the last one', []), page('referral', 'REFERRAL', [])]},
      'COMPLAINTS': {'flows': [page('inbox', 'INBOX', ['open']), page('view', 'VIEW', [])]},
      'CLOSEHOUSEHOLD': {
        // As in our real file: not the name that phones read.
        'name': 'CLOSEDHOUSEHOLD',
        'flows': [
          page('close', 'CLOSE', []),
          if (step < 3) page('reasons', 'REASONS', []),
          if (step > 3) page('reopen', 'REOPEN', []),
        ],
      },
      'PERMISSIONHANDLER': {'flows': [page('permissions', 'PERMISSIONS', ['camera'])]},
    };

/// This module on the branch `other`: one screen changed, one taken away, and one more.
final otherComplaints = {
  'flows': [page('inbox', 'INBOX_OTHER', ['open']), page('outbox', 'OUTBOX', [])],
};

/// The screen [name] of a module.
Map<String, Object?> screenIn(Map<String, Object?> config, String name) =>
    (config['flows'] as List).cast<Map<String, Object?>>().firstWhere((s) => s['name'] == name);

/// Puts [screen] in the place of the one with its name.
void replace(Map<String, Object?> config, Map<String, Object?> screen) {
  final flows = config['flows'] as List;
  flows[flows.indexWhere((s) => (s as Map)['name'] == screen['name'])] = screen;
}

/// One record as the server saves it. A user, the tenant and the campaign ID are in each one.
Map<String, Object?> record(String module, Map<String, Object?> config,
        {bool active = true, bool selected = true, int? changed, String project = campaign}) =>
    {
      'id': '11111111-2222-3333-4444-555555555555',
      'tenantId': tenant,
      'schemaCode': 'HCM-ADMIN-CONSOLE.FormConfig',
      'uniqueIdentifier': '$module.$project',
      'data': {...config, 'name': module, 'project': project, 'isSelected': selected, 'version': 17, 'active': true},
      'isActive': active,
      'auditDetails': {
        'createdBy': 'user-4711',
        'lastModifiedBy': 'user-4711',
        'createdTime': 1,
        'lastModifiedTime': changed ?? DateTime.utc(2026, 12, 1, 12).millisecondsSinceEpoch,
      },
    };

Map<String, Object?> answer(Map<String, Map<String, Object?>> config, [List<Object?> more = const []]) => {
      'ResponseInfo': null,
      'mdms': [for (final e in config.entries) record(e.key, e.value), ...more],
    };

/// What a run gave. [message]: the last line on the screen.
class Result {
  Result(this.code, this.report, this.screen);
  final int code;
  final String report;
  final List<String> screen;
  String get message => screen.last;
}

/// A small app repo with a config clone, the config repo "on GitHub", and a folder for the saved answer.
class Small {
  Small._(this.root, this.app, this.github, this.clone, this.saved, this.config, this.apps);
  final String root;
  final TestRepo app, github, clone;

  /// The name of the saved answer, too, holds a person, a campaign ID and a state.
  final File saved;

  /// Commits of the config repo and of the app repo.
  final Map<String, String> config, apps;

  static const folder = 'apps/health_campaign_field_worker_app/assets/configs';

  static Future<Small> create(String root) async {
    Map<String, String> files(Map<String, Map<String, Object?>> config) => {
          for (final e in config.entries) pathOf(e.key): '${const JsonEncoder.withIndent('  ').convert(e.value)}\n',
        };
    final github = await TestRepo.create('$root/our config');
    NewCommit step(int number, String title, String date) => (
          name: '$number',
          branch: 'main',
          after: number == 1 ? null : '${number - 1}',
          title: title,
          date: date,
          files: files(configAt(number)),
        );
    NewCommit from(String after, String branch, String title, String date, Map<String, String> files) =>
        (name: branch, branch: branch, after: after, title: title, date: date, files: files);
    final config = await makeCommits(github, [
      step(1, 'first version', '2026-01-01'),
      step(2, 'feat: create on home (ɗ, é)', '2026-02-02'),
      step(3, 'fix: headings of home and search', '2026-03-03'),
      from('3', 'last-month', 'a branch without a change', '2026-03-04', files(configAt(3))),
      from('3', 'other', 'feat: inbox for the state of nowhere', '2026-03-10', {
        ...files(configAt(3)),
        ...files({'COMPLAINTS': otherComplaints}),
      }),
      step(4, 'feat: date of delivery', '2026-04-04'),
      from('4', 'broken', 'broken', '2026-04-05',
          {...files(configAt(4)), pathOf('INVENTORY'): '{\n"flows": [\n"text without an end\n]}'}),
      from('4', 'without', 'without', '2026-04-06', files(configAt(4))..remove(pathOf('STOCKREPORTS'))),
      step(5, 'feat: later', '2026-05-05'),
    ]);

    final app = await TestRepo.create('$root/our app');
    // The config clone of a developer: at an old commit, with unsaved work. Only a fetch brings the pin.
    final clone = await TestRepo.create('${app.dir}/$folder');
    await clone.git(['remote', 'add', 'origin', github.dir]);
    await clone.git(['fetch', '-q', 'origin', 'last-month']);
    await clone.git(['checkout', '-q', '-b', 'my-work', config['1']!]);
    // Texts that are not public: they are in a commit that nobody pushed, and in a second remote, a private one.
    clone.write(pathOf('REGISTRATION'), jsonEncode({
      'flows': [page('Zainabu Madeupson', 'zainabu@private.example', ['user-4711', '08099912345'])],
    }));
    final private = await clone.commit('not pushed', date: '2026-04-30');
    await clone.git(['update-ref', 'refs/remotes/private/main', private]);
    await clone.git(['tag', 'a-tag']);
    clone.write('json/REGISTRATION.json', '{"flows": [{"name": "unsaved work"}]}');
    clone.write('json/NEW.json', '{}');

    const pinFile = 'tools/release/settings-pin.json';
    String pin(String commit, {String? repo}) =>
        jsonEncode({'repo': repo ?? github.dir, 'branch': 'main', 'commit': commit});
    final code = {
      '.gitignore': '/$app_/build/\n/$folder/\n',
      pinFile: pin(config['4']!),
      '$app_/lib/functions.dart': "FunctionRegistry.register('known', f);\n",
      namesFile: namesOfTheApp,
      executorFile: 'final contextMap = {\n  "projectId": 1,\n};\n',
      mappingFile: '''
final jsonConfig = {
  "delivery": {"childName": "__context:childName"},
  "mappingOfTheApp": {"x": "__context:keyOfTheApp"},
};
''',
    };
    final versions = {
      'good': code,
      'no pin': {...code}..remove(pinFile),
      'pin without a commit': {...code, pinFile: '{"repo": "x"}'},
      'pin that is not JSON': {...code, pinFile: '{\n"repo": madeupson'},
      'pin that is a branch': {...code, pinFile: pin('main')},
      'pin that is nowhere': {...code, pinFile: pin('1234567890' * 4)},
      'pin that nobody pushed': {...code, pinFile: pin(private)},
      'no network': {...code, pinFile: pin(config['4']!, repo: '$root/not there')},
      'pin of a broken config': {...code, pinFile: pin(config['broken']!)},
      'pin without a module': {...code, pinFile: pin(config['without']!)},
      'no context keys': {...code}..remove(executorFile),
      'mappings with code': {...code, mappingFile: 'final jsonConfig = {\n  "a": madeupson(),\n};\n'},
    };
    final apps = await makeCommits(app, commitsOf(versions));
    // The folder of the app is at another place than the commit: another pin, and a function more.
    await app.git(['reset', '-q', '--hard', apps['good']!]);
    app.write(pinFile, pin(config['1']!));
    app.write('$app_/lib/functions.dart',
        "FunctionRegistry.register('known', f);\nFunctionRegistry.register('newFunction', f);\n");

    for (final repo in [app, clone]) {
      Directory('${repo.dir}/.git/hooks').deleteSync(recursive: true);
    }
    final saved = File('$root/Zainabu Madeupson/mdms $campaign state of nowhere.json')..createSync(recursive: true);
    return Small._(root, app, github, clone, saved, config, apps);
  }

  /// The same with another folder of the app.
  Small withApp(TestRepo other) => Small._(root, other, github, clone, saved, config, apps);

  File get report => File('${app.dir}/$reportPath');

  /// A fetch brings objects and our own refs, and the report has its own folder. Nothing else may change.
  static final _mayChange = RegExp(r'/(\.git/objects|\.git/refs/server-config|build/server-config)$');

  /// All files that must stay as they are, with their time and content.
  Map<String, String> state() {
    final files = <String, String>{};
    void add(Directory folder) {
      for (final entry in folder.listSync()) {
        if (_mayChange.hasMatch(entry.path.replaceAll('\\', '/'))) continue;
        if (entry is Directory) add(entry);
        if (entry is File) files[entry.path] = '${entry.lastModifiedSync()} ${latin1.decode(entry.readAsBytesSync())}';
      }
    }

    add(Directory(app.dir));
    add(saved.parent);
    return files;
  }

  /// Runs the check on [content]: bytes, or data that is saved as JSON. The checks at its end are for every case.
  Future<Result> check(Object? content,
      {String app = 'good',
      List<String>? args,
      List<String> more = const [],
      String project = campaign,
      bool oldReport = true}) async {
    saved.writeAsBytesSync(content is List<int> ? content : utf8.encode(jsonEncode(content)));
    if (oldReport) {
      report
        ..createSync(recursive: true)
        ..writeAsStringSync('the old report');
    }
    final before = state();
    final out = StringBuffer();
    final code = await run(args ?? ['--app', apps[app]!, ...more, saved.path], repoRoot: this.app.dir, out: out);

    final after = state();
    final paths = {...before.keys, ...after.keys};
    equal([for (final path in paths) if (before[path] != after[path]) path], <String>[], 'changed files:');
    final text = report.existsSync() ? report.readAsStringSync() : '';
    nothingPrivate(text);
    final screen = '$out', first = 'Not in the report: campaign $project, tenant $tenant\n';
    if (code == 2) {
      isTrue(!report.existsSync(), 'no report after exit code 2');
      var lines = const LineSplitter().convert(screen.replaceFirst(first, ''));
      // Only here the IDs are shown one by one, because the developer has to pick one.
      if (lines.last.startsWith('This file has ')) lines = [for (final l in lines) if (!l.startsWith('CMP-')) l];
      nothingPrivate(lines.join('\n'));
    } else {
      // Private words are only in the first line and in the lines below the report.
      isTrue(screen.startsWith('$first$text'), 'campaign and report on the screen:\n$screen');
      final rest = const LineSplitter().convert(screen.substring(first.length + text.length));
      equal(rest.last, 'Report: $reportPath');
      for (final line in rest.take(rest.length - 1)) {
        isTrue(RegExp(r'^Not in the report: unknown-fn, [A-Z]+: \w+$').hasMatch(line), 'an unknown function: $line');
      }
    }
    return Result(code, text, const LineSplitter().convert(screen));
  }

  /// The message of a case with exit code 2.
  Future<String> stop(Object? content, {String app = 'good', List<String>? args, List<String> more = const []}) async {
    final result = await check(content, app: app, args: args, more: more);
    equal(result.code, 2, result.report);
    return result.message;
  }
}

/// All keys in the order of the alphabet, at every level.
Object? sorted(Object? value) => switch (value) {
      Map() => {for (final key in value.keys.toList()..sort()) key: sorted(value[key])},
      List() => [for (final item in value) sorted(item)],
      _ => value,
    };

Future<void> runTests(Small small, Directory tool) async {
  String short(String step) => small.config[step]!.substring(0, 7);
  String head(String app, [String pin = '4']) =>
      '# Server config check\n\n- App commit: `${small.apps[app]!.substring(0, 9)}`. Config commit: `${short(pin)}`\n';

  // From here on the current folder is one that has nothing to do with the repos.
  final before = Directory.current;
  Directory.current = Directory('${small.root}/some other folder')..createSync();
  try {
    final good = small.apps['good']!, file = small.saved.path;
    await test('exit code 2: wrong use shows the usage', () async {
      final wrong = [
        <String>[],
        [file],
        ['--app', good],
        ['--app'],
        [file, '--app'],
        ['--app', good, '--app', good, file],
        ['--app', good, '--project', 'a', '--project', 'a', file],
        ['--app', good, file, file],
        ['--app', good, '--madeupson', file],
        ['--app', '--project', 'a', file],
        ['--app', good, '--project', '--app', file],
        ['--app', '', file],
        ['--app', good, '--project', '', file],
        ['--app', good, ''],
        ['--help'],
      ];
      for (final args in wrong) {
        final result = await small.check(answer(configAt(4)), args: args);
        equal(result.code, 2, '$args');
        equal(result.screen, [
          'Usage: dart tools/server_config/check.dart --app <app commit> [--project <campaign ID>] <saved answer>',
          '  --app      the commit of the app that phones run',
          '  --project  needed only if the file has more than one campaign',
        ], '$args');
      }
    });

    await test('exit code 2: the saved file', () async {
      equal(await small.stop('', args: ['--app', good, '$file madeupson']), 'The file is not there');
      equal(await small.stop('', args: ['--app', good, small.saved.parent.path]), 'The file is not there');
      equal(await small.stop([0x7B, 0xFF, 0x7D]), 'The file is not UTF-8 text');
      equal(await small.stop(<int>[]), 'The file is empty');
      const line = '"name": "Zainabu Madeupson", 08099912345 zainabu@private.example user-4711';
      equal(await small.stop(utf8.encode('{"mdms": [\n{"data": {\n$line\n}}]}')), 'The file is not valid JSON, line 3');
      equal(await small.stop({'mdms': [{'data': {'name': 'INVENTORY', 'flows': ['@{name=Zainabu Madeupson}']}}]}),
          'PowerShell cut this file: its deeper parts are missing. '
          'Save the answer again with the curl command in docs/release/SETUP.md');
      equal(await small.stop({'mdms': []}),
          'The file has no config records. Save the whole answer of the search for HCM-ADMIN-CONSOLE.FormConfig');
    });

    await test('exit code 2: a saved file that cannot be read', () async {
      final locked = File('Zainabu Madeupson.json')..writeAsStringSync('{}');
      final lock = locked.openSync(mode: FileMode.append)..lockSync(); // On Windows nobody else can read it now.
      if (!Platform.isWindows) Process.runSync('chmod', ['0', locked.path]);
      try {
        locked.readAsBytesSync();
        stdout.writeln('NOT TRIED: a file that cannot be read. This user can read each file');
        return;
      } on FileSystemException {
        equal(await small.stop('', args: ['--app', good, locked.path]), 'The file cannot be read');
      } finally {
        lock.closeSync();
      }
    });

    await test('exit code 2: a file that git could add to a repo', () async {
      const message = 'Git could add this file to a repo. Move it out of the repo first';
      Future<String> inRepo(String path) async {
        final copy = File('${small.app.dir}/$path')
          ..createSync(recursive: true)
          ..writeAsStringSync('no JSON');
        try {
          return await small.stop('', args: ['--app', good, copy.path]);
        } finally {
          copy.deleteSync();
        }
      }

      equal(await inRepo('mdms.json'), message);
      equal(await inRepo('docs/Zainabu Madeupson.json'), message);
      equal(await inRepo('${Small.folder}/json/mdms.json'), message, 'the config repo');
      // Such a sign in front is an order for git. Windows does not have names with it.
      if (!Platform.isWindows) equal(await inRepo(':(x)mdms.json'), message);
      // Git ignores this folder, so the check goes on.
      equal(await inRepo('$app_/build/mdms.json'), 'The file is not valid JSON, line 1');
    });

    await test('exit code 2: several campaigns, or not the one that was named', () async {
      const other = 'CMP-2099-other', message = 'This file has 2 campaigns. Name one: --project <campaign ID>';
      final config = configAt(4)['INVENTORY']!;
      final two = {
        'mdms': [record('INVENTORY', config), record('INVENTORY', config, project: other)],
      };
      equal((await small.check(two)).screen, [campaign, other, message]);
      // If no record counts, all of them are looked at.
      final off = {
        'mdms': [
          record('INVENTORY', config, active: false),
          record('INVENTORY', config, selected: false, project: other),
        ],
      };
      equal((await small.check(off)).screen, [campaign, other, message]);
      equal(await small.stop(two, more: ['--project', 'CMP-2099-x']), 'The file has no record of this campaign');
    });

    await test('exit code 2: the app commit and its pin', () async {
      final sent = answer(configAt(4));
      for (final app in ['abcdef1', 'no such branch', 'HEAD~100']) {
        equal(await small.stop(sent, args: ['--app', app, file]),
            'This clone does not have the app commit. Run git fetch', app);
      }
      for (final app in ['no pin', 'pin without a commit', 'pin that is a branch']) {
        equal(await small.stop(sent, app: app),
            'This app commit does not name a config commit: it is older than 2026-12-22, or of another branch. '
            'See "App commit" in docs/release/SETUP.md', app);
      }
      equal(await small.stop(sent, app: 'pin that is not JSON'), 'The pin of the app commit is not valid JSON, line 2');
      equal(await small.stop(sent, app: 'pin that is nowhere'),
          'The config folder does not have the pinned commit. Run: bash tools/release/get_settings.sh');
    });

    const notOnGitHub =
        'The pinned commit is not on GitHub, as far as this machine knows. Push it, or run this again online';
    await test('exit code 2: a pinned commit that is only on this machine', () async {
      // All texts and titles in the history of a pin count as public, and those of this one are not.
      equal(await small.stop(answer(configAt(4)), app: 'pin that nobody pushed'), notOnGitHub);
    });

    await test('exit code 2: a first run without a network', () async {
      // As after get_settings.sh: the clone has the pin, but no branch that this check fetched.
      await small.clone.git(['fetch', '-q', 'origin', 'main']);
      final refs = await small.clone.git(['for-each-ref', '--format=%(refname)', 'refs/server-config/']);
      for (final ref in const LineSplitter().convert(refs)) {
        await small.clone.git(['update-ref', '-d', ref]);
      }
      equal(await small.stop(answer(configAt(4)), app: 'no network'), notOnGitHub);
    });

    await test('exit code 2: two active records of one module', () async {
      final sent = answer(configAt(4), [record('INVENTORY', {'flows': []})]);
      equal(await small.stop(sent), 'Two active records of INVENTORY. Switch one off, then save the answer again');
    });

    await test('exit code 2: our config is broken', () async {
      equal(await small.stop(answer(configAt(4)), app: 'pin of a broken config'),
          'json/INVENTORY.json of our config is not valid JSON, line 3');
    });

    await test('exit code 2: the code of the app cannot be read', () async {
      // The other two are in [appCodeTests].
      equal(await small.stop(answer(configAt(4)), app: 'no context keys'),
          'The app commit has no context keys that this check can read');
      equal(await small.stop(answer(configAt(4)), app: 'mappings with code'),
          'The mappings of the app commit are not plain data, line 2');
    });

    await test('exit code 2: the old report cannot be deleted', () async {
      // A folder in its place: that fails on each system.
      if (small.report.existsSync()) small.report.deleteSync();
      final blocked = Directory('${small.report.path}/x')..createSync(recursive: true);
      final out = StringBuffer();
      equal(await run(['--app', good, file], repoRoot: small.app.dir, out: out), 2);
      equal('$out', 'The old report cannot be deleted. Close it in other programs\n');
      blocked.parent.deleteSync(recursive: true);
    });

    await test('exit code 2: the config folder', () async {
      const message = 'The config folder is not there. Run: bash tools/release/get_settings.sh';
      final sent = answer(configAt(4));
      // The same app repo once more, for the harm that follows.
      await small.app.git(['clone', '-q', '--no-checkout', small.app.dir, '${small.root}/app 2']);
      final other = small.withApp(await TestRepo.create('${small.root}/app 2'));
      equal(await other.stop(sent), message, 'no folder');
      // Git now answers for the app repo around this folder.
      other.app.write('${Small.folder}/json/INVENTORY.json', '{}');
      equal(await other.stop(sent), message, 'no repo of its own');

      // A clone with only the last commits: older versions of ours would look like changes of somebody else.
      final folder = Directory('${other.app.dir}/${Small.folder}')..deleteSync(recursive: true);
      await small.app.git(['clone', '-q', '--depth', '1', '${Uri.file(small.github.dir)}', folder.path]);
      equal(await other.stop(sent),
          'The config folder does not have all of its history. Run in this folder: git fetch --unshallow');
      folder.deleteSync(recursive: true);

      final config = await TestRepo.create(folder.path);
      // An empty clone, and no network.
      equal(await other.stop(sent, app: 'no network'),
          'The config folder does not have the pinned commit. Run: bash tools/release/get_settings.sh');
      isTrue(await fetchBranches(Git(config.dir), small.github.dir), 'the branches are there');
      // A clone with a fault: git says so, and no text of git is on the screen.
      final tree = await config.git(['rev-parse', '${small.config['4']}^{tree}']);
      File('${config.dir}/.git/objects/${tree.substring(0, 2)}/${tree.substring(2)}').renameSync('${config.dir}/tree');
      equal(await other.stop(sent), 'git log did not work');
    });

    await test('run: our config, only written in another way, gives exit code 0', () async {
      final config = configAt(4);
      final delivery = screenIn(config['REGISTRATION']!, 'DELIVERY');
      final dose = (((delivery['pages'] as List).first as Map)['properties'] as List).first as Map;
      dose['enums'] = ['a phone replaces this list'];
      final text = const JsonEncoder.withIndent('  ').convert(sorted(answer(config, [
        // A campaign without an active record is no second campaign.
        record('REGISTRATION', {'flows': []}, project: 'another campaign', active: false),
      ])));
      final bytes = [0xEF, 0xBB, 0xBF, ...utf8.encode(text.replaceAll('\n', '\r\n'))];
      final result = await small.check(bytes);
      equal(result.report, """
${head('good')}- Last change on the server: 2026-12-01
- 17 screens: 17 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Nothing to look at.
""");
      equal(result.code, 0);
    });

    // Phones do not read this module from the server.
    final attendance = record('ATTENDANCE', {'flows': [page('zainabu', '{{fn:zainabu(x)}}', [])]});

    await test('run: exactly 10 records may be cut off, but the exit code is still 0', () async {
      final result = await small.check(answer(configAt(4), [attendance, attendance]));
      equal(result.report, """
${head('good')}- Last change on the server: 2026-12-01
- This answer may be cut off: it has 10 records, and 10 is a usual limit
- 17 screens: 17 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Nothing to look at, if the answer is complete.
""");
      equal(result.code, 0);
    });

    await test('run: one older screen names exactly the commits since then that changed it', () async {
      final config = configAt(4);
      replace(config['REGISTRATION']!, screenIn(configAt(1)['REGISTRATION']!, 'home'));
      // This is the first check in a new clone: the folder of the report is not there.
      Directory('${small.app.dir}/$app_/build').deleteSync(recursive: true);
      final result = await small.check(answer(config), oldReport: false);
      equal(result.report, """
${head('good')}- Last change on the server: 2026-12-01
- 17 screens: 16 equal, 1 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

## 1. Not on the server yet. Paste only when phones have an app with this commit

- `${short('3')}` 2026-03-03 fix: headings of home and search
  REGISTRATION: home
- `${short('2')}` 2026-02-02 feat: create on home (ɗ, é)
  REGISTRATION: home

Look at: 1 screen in part 1.
""");
      equal(result.code, 1);
    });

    await test('run: a short ID of the app commit, or a tag, gives the same report', () async {
      final config = configAt(4);
      replace(config['REGISTRATION']!, screenIn(configAt(1)['REGISTRATION']!, 'home'));
      final whole = await small.check(answer(config));
      await small.app.git(['tag', '-a', '-m', 'made up', 'v1', good]);
      for (final name in [good.substring(0, 9), 'v1']) {
        equal((await small.check(answer(config), args: ['--app', name, file])).report, whole.report, name);
      }
    });

    await test('run: a card twice, a changed text, a removed card and another order are in part 2 only', () async {
      final config = configAt(4);
      List<Object?> cards(String screen) => screenIn(config['INVENTORY']!, screen)['body'] as List<Object?>;
      cards('stock').add(cards('stock').last);
      (cards('receipt')[1] as Map)['label'] = 'zainabu';
      cards('issue').removeAt(1);
      cards('returns').insert(0, cards('returns').removeLast());
      final result = await small.check(answer(config));
      equal(result.report, """
${head('good')}- Last change on the server: 2026-12-01
- 17 screens: 13 equal, 0 older than ours, 4 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

## 2. Only on the server. Pasting our file undoes it

- INVENTORY / stock, 1 place. The rest is as in our config
  - body[3]: server a block with 3 entries, fieldName "left", ours not there
- INVENTORY / receipt, 1 place. The rest is as in our config
  - body[lost].label: server (text that is not in our repo, 7 characters), ours "label of lost"
- INVENTORY / issue, 1 place. The rest is as in our config
  - body[lost]: server not there, ours a block with 3 entries, fieldName "lost"
- INVENTORY / returns, 1 place. The rest is as in our config
  - body: another order

Look at: 4 screens in part 2.
""");
      equal(result.code, 1);
    });

    await test('run: what was removed from something that a later commit added is in part 2 too', () async {
      final config = configAt(4);
      final delivery = screenIn(config['REGISTRATION']!, 'DELIVERY');
      final date = (((delivery['pages'] as List).first as Map)['properties'] as List).last as Map;
      date.remove('label');
      // An old screen with a changed label, and only a part of the card that a later commit added.
      final home = screenIn(configAt(1)['REGISTRATION']!, 'home');
      ((home['body'] as List).first as Map)['label'] = 'zainabu';
      (home['body'] as List).add({'fieldName': 'create'});
      replace(config['REGISTRATION']!, home);
      final result = await small.check(answer(config));
      final part2 = result.report.split('## 2. ').last;
      equal(part2, """
Only on the server. Pasting our file undoes it

- REGISTRATION / home, 3 places. The rest is as in `${short('1')}` of 2026-01-01
  - body[search].label: server (text that is not in our repo, 7 characters), ours "label of search"
  - body[create].format: server not there, ours "card"
  - body[create].label: server not there, ours "label of create"
- REGISTRATION / DELIVERY, 1 place. The rest is as in our config
  - pages[details].properties[date].label: server not there, ours "DATE"

## 4. Does not fit the app

- unknown-format, REGISTRATION: home, (empty)

Look at: 2 screens in part 2, 1 line in part 4.
""");
      isTrue(!result.report.contains('partly there'), 'not older');
    });

    // Something in each part, for this and for the next cases.
    final config = configAt(4);
    final registration = config['REGISTRATION']!, inventory = config['INVENTORY']!;
    replace(registration, page('home', 'HOME_NEW', ['search'])); // the new heading, but not the new card
    replace(registration, screenIn(configAt(2)['REGISTRATION']!, 'search'));
    replace(registration, screenIn(configAt(5)['REGISTRATION']!, 'overview'));
    final delivery = screenIn(configAt(3)['REGISTRATION']!, 'DELIVERY');
    ((((delivery['pages'] as List).first as Map)['properties'] as List).first as Map)['label'] = 'Zainabu Madeupson';
    replace(registration, delivery);
    (inventory['flows'] as List)
      ..removeWhere((s) => (s as Map)['name'] == 'returns')
      ..insert(0, page('stock', 'the app keeps the last one', []))
      ..add(page('Zainabu Madeupson', '{{fn:zainabuMadeupson(x)}}', []));
    config['COMPLAINTS'] = otherComplaints;
    config['CLOSEHOUSEHOLD'] = configAt(2)['CLOSEHOUSEHOLD']!;
    config['PERMISSIONHANDLER'] = {'flows': [page('welcome', 'PERMISSIONS', ['camera']), page('permissions', 'x', [])]};
    config.remove('STOCKRECONCILIATION');
    config.remove('STOCKREPORTS');
    config.remove('HFREFERRAL');
    // The newest change is one of a record that is not compared.
    final newest = DateTime.utc(2026, 12, 20).millisecondsSinceEpoch;
    final inAllParts = answer(config, [
      record('HFREFERRAL', configAt(4)['HFREFERRAL']!, changed: DateTime.utc(2026, 12, 15).millisecondsSinceEpoch),
      record('STOCKRECONCILIATION', configAt(4)['STOCKRECONCILIATION']!, selected: false, changed: newest),
      record('REGISTRATION', {'flows': []}, active: false, changed: newest),
      record('ATTENDANCE', (attendance['data'] as Map).cast(), changed: newest),
      {...record('STOCKREPORTS', configAt(4)['STOCKREPORTS']!, changed: newest), 'schemaCode': 'another.Schema'},
    ]);
    late String whole;

    await test('run: something in all four parts', () async {
      final result = await small.check(inAllParts);
      whole = result.report;
      equal(whole, """
${head('good')}- Last change on the server: 2026-12-15
- NOT RUN: STOCKRECONCILIATION, switched off on the server, or cut off
- NOT RUN: STOCKREPORTS, not in this file, or cut off
- This answer may be cut off: it has 10 records, and 10 is a usual limit
- 18 screens: 6 equal, 4 older than ours, 4 changed on the server, 4 as in another commit
- Not compared: option lists (enums) that phones get from a master

## 1. Not on the server yet. Paste only when phones have an app with this commit

- `${short('4')}` 2026-04-04 feat: date of delivery
  REGISTRATION: DELIVERY (see part 2). CLOSEHOUSEHOLD: reopen (not on the server)
- `${short('3')}` 2026-03-03 fix: headings of home and search
  REGISTRATION: home (partly there), search. CLOSEHOUSEHOLD: reasons (deleted in our config)
- `${short('2')}` 2026-02-02 feat: create on home (ɗ, é)
  REGISTRATION: home (partly there)

Partly there: some places are as in our config, some are older. $lookFirst

- REGISTRATION / home, 1 place is not as in our config:
  - body[create]: server not there, ours a block with 3 entries, fieldName "create"

## 2. Only on the server. Pasting our file undoes it

- REGISTRATION / DELIVERY, 1 place. The rest is as in `${short('3')}` of 2026-03-03
  - pages[details].properties[dose].label: server (text that is not in our repo, 17 characters), ours not there
- INVENTORY / returns: not on the server
- INVENTORY / (name that is not in our repo, 17 characters): only on the server
- PERMISSIONHANDLER / first screen, 1 place. The rest is as in our config
  - name: server (text that is not in our repo, 7 characters), ours "permissions"

## 3. Same as another commit. Find out which one is right

- `${short('5')}` 2026-05-05, newer than this app: REGISTRATION: overview
- `${short('other')}` 2026-03-10: COMPLAINTS: inbox, view (not on the server), outbox (only on the server)

## 4. Does not fit the app

- two screens with one name, INVENTORY: stock
- unknown-fn, INVENTORY: (name that is not in our repo, 17 characters), (name that is not in our repo, 16 characters)
- unknown-fn, REGISTRATION: overview, newFunction

Look at: 4 screens in part 1, 4 in part 2, 4 in part 3, 3 lines in part 4, 2 modules that were not compared.
""");
      equal(result.code, 1);
      equal(result.screen.skip(result.screen.length - 2).toList(),
          ['Not in the report: unknown-fn, INVENTORY: zainabuMadeupson', 'Report: $reportPath']);
    });

    await test('run: without a network it goes on with what the clone has', () async {
      final result = await small.check(inAllParts, app: 'no network');
      final lines = result.report.split('\n');
      isTrue(lines.remove('- Other branches: not up to date, the fetch did not work'), 'the line at the top');
      equal(lines.join('\n'), whole.replaceFirst(head('good'), head('no network')));
      equal(result.code, 1);
    });

    await test('run: modules that were not compared, each with its reason', () async {
      // Our config does not have STOCKREPORTS. The server has it, but only for one of the two campaigns.
      const app = 'pin without a module', other = 'CMP-2099-other';
      final all = configAt(4);
      final sent = answer({'STOCKREPORTS': all['STOCKREPORTS']!}, [
        record('ATTENDANCE', {'flows': []}, project: other),
        record('INVENTORY', all['INVENTORY']!, project: other, selected: false),
        record('PERMISSIONHANDLER', all['PERMISSIONHANDLER']!, project: other, active: false),
      ]);
      const nothing = '''
- 0 screens: 0 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Look at: 8 modules that were not compared.
''';
      final result = await small.check(sent, app: app, more: ['--project', other], project: other);
      equal(result.report, """
${head(app, 'without')}- NOT RUN: REGISTRATION, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: INVENTORY, switched off on the server. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: STOCKRECONCILIATION, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: STOCKREPORTS, our config does not have it
- NOT RUN: HFREFERRAL, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: COMPLAINTS, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: CLOSEHOUSEHOLD, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: PERMISSIONHANDLER, switched off on the server. New phones show an empty permission page, others keep the copy that they have
$nothing""");
      equal(result.code, 1);
      equal((await small.check(sent, app: app, more: ['--project', campaign])).report, """
${head(app, 'without')}- NOT RUN: REGISTRATION, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: INVENTORY, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: STOCKRECONCILIATION, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: STOCKREPORTS, our config does not have it, but the server has it. Phones use that copy
- NOT RUN: HFREFERRAL, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: COMPLAINTS, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: CLOSEHOUSEHOLD, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- NOT RUN: PERMISSIONHANDLER, not in this file. New phones show an empty permission page, others keep the copy that they have
$nothing""");
    });

    await test('run: an active record with a name that phones do not read is not silent', () async {
      final result = await small.check(answer(configAt(4), [
        record('CLOSEDHOUSEHOLD', configAt(4)['CLOSEHOUSEHOLD']!),
        record('Zainabu Madeupson', {'flows': []}),
        attendance,
        // Phones do not get these two at all.
        record('SWITCHEDOFF', {'flows': []}, active: false),
        record('NOTSELECTED', {'flows': []}, selected: false),
      ]));
      equal(result.report, """
${head('good')}- Last change on the server: 2026-12-01
- NOT RUN: CLOSEDHOUSEHOLD, phones do not read a module with this name. They read CLOSEHOUSEHOLD, and "name" in our file is wrong
- NOT RUN: (name that is not in our repo, 17 characters), phones do not read a module with this name
- 17 screens: 17 equal, 0 older than ours, 0 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

Look at: 2 modules that were not compared.
""");
      equal(result.code, 1);
    });

    await test('run: a record without a screen is not compared, only a permission page that is switched off', () async {
      final sent = answer({
        'REGISTRATION': {'initialPage': 'home', 'flows': []},
        'INVENTORY': {'data': configAt(4)['INVENTORY']}, // one level too many
        'STOCKRECONCILIATION': {},
        'STOCKREPORTS': {'flows': []}, // our config does not have this one
        'HFREFERRAL': {'flows': 'zainabu'},
        'COMPLAINTS': {
          'flows': [
            {'heading': 'a screen without a name'},
          ],
        },
        'PERMISSIONHANDLER': {'disabled': true, 'flows': []},
      });
      final result = await small.check(sent, app: 'pin without a module');
      equal(result.report, """
${head('pin without a module', 'without')}- Last change on the server: 2026-12-01
- NOT RUN: REGISTRATION, the record on the server has no screens
- NOT RUN: INVENTORY, the record on the server has no screens
- NOT RUN: STOCKRECONCILIATION, the record on the server has no screens
- NOT RUN: STOCKREPORTS, the record on the server has no screens
- NOT RUN: HFREFERRAL, the record on the server has no screens
- NOT RUN: COMPLAINTS, the record on the server has no screens
- NOT RUN: CLOSEHOUSEHOLD, not in this file. New phones use the JSON in the APK, others keep the copy that they have
- 2 screens: 0 equal, 0 older than ours, 2 changed on the server, 0 as in another commit
- Not compared: option lists (enums) that phones get from a master

## 2. Only on the server. Pasting our file undoes it

- PERMISSIONHANDLER / first screen: not on the server
- PERMISSIONHANDLER / disabled: only on the server

Look at: 2 screens in part 2, 7 modules that were not compared.
""");
      equal(result.code, 1);
    });

    await test('run: a module that phones cannot open is not compared', () async {
      final config = configAt(4);
      List<Object?> flows(String module) => config[module]!['flows'] as List<Object?>;
      flows('REGISTRATION').add('Zainabu Madeupson');
      flows('INVENTORY').insert(0, null);
      flows('STOCKRECONCILIATION')
        ..clear()
        ..add([]); // No screen at all, but this reason says more.
      flows('STOCKREPORTS').add(1); // Our config does not have it, but phones cannot use the copy of the server.
      flows('PERMISSIONHANDLER').add('phones show only the first one, but they read all of them');
      Future<List<String>> notRun() async {
        final result = await small.check(answer(config), app: 'pin without a module');
        const reason = ', the record on the server has a screen that is not a block, so phones cannot open this module';
        return [
          for (final l in result.report.split('\n'))
            if (l.startsWith('- NOT RUN: ') && l.endsWith(reason)) l.substring(11, l.length - reason.length),
        ];
      }

      const modules = ['REGISTRATION', 'INVENTORY', 'STOCKRECONCILIATION', 'STOCKREPORTS'];
      equal(await notRun(), [...modules, 'PERMISSIONHANDLER']);
      config['PERMISSIONHANDLER']!['disabled'] = false;
      equal(await notRun(), [...modules, 'PERMISSIONHANDLER']);
      // Then phones do not read its screens. Only this module knows the word.
      config['PERMISSIONHANDLER']!['disabled'] = true;
      config['REGISTRATION']!['disabled'] = true;
      equal(await notRun(), modules);
    });

    await test('run: private data in each place of the config is in the report only as a length', () async {
      const values = [
        'Zainabu Madeupson', '08099912345', 'zainabu@private.example', 'https://private.example/a', 'user-4711', //
        tenant, campaign,
      ];
      final config = configAt(4);
      final registration = config['REGISTRATION']!;
      final home = screenIn(registration, 'home'), delivery = screenIn(registration, 'DELIVERY');
      final details = (delivery['pages'] as List).first as Map;
      final action = (delivery['onAction'] as List).first as Map;
      registration['initialPage'] = values.first;
      (home['body'] as List).cast<Map>().first['label'] = 80999123456;
      home['heading'] = 'HOME_NEW ${values.join(' ')}';
      for (final value in values) {
        screenIn(registration, 'search')[value] = value; // a key and a text
        (screenIn(registration, 'overview')['body'] as List)
            .add({'fieldName': value, 'name': value, 'key': value, 'format': value});
        (details['properties'] as List).add({'fieldName': value, 'schemaCode': value});
        (delivery['pages'] as List).add({'page': value, 'properties': []});
        ((action['properties'] as Map)['data'] as List).add({'key': value, 'value': value});
        (delivery['onAction'] as List).add({
          'actionType': 'FETCH_TRANSFORMER_CONFIG',
          'properties': {'configName': value},
        });
        (delivery['onAction'] as List)
          ..add({'actionType': value})
          ..add({
            'actionType': 'NAVIGATION',
            'properties': {'name': 'no $value'},
          });
        // The same name twice: also a line in part 4.
        (registration['flows'] as List).addAll([page(value, value, [value]), page(value, value, [value])]);
      }
      (registration['flows'] as List).add(page('more', '{{fn:zainabuMadeupson(x)}} {{fn:user4711(x)}} {{fn:inTheForms(x)}}', []));
      // Our config never had this one and the next two names, but the code of the app has them. So they are public, too.
      (delivery['onAction'] as List).add({
        'actionType': 'FETCH_TRANSFORMER_CONFIG',
        'properties': {'configName': 'mappingOfTheApp', 'data': []},
      });

      final result = await small.check(answer(config, [record('Zainabu Madeupson', {'flows': []})]));
      equal(result.code, 1);
      // Not empty: each value is there, as its length.
      final lines = result.report.split('\n').map((l) => l.trim()).toSet();
      for (final value in values) {
        final name = '(name that is not in our repo, ${value.length} characters)';
        const inPart4 = 'REGISTRATION: DELIVERY';
        for (final line in [
          '- $name: server (text that is not in our repo, ${value.length} characters), ours not there',
          '- REGISTRATION / $name: only on the server',
          '- data-key-not-read, $inPart4:delivery, $name',
          '- unknown-transformer-config, $inPart4:FETCH_TRANSFORMER_CONFIG, $name (not in transformer_config.dart)',
          '- two screens with one name, REGISTRATION: $name',
          '- unknown-action, $inPart4, $name',
          '- unknown-format, REGISTRATION: overview, $name',
          '- unknown-screen, $inPart4, NAVIGATION to (name that is not in our repo, ${value.length + 3} characters)',
        ]) {
          isTrue(lines.contains(line), '$line\nis in the report:\n${result.report}');
        }
      }
      const number = '- body[search].label: server (a number with 11 digits), ours "label of search"';
      isTrue(lines.contains(number), 'the number');
      const ofTheApp = '- context-key-not-supplied, REGISTRATION: DELIVERY:mappingOfTheApp, keyOfTheApp';
      isTrue(lines.contains(ofTheApp), 'names in the code of the app:\n${result.report}');
      const formsOnly = '- unknown-fn, REGISTRATION: (name that is not in our repo, 4 characters), inTheForms';
      isTrue(lines.contains(formsOnly), 'a function of the app:\n${result.report}');
      equal(result.screen.where((l) => l.startsWith('Not in the report: unknown-fn')).toList(), [
        'Not in the report: unknown-fn, REGISTRATION: user4711',
        'Not in the report: unknown-fn, REGISTRATION: zainabuMadeupson',
      ]);
    });

    await test('main: the program finds its repo from another folder, and gives the exit code', () async {
      const lint = '$app_/test/config_lint/flow_config_lint.dart';
      for (final f in tool.listSync().whereType<File>()) {
        small.app.write('tools/server_config/${f.uri.pathSegments.last}', f.readAsStringSync());
      }
      small.app.write(lint, File.fromUri(tool.uri.resolve('../../$lint')).readAsStringSync());
      final expected = await small.check(inAllParts);
      Future<ProcessResult> main([Map<String, String>? environment]) => Process.run(
            Platform.resolvedExecutable,
            [
              '${small.app.dir}/tools/server_config/check.dart', '--app', good, //
              '../Zainabu Madeupson/${small.saved.uri.pathSegments.last}',
            ],
            environment: environment,
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          );
      // A variable as in a git hook must not reach git. Not GIT_DIR: the `dart` of the Flutter folder must never see it.
      final done = await main({'GIT_OBJECT_DIRECTORY': '${small.root}/none'});
      equal('${done.stderr}', '');
      equal(const LineSplitter().convert('${done.stdout}'), expected.screen);
      equal(done.exitCode, 1);
      equal(small.report.readAsStringSync(), whole);

      // Without the program git. The error of Dart would show the name of the saved file.
      final withoutGit = await main({'PATH': ''});
      equal('${withoutGit.stderr}${withoutGit.stdout}'.trim(), 'git check-ignore did not work');
      equal(withoutGit.exitCode, 2);
      isTrue(!small.report.existsSync(), 'the old report is gone');
    });

    await test('main: the program ends, also if something is still open', () async {
      // On Windows Dart keeps the pipe to a git that stopped early. Then only `exit` ends the program.
      final open = File('${small.root}/still open.dart')..writeAsStringSync("""
// @dart=3.0
import 'dart:isolate';
import '${tool.uri.resolve('check.dart')}' as check;
void main(List<String> args) {
  ReceivePort(); // Nobody closes it.
  check.main(args);
}
""");
      final program = await Process.start(Platform.resolvedExecutable, [open.path]);
      final screen = program.stdout.transform(utf8.decoder).join();
      final errors = program.stderr.transform(utf8.decoder).join();
      final code = await program.exitCode.timeout(const Duration(seconds: 60), onTimeout: () {
        program.kill();
        return -1;
      });
      equal([code, await errors], [2, '']);
      isTrue((await screen).startsWith('Usage: '), 'the text is there, too');
    });

    await test('run: a config folder at the pin, without unsaved work, gives the same report', () async {
      await small.clone.git(['checkout', '-q', '-f', '--detach', small.config['4']!]);
      small.clone.delete('json/NEW.json');
      equal((await small.check(inAllParts)).report, whole);
    });
  } finally {
    Directory.current = before;
  }
}
