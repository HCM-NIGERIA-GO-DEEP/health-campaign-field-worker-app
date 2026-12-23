/// Command-line orchestration for the fix ledger tool.
///
/// Branchy helpers (ref resolution, log parsing) are pure functions so they
/// stay unit-testable; process execution lives in git_cli.dart.
library;

import 'dart:io';

import 'package:args/args.dart';

import 'core/classify.dart';
import 'core/render.dart';
import 'git/git_cli.dart';
import 'report.dart';

const String defaultBase = 'smc-mc-base';

/// Ships with the package - lives next to pubspec.yaml, so the default works
/// when the tool is run from its own folder (the documented usage).
const String defaultIgnoreFile = 'ignored.txt';

/// The branches of `report`. When a change is on more than one of them, the
/// report prints it with the first one.
const List<String> _reportAppBranches = [
  'azm-develop',
  'smc-nmep-develop',
  'smc-mc-develop',
  'smc-mc-base',
];
const List<String> _reportConfigBranches = [
  'azm-develop',
  'smc-nmep-develop',
  'smc-mc-develop',
  'feat/smc-mc-base',
];

/// Resolves [ref] against the repo: tries it as given, then under `origin/`.
/// Returns the usable ref name, or null when neither exists. [revParse]
/// returns a sha for a valid ref and null otherwise.
String? resolveRef(String ref, String? Function(String ref) revParse) {
  if (revParse(ref) != null) return ref;
  if (!ref.startsWith('origin/')) {
    final remote = 'origin/$ref';
    if (revParse(remote) != null) return remote;
  }
  return null;
}

/// Warns when a locally-resolved [ref] has an origin counterpart at a
/// different tip - a stale local branch silently understates what the remote
/// already has. Returns null when there is nothing to warn about.
String? warnIfLocalDiffersFromOrigin(
    String ref, String? Function(String ref) revParse) {
  if (ref.startsWith('origin/')) return null;
  final localSha = revParse(ref);
  final originSha = revParse('origin/$ref');
  if (localSha == null || originSha == null || localSha == originSha) {
    return null;
  }
  return "note: local '$ref' differs from 'origin/$ref' - using the local "
      'branch. Fetch or pass origin/$ref to compare the remote state.';
}

/// Parses `git log --format=%H%x09%ad%x09%s` output. Subjects may themselves
/// contain tabs, so only the first two tabs split fields.
List<Commit> parseTabbedCommits(String raw) {
  final commits = <Commit>[];
  for (final line in raw.split('\n')) {
    if (line.trim().isEmpty) continue;
    final first = line.indexOf('\t');
    final second = line.indexOf('\t', first + 1);
    if (first < 0 || second < 0) continue;
    commits.add(Commit(
      sha: line.substring(0, first),
      date: line.substring(first + 1, second),
      subject: line.substring(second + 1),
    ));
  }
  return commits;
}

const String _usage = '''
fix_ledger - verify fix propagation between campaign branches and the ledger.

Usage:
  dart run fix_ledger check   [<branch>] [options]   are all ledger fixes in <branch>?
  dart run fix_ledger pending [<branch>] [options]   which <branch> commits are not in the ledger?
  dart run fix_ledger report                         which changes of the other branches do we not have?

<branch> defaults to the currently checked-out branch. Local branch names are
tried first, then origin/<branch>.

Exit codes: 0 = nothing missing, 1 = missing commits found, 2 = error.
Exit codes of report: 0 = a report was written, 2 = wrong use or no list,
1 = anything else.

Run it inside the app repo or the config repo (or point --repo at one).
''';

/// Runs `report`, started in the folder of this tool.
Future<int> _runReport() async {
  try {
    return await report(
      appRepo: '.',
      configRepo: '../../apps/health_campaign_field_worker_app/assets/configs',
      listFile: 'decisions.md',
      appBranches: _reportAppBranches,
      configBranches: _reportConfigBranches,
      environment: Platform.environment,
      output: stdout,
    );
  } catch (error, stack) {
    // The log is public, and the text of an error can hold an address.
    stderr.writeln(stack);
    print('The report stopped: ${error is GitException ? 'git stopped with '
        'exit code ${error.exitCode}' : error.runtimeType}');
    return 1;
  }
}

/// Runs the CLI. Returns the process exit code.
Future<int> runCli(List<String> args,
    {GitCli Function(String repoPath)? gitFactory}) async {
  final parser = ArgParser()
    ..addOption('base',
        defaultsTo: defaultBase, help: 'Ledger branch to compare against.')
    ..addOption('branch', abbr: 'b', help: 'Branch to verify (default: current).')
    ..addOption('repo',
        defaultsTo: '.', help: 'Path to the git repo to inspect.')
    ..addFlag('all',
        negatable: false, help: 'Include non-fix commits (chore, docs, ...).')
    ..addOption('since',
        help: 'Only consider commits after this date (e.g. 2026-07-01). '
            'Speeds up long-diverged or partial-clone comparisons; a fix '
            'cherry-picked before the cutoff will not be matched.')
    ..addOption('ignore-file',
        defaultsTo: defaultIgnoreFile,
        help: 'File listing commit shas to never report (one per line).')
    ..addFlag('no-color',
        negatable: false,
        help: 'Disable colored output (auto-disabled when piped).')
    ..addFlag('help', abbr: 'h', negatable: false);

  final String command;
  final ArgResults options;
  try {
    if (args.isEmpty || args.first == '--help' || args.first == '-h') {
      print(_usage);
      print(parser.usage);
      return 0;
    }
    command = args.first;
    if (command == 'report') {
      if (args.length == 1) return await _runReport();
      print('report takes no options.');
      print(_usage);
      return 2;
    }
    options = parser.parse(args.sublist(1));
  } on FormatException catch (e) {
    print(e.message);
    print(_usage);
    return 2;
  }

  if (options['help'] as bool) {
    print(_usage);
    print(parser.usage);
    return 0;
  }
  if (command != 'check' && command != 'pending') {
    print("Unknown command '$command'.");
    print(_usage);
    return 2;
  }

  final git = (gitFactory ?? GitCli.new)(options['repo'] as String);

  try {
    final base = resolveRef(options['base'] as String, git.tryRevParse);
    if (base == null) {
      print("Base branch '${options['base']}' not found "
          '(tried locally and under origin/).');
      return 2;
    }

    var branchInput = options['branch'] as String? ??
        (options.rest.isNotEmpty ? options.rest.first : null);
    branchInput ??= git.currentBranch();
    if (branchInput == null || branchInput.isEmpty) {
      print('Could not determine the current branch; pass one explicitly.');
      return 2;
    }
    if (branchInput == options['base'] || branchInput == base) {
      print("Branch and base are both '$branchInput' - "
          'pass the branch to verify via --branch or a positional argument.');
      return 2;
    }
    final branch = resolveRef(branchInput, git.tryRevParse);
    if (branch == null) {
      print("Branch '$branchInput' not found "
          '(tried locally and under origin/).');
      return 2;
    }

    for (final ref in [base, branch]) {
      final warning = warnIfLocalDiffersFromOrigin(ref, git.tryRevParse);
      if (warning != null) print(warning);
    }

    final isCheck = command == 'check';
    final source = isCheck ? base : branch;
    final target = isCheck ? branch : base;

    final since = options['since'] as String?;
    final leftOnly = git.leftOnlyCommits(source, target, since: since);
    final missingShas = git.genuinelyMissingShas(source, target, since: since);
    final ignoreFile = File(options['ignore-file'] as String);
    final ignored = parseIgnoreFile(
        ignoreFile.existsSync() ? ignoreFile.readAsStringSync() : null);
    final all = options['all'] as bool;

    final result = classify(
      leftOnly: leftOnly,
      genuinelyMissingShas: missingShas,
      ignoredShas: ignored,
      fixesOnly: !all,
    );

    final headline = isCheck
        ? 'Fixes on $base missing from $branch'
        : 'Commits on $branch not yet in $base';
    final applyHint = isCheck
        ? 'To apply (run on $branchInput, oldest first):'
        : 'To move into ${options['base']} (run on that branch, oldest first):';

    final color = !(options['no-color'] as bool) &&
        stdout.hasTerminal &&
        stdout.supportsAnsiEscapes;

    print(renderReport(
      headline: headline,
      result: result,
      applyHint: applyHint,
      showAllHint: !all,
      color: color,
    ));
    return result.missing.isEmpty ? 0 : 1;
  } on GitException catch (e) {
    print('git error: ${e.message}');
    return 2;
  }
}
