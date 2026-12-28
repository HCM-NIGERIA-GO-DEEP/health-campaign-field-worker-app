/// The rules of `report`, tried on real git repos in a temporary folder.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fix_ledger/src/cli.dart';
import 'package:fix_ledger/src/git/git_cli.dart';
import 'package:fix_ledger/src/report.dart';
import 'package:test/test.dart';

const azm = 'azm-develop';
const nmep = 'smc-nmep-develop';

late final Directory temp;
late final Map<String, String> gitEnvironment;

/// Writes the history of a repo as one stream for `git fast-import`, so that
/// a whole repo needs two starts of git. All times are fixed.
class History {
  final _stream = StringBuffer();
  final _marks = <String, int>{};

  /// Puts a commit with the changed [files] on [branch]. Tests find it again
  /// by [name]. [at] is the author time. A file without text is deleted.
  void commit(String name, String branch, String title,
      {int? at, Map<String, String?>? files, String? from, String? merge}) {
    final mark = _marks[name] = _marks.length + 1;
    _stream
      ..write('commit refs/heads/$branch\nmark :$mark\n')
      ..write('author A <a@example.invalid> ${at ?? 1700000000 + mark} +0000\n')
      ..write('committer C <c@example.invalid> ${1700100000 + mark} +0000\n');
    _data(title);
    if (from != null) _stream.write('from :${_marks[from]}\n');
    if (merge != null) _stream.write('merge :${_marks[merge]}\n');
    (files ?? {'$name.txt': '$name\n'}).forEach((path, text) {
      if (text == null) {
        _stream.write('D $path\n');
      } else {
        _stream.write('M 100644 inline $path\n');
        _data(text);
      }
    });
  }

  void _data(String text) =>
      _stream.write('data ${utf8.encode(text).length}\n$text\n');

  /// Makes the repo in [name], with itself as `origin`.
  Future<Repo> write(String name) async {
    final folder = Directory('${temp.path}/$name')..createSync(recursive: true);
    final path = folder.path.replaceAll(r'\', '/');
    await git(path, ['init', '-q', '--template=', '-b', 'ours']);
    File('$path/.git/config').writeAsStringSync(
        '[remote "origin"]\n\turl = $path\n'
        '\tfetch = +refs/heads/*:refs/remotes/origin/*\n',
        mode: FileMode.append);
    await git(path, ['fast-import', '--quiet', '--export-marks=marks'],
        input: _stream.toString());
    final numbers = {
      for (final line in File('$path/marks').readAsLinesSync())
        int.parse(line.substring(1, line.indexOf(' '))):
            line.substring(line.indexOf(' ') + 1)
    };
    return Repo(path, {
      for (final MapEntry(:key, :value) in _marks.entries) key: numbers[value]!
    });
  }
}

class Repo {
  final String path;
  final Map<String, String> _shas;

  Repo(this.path, this._shas);

  /// The full number of the commit with this name.
  String sha(String name) => _shas[name]!;

  /// The number as the report prints it.
  String operator [](String name) => sha(name).substring(0, 9);
}

Future<String> git(String folder, List<String> args, {String? input}) async {
  final process = await Process.start('git', args,
      workingDirectory: folder,
      environment: gitEnvironment,
      includeParentEnvironment: false);
  final output = process.stdout.transform(utf8.decoder).join();
  final errors = process.stderr.transform(utf8.decoder).join();
  if (input != null) process.stdin.add(utf8.encode(input));
  await process.stdin.close();
  if (await process.exitCode != 0) throw StateError(await errors);
  return output;
}

const header = '| Repo | Commit | Branch | Decision | Reason | Title |\n'
    '| --- | --- | --- | --- | --- | --- |\n';

class Run {
  final int code;
  final String text;

  Run(this.code, this.text);

  /// The lines of the report that hold [part].
  List<String> lines(String part) => [
        for (final line in const LineSplitter().convert(text))
          if (line.contains(part)) line
      ];
}

var _lists = 0;

/// Runs the report. [list] holds the lines below the header, so the first one
/// is line 3.
Future<Run> run(String app, String config,
    {List<String> list = const [],
    List<String> branches = const [azm],
    List<String> configBranches = const [],
    Map<String, String> environment = const {}}) async {
  final file = File('${temp.path}/list${_lists++}.md')
    ..writeAsStringSync('$header${list.join('\n')}\n');
  final output = StringBuffer();
  final code = await report(
      appRepo: app,
      configRepo: config,
      listFile: file.path,
      appBranches: branches,
      configBranches: configBranches,
      environment: {...gitEnvironment, ...environment},
      output: output);
  return Run(code, output.toString());
}

final _started = <Future<void>>[];

/// Starts now, together with the others. A test that awaits it gets its error.
Future<T> start<T>(Future<T> Function() work) {
  final result = work();
  _started.add(result.then((_) {}, onError: (_) {}));
  return result;
}

/// A test that runs at the same time as the others of its kind: starting git
/// takes long on Windows. It has its own repo.
void parallelTest(String name, Future<void> Function() body) {
  late Future<void> running;
  setUpAll(() {
    running = start(body); // Not returned: setUpAll would wait for it.
  });
  test(name, () => running);
}

const pinFile = 'tools/release/settings-pin.json';

/// The config repo of a test: `ours` is the pinned commit.
Future<Repo> configRepo(String name) => (History()
      ..commit('ours', 'ours', 'start')
      ..commit('change', azm, 'fix: a config value',
          from: 'ours', at: 1600000001)
      ..commit('equalCopy', nmep, 'fix: a config value',
          from: 'ours', at: 1600000001, files: {'change.txt': 'change\n'}))
    .write(name);

/// An app repo in which one branch has one change.
Future<Repo> smallApp(String name, Repo config) => (History()
      ..commit('base', 'ours', 'start',
          files: {pinFile: '{"commit": "${config.sha('ours')}"}'})
      ..commit('change', azm, 'fix: a change', from: 'base')
      ..commit('other', nmep, 'fix: another change', from: 'base'))
    .write(name);

/// A file with the same lines at two places.
String places(String first, String second) => [
      for (final value in [first, second]) 'a\nb\nc\n$value\nd\ne\nf\n'
    ].join();

/// The report cuts it.
final longTitle = 'fix: a long title${' and more' * 12}';

/// The app repo with one commit for each case of the rules.
Future<Repo> fullApp(Repo config) {
  final h = History()
    ..commit('base', 'ours', 'start', files: {
      pinFile: '{"commit": "${config.sha('ours')}"}',
      'places.txt': places('old', 'old'),
    })
    // Rule 7: this one is merged into ours.
    ..commit('merged', azm, 'fix: merged into ours', from: 'base')
    ..commit('mergeOurs', 'ours', 'Merge of another branch',
        merge: 'merged', files: {'merged.txt': 'merged\n', 'o.txt': 'o\n'})
    // Rule 1.
    ..commit('noFixTitle', azm, 'show name, not id')
    // Rule 2.
    ..commit('version', azm, 'chore: new version',
        files: {'apps/x/pubspec.yaml': 'version: 2\n'})
    ..commit('topVersion', azm, 'chore: new version of the top file',
        files: {'pubspec.yaml': 'version: 2\n'})
    ..commit('versionAndCode', azm, 'fix: code and version',
        files: {'apps/x/pubspec.yaml': 'version: 3\n', 'code.txt': 'c\n'})
    ..commit('dropped', 'side', 'fix: dropped by a merge', from: 'base')
    ..commit('dropMerge', azm, 'Merge that drops the fix',
        merge: 'dropped', files: {})
    ..commit('sideWork', 'side2', 'fix: work of the side', from: 'base')
    ..commit('merge', azm, 'Merge with both sides',
        at: 1600000008,
        merge: 'sideWork',
        files: {'sideWork.txt': 'sideWork\n'})
    // What `git cherry-pick -m 1` makes of it: same time and title, no merge.
    ..commit('ourMerge', 'ours', 'Merge with both sides', at: 1600000008)
    ..commit('empty', azm, 'fix: an empty commit', files: {})
    // Rule 3: the same content, only another version next to it.
    ..commit('ourPick', 'ours', 'fix: picked',
        at: 1600000001,
        files: {'picked.txt': 'p\n', 'apps/x/pubspec.yaml': 'version: 9\n'})
    ..commit('picked', azm, 'fix: picked',
        at: 1600000001, files: {'picked.txt': 'p\n'})
    // The same text, but at another place of the file.
    ..commit('ourPlace', 'ours', 'fix: the first place',
        files: {'places.txt': places('new', 'old')})
    ..commit('otherPlace', azm, 'fix: the second place',
        files: {'places.txt': places('old', 'new')})
    // Rule 4.
    ..commit('ourHand', 'ours', 'fix: by hand',
        at: 1600000002, files: {'hand.txt': 'only a part\n'})
    ..commit('byHand', azm, 'fix: by hand',
        at: 1600000002, files: {'hand.txt': 'all of it\nand more\n'})
    ..commit('sameSecond', azm, 'fix: other title', at: 1600000002)
    ..commit('sameTitle', azm, 'fix: by hand', at: 1600000003)
    // Rule 5: three copies on two branches. One has other content.
    ..commit('copy', azm, 'fix: copied',
        at: 1600000005, files: {'copy.txt': 'c\n'})
    ..commit('equalCopy', nmep, 'fix: copied',
        from: 'base',
        at: 1600000005,
        files: {'copy.txt': 'c\n', 'apps/x/pubspec.yaml': 'version: 7\n'})
    ..commit('otherCopy', nmep, 'fix: copied',
        at: 1600000005, files: {'half.txt': 'half\n'})
    ..commit('twin', azm, 'fix: twin',
        at: 1600000006, files: {'twin.txt': 't\n'})
    ..commit('ownTwin', nmep, 'fix: twin',
        at: 1600000006, files: {'twin.txt': 't\n'})
    // The content of 'copy' once more, on both branches, at another time.
    ..commit('undo', azm, 'Revert "fix: copied"', files: {'copy.txt': null})
    ..commit('again', azm, 'fix: copied, second try',
        at: 1600000007, files: {'copy.txt': 'c\n'})
    ..commit('undoToo', nmep, 'Revert "fix: copied"', files: {'copy.txt': null})
    ..commit('againToo', nmep, 'fix: copied, second try',
        at: 1600000007, files: {'copy.txt': 'c\n'})
    // Rules 11 and 12, and titles that try to break out of the report.
    ..commit('quote', azm, 'fix: don’t lose “names”')
    ..commit('long', azm, longTitle)
    ..commit('web', azm, 'fix: open https://x.example.invalid/a now')
    ..commit('www', azm, 'fix: open www.example.invalid now')
    ..commit('mail', azm, 'fix: ask a.b@example.invalid now')
    ..commit('pipe', azm, 'fix: a | b')
    ..commit('fence', azm, '```')
    ..commit('command', azm, '::error::x ##[error]y')
    ..commit('control', azm, 'fix: a\r```\x1B[31m b');
  return h.write('app');
}

/// A line for the list.
String row(Repo repo, String name, String branch, String decision,
        String reason, String title,
        {String place = 'App'}) =>
    '| $place | ${repo[name]} | $branch | $decision | $reason | $title |';

/// The row of the table for a branch.
String tableRow(Run run, String repo, String branch) => run.text
    .split('\n')
    .firstWhere((line) => line.startsWith('| $repo | $branch |'));

/// What `check` and `pending` print.
Future<String> runOld(List<String> args) async {
  final printed = StringBuffer();
  await runZoned(
      () => runCli(args,
          gitFactory: (path) => GitCli(path, environment: gitEnvironment)),
      zoneSpecification: ZoneSpecification(
          print: (_, __, ___, line) => printed.writeln(line)));
  return printed.toString();
}

/// Starts the real command in [folder].
Future<ProcessResult> command(String folder,
        {List<String> args = const [],
        Map<String, String> environment = const {}}) =>
    Process.run(Platform.resolvedExecutable,
        ['${Directory.current.path}/bin/fix_ledger.dart', 'report', ...args],
        workingDirectory: folder,
        environment: {...gitEnvironment, ...environment},
        includeParentEnvironment: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8);

void main() {
  late Future<Repo> config, app;
  late Future<Run> empty, fromTool, decided, allDecided;

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('fix_ledger_test');
    final gitConfig = File('${temp.path}/gitconfig')
      ..writeAsStringSync('[user]\n\tname = T\n\temail = t@example.invalid\n'
          '[core]\n\tautocrlf = false\n[init]\n\tdefaultBranch = main\n'
          '[commit]\n\tgpgsign = false\n');
    gitEnvironment = {
      for (final MapEntry(:key, :value) in Platform.environment.entries)
        if (!key.startsWith('GIT')) key: value,
      'GIT_CONFIG_GLOBAL': gitConfig.path,
      'GIT_CONFIG_NOSYSTEM': '1',
      // The temporary folder of this machine can be in a repo.
      'GIT_CEILING_DIRECTORIES': temp.path,
    };

    config = start(() => configRepo('config'));
    app = start(() async => fullApp(await config));

    Future<Run> runFull(
            {String folder = '', List<String> list = const []}) async =>
        run('${(await app).path}$folder', (await config).path,
            branches: [azm, nmep], configBranches: [azm, nmep], list: list);
    empty = start(runFull);
    // These use the same repo, so one after the other.
    fromTool = start(() async {
      await empty;
      Directory('${(await app).path}/tools/fix_ledger')
          .createSync(recursive: true);
      return runFull(folder: '/tools/fix_ledger');
    });
    decided = start(() async {
      await fromTool;
      final (a, c) = (await app, await config);
      return runFull(list: [
        /* 3 */ row(a, 'picked', azm, 'later', 'r', 'fix: picked'),
        /* 4 */ row(a, 'merged', azm, 'later', 'r', 'fix: merged into ours'),
        /* 5 */ row(a, 'noFixTitle', azm, 'later', 'one', 'show name, not id'),
        /* 6 */ row(a, 'noFixTitle', azm, 'later', 'two', 'show name, not id'),
        /* 7 */ row(a, 'copy', azm, 'not needed', 'r', 'fix: copied'),
        /* 8 */ row(a, 'twin', azm, 'later', 'r', 'fix: twin'),
        /* 9 */ row(a, 'ownTwin', nmep, 'not needed', 'r', 'fix: twin'),
        /* 10 */ row(a, 'quote', azm, 'later', 'r', 'fix: don’t lose “names”'),
        /* 11 */ row(a, 'www', azm, 'later', 'r', 'fix - open address, now'),
        /* 12 */ row(a, 'pipe', azm, 'later', 'r', 'fix: a / b'),
        /* 13 */ row(a, 'pipe', azm, 'not needed', 'r', 'fix: a / b'),
        /* 14 */ '| App | fffffffff | $azm | later | r | t |',
        /* 15 */ row(a, 'otherCopy', azm, 'not needed', 'r', 'fix: copied'),
        /* 16 */ row(a, 'sameTitle', azm, 'not needed', 'r', 'fix: by hands'),
        /* 17 */ '| App | ${a['mail']} |',
        /* 18 */ row(c, 'change', azm, 'not needed', 'r', 'fix: a config value',
            place: 'Config'),
        /* 19 */ row(a, 'again', azm, 'later', 'r', 'fix: copied, second try'),
        /* 20 */ row(
            a, 'againToo', nmep, 'later', 'r', 'fix: copied, second try'),
        /* 21 */ row(a, 'long', azm, 'later', 'see ##[x]', longTitle),
        /* 22 */ row(a, 'merge', azm, 'later', 'r', 'Merge with both sides'),
        /* 23 */ row(a, 'version', azm, 'later', 'r', 'chore: new version'),
        /* 24 */ row(a, 'empty', azm, 'later', 'r', 'fix: an empty commit'),
        /* 25 */ row(a, 'topVersion', azm, 'not needed', 'r',
            'chore: new version of the top file'),
        /* 26 */ row(a, 'byHand', azm, 'later', 'r', 'fix: by hand'),
      ]);
    });
    // What a developer does: copy each new line, and write a decision.
    allDecided = start(() async {
      await decided;
      final newLine = RegExp(r'^\| (App|Config) \| [0-9a-f]{9} \|');
      return runFull(list: [
        for (final line in (await empty).lines('|'))
          if (newLine.hasMatch(line))
            (line.split(' | ')
                  ..[3] = 'later'
                  ..[4] += ', next week')
                .join(' | ')
      ]);
    });
  });

  tearDownAll(() async {
    // With `--name`, some of them can still be at work in the folder.
    await Future.wait(_started);
    // The object files of git are read-only, which stops Dart on Windows.
    if (Platform.isWindows) {
      Process.runSync('attrib', ['-R', '/S', '${temp.path}\\*']);
    }
    temp.deleteSync(recursive: true);
  });

  test('rule 1: a repair without fix in its title is listed', () async {
    expect((await empty).lines((await app)['noFixTitle']), [
      '| App | ${(await app)['noFixTitle']} | $azm |  |  | show name, not id |'
    ]);
  });

  test('rule 2: version commits, merges and empty commits are not listed',
      () async {
    for (final name in [
      'version',
      'topVersion',
      'dropMerge',
      'merge',
      'empty'
    ]) {
      expect((await empty).lines((await app)[name]), isEmpty, reason: name);
    }
  });

  test('rule 2: but a line with "later" for one of them stays', () async {
    final a = await app;
    for (final (name, reason, title) in [
      ('merge', 'r, like our ${a['ourMerge']}', 'Merge with both sides'),
      ('version', 'r', 'chore: new version'),
      ('empty', 'r', 'fix: an empty commit'),
    ]) {
      expect((await decided).lines(a[name]),
          ['| App | ${a[name]} | $azm | later | $reason | $title |']);
    }
    expect(tableRow(await decided, 'App', azm), endsWith('| 13 | 10 | 1 |'));
  });

  test('rule 2: a commit with version and code is listed', () async {
    expect((await empty).lines((await app)['versionAndCode']), hasLength(1));
  });

  test('rule 2: a fix that a merge dropped is listed', () async {
    expect((await empty).lines((await app)['dropped']), hasLength(1));
    expect((await empty).lines((await app)['sideWork']), hasLength(1));
  });

  test('rule 3: a clean pick is not listed, also with another version',
      () async {
    expect((await empty).lines((await app)['noFixTitle']), hasLength(1));
    expect((await empty).lines((await app)['picked']), isEmpty);
  });

  test('rule 3: the same text at another place is listed', () async {
    final number = (await app)['otherPlace'];
    expect((await empty).lines(number), [
      '| App | $number | $azm |  | ours has an equal change, maybe at another '
          'place | fix: the second place |'
    ]);
  });

  test('rule 4: a pick changed by hand is like ours', () async {
    final a = await app;
    expect((await empty).lines(a['byHand']), [
      '| App | ${a['byHand']} | $azm |  | like our ${a['ourHand']} '
          '| fix: by hand |'
    ]);
    // The same second, or the same title, is not enough.
    expect((await empty).lines(a['sameSecond']).single,
        contains('| $azm |  |  | fix: other title |'));
    expect((await empty).lines(a['sameTitle']).single,
        contains('| $azm |  |  | fix: by hand |'));
  });

  test('rule 4: a wanted change is like ours too, and says it once', () async {
    final a = await app;
    expect((await decided).lines(a['byHand']), [
      '| App | ${a['byHand']} | $azm | later | r, like our ${a['ourHand']} '
          '| fix: by hand |'
    ]);
    expect((await allDecided).lines(a['byHand']), [
      '| App | ${a['byHand']} | $azm | later '
          '| like our ${a['ourHand']}, next week | fix: by hand |'
    ]);
  });

  test('without a list, equal copies are printed once, for the first branch',
      () async {
    final a = await app;
    int printed(String name, String text) =>
        '| App | ${a[name]} |'.allMatches(text).length;
    final text = (await empty).text;
    expect(printed('copy', text), 1);
    expect(printed('equalCopy', text), 0);
    expect(printed('otherCopy', text), 1);
    // The same content under another title is another change.
    expect(printed('again', text), 1);
    expect(printed('againToo', text), 0);
  });

  test('rule 5: a line covers an equal copy on another branch', () async {
    final a = await app;
    expect((await decided).code, 0);
    expect((await decided).lines(a['equalCopy']), isEmpty);
  });

  test('rule 5: a copy that differs is listed, with the line it is like',
      () async {
    final a = await app;
    expect((await decided).lines('| App | ${a['otherCopy']} |'), [
      '| App | ${a['otherCopy']} | $nmep |  | like line 7 (${a['copy']}) '
          '| fix: copied |'
    ]);
  });

  test('rule 5: it is the same for the config', () async {
    expect((await empty).lines('fix: a config value'), [
      '| Config | ${(await config)['change']} | $azm |  |  '
          '| fix: a config value |'
    ]);
    expect(tableRow(await decided, 'Config', nmep), endsWith('| 0 | 0 | 1 |'));
  });

  parallelTest('rule 5: picked again on the same branch, a fix is new again',
      () async {
    const dose = {'dose.txt': 'new\n'};
    final a = await (History()
          ..commit('base', 'ours', 'start')
          ..commit('ourWords', 'ours', 'fix: in our words', files: dose)
          ..commit('fix', azm, 'fix: dose',
              from: 'base', at: 1600000001, files: dose)
          ..commit('undo', azm, 'Revert "fix: dose"', files: {'dose.txt': null})
          ..commit('again', azm, 'fix: dose', at: 1600000001, files: dose)
          ..commit('copy', nmep, 'fix: dose',
              from: 'base', at: 1600000001, files: dose))
        .write('again');
    Future<Run> decide(List<String> list) =>
        run(a.path, a.path, branches: [azm, nmep], list: list);

    final result = await decide([
      row(a, 'fix', azm, 'not needed', 'they took it back', 'fix: dose'),
      row(a, 'undo', azm, 'not needed', 'r', 'Revert "fix: dose"'),
    ]);
    expect(result.lines('| App | ${a['again']} |'), [
      '| App | ${a['again']} | $azm |  | ours has an equal change, maybe at '
          'another place, like line 3 (${a['fix']}) | fix: dose |'
    ]);
    // So without a list, both are printed.
    expect((await decide([])).text, startsWith('3 new, 0 wanted'));
    // A line for the copy on the other branch covers both. It is printed once.
    expect(
        (await decide([row(a, 'copy', nmep, 'later', 'r', 'fix: dose')])).text,
        startsWith('1 new, 1 wanted'));
  });

  test('a wanted change with a line for each copy is printed once', () async {
    expect((await decided).lines('fix: copied, second try'), hasLength(1));
  });

  test('rule 5: the own line of a commit wins over the line of a copy',
      () async {
    // New: otherCopy and undoToo. Later: againToo. Not needed: equalCopy, and
    // ownTwin by its own line.
    expect(tableRow(await decided, 'App', nmep), endsWith('| 2 | 1 | 2 |'));
  });

  test('rule 6: wrong lines hide nothing, and the report names them', () async {
    final a = await app;
    final run = await decided;
    expect(run.lines('- Line '), [
      '- Line 12: another line has a different decision for ${a['pipe']}',
      '- Line 13: another line has a different decision for ${a['pipe']}',
      '- Line 14: fffffffff is not on $azm',
      '- Line 15: ${a['otherCopy']} is not on $azm',
      '- Line 16: the title is not the title of ${a['sameTitle']}',
      '- Line 17: needs 6 columns',
    ]);
    for (final name in ['pipe', 'otherCopy', 'sameTitle', 'mail']) {
      // Listed as new: the column of the decision is empty.
      expect(run.lines('| App | ${a[name]} |').single, contains('develop |  |'),
          reason: name);
    }
  });

  test('rule 7: a line is silent after a clean pick, and after a merge',
      () async {
    final a = await app;
    expect((await decided).lines(a['picked']), isEmpty);
    expect((await decided).lines(a['merged']), isEmpty);
    expect((await decided).lines('- Line 3:'), isEmpty);
    expect((await decided).lines('- Line 4:'), isEmpty);
  });

  parallelTest('rule 7: a clean pick is silent, also when a branch has both',
      () async {
    const file = {'a.txt': 'a\n'};
    final a = await (History()
          ..commit('base', 'ours', 'start')
          ..commit('fix', azm, 'fix: a',
              from: 'base', at: 1600000001, files: file)
          ..commit('other', azm, 'fix: b', at: 1600000002)
          ..commit('pick', 'ours', 'fix: a', at: 1600000001, files: file)
          ..commit('byHand', 'ours', 'fix: b', at: 1600000002)
          // Git does not compare a commit of ours that the branch has too.
          ..commit('merge', azm, 'Merge', merge: 'byHand', files: {})
          // Here it is the other way round: the branch picked from ours.
          ..commit('theirPick', nmep, 'fix: a',
              from: 'base', at: 1600000001, files: file)
          ..commit('mergeToo', nmep, 'Merge', merge: 'pick', files: {}))
        .write('merged_pick');
    final result = await run(a.path, a.path, branches: [azm, nmep]);
    expect(tableRow(result, 'App', azm), endsWith('| 1 | 0 | 0 |'));
    expect(tableRow(result, 'App', nmep), endsWith('| 0 | 0 | 0 |'));
    expect(result.lines('| App | ${a['other']} |').single,
        contains('like our ${a['byHand']}'));
  });

  test('rule 8: the same decision twice: the first counts, no message',
      () async {
    final a = await app;
    expect((await decided).lines(a['noFixTitle']), [
      '| App | ${a['noFixTitle']} | $azm | later | one | show name, not id |'
    ]);
    expect((await decided).lines('- Line 6:'), isEmpty);
  });

  test('rule 9: started in tools/fix_ledger, the report is the same', () async {
    expect((await empty).lines((await app)['noFixTitle']), hasLength(1));
    expect((await fromTool).text, (await empty).text);
  });

  test('rule 11: a curved quote is printed right, and its line is accepted',
      () async {
    final number = (await app)['quote'];
    expect((await empty).lines(number).single,
        endsWith('| fix: don’t lose “names” |'));
    expect((await decided).lines(number),
        ['| App | $number | $azm | later | r | fix: don’t lose “names” |']);
  });

  test('rule 11: only letters and digits of a title are compared', () async {
    expect((await decided).lines((await app)['www']).single,
        contains('| later |'));
  });

  test('rule 12: no address in the report', () async {
    final a = await app;
    expect((await empty).lines(a['web']).single,
        endsWith('| fix: open (address) now |'));
    expect((await empty).lines(a['www']).single,
        endsWith('| fix: open (address) now |'));
    expect((await empty).lines(a['mail']).single,
        endsWith('| fix: ask (address) now |'));
    expect((await empty).lines(a['pipe']).single, endsWith('| fix: a / b |'));
  });

  test('a title cannot break out of the report', () async {
    final a = await app;
    final run = await empty;
    for (final name in ['fence', 'command', 'control']) {
      expect(run.lines('| App | ${a[name]} |'), hasLength(1), reason: name);
    }
    expect(run.text.split('\n').where((line) => line.startsWith('```')),
        ['```text', '```']);
    expect(
        run.text.split('\n').where((line) => line.startsWith('::')), isEmpty);
    expect(run.text, isNot(contains('##[')));
    expect(run.text, isNot(matches(RegExp(r'[\x00-\x09\x0B-\x1F\x7F]'))));
  });

  test('a line of the list is printed clean, and with a short title', () async {
    final number = (await app)['long'];
    expect((await decided).lines(number), [
      '| App | $number | $azm | later | see ## [x] '
          '| ${longTitle.substring(0, 100)} |'
    ]);
  });

  test('each printed line is accepted when it comes back with a decision',
      () async {
    final open = (await empty).text.split(' new').first;
    expect(int.parse(open), greaterThan(15));
    expect((await allDecided).text,
        startsWith('0 new, $open wanted and still missing. Ours: app '));
    expect((await allDecided).text, isNot(contains('Wrong lines')));
  });

  test('"Compared" names each branch once', () async {
    expect((await empty).lines('Compared: ').single,
        startsWith('Compared: $azm, $nmep. Not seen: '));
  });

  parallelTest('the form of the report', () async {
    final c =
        await (History()..commit('ours', 'ours', 'start')).write('form_config');
    final a = await smallApp('form', c);
    final result = await run(a.path, c.path, branches: [
      azm,
      nmep
    ], configBranches: [
      azm,
      'feat/x'
    ], list: [
      row(a, 'other', nmep, 'later', 'r', 'fix: another change'),
      'x'
    ]);
    const gone = 'NOT CHECKED: could not fetch the branch: no network, '
        'no access, or the branch is gone | | | |';
    expect(result.text, """
1 new, 1 wanted and still missing, 2 branches not checked. Ours: app ${a['base']}, config ${c['ours']}

| Repo | Branch | Compared | New | Later | Not needed |
| --- | --- | --- | --- | --- | --- |
| App | azm-develop | ${a['change']} | 1 | 0 | 0 |
| App | smc-nmep-develop | ${a['other']} | 0 | 1 | 0 |
| Config | azm-develop | $gone
| Config | feat/x | $gone

Compared: azm-develop, smc-nmep-develop. Not seen: campaign and ITN branches, and a fix that we had and lost by a revert or in a merge.

New. Copy each line to tools/fix_ledger/decisions.md. Write "later" or "not needed", and a reason.

```text
| App | ${a['change']} | azm-develop |  |  | fix: a change |
```

Later.

```text
| App | ${a['other']} | smc-nmep-develop | later | r | fix: another change |
```

Wrong lines in decisions.md.

- Line 4: needs 6 columns
""");
  });

  group('rule 10: NOT CHECKED', () {
    parallelTest(
        'a branch is gone, and its ref of an earlier run is still there',
        () async {
      final a = await smallApp('gone', await config);
      Future<Run> again() async => run(a.path, (await config).path, branches: [
            nmep,
            azm
          ], list: [
            '| App | fffffffff | $nmep | later | r | t |',
            row(a, 'change', azm, 'later', 'r', 'fix: a change'),
          ]);
      expect((await again()).lines('- Line '), hasLength(1));
      File('${a.path}/.git/refs/heads/$nmep').deleteSync();
      final result = await again();
      expect(result.code, 0);
      expect(
          result.text,
          startsWith('0 new, 1 wanted and still missing, '
              '1 branch not checked. Ours: app '));
      expect(
          tableRow(result, 'App', nmep),
          contains('NOT CHECKED: could not fetch the branch: '
              'no network, no access, or the branch is gone'));
      expect(tableRow(result, 'App', azm), endsWith('| 0 | 1 | 0 |'));
      expect(result.lines('- Line '), isEmpty, reason: 'lines are not judged');
      expect(result.lines(a.path), isEmpty, reason: 'no text of git');
    });

    parallelTest(
        'its line still counts for a commit that another branch has too',
        () async {
      final a = await (History()
            ..commit('base', 'ours', 'start')
            ..commit('shared', azm, 'fix: shared', from: 'base'))
          .write('shared');
      final result = await run(a.path, a.path,
          branches: [nmep, azm],
          list: [row(a, 'shared', nmep, 'later', 'r', 'fix: shared')]);
      expect(result.text, startsWith('0 new, 1 wanted'));
    });

    parallelTest('a clone has only one commit of each branch', () async {
      final (c, a) = (await config, await smallApp('whole', await config));
      Future<Run> runCut(Repo repo, {String? app, String? config}) async {
        final to = '${repo.path}_cut';
        final slash = repo.path.startsWith('/') ? '' : '/';
        await git(temp.path, [
          'clone',
          '-q',
          '--depth=1',
          '--no-single-branch',
          'file://$slash${repo.path}',
          to
        ]);
        return run(app ?? to, config ?? to, configBranches: [azm]);
      }

      const reason = 'NOT CHECKED: this clone does not have the full history. '
          'Run: git fetch --unshallow';
      final appCut = await runCut(a, config: c.path);
      expect(tableRow(appCut, 'App', azm), contains(reason));
      expect(tableRow(appCut, 'Config', azm), endsWith('| 1 | 0 | 0 |'));
      expect(appCut.text, contains('Compared: none (config: $azm). Not seen'));

      final configCut = await runCut(c, app: a.path);
      expect(tableRow(configCut, 'App', azm), endsWith('| 1 | 0 | 0 |'));
      expect(tableRow(configCut, 'Config', azm), contains(reason));
      expect(configCut.text, contains('Compared: $azm. Not seen'));
    });

    parallelTest(
        'the config folder has no .git, is not there, or is another repo',
        () async {
      final a = await smallApp('noconfig', await config);
      Directory('${a.path}/configs').createSync();
      final other = await (History()..commit('x', 'ours', 'x')).write('other');
      for (final folder in [
        '${a.path}/configs',
        '${a.path}/nothing',
        other.path
      ]) {
        final result = await run(a.path, folder, configBranches: [azm]);
        expect(
            tableRow(result, 'Config', azm),
            contains('NOT CHECKED: the config folder does not have the pinned '
                'commit. Run: bash tools/release/get_settings.sh'),
            reason: folder);
        expect(tableRow(result, 'App', azm), endsWith('| 1 | 0 | 0 |'));
      }
    });

    parallelTest('HEAD has no settings-pin.json, or one that nobody can read',
        () async {
      for (final (name, pin) in [
        ('pin0', null),
        ('pin1', '{"commit": '),
        ('pin2', '{"commit": "0d1b4d089"}'),
        ('pin3', '["commit"]'),
      ]) {
        final a = await (History()
              ..commit('base', 'ours', 'start', files: {
                'a.txt': 'a\n',
                if (pin != null) pinFile: pin,
              })
              ..commit('change', azm, 'fix: a change', from: 'base'))
            .write(name);
        final result =
            await run(a.path, (await config).path, configBranches: [azm]);
        expect(tableRow(result, 'Config', azm),
            contains('NOT CHECKED: HEAD has no readable settings-pin.json'));
        expect(result.text, contains('config not known'));
        expect(tableRow(result, 'App', azm), endsWith('| 1 | 0 | 0 |'));
      }
    });

    parallelTest('git stops, and its own text is not in the report', () async {
      final a = await smallApp('stops', await config);
      File('${a.path}/.git/config').writeAsStringSync(
          '[log]\n\tdate = https://x.example.invalid\n',
          mode: FileMode.append);
      final result =
          await run(a.path, (await config).path, configBranches: [azm]);
      expect(tableRow(result, 'App', azm),
          contains('NOT CHECKED: git stopped with exit code 128'));
      expect(result.text, isNot(contains('example.invalid')));
      expect(tableRow(result, 'Config', azm), endsWith('| 1 | 0 | 0 |'));
    });
  });

  parallelTest('the config is the pinned commit, also when HEAD is another one',
      () async {
    final c = await (History()
          ..commit('ours', 'ours', 'start')
          ..commit('change', azm, 'fix: a config value',
              from: 'ours', at: 1600000001)
          ..commit('pick', 'ours', 'fix: a config value',
              from: 'ours', at: 1600000001, files: {'change.txt': 'change\n'}))
        .write('config_moved');
    final a = await smallApp('moved', c);
    final result = await run(a.path, c.path, configBranches: [azm]);
    expect(result.lines('| Config | ${c['change']} |'),
        ['| Config | ${c['change']} | $azm |  |  | fix: a config value |']);
  });

  parallelTest('git cannot read a file of a commit: there is no report',
      () async {
    final a = await (History()
          ..commit('base', 'ours', 'start')
          ..commit('copy', azm, 'fix: copied', from: 'base', at: 1600000005)
          ..commit('otherCopy', nmep, 'fix: copied',
              from: 'base', at: 1600000005))
        .write('damaged');
    final file =
        (await git(a.path, ['rev-parse', '${a.sha('copy')}:copy.txt'])).trim();
    File('${a.path}/.git/objects/${file.substring(0, 2)}/${file.substring(2)}')
        .renameSync('${a.path}/away');
    await expectLater(run(a.path, a.path, branches: [azm, nmep]),
        throwsA(isA<GitException>()));
  });

  group('rule 13: the warning', () {
    late Repo a, c;
    setUpAll(() async {
      c = await config;
      a = await smallApp('warning', c);
    });
    const onGitHub = {'GITHUB_ACTIONS': 'true'};
    String decide(String decision) =>
        row(a, 'change', azm, decision, 'r', 'fix: a change');
    Future<List<String>> warnings(
            {List<String> list = const [],
            List<String> branches = const [azm],
            List<String> configBranches = const [],
            Map<String, String> environment = onGitHub}) async =>
        (await run(a.path, c.path,
                list: list,
                branches: branches,
                configBranches: configBranches,
                environment: environment))
            .lines('::');

    test('a new change gives one, only on GitHub', () async {
      expect(await warnings(), [
        '::warning title=Fixes of other branches::1 new, '
            '0 branches not checked, 0 wrong lines. '
            'See the summary of this run.'
      ]);
      expect(await warnings(environment: {}), isEmpty);
    });

    test('NOT CHECKED gives one, for the app and for the config', () async {
      final result = await warnings(
          list: [decide('later')],
          branches: [azm, 'gone'],
          configBranches: ['gone']);
      expect(result.single,
          contains('0 new, 2 branches not checked, 0 wrong lines'));
    });

    test('a wrong line gives one', () async {
      expect((await warnings(list: [decide('later'), 'x'])).single,
          contains('0 new, 0 branches not checked, 1 wrong line.'));
    });

    test('later and not needed give none', () async {
      expect(await warnings(list: [decide('later')]), isEmpty);
      expect(await warnings(list: [decide('not needed')]), isEmpty);
    });

    test('the summary of the run gets the report, without the warning',
        () async {
      final summary = File('${temp.path}/summary.md')
        ..writeAsStringSync('from before\n');
      final result = await run(a.path, c.path, environment: {
        ...onGitHub,
        'GITHUB_STEP_SUMMARY': summary.path,
      });
      final text = summary.readAsStringSync();
      expect(text, startsWith('from before\n1 new, 0 wanted'));
      expect(result.text, startsWith(text.substring('from before\n'.length)));
      expect(text, isNot(contains('::warning')));
    });
  });

  parallelTest(
      'rule 9: git gets the given environment, and never waits for a password',
      () async {
    final a = await smallApp('prompt', await config);
    File('${a.path}/.git/config').writeAsStringSync(
        '[remote "origin"]\n\tuploadpack = "echo '
        r'\"$GIVEN, prompt=$GIT_TERMINAL_PROMPT\"'
        ' > \'${a.path}/seen\'; git-upload-pack"\n',
        mode: FileMode.append);
    await run(a.path, (await config).path,
        environment: {'GIVEN': 'given', 'GIT_TERMINAL_PROMPT': '1'});
    expect(File('${a.path}/seen').readAsStringSync().trim(), 'given, prompt=0');
  });

  parallelTest('a network that hangs: each fetch gives up, also with SSH',
      () async {
    final c = await config;
    final a = await smallApp('slow', c);
    // Git writes one file for each of its programs into this folder.
    final trace = Directory('${temp.path}/slow trace')..createSync();
    await run(a.path, c.path,
        environment: {'GIT_TRACE2_EVENT': trace.path.replaceAll(r'\', '/')});
    final fetches = [
      for (final file in trace.listSync().cast<File>())
        for (final line in file.readAsLinesSync())
          if (jsonDecode(line)
              case {'event': 'start', 'argv': final List<Object?> argv}
              when argv.contains('fetch') && argv.contains('origin'))
            argv,
    ];
    expect(fetches, isNotEmpty);
    for (final argv in fetches) {
      expect(argv, contains('http.lowSpeedLimit=1000'));
      expect(argv, contains('http.lowSpeedTime=120'));
      expect(argv, contains(startsWith('core.sshCommand=ssh -o Conn')));
    }
  });

  parallelTest('the SSH program of the developer stays', () async {
    final a = await smallApp('own ssh', await config);
    final own = File('${temp.path}/own ssh was here');
    // Git gives it to its shell.
    await git(a.path, [
      'config',
      'core.sshCommand',
      "echo x >>'${own.path.replaceAll(r'\', '/')}'; false"
    ]);
    await git(a.path, ['remote', 'set-url', 'origin', 'git@a.invalid:b.git']);
    await run(a.path, (await config).path);
    expect(own.existsSync(), isTrue);
  });

  parallelTest(
      'takes the new state of origin, also of a rewritten branch, and changes '
      'nothing of the developer', () async {
    final origin = await smallApp('origin', await config);
    await git(temp.path, ['clone', '-q', origin.path, 'mine']);
    final mine = '${temp.path}/mine';
    // Newer versions of git put this one back during a fetch.
    File('$mine/.git/refs/remotes/origin/HEAD').deleteSync();
    File('$mine/new.txt').writeAsStringSync('not in a commit');
    Future<List<String>> state() async => [
          await git(mine, ['status', '--porcelain']),
          for (final line
              in (await git(mine, ['for-each-ref'])).trim().split('\n'))
            if (!line.contains('refs/fix-ledger/')) line,
          '${File('$mine/.git/FETCH_HEAD').existsSync()}',
        ];
    Future<String> compared() async =>
        tableRow(await run(mine, (await config).path), 'App', azm);
    final before = await state();
    expect(await compared(), contains(origin['change']));
    // The new commit does not follow the old one.
    await git(origin.path, ['branch', '-qf', azm, origin.sha('other')]);
    await git(origin.path, ['tag', 'new', origin.sha('other')]);
    expect(await compared(), contains(origin['other']));
    expect(await state(), before);
  });

  group('the command', () {
    parallelTest('report, started in tools/fix_ledger', () async {
      final c = await configRepo(
          'real/apps/health_campaign_field_worker_app/assets/configs');
      final a = await smallApp('real', c);
      final folder = '${a.path}/tools/fix_ledger';
      Directory(folder).createSync(recursive: true);

      final missing = await command(folder);
      expect(
          missing.stdout, contains('tools/fix_ledger/decisions.md is missing'));
      expect(missing.exitCode, 2);

      File('$folder/decisions.md').writeAsStringSync(header);
      final result = await command(folder);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final report = Run(result.exitCode, result.stdout as String);
      expect(tableRow(report, 'App', azm), endsWith('| 1 | 0 | 0 |'));
      expect(tableRow(report, 'Config', azm), endsWith('| 1 | 0 | 0 |'));
      final table = report.text.split('\n').skip(4);
      expect([
        for (final line in table.takeWhile((line) => line.isNotEmpty))
          line.split(' | ').take(2).join(' | ')
      ], [
        '| App | azm-develop',
        '| App | smc-nmep-develop',
        '| App | smc-mc-develop',
        '| App | smc-mc-base',
        '| Config | azm-develop',
        '| Config | smc-nmep-develop',
        '| Config | smc-mc-develop',
        '| Config | feat/smc-mc-base',
      ]);

      // A folder cannot be the summary: any other fault gives 1.
      final crash = await command(folder,
          environment: {'GITHUB_STEP_SUMMARY': temp.path});
      expect(crash.exitCode, 1);
      expect(crash.stdout, contains('The report stopped:'));
      expect('${crash.stdout}${crash.stderr}',
          isNot(contains(temp.uri.pathSegments.lastWhere((s) => s != ''))));
    });

    parallelTest('takes no options', () async {
      final result = await command(temp.path, args: ['--all']);
      expect(result.stdout, contains('report takes no options.'));
      expect(result.exitCode, 2);
    });

    parallelTest('outside of a git repo: 1, without the text of git', () async {
      final folder = Directory('${temp.path}/no_repo')..createSync();
      File('${folder.path}/decisions.md').writeAsStringSync(header);
      final result = await command(folder.path);
      expect(result.exitCode, 1);
      expect('${result.stdout}'.trim(),
          'The report stopped: git stopped with exit code 128');
      expect(result.stderr, isNot(contains('fatal')));
    });
  });

  test('rule 14: check and pending still list a version commit', () async {
    final a = await app;
    await fromTool; // Makes the folder.
    final folder = '${a.path}/tools/fix_ledger';
    for (final args in [
      ['check', 'ours', '--base', azm],
      ['pending', azm, '--base', 'ours'],
    ]) {
      final text = await runOld([...args, '--all', '--repo', folder]);
      expect(text, contains(a.sha('version').substring(0, 12)));
      expect(text, contains(a.sha('noFixTitle').substring(0, 12)));
      expect(text, contains('fix: don’t lose “names”'));
    }
  });
}
