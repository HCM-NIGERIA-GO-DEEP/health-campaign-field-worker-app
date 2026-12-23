// @dart=3.0
/// Tests of git_read.dart and history.dart, with small config repos in a temporary folder.
///
///   dart tools/server_config/history_test.dart
library history_test;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'compare.dart';
import 'git_read.dart';
import 'history.dart';
import 'test_tools.dart';

Future<void> main() async {
  // Everything must also work in a folder with a space and a special letter.
  final temp = Directory.systemTemp.createTempSync('server config ü ');
  try {
    await logLineTests();
    // At the same time: a test of this file mostly waits for git.
    await Future.wait([
      gitReadTests(temp.path),
      fetchTests(temp.path),
      historyTests(temp.path),
      firstRunTests(temp.path),
    ]);
  } finally {
    temp.deleteSync(recursive: true);
  }
  await finish();
}

// ---------------------------------------------------------------- git_read.dart

Future<void> gitReadTests(String temp) async {
  final repo = await TestRepo.create('$temp/read');
  final small = 'grün, été, 🙂\n' * 60; // About 1 KB.
  repo
    ..write('json/small.json', small)
    ..write('json/with a space ü.json', '{}')
    ..write('json/empty.json', '')
    ..write('json/ends.json', 'two line breaks at the end\n\n')
    // The IDs of these two contents start with 9448.
    ..write('one.txt', 'text 461')
    ..write('two.txt', 'text 575');
  final commit = await repo.commit('Größe:\tété 🙂', date: '2026-01-01');
  await repo.git(['repack', '-adq']); // One file with all objects. To open the small ones 3000 times takes 10 seconds.
  final git = Git(repo.dir);
  String? text(Uint8List? bytes) => bytes == null ? null : utf8.decode(bytes);

  await test('files: contents in the order of the questions, null for what is not a file', () async {
    final all = await git.files([
      '$commit:json/none.json', // Not there.
      '$commit:json/ends.json',
      '$commit:json', // A folder.
      '$commit:json/empty.json',
      '$commit:json/with a space ü.json',
      '${'0' * 40}:json/small.json', // No such commit.
      '$commit:json/small.json',
    ]);
    equal(all.map(text).toList(), [null, 'two line breaks at the end\n\n', null, '', '{}', null, small]);
    equal(await git.files([]), <Object?>[]);
  });

  await test('files: thousands of questions and more than 1 MB of answers in one call', () async {
    final all = await git.files([
      for (var i = 0; i < 3000; i++) i % 100 == 0 ? '$commit:json/none.json' : '$commit:json/small.json',
    ]).timeout(const Duration(seconds: 60)); // If both sides wait for each other, this test must fail and not hang.
    equal(all.length, 3000);
    equal(all.fold<int>(0, (sum, bytes) => sum + (bytes?.length ?? 0)), 2970 * utf8.encode(small).length);
    equal([for (var i = 0; i < 3000; i++) if (all[i] == null) i], [for (var i = 0; i < 3000; i += 100) i]);
    equal(text(all.last), small);
  });

  await test('files: a line break in a name would shift all answers, so it is an error', () async {
    await throwsA<ArgumentError>(() => git.files(['$commit:json/a\nb.json']));
  });

  await test('files: another answer than "missing" is an error, and not a file that is not there', () async {
    await throwsA<GitError>(() => git.files(['9448'])); // git: "9448 ambiguous"
  });

  await test('ids: the same content has the same ID, null for what is not a file', () async {
    final ids = await git.ids([
      '$commit:json/small.json',
      '$commit:json/none.json',
      'HEAD:json/small.json',
      '$commit:json',
      '$commit:json/empty.json',
    ]);
    equal([ids[1], ids[3]], [null, null]);
    equal(ids[2], ids[0]);
    isTrue(ids[4] != null && ids[4] != ids[0], 'another content has another ID');
    equal((await git.files([ids[0]!])).map(text).toList(), [small], 'files takes an ID too:');
  });

  await test('text: UTF-8 on each system', () async {
    equal(await git.text(['log', '-1', '--format=%s']), 'Größe:\tété 🙂\n');
  });

  await test('an error of git: the command, the exit code and what git wrote', () async {
    final error = await throwsA<GitError>(() => git.text(['-c', 'a.b=c', 'rev-parse', '--verify', 'none']));
    equal([error.command, error.code], ['rev-parse', 128]);
    isTrue(error.text.contains('fatal'), 'the text of git: ${error.text}');
  });

  await test('an error of git also if it stops before it read all questions', () async {
    final questions = List.filled(20000, '$commit:json/small.json');
    equal((await throwsA<GitError>(() => Git('$temp/none').files(questions))).command, 'cat-file');
  });

  await test('an error of git that is not UTF-8 is still an error of git', () async {
    await repo.git(['config', 'alias.broken', r"!printf 'caf\351' >&2; exit 3"]);
    equal((await throwsA<GitError>(() => git.text(['broken']))).code, 3);
  });

  await test('an error of git also if the program git is not there, without the folder in its text', () async {
    final error = await throwsA<GitError>(() => Git(repo.dir, program: 'no-git-here').text(['-c', 'a.b=c', 'status']));
    equal(error.command, 'status');
    isTrue(!'$error'.contains('server config'), 'no folder in: $error');
  });

  await test('the variables of a git hook are left out, and nobody is asked for a password', () async {
    // All that git itself calls "local to a repo". So a newer git that has one more turns this test red.
    final names = LineSplitter.split(await git.text(['rev-parse', '--local-env-vars'])).toList();
    isTrue(names.contains('GIT_DIR') && names.contains('GIT_WORK_TREE'), 'the names: $names');
    final all = {for (final name in names) name: 'x', 'git_dir': 'x', 'PATH': 'p', 'GIT_SSL_CAINFO': 'c'};
    const quiet = {'GIT_TERMINAL_PROMPT': '0', 'GIT_ASKPASS': '', 'SSH_ASKPASS': ''};
    equal(Git.clean(all), {'PATH': 'p', 'GIT_SSL_CAINFO': 'c', ...quiet});
    equal(Git.clean({'GIT_TERMINAL_PROMPT': '1', 'GIT_ASKPASS': 'window', 'SSH_ASKPASS': 'window'}), quiet);
    // Of this machine only the names: if this fails, no value may be printed.
    equal(Git.env.keys.toList(), Git.clean(Platform.environment).keys.toList());
    isTrue(quiet.entries.every((e) => Git.env[e.key] == e.value), 'Git.env must ask nobody');
  });

  await test('a command that only reads writes nothing into .git', () async {
    // The file has a new time and the old content. Then `git status` writes the index again, if it may.
    File('${repo.dir}/json/small.json').setLastModifiedSync(DateTime(2026, 2));
    final index = File('${repo.dir}/.git/index');
    final before = index.readAsBytesSync();
    equal(await git.text(['status', '--porcelain']), '');
    equal(index.readAsBytesSync(), before);
  });
}

// ---------------------------------------------------------------- fetchBranches

Future<void> fetchTests(String temp) async {
  final hub = await TestRepo.create('$temp/hub');
  final one = _Commits()
    ..add('first', '2026-01-01', {'json/A.json': '{"a": 1}'})
    ..add('second', '2026-01-03', after: ['first'], {'json/A.json': '{"a": 2}'})
    ..ref('refs/heads/main', 'second')
    ..ref('refs/heads/feat/x', 'second')
    ..ref('refs/heads/gone', 'first')
    ..ref('refs/tags/v1', 'first');
  await one.save(hub);

  // The clone of a developer: another commit than the newest one, and work that is not committed.
  await hub.git(['clone', '-q', '-b', 'gone', hub.dir, '$temp/clone']);
  final clone = await TestRepo.create('$temp/clone');
  clone
    ..write('json/A.json', '{"a": "staged"}')
    ..write('.git/refs/tags/my-tag', '${one.id['first']}\n');
  await clone.git(['add', '-A']);
  await clone.git(['fetch', '-q', 'origin', 'main']); // Writes FETCH_HEAD.
  await clone.git(['repack', '-adq']); // With one more pack, git wants to clean up: see the settings.
  clone
    ..write('json/A.json', '{"a": "not saved"}')
    ..write('new.txt', 'new')
    // Settings that let git clean up whenever it can, that answer if it asks for a password, and that send it to
    // another address. The empty ones switch off what this machine has.
    ..write('.git/config', '''
${File('$temp/clone/.git/config').readAsStringSync()}
[credential]
  helper =
  helper = "!echo username=x; echo password=x; true"
[core]
  askPass = echo
[http]
  proxy =
[url "nowhere/"]
  insteadOf = http://127.0.0.1
[fetch]
  prune = false
  pruneTags = true
  unpackLimit = 1
[gc]
  autoPackLimit = 1
  autoDetach = false
[maintenance]
  autoDetach = false
''');
  final git = Git(clone.dir);

  const ours = '.git/refs/server-config/';
  Map<String, String> state() => _filesIn(clone.dir)..removeWhere((name, _) => name.startsWith(ours));
  Map<String, String> branches() => {
        for (final e in _filesIn(clone.dir).entries)
          if (e.key.startsWith(ours)) e.key.substring(ours.length): utf8.decode(base64.decode(e.value)).trim(),
      };
  final before = state();
  List<String> changes() => [
        for (final name in {...before.keys, ...state().keys})
          if (before[name] != state()[name]) name,
      ];

  await test('fetchBranches: gets all branches of a folder, and nothing else in the clone changes', () async {
    equal(await fetchBranches(git, hub.dir), true);
    equal(branches(), {'main': one.id['second'], 'feat/x': one.id['second'], 'gone': one.id['first']});
    equal(changes(), <String>[]);
  });

  // Then on the server: a new commit, a branch that starts again, a deleted branch whose name is now a folder, a new
  // tag and a moved one.
  final two = _Commits()
    ..add('third', '2026-01-04', after: [one.id['second']!], {'json/A.json': '{"a": 3}'})
    ..add('other', '2026-01-05', {'json/A.json': '{"a": 4}'})
    ..ref('refs/heads/main', 'third')
    ..ref('refs/heads/feat/x', 'other')
    ..ref('refs/heads/gone', null)
    ..ref('refs/tags/v1', 'third')
    ..ref('refs/tags/v2', 'third');
  await two.save(hub);
  await hub.git(['branch', 'gone/again', 'main']);
  final now = {'main': two.id['third'], 'feat/x': two.id['other'], 'gone/again': two.id['third']};

  await test('fetchBranches: follows the server, also a deleted and a rewritten branch', () async {
    equal(await fetchBranches(git, hub.dir), true);
    equal(branches(), now);
    equal(changes(), <String>[]);
  });

  await test('fetchBranches: origin/* stays, also if the repo is given as origin', () async {
    equal(await fetchBranches(git, 'origin'), true);
    equal(branches(), now);
    equal(changes(), <String>[]);
  });

  // At the same time: all of them stop before git writes anything.
  final fails = [
    test('fetchBranches: false if the repo is not there', () async {
      equal(await fetchBranches(git, '$temp/none'), false);
    }),
    test('fetchBranches: false if the repo looks like an option, and git does not use it as one', () async {
      equal(await fetchBranches(git, '--upload-pack=echo x >made-by-git;'), false);
    }),
    test('fetchBranches: asks the server at this address, and nobody for the password that it wants', () async {
      // Only on this machine. With the rule of the developer, no request would come here. And if git gets a password
      // from somebody, it sends the request again with it.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final passwords = <String?>[];
      server.listen((request) {
        passwords.add(request.headers.value('authorization'));
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..headers.set('www-authenticate', 'Basic realm="test"')
          ..close();
      });
      final url = 'http://127.0.0.1:${server.port}/config.git';
      equal(await fetchBranches(git, url).timeout(const Duration(seconds: 60)), false);
      await server.close(force: true);
      equal(passwords, [null]);
    }),
  ];
  await Future.wait(fails);
  await test('fetchBranches: if it fails, nothing changes', () {
    equal(branches(), now);
    equal(changes(), <String>[]);
  });
}

/// Every file below [dir], also in `.git`, and its content. Without `.git/objects`: a fetch may add some.
Map<String, String> _filesIn(String dir) => {
      for (final file in Directory(dir).listSync(recursive: true).whereType<File>())
        if (!file.path.contains(RegExp(r'\.git[/\\]objects')))
          file.path.substring(dir.length + 1).replaceAll(r'\', '/'): base64.encode(file.readAsBytesSync()),
    };

/// Many commits and refs, made with one git call. [TestRepo.commit] needs three calls for each commit.
class _Commits {
  final _input = BytesBuilder();
  final _names = <String>[];

  /// The ID of each commit by its name. [save] fills it.
  final id = <String, String>{};

  /// [after]: the parents, by name or ID. [files]: the changes against the first parent. Null deletes a file.
  /// [day]: a day, or a time such as 2026-02-05T03:00:00Z. [zone]: where the committer is.
  void add(String name, String day, Map<String, String?> files,
      {List<String> after = const [], String? title, String zone = '+0000'}) {
    _names.add(name);
    final time = DateTime.parse(day.length == 10 ? '${day}T12:00:00Z' : day).millisecondsSinceEpoch ~/ 1000;
    if (after.isEmpty) _write('reset refs/made/here\n\n'); // Without it the commit before would be the parent.
    _write('commit refs/made/here\nmark :${_names.length}\n');
    _write('author Test <test@example.com> 946684800 +0000\n'); // Of the year 2000: it must not count.
    _write('committer Test <test@example.com> $time $zone\n');
    _data(title ?? name);
    for (var i = 0; i < after.length; i++) {
      _write('${i == 0 ? 'from' : 'merge'} ${_mark(after[i])}\n');
    }
    files.forEach((path, text) {
      _write(text == null ? 'D $path\n' : 'M 100644 inline $path\n');
      if (text != null) _data(text);
    });
    _write('\nget-mark :${_names.length}\n');
  }

  /// [ref] points to [commit] then. Null deletes it.
  void ref(String ref, String? commit) => _write('reset $ref\nfrom ${commit == null ? '0' * 40 : _mark(commit)}\n\n');

  Future<void> save(TestRepo repo) async {
    final git = await Process.start('git', ['-C', repo.dir, 'fast-import', '--quiet', '--force'],
        environment: Git.env, includeParentEnvironment: false);
    final lines = git.stdout.transform(utf8.decoder).transform(const LineSplitter()).toList();
    final errors = git.stderr.transform(utf8.decoder).join();
    git.stdin.add(_input.takeBytes());
    await git.stdin.close();
    if (await git.exitCode != 0) throw TestFailure('git fast-import: ${await errors}');
    id.addAll(Map.fromIterables(_names, await lines));
  }

  String _mark(String commit) => _names.contains(commit) ? ':${_names.indexOf(commit) + 1}' : commit;
  void _write(String text) => _input.add(utf8.encode(text));
  void _data(String text) {
    final bytes = utf8.encode(text);
    _write('data ${bytes.length}\n');
    _input.add(bytes);
    _write('\n');
  }
}

// ---------------------------------------------------------------- history.dart

Future<void> logLineTests() async {
  await test('a line of git log: the first four tabs divide it, the rest is the title', () {
    final commit = Commit.fromLog('1234567890\t1767268800\t2026-01-01\tabc def\tfix:\tthe title ');
    equal([commit.id, commit.short, commit.time, commit.date, commit.parents, commit.title],
        ['1234567890', '1234567', 1767268800, '2026-01-01', ['abc', 'def'], 'fix:\tthe title ']);
  });

  await test('a line of git log: no parent and no title', () {
    final commit = Commit.fromLog('1234567890\t1767268800\t2026-01-01\t\t');
    equal([commit.parents, commit.title], [<String>[], '']);
  });

  await test('a line of git log that is not a commit is an error', () async {
    await throwsA<FormatException>(() => Commit.fromLog('gpg: Signature made'));
    await throwsA<FormatException>(() => Commit.fromLog('1234567890\ttoday\t2026-01-01\t\ttitle'));
  });
}

/// The config repo of these tests. Its folder shows another commit than the pin, with work that is not saved.
///
/// A screen is written as words: 'a1 b2' is {"a": "a1", "b": "b2"}. So each other word is one place.
/// Our commits: o01 to o17, the sides s01 to s05, the merges g01 to g05, c01 to c05 for other files, and the pin. The
/// other letters are other branches.
class _Story {
  final made = _Commits();

  /// The screens of REGISTRATION in each commit.
  final _screens = <String, Map<String, String>>{};

  /// [screens]: the changes against the first parent. Null deletes a screen. Also `initialPage`, which is no screen.
  void _add(String name, String day, Map<String, String?> screens,
      {List<String> after = const [], Map<String, String?> files = const {}, String? title, String zone = '+0000'}) {
    _screens[name] = _changed(after.isEmpty ? const {} : _screens[after.first]!, screens);
    final changed = {if (screens.isNotEmpty) 'json/REGISTRATION.json': jsonEncode(config(_screens[name]!)), ...files};
    made.add(name, day, changed, after: after, title: title, zone: zone);
  }

  static Map<String, String> _changed(Map<String, String> screens, Map<String, String?> changes) => {
        for (final e in {...screens, ...changes}.entries)
          if (e.value != null) e.key: e.value!,
      };

  static Map<String, Object?> config(Map<String, String> screens) => {
        'project': 'text of a top field',
        if (screens.containsKey('initialPage')) 'initialPage': screens['initialPage'],
        'flows': [
          for (final e in screens.entries)
            if (e.key != 'initialPage') {'name': e.key, for (final word in e.value.split(' ')) word[0]: _value(word)},
        ],
      };

  /// Two or more cards: 'cone+two' is {"c": [{"label": "cone"}, {"label": "two"}]}.
  static Object _value(String word) =>
      word.contains('+') ? [for (final label in word.split('+')) {'label': label}] : word;

  /// Our config at the pin with [changes], as the server could have it.
  Map<String, Object?> server(Map<String, String?> changes) => config(_changed(_screens['pin']!, changes));

  static const complaints = 'json/COMPLAINTS.json';
  static String complaint(String list) => jsonEncode(config({'list': list, 'first': 'a1'}));
  static const permissions = 'json/PERMISSION_HANDLER.json';
  static String permission(String first, {bool disabled = true}) => jsonEncode({
        'disabled': disabled,
        'flows': [
          {'name': 'x', 'a': first},
          {'name': 'y'},
        ],
      });

  Future<void> save(TestRepo repo) async {
    // A screen for each rule. All of them are there since the first version of the file.
    _add('o01', '2026-01-01', {}, files: {'README.md': 'No config yet'});
    _add('o02', '2026-01-02', after: ['o01'], {
      'initialPage': 'home',
      for (final name in ['base', 'home', 'gone', 'flip', 'via', 'evil', 'twice', 'drop', 'other', 'slow']) name: 'a1',
      'pair': 'a1 b1',
      'sides': 'a1 b1',
      'mix': 'a1 b1 c1 d1',
      'few': 'a1 b1 c1 d1',
      'explain': 'a1 b1 c1 d1',
      'tieOurs': 'a1 b1 c1 d3',
      'tieDate': 'a1 b1 c1 d3',
      'tieElsewhere': 'a3 b3 c3 d3',
      'tieId': 'a3 b3 c3 d3',
      'cards': 'cone+three',
      'texts': 'a-first',
    });
    _add('o03', '2026-01-03', after: ['o02'], {'home': 'a2', 'tieDate': 'a1 b1 c2 d3', 'texts': 'a-old-version'});
    _add('o04', '2026-01-04', after: ['o03'], {'other': 'a2', 'texts': 'a-now'});
    _add('o05', '2026-01-05', after: ['o04'], {'home': 'a3'}, title: 'feat:\tgrün, été 🙂');
    _add('o06', '2026-01-06', after: ['o05'], {'late': 'a1'});
    _add('o07', '2026-01-07', after: ['o06'], {'gone': null});
    _add('o08', '2026-01-08', after: ['o07'], {'late': 'a2'});
    _add('o09', '2026-01-09', after: ['o08'], {
      'mix': 'a2 b2 c2 d1',
      'cards': 'cone+two+three',
      for (final name in ['few', 'explain', 'tieOurs', 'tieDate']) name: 'a3 b3 c3 d3',
    });
    _add('o10', '2026-01-10', after: ['o09'], {'flip': 'a2'});
    _add('o11', '2026-01-11', after: ['o10'], {'flip': 'a1'});
    _add('o12', '2026-01-12', after: ['o11'], {'flip': 'a3'});
    _add('o13', '2026-01-13', after: ['o12'], {'initialPage': 'late'});

    // Merges. s01 comes through one. g02 changes `evil` itself. g03 drops all that s03, s05 and g05 did. s04 starts
    // before g02 and is merged after it, so `evil` differs from only one parent of g04. The `twice` of g04 is in no
    // other commit.
    _add('s01', '2026-01-14', after: ['o13'], {'via': 'a2', 'pair': 'a2 b1'});
    _add('o14', '2026-01-14', after: ['o13'], {'other': 'a3', 'pair': 'a1 b2'});
    _add('s04', '2026-01-14', after: ['o13'], {'slow': 'a2'});
    _add('g01', '2026-01-15', after: ['o14', 's01'], {'via': 'a2', 'pair': 'a2 b2'});
    _add('s02', '2026-01-16', after: ['g01'], {'other': 'a4', 'sides': 'a2 b1'});
    _add('o15', '2026-01-17', after: ['g01'], {'texts': 'a-now b-now', 'sides': 'a1 b2'});
    _add('g02', '2026-01-18', after: ['o15', 's02'], {'other': 'a4', 'sides': 'a2 b2', 'evil': 'a2'});
    _add('s03', '2026-01-19', after: ['g02'], {'drop': 'a2'});
    _add('s05', '2026-01-19', after: ['g02'], {'drop': 'a3'});
    _add('g05', '2026-01-20', after: ['s03', 's05'], {'drop': 'a4'});
    _add('o16', '2026-01-20', after: ['g02'], {'other': 'a5'});
    _add('g03', '2026-01-21', after: ['o16', 'g05'], {});
    _add('g04', '2026-01-22', after: ['g03', 's04'], {'slow': 'a2', 'twice': 'a2'});
    _add('o17', '2026-01-23', after: ['g04'], {'other': 'a6', 'twice': 'a3'});

    // Other files. COMPLAINTS: a broken file, then right again, then deleted, and there again.
    const deleted = 'json/DELETED.json';
    void files(String name, String day, String after, Map<String, String?> files) =>
        _add(name, day, {}, after: [after], files: files);
    files('c01', '2026-01-24', 'o17', {complaints: complaint('a1'), permissions: permission('a1'), deleted: '{}'});
    files('c02', '2026-01-25', 'c01', {complaints: '{\n"flows": [\n<<<<<<< HEAD\n', deleted: null});
    files('c03', '2026-01-26', 'c02', {complaints: complaint('a2'), permissions: permission('a2')});
    files('c04', '2026-01-27', 'c03', {complaints: null});
    files('c05', '2026-01-28', 'c04', {complaints: complaint('a3')});
    files('pin', '2026-01-29', 'c05', {'README.md': 'The pin itself changes no config'});

    // Newer than the pin.
    _add('n01', '2026-02-01', after: ['pin'], {'home': 'a9', 'texts': 'a-newer'});
    _add('n02', '2026-02-02', after: ['n01'], {'mix': 'a8 b8 c2 d1'});
    // Two other branches, both older than the pin and with later dates. 03:00 is the day before in California.
    _add('x01', '2026-01-06', after: ['o05'], {'home': 'a7', 'theirs': 'a1', 'texts': 'a-other-branch'});
    _add('x02', '2026-01-07', after: ['x01'], {
      'mix': 'a1 b1 c5 d5',
      'few': 'a1 b1 c3 d3',
      'explain': 'a2 b3 c3 d3',
      'tieElsewhere': 'a1 b1 c2 d3',
    });
    _add('x03', '2026-02-06', after: ['x02'], {'home': 'a2'});
    _add('y01', '2026-02-05T03:00:00Z', zone: '-0800', title: 'Größe', after: ['o05'], {
      'home': 'a7',
      'flip': null,
      'tieOurs': 'a1 b1 c2 d3',
      'tieElsewhere': 'a1 b1 c1 d3',
    });
    // It has the pin in it, but its first parent is the other branch.
    _add('w01', '2026-02-07', after: ['x03', 'pin'], {'home': 'a4'});
    // At the same second.
    _add('z01', '2026-02-10', after: ['o05'], {'home': 'a6', 'tieId': 'a1 b1 c1 d3'});
    _add('z02', '2026-02-10', after: ['o05'], {'home': 'a6', 'tieId': 'a1 b1 c2 d3'});
    // Not public: a branch that is only in this clone, and a private fork that is a second remote of it.
    _add('own', '2026-02-11', after: ['pin'], {'home': 'a5', 'texts': 'a-only-in-this-clone'});
    _add('fork', '2026-02-12', after: ['pin'], {'home': 'a8', 'texts': 'a-private-fork'});

    made
      ..ref('refs/server-config/main', 'n02')
      ..ref('refs/server-config/feat/x', 'x03')
      ..ref('refs/server-config/feat/y', 'y01')
      ..ref('refs/server-config/feat/w', 'w01')
      ..ref('refs/server-config/z1', 'z01')
      ..ref('refs/server-config/z2', 'z02')
      ..ref('refs/heads/main', 'own')
      ..ref('refs/remotes/fork/main', 'fork');
    await made.save(repo);

    // z03 is z01 with a signature, as GitHub signs its merges.
    final commit = await repo.git(['cat-file', 'commit', made.id['z01']!]);
    repo.write('.git/z03', commit.replaceFirst('\n\n', '\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n x\n\n'));
    made.id['z03'] = await repo.git(['hash-object', '-t', 'commit', '-w', '.git/z03']);
    repo
      ..write('.git/refs/server-config/z3', '${made.id['z03']}\n')
      ..write('json/REGISTRATION.json', 'work that is not saved')
      // Settings of a developer that change what git log writes.
      ..write('.git/config', '''
${File('${repo.dir}/.git/config').readAsStringSync()}
[log]
  follow = true
  showSignature = true
[gpg]
  program = git
[i18n]
  logOutputEncoding = ISO-8859-1
''');
  }
}

Future<void> historyTests(String temp) async {
  final repo = await TestRepo.create('$temp/config');
  final story = _Story();
  await story.save(repo);
  final id = story.made.id;
  final git = Git(repo.dir);
  final history = await History.read(git, id['pin']!, {
    'REGISTRATION': 'json/REGISTRATION.json',
    'COMPLAINTS': _Story.complaints,
    'PERMISSIONHANDLER': 'json/PERMISSION_HANDLER.json',
    'DELETED': 'json/DELETED.json',
    'NEVER': 'json/NEVER.json',
  });

  final names = {for (final e in id.entries) e.value: e.key};
  String where(Place p) => p.address.isEmpty
      ? p.kind.name
      : p.address.last.key ?? '${p.address.first.key}[] ${p.kind.name}';
  String show(PartResult r) => [
        r.group.name,
        if (r.partly) 'partly',
        if (r.newer) 'newer',
        if (r.version != null) 'version ${names[r.version!.id]}',
        if (r.missing.isNotEmpty) 'then ${r.missing.map((c) => names[c.id]).join(' ')}',
        if (r.places.isNotEmpty) 'at ${r.places.map(where).join(' ')}',
        'count ${r.count}',
      ].join(', ');

  /// All parts that are not equal, and what the check says about them.
  Future<Map<String, String>> differences(Object? server, [String module = 'REGISTRATION']) async => {
        for (final r in await history.compare(module, server))
          if (r.group != Group.equal) r.name: show(r),
      };

  /// The first name whose commit has the smallest ID.
  String smallest(List<String> commits) => (commits.toList()..sort((a, b) => id[a]!.compareTo(id[b]!))).first;

  final cases = <String, (Map<String, String?>, Map<String, String>)>{
    'nothing is different': ({}, {}),

    // Our history.
    'an older version names exactly the commits after it that changed this screen': (
      {'home': 'a2'},
      {'home': 'missing, version o04, then o05, count 1'},
    ),
    'more commits, the newest first, from each side of a merge': (
      {'home': 'a1', 'other': 'a2'},
      {
        'home': 'missing, version o02, then o05 o03, count 1',
        'other': 'missing, version ${smallest(['s01', 's04'])}, then o17 o16 s02 o14, count 1',
      },
    ),
    'a screen that we added later': (
      {'late': null},
      {'late': 'missing, version o05, then o08 o06, at notOnServer, count 1'},
    ),
    'a screen that we deleted': (
      {'gone': 'a1'},
      {'gone': 'missing, version o06, then o07, at onlyOnServer, count 1'},
    ),
    'only initialPage': ({'initialPage': 'home'}, {'initialPage': 'missing, version o12, then o13, count 1'}),
    'a part of a newer commit only': (
      {'mix': 'a2 b1 c1 d1'},
      {'mix': 'missing, partly, version o08, then o09, at b c, count 2'},
    ),

    // Other branches, and commits after the pin.
    'a version of another branch': ({'mix': 'a1 b1 c5 d5'}, {'mix': 'elsewhere, version x02, count 4'}),
    'a screen that only another branch has': (
      {'theirs': 'a1'},
      {'theirs': 'elsewhere, version x01, at onlyOnServer, count 1'},
    ),
    'a screen that only another branch deleted': (
      {'flip': null},
      {'flip': 'elsewhere, version y01, at notOnServer, count 1'},
    ),
    'a version that is newer than the pin': ({'home': 'a9'}, {'home': 'elsewhere, newer, version n01, count 1'}),
    'newer means that the pin is in it, not that the date is later': (
      {'home': 'a4'},
      {'home': 'elsewhere, newer, version w01, count 1'},
    ),
    'a mix with another branch': (
      {'mix': 'a2 b2 c5 d1'},
      {'mix': 'elsewhere, partly, version x02, at c, count 1'},
    ),
    'a mix with a newer commit': (
      {'mix': 'a8 b2 c2 d1'},
      {'mix': 'elsewhere, partly, newer, version n02, at a, count 1'},
    ),

    // In no commit.
    'a change of the server, ours is the closest version': (
      {'mix': 'a2 b2 cX d1'},
      {'mix': 'onlyServer, at c, count 1'},
    ),
    'a change of the server, an older one of ours is the closest': (
      {'mix': 'a1 b1 cX d1'},
      {'mix': 'onlyServer, version o08, then o09, at c, count 3'},
    ),
    'a change of the server, another branch is the closest': (
      {'mix': 'a1 b1 c5 dX'},
      {'mix': 'onlyServer, version x02, at d, count 4'},
    ),
    'a change of the server, a newer commit is the closest': (
      {'mix': 'a8 b8 cX d1'},
      {'mix': 'onlyServer, version n02, at c, count 3'},
    ),
    'a screen that only the server has': ({'new': 'a1'}, {'new': 'onlyServer, at onlyOnServer, count 1'}),
    'a screen that we deleted and the server changed': (
      {'gone': 'aX'},
      {'gone': 'onlyServer, at onlyOnServer, count 1'},
    ),
    'a version without the screen is never the closest one': (
      {'late': 'a9 b9'},
      {'late': 'onlyServer, at a b, count 2'},
    ),
    'a screen that we have since the first version, and the server does not': (
      {'base': null},
      {'base': 'onlyServer, at notOnServer, count 1'},
    ),
    'a version that is only in this clone is in no public commit': (
      {'home': 'a5'},
      {'home': 'onlyServer, at a, count 1'},
    ),
    'a version that is only in a private fork is in no public commit': (
      {'home': 'a8'},
      {'home': 'onlyServer, at a, count 1'},
    ),
    'a card that somebody removed on the server: an older version without another card does not explain it': (
      {'cards': 'cone+two'},
      {'cards': 'onlyServer, at c[] notOnServer, count 1'},
    ),

    // Ties, and what comes first.
    'two equal versions of ours: the newest counts': (
      {'flip': 'a1'},
      {'flip': 'missing, version o11, then o12, count 1'},
    ),
    'two equal versions elsewhere: the oldest counts': ({'home': 'a7'}, {'home': 'elsewhere, version x01, count 1'}),
    'three equal versions elsewhere at the same second: the smallest ID counts': (
      {'home': 'a6'},
      {'home': 'elsewhere, version ${smallest(['z01', 'z02', 'z03'])}, count 1'},
    ),
    'a version that explains all counts, also if another one is closer': (
      {'explain': 'a1 b3 c3 d3'},
      {'explain': 'missing, partly, version o08, then o09, at a, count 1'},
    ),
    'of versions that explain all, the closest counts, not ours': (
      {'few': 'a1 b3 c3 d3'},
      {'few': 'elsewhere, partly, version x02, at a, count 1'},
    ),
    'the same number of places: our config before all others': (
      {'tieDate': 'a3 b1 c9 d9'},
      {'tieDate': 'onlyServer, at b c d, count 3'},
    ),
    'the same number of places: our history before a newer one': (
      {'tieOurs': 'a1 b1 c3 d3'},
      {'tieOurs': 'missing, partly, version o08, then o09, at a b, count 2'},
    ),
    'the same number of places, in no commit: our history before a newer one': (
      {'tieOurs': 'a1 b1 c3 dX'},
      {'tieOurs': 'onlyServer, version o08, then o09, at d, count 3'},
    ),
    'the same number of places, both ours: the newest date': (
      {'tieDate': 'a1 b1 c3 d3'},
      {'tieDate': 'missing, partly, version o08, then o09, at a b, count 2'},
    ),
    'the same number of places, both elsewhere: the newest date': (
      {'tieElsewhere': 'a1 b1 c3 d3'},
      {'tieElsewhere': 'elsewhere, partly, version y01, at a b, count 2'},
    ),
    'the same number of places, in no commit, both elsewhere: the newest date': (
      {'tieElsewhere': 'a1 b1 c3 dX'},
      {'tieElsewhere': 'onlyServer, version y01, at d, count 3'},
    ),
    'the same number of places at the same second: the smallest ID': (
      {'tieId': 'a1 b1 c3 d3'},
      {'tieId': 'elsewhere, partly, version ${smallest(['z01', 'z02', 'z03'])}, at a b, count 2'},
    ),

    // Merges.
    'a change that comes through a merge has its own commit, and not the merge': (
      {'via': 'a1'},
      {'via': 'missing, version ${smallest(['o14', 's04'])}, then s01, count 1'},
    ),
    'two commits at the same second: the smallest ID first': (
      {'pair': 'a1 b1'},
      {
        'pair': 'missing, version s04, then ${smallest(['s01', 'o14'])} '
            '${smallest(['s01', 'o14']) == 's01' ? 'o14' : 's01'}, count 2',
      },
    ),
    'commits of two sides: by time, and not one side after the other': (
      {'sides': 'a1 b1'},
      {'sides': 'missing, version g01, then o15 s02, count 2'},
    ),
    'a change that only a merge has': ({'evil': 'a1'}, {'evil': 'missing, version o15, then g02, count 1'}),
    'a version that only a merge has': ({'twice': 'a2'}, {'twice': 'missing, version g04, then o17, count 1'}),
    'a change of a merge is not listed next to other commits': (
      {'twice': 'a1'},
      {'twice': 'missing, version g03, then o17, count 1'},
    ),
    'a change that a merge dropped: the list still has a commit': (
      {'drop': 'a4'},
      {'drop': 'missing, version g05, then o17, count 1'},
    ),
    'a change of a merge that another merge dropped': (
      {'drop': 'a2'},
      {'drop': 'missing, version s03, then g05, count 1'},
    ),
  };
  await Future.wait([
    for (final e in cases.entries)
      test('compare: ${e.key}', () async => equal(await differences(story.server(e.value.$1)), e.value.$2)),
  ]);

  await test('compare: ours in their order, then the rest of the server. The order of keys does not count', () async {
    Object? turned(Object? value) => value is Map
        ? {for (final key in value.keys.toList().reversed) key: turned(value[key])}
        : value is List
            ? value.map(turned).toList()
            : value;
    final server = turned(story.server({'zz': 'a1', 'aa': 'a1'})) as Map;
    server['flows'] = (server['flows'] as List).reversed.toList();
    final results = await history.compare('REGISTRATION', server);
    final flows = (history.pinned['REGISTRATION'] as Map)['flows'] as List;
    final ours = [for (final screen in flows) (screen as Map)['name']];
    equal([for (final r in results) if (r.name != initialPagePart) r.name], [...ours, 'aa', 'zz']);
    equal({for (final r in results) if (r.name != 'zz' && r.name != 'aa') show(r)}, {'equal, count 0'});
    equal({for (final r in results) r.module}, {'REGISTRATION'});
  });

  await test('compare: a broken or deleted file is no version, but the commits around it count', () async {
    Future<Map<String, String>> complaints(Map<String, String> screens) =>
        differences(_Story.config(screens), 'COMPLAINTS');
    equal(await complaints({'list': 'a1', 'first': 'a1'}), {
      'list': 'missing, version c01, then c05 c04 c03 c02, count 1',
    });
    equal(await complaints({'list': 'a2', 'first': 'a1'}), {'list': 'missing, version c03, then c05 c04, count 1'});
    equal(await complaints({'list': 'a3'}), {'first': 'onlyServer, at notOnServer, count 1'});
  });

  await test('compare: the permission page has its own parts', () async {
    equal(await differences(jsonDecode(_Story.permission('a1', disabled: false)), 'PERMISSIONHANDLER'), {
      firstScreenPart: 'missing, version c01, then c03, count 1',
      disabledPart: 'onlyServer, at notOnServer, count 1',
    });
  });

  await test('compare: a module without a file at the pin', () async {
    equal(await differences(_Story.config({'initialPage': 'x', 'new': 'a1'}), 'NEVER'), {
      for (final name in ['new', 'initialPage']) name: 'onlyServer, at onlyOnServer, count 1',
    });
  });

  await test('compare: a module that was not read is an error', () async {
    await throwsA<ArgumentError>(() => history.compare('INVENTORY', {}));
  });

  await test('a commit: title with a tab and special letters, day, parents. It is the same in two results', () async {
    Future<List<Commit>> missing(String home) async {
      final results = await history.compare('REGISTRATION', story.server({'home': home}));
      return results.singleWhere((r) => r.name == 'home').missing;
    }

    final commit = (await missing('a2')).single;
    equal([commit.id, commit.title, commit.date], [id['o05'], 'feat:\tgrün, été 🙂', '2026-01-05']);
    equal(commit.parents, [id['o04']]);
    equal({commit, ...await missing('a1')}.length, 2, 'o05 and o03, without a double:');
  });

  await test('a commit: the day of the committer, not the one of this machine, and always UTF-8', () async {
    final results = await history.compare('REGISTRATION', story.server({'tieElsewhere': 'a1 b1 c1 d3'}));
    final commit = results.singleWhere((r) => r.name == 'tieElsewhere').version!;
    // The settings of the repo want another encoding. An emoji does not fit it, and then git changes nothing.
    equal([names[commit.id], commit.date, commit.title], ['y01', '2026-02-04', 'Größe']);
    equal(commit.time, DateTime.utc(2026, 2, 5, 3).millisecondsSinceEpoch ~/ 1000);
  });

  await test('pinned: our files at the pin. A module without a file is not there', () {
    equal(history.pinned.keys.toList(), ['REGISTRATION', 'COMPLAINTS', 'PERMISSIONHANDLER']);
    equal(history.pinned['REGISTRATION'], story.server({}));
    equal(history.pinned['COMPLAINTS'], jsonDecode(_Story.complaint('a3')));
  });

  await test('public: keys and texts of all versions, on all public branches', () {
    const old = 'a-old-version', other = 'a-other-branch', newer = 'a-newer', top = 'text of a top field';
    equal([for (final text in ['a-now', old, other, newer, top, 'initialPage']) if (!history.public.has(text)) text],
        <String>[], 'not known:');
    equal([for (final text in ['a-only-in-this-clone', 'a-private-fork', 'a-X']) if (history.public.has(text)) text],
        <String>[], 'known, but not public:');
  });

  await test('our own file is broken: the check stops, with the line', () async {
    final stop = await throwsA<Stop>(() => History.read(git, id['c02']!, {'COMPLAINTS': _Story.complaints}));
    equal(stop.message, 'json/COMPLAINTS.json of our config is not valid JSON, line 3');
  });
}

/// The first run without a network: no other branch is known. This history has two commits without a parent.
Future<void> firstRunTests(String temp) async {
  final repo = await TestRepo.create('$temp/first run');
  Map<String, String> file(Map<String, String> screens) => {_Story.complaints: jsonEncode(_Story.config(screens))};
  final made = _Commits()
    ..add('first', '2026-01-01', file({'list': 'a1'}))
    ..add('second', '2026-01-02', after: ['first'], file({'list': 'a2'}))
    ..add('another first', '2026-01-03', file({'more': 'a1'}))
    ..add('pin', '2026-01-04', after: ['second', 'another first'], file({'list': 'a2', 'more': 'a1'}))
    ..ref('refs/heads/main', 'pin');
  await made.save(repo);

  await test('History works without any other branch, and with two first commits', () async {
    final history = await History.read(Git(repo.dir), made.id['pin']!, {'COMPLAINTS': _Story.complaints});
    final results = await history.compare('COMPLAINTS', _Story.config({'list': 'a1'}));
    final names = {for (final e in made.id.entries) e.value: e.key};
    equal({for (final r in results) r.name: [names[r.version?.id], for (final c in r.missing) names[c.id]]}, {
      'list': ['first', 'second'],
      'more': ['second', 'another first'],
    });
  });
}
