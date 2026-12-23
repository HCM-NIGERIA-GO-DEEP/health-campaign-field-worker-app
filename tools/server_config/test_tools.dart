// @dart=3.0
/// Small helpers for the tests of this folder. They need no packages, so
/// `dart tools/server_config/<name>_test.dart` works after a plain clone.
library test_tools;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'git_read.dart';

int _started = 0, _good = 0;
final List<String> _failed = [];

/// Runs [body]. An error in it fails this test only, and the next one still runs.
Future<void> test(String name, FutureOr<void> Function() body) async {
  _started++;
  exitCode = 1; // Until [finish]: if a test waits for something that never comes, Dart just ends the program.
  try {
    await body();
    _good++;
  } catch (error, stack) {
    _failed.add(name);
    stdout.writeln('FAILED: $name\n  ${'$error'.replaceAll('\n', '\n  ')}');
    if (error is! TestFailure) stdout.writeln('  ${'$stack'.split('\n').take(6).join('\n  ')}');
  }
}

/// Call this at the end of `main`: it ends the program. Exit code 1 if a test failed or did not finish, or if none ran.
Future<void> finish() async {
  final open = _started - _good - _failed.length;
  stdout.writeln('$_good passed, ${_failed.length} failed${open == 0 ? '' : ', $open not finished'}');
  await stdout.flush();
  // Not only `exitCode`: if git stops early, Dart on Windows keeps the pipe to it, and the program would never end.
  exit(_failed.isEmpty && open == 0 && _good > 0 ? 0 : 1);
}

class TestFailure implements Exception {
  TestFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Compares lists, maps and sets by their content. The texts of both sides are in the message.
void equal(Object? actual, Object? expected, [String what = '']) {
  if (!_same(actual, expected)) {
    throw TestFailure('${what.isEmpty ? '' : '$what\n'}expected: ${_show(expected)}\n  actual: ${_show(actual)}');
  }
}

void isTrue(bool value, String what) {
  if (!value) throw TestFailure('not true: $what');
}

/// The error that [body] throws. Fails if there is none, or one of another type.
Future<T> throwsA<T extends Object>(FutureOr<Object?> Function() body) async {
  final Object? result;
  try {
    result = await body();
  } on T catch (error) {
    return error;
  }
  throw TestFailure('expected an error of type $T, but got the result ${_show(result)}');
}

bool _same(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((k) => b.containsKey(k) && _same(a[k], b[k]));
  }
  if (a is Set && b is Set) return a.length == b.length && a.containsAll(b);
  return a == b;
}

String _show(Object? value) {
  final text = value is List
      ? '[\n${value.map((x) => '    $x').join('\n')}\n  ]'
      : '$value';
  return text.length > 4000 ? '${text.substring(0, 4000)}...' : text;
}

/// A git repo in a temporary folder, with its own user. It ignores the git
/// settings of this machine. Each commit gets the date that the test gives.
class TestRepo {
  TestRepo._(this.dir);
  final String dir;

  static Map<String, String> _env(String date) => {
        ...Git.env,
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_CONFIG_GLOBAL': Platform.isWindows ? 'NUL' : '/dev/null',
        // As on GitHub. A later git can have other defaults for a new repo.
        'GIT_DEFAULT_HASH': 'sha1',
        'GIT_DEFAULT_REF_FORMAT': 'files',
        'GIT_AUTHOR_NAME': 'Test',
        'GIT_AUTHOR_EMAIL': 'test@example.com',
        'GIT_COMMITTER_NAME': 'Test',
        'GIT_COMMITTER_EMAIL': 'test@example.com',
        'GIT_AUTHOR_DATE': '${date}T12:00:00+0000',
        'GIT_COMMITTER_DATE': '${date}T12:00:00+0000',
      };

  /// A new repo in [dir], with the branch `main` and no commit.
  static Future<TestRepo> create(String dir) async {
    Directory(dir).createSync(recursive: true);
    final repo = TestRepo._(dir);
    await repo.git(['init', '-q', '-b', 'main']);
    await repo.git(['config', 'core.autocrlf', 'false']);
    await repo.git(['config', 'commit.gpgsign', 'false']);
    await repo.git(['config', 'core.hooksPath', 'no-hooks']);
    return repo;
  }

  Future<String> git(List<String> args, {String date = '2026-01-01'}) async {
    final r = await Process.run('git', ['-C', dir, ...args],
        environment: _env(date), includeParentEnvironment: false, stdoutEncoding: utf8, stderrEncoding: utf8);
    if (r.exitCode != 0) throw TestFailure('git ${args.join(' ')}: exit ${r.exitCode}: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  void write(String path, String text) => File('$dir/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  void delete(String path) => File('$dir/$path').deleteSync();

  /// Commits all files as they are now. [date] is a day, such as 2026-10-02.
  Future<String> commit(String title, {required String date}) async {
    await git(['add', '-A']);
    await git(['commit', '-q', '--allow-empty', '-m', title], date: date);
    return git(['rev-parse', 'HEAD']);
  }

  /// Goes to [branch]. With [from], makes it there first.
  Future<void> checkout(String branch, {String? from}) =>
      git(from == null ? ['checkout', '-q', branch] : ['checkout', '-q', '-b', branch, from]);
}
