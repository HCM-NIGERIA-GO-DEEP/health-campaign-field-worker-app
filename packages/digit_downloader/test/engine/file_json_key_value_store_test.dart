import 'dart:io';

import 'package:digit_downloader/src/engine/file_json_key_value_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late FileJsonKeyValueStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('file_store_test');
    // A folder that does not exist yet: the first write creates it.
    store = FileJsonKeyValueStore(Directory('${root.path}/state'));
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Map<String, dynamic> identity(Map<String, dynamic> value) => value;

  test('reads back what was written, under a key with dots and slashes', () async {
    const key = 'digit_downloader.snapshot.digit_installer.115.ab/cd';
    await store.writeJson(key, {'received': 10}, identity);
    expect(await store.readJson(key, identity), {'received': 10});
  });

  test('a second write replaces the first', () async {
    await store.writeJson('k', {'v': 1}, identity);
    await store.writeJson('k', {'v': 2}, identity);
    expect(await store.readJson('k', identity), {'v': 2});
  });

  test('a key never written reads as null', () async {
    expect(await store.readJson('missing', identity), isNull);
  });

  test('a damaged file reads as null, so the download starts again', () async {
    await store.writeJson('k', {'v': 1}, identity);
    final file = Directory('${root.path}/state').listSync().whereType<File>().single;
    await file.writeAsString('{"v": 1');
    expect(await store.readJson('k', identity), isNull);
  });

  test('delete removes the key, and deleting a missing key is fine', () async {
    await store.writeJson('k', {'v': 1}, identity);
    await store.delete('k');
    await store.delete('k');
    expect(await store.readJson('k', identity), isNull);
  });

  // Progress writes are fired without waiting, so they overlap.
  test('overlapping writes to one key all succeed and the last one wins', () async {
    await Future.wait([
      for (var i = 0; i < 50; i++) store.writeJson('k', {'v': i}, identity),
    ]);
    expect(await store.readJson('k', identity), {'v': 49});
  });

  test('a failed write does not block the next one', () async {
    final failing = store.writeJson<int>('k', 1, (_) => throw StateError('encode'));
    await expectLater(failing, throwsStateError);
    await store.writeJson('k', {'v': 2}, identity);
    expect(await store.readJson('k', identity), {'v': 2});
  });

  test('a write that fails on disk does not block the next one', () async {
    // A folder where the temporary file should go makes the write fail.
    final blocker = Directory('${root.path}/state/k.json.tmp')..createSync(recursive: true);
    await expectLater(store.writeJson('k', {'v': 1}, identity), throwsA(isA<FileSystemException>()));
    blocker.deleteSync();
    await store.writeJson('k', {'v': 2}, identity);
    expect(await store.readJson('k', identity), {'v': 2});
  });

  test('leaves no temporary file behind', () async {
    await store.writeJson('k', {'v': 1}, identity);
    final names = Directory('${root.path}/state').listSync().map((e) => e.uri.pathSegments.last);
    expect(names, ['k.json']);
  });
}
