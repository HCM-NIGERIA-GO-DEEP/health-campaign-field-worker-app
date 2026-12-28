// @dart=3.0
/// Compares the config on the server with the config of one app. It only reads.
///
///   dart tools/server_config/check.dart --app <app commit> [--project <campaign ID>] <saved answer>
library check;

import 'dart:io';
import 'dart:math';

import 'compare.dart';
import 'git_read.dart';
import 'history.dart';
import 'rules.dart';

/// The report, inside of the repo. Git ignores this folder.
const reportPath = 'apps/health_campaign_field_worker_app/build/server-config/report.md';

/// The modules that a phone reads from the server first, and the file of each in our config.
const modules = {
  'REGISTRATION': 'json/REGISTRATION.json',
  'INVENTORY': 'json/INVENTORY.json',
  'STOCKRECONCILIATION': 'json/STOCKRECONCILIATION.json',
  'STOCKREPORTS': 'json/STOCKREPORTS.json',
  'HFREFERRAL': 'json/HFREFERRAL.json',
  'COMPLAINTS': 'json/COMPLAINTS.json',
  'CLOSEHOUSEHOLD': 'json/CLOSEHOUSEHOLD.json',
  'PERMISSIONHANDLER': 'json/PERMISSION_HANDLER.json',
};

/// The app opens it, but it never reads it from the server (flow_navigation_utils.dart).
const notFromServer = {'ATTENDANCE'};

/// `PERMISSION_HANDLER.json` for `PERMISSIONHANDLER`: the config rules know files, not modules.
String _fileOf(String module) => modules[module]!.split('/').last;
String _moduleOf(String file) => modules.keys.firstWhere((module) => _fileOf(module) == file);

/// The server gives 10 records if the search does not ask for more, and the search in SETUP.md asks for 100. Then a
/// record that is not in the file, or only one that is switched off, says nothing.
bool _mayBeCutOff(int records) => records == 10 || records == 100;

const _usage = '''
Usage: dart tools/server_config/check.dart --app <app commit> [--project <campaign ID>] <saved answer>
  --app      the commit of the app that phones run
  --project  needed only if the file has more than one campaign''';

const _getSettings = 'Run: bash tools/release/get_settings.sh';

Future<void> main(List<String> args) async {
  final code = await run(args, repoRoot: Platform.script.resolve('../..').toFilePath());
  await stdout.flush();
  // Not only `exitCode`: if git stops early, Dart on Windows keeps the pipe to it, and this program would never end.
  exit(code);
}

/// Exit code: 0 nothing to look at, 1 something to look at, 2 the check could not run.
Future<int> run(List<String> args, {required String repoRoot, StringSink? out}) async {
  final screen = out ?? stdout;
  try {
    return await _check(args, repoRoot, screen);
  } on Stop catch (stop) {
    screen.writeln(stop.message);
  } on GitError catch (error) {
    // Not the text of git: it can hold a path or a web address.
    screen.writeln('git ${error.command} did not work');
  }
  return 2;
}

Future<int> _check(List<String> args, String repoRoot, StringSink screen) async {
  // First of all: after exit code 2 nobody may take an old report for the new one.
  final report = File('$repoRoot/$reportPath');
  try {
    if (FileSystemEntity.typeSync(report.path) != FileSystemEntityType.notFound) report.deleteSync();
  } on FileSystemException {
    throw const Stop('The old report cannot be deleted. Close it in other programs');
  }

  final (:app, :project, :file) = _readArguments(args);
  final answer = readJson(await _readFile(file), 'The file');
  final records = _recordsOfCampaign(readRecords(answer), project, screen);

  final appRepo = Git(repoRoot);
  final commit = await _commitOf(appRepo, app) ??
      (throw const Stop('This clone does not have the app commit. Run git fetch'));
  final (:repo, :pin) = await _pinOf(appRepo, commit);

  final configRepo = Git('$repoRoot/apps/health_campaign_field_worker_app/assets/configs');
  if (!await _isRepo(configRepo)) throw const Stop('The config folder is not there. $_getSettings');
  // Then git does not know that an older version is ours, and it would look like a change of somebody else.
  if ((await configRepo.text(['rev-parse', '--is-shallow-repository'])).trim() == 'true') {
    throw const Stop('The config folder does not have all of its history. Run in this folder: git fetch --unshallow');
  }
  final upToDate = await fetchBranches(configRepo, repo);
  if (await _commitOf(configRepo, pin) == null) {
    throw const Stop('The config folder does not have the pinned commit. $_getSettings');
  }
  // All texts and titles in the history of the pin count as public. So it must be on GitHub, not only here.
  if ((await configRepo.text(['for-each-ref', '--count=1', '--contains', pin, 'refs/server-config/'])).isEmpty) {
    throw const Stop('The pinned commit is not on GitHub, as far as this machine knows. '
        'Push it, or run this again online');
  }
  final history = await History.read(configRepo, pin, modules);
  final ours = history.pinned;

  final count = ((answer is Map ? answer['mdms'] : answer) as List).length;
  final server = <String, ServerRecord>{};
  final notRun = <String, String>{};
  for (final module in modules.keys) {
    final all = records.where((r) => r.module == module);
    final active = all.where((r) => r.counts).toList();
    if (active.length > 1) throw Stop('Two active records of $module. Switch one off, then save the answer again');
    final record = active.firstOrNull;
    if (record != null && !_phonesCanOpen(module, record.data)) {
      notRun[module] = 'the record on the server has a screen that is not a block, so phones cannot open this module';
    } else if (record != null && !_hasScreen(module, record.data)) {
      // Not "the server has none of our screens": then part 1 would name nearly each commit of this module.
      notRun[module] = 'the record on the server has no screens';
    } else if (!ours.containsKey(module)) {
      final phones = record == null ? '' : ', but the server has it. Phones use that copy';
      notRun[module] = 'our config does not have it$phones';
    } else if (record == null) {
      final phones = module == 'PERMISSIONHANDLER' ? 'show an empty permission page' : 'use the JSON in the APK';
      final reason = all.isEmpty ? 'not in this file' : 'switched off on the server';
      // A phone never deletes a module that it got (`storeFormConfigs` in project_config_refresh.dart).
      notRun[module] = _mayBeCutOff(count)
          ? '$reason, or cut off'
          : '$reason. New phones $phones, others keep the copy that they have';
    } else {
      server[module] = record;
    }
  }

  // A phone saves such a record, but no code asks for its name. The second name: the module that has it in our file.
  final unread = <String, String?>{
    for (final r in records)
      if (r.counts && !modules.containsKey(r.module) && !notFromServer.contains(r.module))
        r.module: ours.keys.where((module) => _nameInside(ours[module]) == r.module).firstOrNull,
  };

  final results = [
    for (final module in server.keys) ...await history.compare(module, server[module]!.data),
  ];
  final code = await AppCode.read(appRepo, commit);
  final findings = newFindings(
    code,
    ours: {for (final module in server.keys) _fileOf(module): ours[module]},
    server: {for (final module in server.keys) _fileOf(module): server[module]!.data},
  );
  // Not only our config is public, the code of the app is too.
  final public = history.public..add(code.names);
  Set<String> doubleNames(String module, Object? config) => partsOf(module, config).doubleNames.toSet();
  final changes = [for (final r in server.values) r.changed].whereType<int>();

  final (:text, :exitCode) = makeReport(
    app: commit,
    pin: pin,
    changed: changes.isEmpty ? null : changes.reduce(max),
    notRun: notRun,
    unread: unread,
    upToDate: upToDate,
    records: count,
    results: results,
    findings: findings,
    doubleNames: {
      for (final module in server.keys)
        module: doubleNames(module, server[module]!.data).difference(doubleNames(module, ours[module])).toList(),
    },
    public: public,
  );
  report
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  screen.write(text);
  final onlyHere = {
    for (final f in findings)
      if (f.rule == LintRules.unknownFunction && !public.hasWord(f.detail))
        'Not in the report: ${f.rule}, ${_moduleOf(f.file)}: ${f.detail}',
  };
  onlyHere.forEach(screen.writeln);
  screen.writeln('Report: $reportPath');
  return exitCode;
}

Object? _nameInside(Object? config) => config is Map ? config['name'] : null;

/// If one item of `flows` is not a map, the app opens nothing of this module (`_parseFlowsInIsolate` in
/// flow_navigation_utils.dart, `_initializeConfig` in permissions_handler.dart).
bool _phonesCanOpen(String module, Map<String, Object?> config) {
  // Then phones skip the permission page and do not read its screens.
  if (module == 'PERMISSIONHANDLER' && config['disabled'] == true) return true;
  final flows = config['flows'];
  return flows is! List || flows.every((screen) => screen is Map);
}

/// `initialPage` alone is no screen. A permission page that is switched off needs none.
bool _hasScreen(String module, Object? config) =>
    partsOf(module, config).byName.keys.any((name) => name != initialPagePart);

({String app, String? project, String file}) _readArguments(List<String> args) {
  final options = <String, String>{};
  String? file;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if ((arg == '--app' || arg == '--project') && !options.containsKey(arg) && i + 1 < args.length) {
      options[arg] = args[++i];
    } else if (file == null) {
      file = arg;
    } else {
      throw const Stop(_usage);
    }
  }
  final app = options['--app'];
  // An unknown option stands in the place of the file. Another one can stand in the place of a value.
  if (app == null || file == null || [file, ...options.values].any((v) => v.isEmpty || v.startsWith('-'))) {
    throw const Stop(_usage);
  }
  return (app: app, project: options['--project'], file: file);
}

/// The saved answer. Its name and its folder can name a state or a person, so no message holds them.
Future<List<int>> _readFile(String path) async {
  final file = File(path).absolute;
  if (!file.existsSync()) throw const Stop('The file is not there');
  try {
    // Only the name, because Windows can write one folder in two ways. With `./` no sign in it is an order for git.
    await Git(file.parent.path).bytes(['check-ignore', '-q', '--', './${file.uri.pathSegments.last}']);
  } on GitError catch (error) {
    // No error: git ignores the file. 1: git could add it. 128: it is not in a repo.
    if (error.code == 1) throw const Stop('Git could add this file to a repo. Move it out of the repo first');
    if (error.code != 128) rethrow;
  }
  try {
    return file.readAsBytesSync();
  } on FileSystemException {
    throw const Stop('The file cannot be read');
  }
}

/// The records of the campaign that the check looks at. Its ID is only for the screen.
List<ServerRecord> _recordsOfCampaign(List<ServerRecord> records, String? project, StringSink screen) {
  final active = records.where((r) => r.counts);
  final campaigns = {for (final r in active.isEmpty ? records : active) r.project};
  if (project == null && campaigns.length > 1) {
    campaigns.forEach(screen.writeln);
    throw Stop('This file has ${campaigns.length} campaigns. Name one: --project <campaign ID>');
  }
  final campaign = project ?? campaigns.single;
  final own = records.where((r) => r.project == campaign).toList();
  if (own.isEmpty) throw const Stop('The file has no record of this campaign');
  screen.writeln('Not in the report: campaign $campaign, tenant ${{for (final r in own) r.tenant}.join(', ')}');
  return own;
}

/// The full ID of the commit [name]. Null: this clone does not have it.
Future<String?> _commitOf(Git git, String name) async {
  try {
    return (await git.text(['rev-parse', '--verify', '-q', '--end-of-options', '$name^{commit}'])).trim();
  } on GitError {
    return null;
  }
}

/// The config that the app [commit] is built with.
Future<({String repo, String pin})> _pinOf(Git app, String commit) async {
  final bytes = (await app.files(['$commit:tools/release/settings-pin.json'])).single;
  final json = bytes == null ? null : readJson(bytes, 'The pin of the app commit');
  if (json case {'repo': final String repo, 'commit': final String pin} when RegExp(r'^[0-9a-f]{40}$').hasMatch(pin)) {
    return (repo: repo, pin: pin);
  }
  throw const Stop('This app commit does not name a config commit: it is older than 2026-12-22, or of another branch. '
      'See "App commit" in docs/release/SETUP.md');
}

/// In a folder without a repo of its own, git answers for the repo around it.
Future<bool> _isRepo(Git git) async {
  try {
    return (await git.text(['rev-parse', '--show-prefix'])).trim().isEmpty;
  } on GitError {
    return false;
  }
}

/// The report, and the exit code that fits its last line. It holds nothing private: every word of
/// the server goes through [public], here or in `compare.dart`.
({String text, int exitCode}) makeReport({
  required String app,
  required String pin,
  required int? changed,
  required Map<String, String> notRun,
  required Map<String, String?> unread,
  required bool upToDate,
  required int records,
  required List<PartResult> results,
  required List<LintFinding> findings,
  required Map<String, List<String>> doubleNames,
  required PublicTexts public,
}) {
  final parts = _Parts(results, public);
  final fit = parts.doesNotFit(findings, doubleNames);
  final day = _day(changed);
  int n(Group group) => parts.of(group).length;

  final screens = {1: n(Group.missing), 2: n(Group.onlyServer), 3: n(Group.elsewhere)}
    ..removeWhere((_, n) => n == 0);
  final notCompared = notRun.length + unread.length;
  final lookAt = [
    for (final MapEntry(key: part, value: n) in screens.entries)
      '${part == screens.keys.first ? _count(n, 'screen') : n} in part $part',
    if (fit.isNotEmpty) '${_count(fit.length, 'line')} in part 4',
    if (notCompared > 0) '${_count(notCompared, 'module')} that ${notCompared == 1 ? 'was' : 'were'} not compared',
  ];
  final complete = _mayBeCutOff(records) ? ', if the answer is complete' : '';
  List<String> section(String heading, List<String> lines) => lines.isEmpty ? [] : ['', '## $heading', '', ...lines];
  final lines = [
    '# Server config check',
    '',
    '- App commit: `${app.substring(0, 9)}`. Config commit: `${pin.substring(0, 7)}`',
    if (day != null) '- Last change on the server: $day',
    for (final MapEntry(key: module, value: reason) in notRun.entries) '- NOT RUN: $module, $reason',
    for (final MapEntry(key: name, value: ours) in unread.entries)
      '- NOT RUN: ${parts.name(name)}, phones do not read a module with this name'
          '${ours == null ? '' : '. They read $ours, and "name" in our file is wrong'}',
    if (!upToDate) '- Other branches: not up to date, the fetch did not work',
    if (_mayBeCutOff(records)) '- This answer may be cut off: it has $records records, and $records is a usual limit',
    // Not the numbers of the parts: a screen of part 2 can be in part 1 too, with "see part 2".
    '- ${_count(results.length, 'screen')}: ${n(Group.equal)} equal, ${n(Group.missing)} older than ours, '
        '${n(Group.onlyServer)} changed on the server, ${n(Group.elsewhere)} as in another commit',
    '- Not compared: option lists (enums) that phones get from a master',
    ...section('1. Not on the server yet. Paste only when phones have an app with this commit', parts.notThereYet()),
    ...section('2. Only on the server. Pasting our file undoes it', parts.onlyThere()),
    ...section('3. Same as another commit. Find out which one is right', parts.fromElsewhere()),
    ...section('4. Does not fit the app', fit),
    '',
    lookAt.isEmpty ? 'Nothing to look at$complete.' : 'Look at: ${lookAt.join(', ')}.',
  ];
  return (text: lines.map((line) => '$line\n').join(), exitCode: lookAt.isEmpty ? 0 : 1);
}

/// The lines of the four parts.
class _Parts {
  _Parts(this.results, this.public);
  final List<PartResult> results;
  final PublicTexts public;

  List<PartResult> of(Group group) => results.where((r) => r.group == group).toList();

  /// The config is so different that it was hardly made from our repo. A few screens are not enough to say that. One
  /// small change in each screen is not enough either: the console can do that when somebody saves there.
  late final bool notOurs = () {
    // The name of the first page is nearly always the same, also in a config that has nothing else of ours.
    final some = results.where((r) => r.name != initialPagePart);
    final equal = some.where((r) => r.group == Group.equal), own = some.where((r) => r.group == Group.onlyServer);
    // Lines, not places: the same key in each block is many places, but only one line.
    final lines = own.fold(0, (sum, r) => sum + showPlaces(r.places, public).length);
    final mostlyOwn = equal.length * 10 < some.length && own.length * 2 > some.length;
    return some.length >= 10 && mostlyOwn && lines > own.length * 5;
  }();

  /// Part 1.
  List<String> notThereYet() {
    // In such a config, no commit of ours is missing below somebody else's screen.
    final some = notOurs ? of(Group.missing) : results;
    return [
      for (final c in _newestFirst([for (final r in some) ...r.missing])) ...[
        '- `${c.short}` ${c.date} ${c.parents.length > 1 ? '(merge)' : _cleanTitle(c.title)}',
        '  ${_byModule(some.where((r) => r.missing.any((m) => m.id == c.id)))}',
      ],
      ..._partlyThere(Group.missing, 'older'),
    ];
  }

  /// Part 2. Hundreds of places of such a config would say no more than one line.
  List<String> onlyThere() => [
        if (notOurs) ...[
          'This config is very different from all versions in our repo. Perhaps it was made in the console. '
              'So here is only the number of places for each screen, and part 1 does not name our commits for them:',
          '',
        ],
        for (final r in of(Group.onlyServer)) ..._ownPlaces(r, onlyNumber: notOurs),
      ];

  List<String> _ownPlaces(PartResult r, {required bool onlyNumber}) {
    final oneSide = _oneSide(r);
    if (oneSide != null) return ['- ${_heading(r)}: $oneSide'];
    if (onlyNumber) return ['- ${_heading(r)}, ${_count(r.count, 'place')}'];
    final version = r.version;
    return [
      '- ${_heading(r)}, ${_count(r.places.length, 'place')}. '
          'The rest is as in ${version == null ? 'our config' : '`${version.short}` of ${version.date}'}',
      for (final line in showPlaces(r.places, public)) '  - $line',
    ];
  }

  /// Part 3. No title: that of another branch can name a state.
  List<String> fromElsewhere() {
    final some = of(Group.elsewhere);
    String line(Commit c, List<PartResult> its) =>
        '- `${c.short}` ${c.date}${its.first.newer ? ', newer than this app' : ''}: ${_byModule(its)}';
    return [
      for (final c in _newestFirst([for (final r in some) r.version!]))
        line(c, some.where((r) => r.version!.id == c.id).toList()),
      ..._partlyThere(Group.elsewhere, 'as in the other commit'),
    ];
  }

  /// Part 4.
  List<String> doesNotFit(List<LintFinding> findings, Map<String, List<String>> doubleNames) => {
        for (final f in findings)
          '- ${f.rule}, ${_moduleOf(f.file)}: ${f.where == '-' ? '' : '${_where(f.where)}, '}${_detail(f)}',
        for (final MapEntry(key: module, value: names) in doubleNames.entries)
          for (final name in names) '- two screens with one name, $module: ${this.name(name)}',
      }.toList()
        ..sort();

  /// A name from the server. If it is not public, only its length.
  String name(String name) => showAddress([Step.key(name)], public);

  String _screen(PartResult r) =>
      const {initialPagePart, firstScreenPart, disabledPart}.contains(r.name) ? r.name : name(r.name);
  String _heading(PartResult r) => '${r.module} / ${_screen(r)}';

  /// Null: both sides have this screen.
  String? _oneSide(PartResult r) {
    if (r.places.length != 1 || r.places.single.address.isNotEmpty) return null;
    return switch (r.places.single.kind) {
      PlaceKind.notOnServer => 'not on the server',
      // Below "Not on the server yet", "only on the server" would be a riddle.
      PlaceKind.onlyOnServer => r.group == Group.missing ? 'deleted in our config' : 'only on the server',
      _ => null,
    };
  }

  /// `REGISTRATION: home, search (partly there). INVENTORY: stock (not on the server)`
  String _byModule(Iterable<PartResult> some) {
    final modules = <String, List<String>>{};
    for (final r in some) {
      final note = r.partly
          ? 'partly there'
          : r.group == Group.onlyServer
              ? 'see part 2'
              : _oneSide(r);
      (modules[r.module] ??= []).add('${_screen(r)}${note == null ? '' : ' ($note)'}');
    }
    return [
      for (final MapEntry(key: module, value: names) in modules.entries) '$module: ${names.join(', ')}',
    ].join('. ');
  }

  List<String> _partlyThere(Group group, String theOthers) {
    final some = of(group).where((r) => r.partly);
    return [
      if (some.isNotEmpty) ...[
        '',
        // The check cannot see who took a part away: a commit of ours that is not there yet, or somebody on the server.
        'Partly there: some places are as in our config, some are $theOthers. '
            'Look before you paste: what is "not there" may have been removed on purpose',
        '',
      ],
      for (final r in some) ...[
        '- ${_heading(r)}, ${_count(r.count, 'place')} ${r.count == 1 ? 'is' : 'are'} not as in our config:',
        for (final line in showPlaces(r.places, public)) '  - $line',
      ],
    ];
  }

  /// `<screen>:<mapping>` or `<screen>/<page>`: each name must be public by itself.
  String _where(String where) {
    final at = where.lastIndexOf(RegExp('[:/]'));
    if (at < 0) return _word(where);
    return '${_word(where.substring(0, at))}${where[at]}${_word(where.substring(at + 1))}';
  }

  String _detail(LintFinding f) {
    final count = f.count ?? 1;
    return count == 1 ? _what(f) : '${_what(f)} x$count';
  }

  static final _screenWords = RegExp(
      r'^((?:NAVIGATION to|BACK_NAVIGATION to|popUntilPageName|conditionalNavigateTo|initialPage|screenType) )(.*)$',
      dotAll: true);

  String _what(LintFinding f) {
    const functions = {LintRules.unknownFunction, LintRules.malformedFunction, LintRules.functionInFormText};
    if (functions.contains(f.rule) && public.hasWord(f.detail)) return f.detail;
    final screen = f.rule == LintRules.unknownScreen ? _screenWords.firstMatch(f.detail) : null;
    if (screen != null) return '${screen[1]}${_word(screen[2]!)}';
    const end = ' (not in transformer_config.dart)';
    if (!f.detail.endsWith(end)) return _word(f.detail);
    return '${_word(f.detail.substring(0, f.detail.length - end.length))}$end';
  }

  /// The config rules write some words themselves. All others can be from the server.
  String _word(String word) =>
      const {'?', '(no configName)', 'data is not a list', 'entry without a String key', '(empty)', '(no name)'}
              .contains(word)
          ? word
          : name(word);
}

/// Each commit once.
List<Commit> _newestFirst(List<Commit> commits) => {for (final c in commits) c.id: c}.values.toList()
  ..sort((a, b) => a.time != b.time ? b.time.compareTo(a.time) : a.id.compareTo(b.id));

/// Chats make links of addresses, an e-mail address names a person, and a campaign ID is not public.
String _cleanTitle(String title) => title
    .replaceAll(RegExp(r'\b[a-z][a-z0-9+.-]*://\S+|\bwww\.\S+', caseSensitive: false), '(web address)')
    .replaceAll(RegExp(r'[^\s@]+@[^\s@]+'), '(e-mail)')
    .replaceAll(campaignId, '(campaign ID)');

/// `1 place`, `2 places`.
String _count(int n, String what) => '$n $what${n == 1 ? '' : 's'}';

/// In UTC: the same file gives the same report on each machine. Null: no time, or one that is out of the range of
/// [DateTime].
String? _day(int? milliseconds) => milliseconds == null || milliseconds.abs() > 8640000000000000
    ? null
    : '${DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true)}'.split(' ').first;
