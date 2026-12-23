import 'dart:io';

import 'package:fix_ledger/src/cli.dart';

Future<void> main(List<String> args) async {
  exitCode = await runCli(args);
}
