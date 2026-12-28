/// Thin git adapter - the only file that spawns processes.
library;

import 'dart:convert';
import 'dart:io';

import '../cli.dart' show parseTabbedCommits;
import '../core/classify.dart';

class GitException implements Exception {
  final String message;
  final int exitCode;
  GitException(this.message, this.exitCode);

  @override
  String toString() => 'GitException: $message';
}

/// Git writes UTF-8 on each system. Without this, Dart reads it on Windows
/// with the code page of that machine.
const Encoding _utf8 = Utf8Codec(allowMalformed: true);

/// Files that differ on each branch because of the version number.
const List<String> _withoutVersionFiles = [
  '--',
  '.',
  ':(exclude,glob)**/pubspec.yaml',
];

class GitCli {
  final String repoPath;
  final Map<String, String> _environment;

  GitCli(this.repoPath, {Map<String, String>? environment})
      : _environment = {
          ...environment ?? Platform.environment,
          'GIT_TERMINAL_PROMPT': '0', // Fail, never wait for a password.
        };

  ProcessResult _run(List<String> args) {
    try {
      return Process.runSync('git', args,
          workingDirectory: repoPath,
          environment: _environment,
          includeParentEnvironment: false,
          stdoutEncoding: _utf8,
          stderrEncoding: _utf8);
    } on ProcessException catch (e) {
      throw GitException('failed to run git: ${e.message}', e.errorCode);
    }
  }

  String _mustRun(List<String> args) {
    final result = _run(args);
    if (result.exitCode != 0) {
      throw GitException((result.stderr as String).trim(), result.exitCode);
    }
    return result.stdout as String;
  }

  /// Sha for [ref], or null when it does not resolve to a commit.
  String? tryRevParse(String ref) {
    final result = _run(['rev-parse', '--verify', '--quiet', '$ref^{commit}']);
    if (result.exitCode != 0) return null;
    final sha = (result.stdout as String).trim();
    return sha.isEmpty ? null : sha;
  }

  /// Currently checked-out branch name, or null (detached HEAD / error).
  String? currentBranch() {
    final result = _run(['branch', '--show-current']);
    if (result.exitCode != 0) return null;
    final name = (result.stdout as String).trim();
    return name.isEmpty ? null : name;
  }

  /// All non-merge commits reachable from [source] but not [target],
  /// newest first, with date and subject. [since] (any git-approxidate)
  /// bounds the walk - useful on long-diverged or partial-clone repos.
  List<Commit> leftOnlyCommits(String source, String target, {String? since}) {
    final raw = _mustRun([
      'log',
      '--left-only',
      '--no-merges',
      if (since != null) '--since=$since',
      '--format=%H%x09%ad%x09%s',
      '--date=short',
      '$source...$target',
    ]);
    return parseTabbedCommits(raw);
  }

  /// The subset of left-only commits that is not even patch-equivalent on
  /// [target] (i.e. genuinely missing; cherry-picked copies are excluded).
  Set<String> genuinelyMissingShas(String source, String target,
      {String? since}) {
    final raw = _mustRun([
      'rev-list',
      '--left-only',
      '--cherry-pick',
      '--no-merges',
      if (since != null) '--since=$since',
      '$source...$target',
    ]);
    return raw
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toSet();
  }

  // From here on: only for `report`. The text of a fault of git is dropped
  // here, because it can hold an address and the log on GitHub is public.

  /// The top folder of the repo, the full number of [ref], and if the history
  /// of this clone is cut. Throws when the repo does not have [ref].
  Future<({String top, String sha, bool shallow})> describe(String ref) async {
    final lines = (await _output([
      'rev-parse',
      '--show-toplevel',
      '--is-shallow-repository',
      '$ref^{commit}',
    ]))
        .split('\n');
    return (top: lines[0], sha: lines[2], shallow: lines[1] == 'true');
  }

  /// The text of the file [path] in the commit [sha].
  Future<String> fileIn(String sha, String path) =>
      _output(['cat-file', 'blob', '$sha:$path']);

  /// Gets [branch] from `origin` into [fetchedRef]. Changes nothing else: no
  /// `origin/*`, no tag, no FETCH_HEAD. Throws when that failed. The
  /// [fetchedRef] of an earlier run is then still there, so do not look at it.
  Future<void> fetch(String branch) => _output([
        // Newer versions of git also set origin/HEAD during a fetch.
        '-c',
        'remote.origin.followRemoteHEAD=never',
        // A network that hangs: git gives up after 2 minutes without data.
        '-c',
        'http.lowSpeedLimit=1000',
        '-c',
        'http.lowSpeedTime=120',
        if (_usesNormalSsh) ...[
          '-c',
          'core.sshCommand=ssh -o ConnectTimeout=30 '
              '-o ServerAliveInterval=30 -o ServerAliveCountMax=4',
        ],
        'fetch',
        '--refmap=',
        '--no-tags',
        '--no-write-fetch-head',
        '--no-auto-maintenance',
        'origin',
        '+refs/heads/$branch:${fetchedRef(branch)}',
      ]);

  /// False: the developer has set another program, or another key for it.
  late final bool _usesNormalSsh = !_environment.containsKey('GIT_SSH') &&
      _run(['config', 'core.sshCommand']).exitCode == 1;

  static String fetchedRef(String branch) => 'refs/fix-ledger/$branch';

  /// All commits on [ref], the newest first. Their date is the author time in
  /// seconds.
  Future<List<Commit>> commitsOn(String ref) async => parseTabbedCommits(
      await _output(['log', '--format=%H%x09%at%x09%s', ref]));

  /// The numbers of all changes in [other] that are not in [ours]. True: [ours]
  /// has another change with the same text. That is a clean pick, or the same
  /// text at another place of the file, because git compares no line numbers.
  ///
  /// Without `--full-history` git skips, with no word, a fix that a merge on
  /// the other branch dropped.
  Future<Map<String, bool>> openChanges(String ours, String other) async => {
        for (final line in const LineSplitter().convert(await _output([
          'rev-list',
          '--full-history',
          '--right-only',
          '--cherry-mark',
          '--no-merges',
          '$ours...$other',
          ..._withoutVersionFiles,
        ])))
          line.substring(1): line.startsWith('='),
      };

  /// The patch id of each commit in [shas]: the same id is the same content.
  Future<Map<String, String>> patchIds(Iterable<String> shas) async {
    final diff = await _start(
        ['diff-tree', '--stdin', '--root', '-p', ..._withoutVersionFiles]);
    final ids = await _start(['patch-id', '--stable']);
    final lines = _read(ids)..ignore(); // Awaited below.
    final piped = diff.stdout.pipe(ids.stdin);
    diff.stdin.writeln(shas.join('\n'));
    await diff.stdin.close();
    await piped;
    final code = await diff.exitCode;
    if (code != 0) throw GitException('', code);
    return {
      for (final line in const LineSplitter().convert(await lines))
        line.split(' ')[1]: line.split(' ')[0],
    };
  }

  Future<String> _output(List<String> args) async => _read(await _start(args));

  Future<Process> _start(List<String> args) async {
    try {
      final git = await Process.start('git', args,
          workingDirectory: repoPath,
          environment: _environment,
          includeParentEnvironment: false);
      git.stderr.drain<void>().ignore();
      return git;
    } on ProcessException catch (e) {
      throw GitException('', e.errorCode);
    }
  }

  Future<String> _read(Process git) async {
    final text = await git.stdout.transform(_utf8.decoder).join();
    final code = await git.exitCode;
    if (code != 0) throw GitException('', code);
    return text;
  }
}
