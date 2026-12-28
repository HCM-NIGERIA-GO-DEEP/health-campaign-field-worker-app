import 'dart:io';

import 'package:digit_downloader/src/engine/ranged_answer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Phones use the Android engine, every other platform the Dart one. With a
/// longer limit, or none, a download without network would never end. Every
/// other test sets a short limit of its own, so only this one notices that.
void main() {
  // The tests run from the app folder or from the package.
  final package = [
    '.',
    '../../packages/digit_downloader',
  ].firstWhere((folder) => File('$folder/lib/digit_downloader.dart').existsSync());

  test('the Dart engine waits 30 seconds, and has the number in one place', () {
    expect(stallLimit, const Duration(seconds: 30));
    final seconds = [
      for (final file in Directory('$package/lib').listSync(recursive: true).whereType<File>())
        ...RegExp(r'.*\bDuration\((?!milliseconds: 300 ).*').allMatches(file.readAsStringSync()).map((line) => line[0]!.trim()),
    ];
    expect(seconds, ['const stallLimit = Duration(seconds: 30);']);
    for (final name in ['digit_downloader', 'engine/chunk_worker']) {
      expect(File('$package/lib/src/$name.dart').readAsStringSync(), contains('stallTimeout = stallLimit,'), reason: name);
    }
  });

  test('the Android engine waits just as long, and 15 seconds to connect', () {
    final kotlin = File(
      '$package/android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt',
    ).readAsStringSync();
    int number(String name) => int.parse(
      RegExp('^internal const val $name = ([0-9_]+)\\s*\$', multiLine: true).firstMatch(kotlin)![1]!.replaceAll('_', ''),
    );
    expect(number('STALL_MILLIS'), stallLimit.inMilliseconds);
    expect(number('CONNECT_MILLIS'), 15000);
    // Both numbers are used, and the service gives the job no other one.
    expect(kotlin, contains('private val stallMillis: Int = STALL_MILLIS,'));
    expect(RegExp(r'\.(?:connect|read)Timeout = (.+?)\s*$', multiLine: true).allMatches(kotlin).map((m) => m[1]), [
      'CONNECT_MILLIS',
      'stallMillis',
    ]);
    expect(
      RegExp(r'= DownloadJob\((.*)\)').allMatches(kotlin).map((m) => m[1]),
      ['applicationContext.filesDir, spec, snapshotStore, ::onJobProgress, ::onJobTerminal'],
    );
  });
}
