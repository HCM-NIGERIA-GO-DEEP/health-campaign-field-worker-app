// @dart=3.0
/// Reads a git repo without its folder: commands as text, contents as bytes.
library git_read;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class GitError implements Exception {
  GitError(this.command, this.code, this.text);
  final String command;

  /// The exit code of git, or the error of the system if git is not there.
  final int code;

  /// What git wrote. It can hold a path or a web address: do not put it in the report.
  final String text;
  @override
  String toString() => 'git $command: exit $code: $text';
}

class Git {
  Git(this.dir, {this.program = 'git'});
  final String dir;

  /// Another name only in tests: what happens if git is not there?
  final String program;

  /// `git rev-parse --local-env-vars`. A git hook sets them, and git then
  /// answers for the repo of the hook, whatever `-C` says.
  static const _repoVars = {
    'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS',
    'GIT_CONFIG_COUNT', 'GIT_OBJECT_DIRECTORY', 'GIT_DIR', 'GIT_WORK_TREE',
    'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE', 'GIT_INDEX_FILE',
    'GIT_NO_REPLACE_OBJECTS', 'GIT_REPLACE_REF_BASE', 'GIT_PREFIX',
    'GIT_SHALLOW_FILE', 'GIT_COMMON_DIR',
    'GIT_INTERNAL_SUPER_PREFIX', // Only in an older git, for example 2.34 of Ubuntu 22.04.
  };

  /// [all] without the variables of a git hook. And nobody is asked for a
  /// password: not in the terminal, and not by a program with a window.
  static Map<String, String> clean(Map<String, String> all) => {
        for (final e in all.entries)
          if (!_repoVars.contains(e.key.toUpperCase())) e.key: e.value,
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_ASKPASS': '',
        'SSH_ASKPASS': '',
      };

  static final Map<String, String> env = clean(Platform.environment);

  /// UTF-8, not the code page of Windows: titles hold special letters.
  static const _utf8 = Utf8Codec(allowMalformed: true);

  Future<Uint8List> bytes(List<String> args) => _run(args, '');

  Future<String> text(List<String> args) async => _utf8.decode(await bytes(args));

  /// The contents of files, for example `<commit>:json/REGISTRATION.json`, in
  /// the same order. Null: git has no such object, or it is not a file.
  Future<List<Uint8List?>> files(List<String> specs) async =>
      [for (final file in await _catFile('--batch', specs)) file?.bytes];

  /// The IDs of the contents of files, null as in [files]. The same content has
  /// the same ID, and git finds it without reading the content.
  Future<List<String?>> ids(List<String> specs) async =>
      [for (final file in await _catFile('--batch-check', specs)) file?.id];

  /// `--no-optional-locks`: a command that only reads writes nothing into the folder `.git`.
  Future<Uint8List> _run(List<String> args, String input) async {
    final command = args.firstWhere((a) => !a.startsWith('-') && !a.contains('='), orElse: () => '');
    final Process p;
    try {
      p = await Process.start(program, ['--no-optional-locks', '-C', dir, ...args],
          environment: env, includeParentEnvironment: false);
    } on ProcessException catch (e) {
      throw GitError(command, e.errorCode, e.message); // Not `$e`: it has the whole command, with the folder.
    }
    final all = BytesBuilder(copy: false);
    // Read before and while writing: a full pipe would stop both sides.
    final reading = p.stdout.forEach(all.add);
    final errors = p.stderr.transform(_utf8.decoder).join();
    p.stdin.add(utf8.encode(input));
    try {
      await p.stdin.close();
    } on IOException {
      // git stopped before it read everything. Its exit code tells why. On Windows, Dart keeps
      // the broken pipe, and the program then only ends with `exit`.
    }
    await reading;
    final code = await p.exitCode;
    if (code != 0) throw GitError(command, code, (await errors).trim());
    return all.takeBytes();
  }

  static final _head = RegExp(r'^([0-9a-f]{40,64}) (\w+) (\d+)$');

  /// One answer for each of [specs]. Only [mode] `--batch` gives the content too.
  Future<List<({String id, Uint8List bytes})?>> _catFile(String mode, List<String> specs) async {
    if (specs.any((s) => s.contains('\n'))) throw ArgumentError('a line break in the name of a file');
    final all = await _run(['cat-file', mode], specs.map((s) => '$s\n').join());
    final out = <({String id, Uint8List bytes})?>[];
    var at = 0;
    while (out.length < specs.length) {
      final end = all.indexOf(10, at);
      final head = _utf8.decode(Uint8List.sublistView(all, at, end));
      at = end + 1;
      final m = _head.firstMatch(head);
      if (m == null) {
        if (!head.endsWith(' missing')) throw GitError('cat-file', 0, 'not an expected answer');
        out.add(null);
        continue;
      }
      final from = at;
      if (mode == '--batch') at += int.parse(m[3]!) + 1; // The content, and a line break.
      final bytes = Uint8List.sublistView(all, from, at == from ? from : at - 1);
      out.add(m[2] == 'blob' ? (id: m[1]!, bytes: bytes) : null);
    }
    return out;
  }
}
