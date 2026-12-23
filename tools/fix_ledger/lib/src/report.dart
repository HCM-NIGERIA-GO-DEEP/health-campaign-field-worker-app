/// The command `report`: which changes of the other branches does ours not
/// have, and what did people decide about them?
library;

import 'dart:convert';
import 'dart:io';

import 'core/decisions.dart';
import 'git/git_cli.dart';

/// Compares the branches of both repos with ours, and writes the report to
/// [output], and on GitHub also to the summary of the run. Returns the exit
/// code: 0 when a report was written, 2 when the list is missing. Throws a
/// [GitException] when git cannot work in [appRepo] at all, or cannot read the
/// files of a commit.
///
/// Ours is `HEAD` of the app repo. For the config it is the commit that the
/// app repo names in `settings-pin.json`.
Future<int> report({
  required String appRepo,
  required String configRepo,
  required String listFile,
  required List<String> appBranches,
  required List<String> configBranches,
  required Map<String, String> environment,
  required StringSink output,
}) async {
  final list = File(listFile);
  if (!list.existsSync()) {
    output.writeln('tools/fix_ledger/decisions.md is missing');
    return 2;
  }
  final (:decisions, :wrong) = readDecisions(
      utf8.decode(list.readAsBytesSync(), allowMalformed: true),
      {'App': appBranches, 'Config': configBranches});

  GitCli gitIn(String folder) => GitCli(folder, environment: environment);
  final app = await gitIn(appRepo).describe('HEAD');
  final repos = {'App': gitIn(app.top)};
  final pin = await _pinnedCommit(repos['App']!, app.sha);
  final branches = await _compare('App', appBranches, repos['App']!, app);
  if (pin == null) {
    branches.addAll(_notChecked(
        'Config', configBranches, 'HEAD has no readable settings-pin.json'));
  } else {
    try {
      final config = await gitIn(configRepo).describe(pin);
      repos['Config'] = gitIn(config.top);
      branches.addAll(
          await _compare('Config', configBranches, repos['Config']!, config));
    } on GitException {
      branches.addAll(_notChecked(
          'Config',
          configBranches,
          'the config folder does not have the pinned commit. '
              'Run: bash tools/release/get_settings.sh'));
    }
  }

  final found = findCommits(decisions, branches, wrong);
  final patchIds = <String, String>{};
  for (final MapEntry(key: repo, value: git) in repos.entries) {
    final shas = withSameTimeAndTitle([
      for (final branch in branches)
        if (branch.repo == repo) ...branch.commits,
    ]);
    if (shas.isNotEmpty) patchIds.addAll(await git.patchIds(shas));
  }
  final sorted = SortedChanges(branches, found, patchIds);

  final notChecked =
      branches.where((branch) => branch.notChecked != null).length;
  final text = _render(branches, sorted, wrong,
      notChecked: notChecked,
      ours: 'app ${short(app.sha)}, '
          'config ${pin == null ? 'not known' : short(pin)}');
  output.write(text);
  final summary = environment['GITHUB_STEP_SUMMARY'] ?? '';
  if (summary.isNotEmpty) {
    File(summary).writeAsStringSync(text, mode: FileMode.append);
  }

  final warning = _warning(sorted.newLines.length, notChecked, wrong.length);
  if (environment['GITHUB_ACTIONS'] == 'true' && warning != null) {
    output.writeln(warning);
  }
  return 0;
}

/// The config commit that belongs to the app commit [head], or null.
Future<String?> _pinnedCommit(GitCli app, String head) async {
  try {
    final pin =
        jsonDecode(await app.fileIn(head, 'tools/release/settings-pin.json'));
    if (pin case {'commit': final String commit}
        when RegExp(r'^[0-9a-f]{40}$').hasMatch(commit)) {
      return commit;
    }
  } on GitException {
    // No such file.
  } on FormatException {
    // Not JSON.
  }
  return null;
}

List<Branch> _notChecked(String repo, List<String> names, String reason) =>
    [for (final name in names) Branch.notChecked(repo, name, reason)];

Future<List<Branch>> _compare(String repo, List<String> names, GitCli git,
    ({String top, String sha, bool shallow}) ours) async {
  if (ours.shallow) {
    return _notChecked(
        repo,
        names,
        'this clone does not have the full history. '
        'Run: git fetch --unshallow');
  }
  final ourCommits = git.commitsOn(ours.sha)..ignore(); // Awaited below.

  Future<Branch> compare(String name) async {
    try {
      await git.fetch(name);
    } on GitException {
      return Branch.notChecked(
          repo,
          name,
          'could not fetch the branch: '
          'no network, no access, or the branch is gone');
    }
    try {
      final commits = await git.commitsOn(GitCli.fetchedRef(name));
      return Branch(repo, name,
          commits: commits,
          // Not by the ref: another run can move it between the two calls.
          open: await git.openChanges(ours.sha, commits.first.sha),
          ours: await ourCommits);
    } on GitException catch (e) {
      return Branch.notChecked(
          repo, name, 'git stopped with exit code ${e.exitCode}');
    }
  }

  return [for (final name in names) await compare(name)];
}

String _render(
    List<Branch> branches, SortedChanges sorted, Map<int, String> wrong,
    {required int notChecked, required String ours}) {
  final text = StringBuffer()
    ..writeln('${sorted.newLines.length} new, ${sorted.laterLines.length} '
        'wanted and still missing'
        '${notChecked == 0 ? '' : ', ${_notCheckedText(notChecked)}'}. '
        'Ours: $ours')
    ..writeln()
    ..writeln('| Repo | Branch | Compared | New | Later | Not needed |')
    ..writeln('| --- | --- | --- | --- | --- | --- |');
  for (final branch in branches) {
    final start = '| ${branch.repo} | ${branch.name} |';
    if (branch.notChecked != null) {
      text.writeln('$start NOT CHECKED: ${branch.notChecked} | | | |');
      continue;
    }
    int count(String? decision) => (sorted.lines[branch] ?? [])
        .where((line) => line?.decision == decision)
        .length;
    text.writeln('$start ${short(branch.commits.first.sha)} | ${count(null)} '
        '| ${count(later)} | ${count(notNeeded)} |');
  }

  Iterable<String> names(String repo) => branches
      .where((branch) => branch.repo == repo && branch.notChecked == null)
      .map((branch) => branch.name);
  final onlyConfig =
      names('Config').where((name) => !names('App').contains(name));
  text
    ..writeln()
    ..writeln('Compared: '
        '${names('App').isEmpty ? 'none' : names('App').join(', ')}'
        '${onlyConfig.isEmpty ? '' : ' (config: ${onlyConfig.join(', ')})'}. '
        'Not seen: campaign and ITN branches, and a fix that we had and lost '
        'by a revert or in a merge.');

  // A line starts with a pipe, so no title in it can end the code block.
  void block(String title, Iterable<String> lines) {
    if (lines.isEmpty) return;
    text.writeln('\n$title\n\n```text\n${lines.join('\n')}\n```');
  }

  block(
      'New. Copy each line to tools/fix_ledger/decisions.md. '
      'Write "later" or "not needed", and a reason.',
      sorted.newLines);
  block('Later.', sorted.laterLines);
  if (wrong.isNotEmpty) {
    text.writeln('\nWrong lines in decisions.md.\n');
    for (final line in wrong.keys.toList()..sort()) {
      text.writeln('- Line $line: ${wrong[line]}');
    }
  }
  return text.toString();
}

String _notCheckedText(int count) =>
    '$count ${count == 1 ? 'branch' : 'branches'} not checked';

/// The line that makes GitHub show a warning. Only numbers of ours are in it.
/// Null when nothing asks for a person: a wanted change does not.
String? _warning(int fresh, int notChecked, int wrong) {
  if (fresh + notChecked + wrong == 0) return null;
  return '::warning title=Fixes of other branches::$fresh new, '
      '${_notCheckedText(notChecked)}, '
      '$wrong wrong ${wrong == 1 ? 'line' : 'lines'}. '
      'See the summary of this run.';
}
