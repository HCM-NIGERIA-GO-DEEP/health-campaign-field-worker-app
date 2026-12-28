import 'dart:convert';
import 'dart:io';

import '../lib/src/commands.dart'; // ignore: avoid_relative_lib_imports

class _Terminal implements Console {
  @override
  void out(String line) => stdout.writeln(line);

  @override
  void info(String line) => stderr.writeln(line);

  @override
  String? ask(String question) {
    stderr.write(question);
    try {
      return stdin.readLineSync(encoding: utf8);
    } on IOException {
      return null; // on Windows, when the input is /dev/null
    }
  }
}

/// Started by tools/release/filestore_publish.sh.
Future<void> main(List<String> args) async {
  exit(await guarded(() async {
    final code = await run(args, environment: Platform.environment, console: _Terminal());
    await stdout.flush();
    return code;
  }, stderr.writeln));
}
