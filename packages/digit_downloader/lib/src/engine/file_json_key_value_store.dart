import 'dart:convert';
import 'dart:io';

import 'json_key_value_store.dart';

/// Keeps each key as one JSON file in [directory]. A write goes to a
/// temporary file that is then renamed, so an app killed mid-write never
/// leaves half a file behind.
class FileJsonKeyValueStore implements JsonKeyValueStore {
  FileJsonKeyValueStore(this.directory);

  final Directory directory;

  File _file(String key) => File('${directory.path}${Platform.pathSeparator}${Uri.encodeComponent(key)}.json');

  /// Null when the key was never written or its file cannot be read: the
  /// download then starts again from the beginning.
  @override
  Future<T?> readJson<T>(String key, T Function(Map<String, dynamic> json) decoder) async {
    final file = _file(key);
    try {
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString());
      return json is Map<String, dynamic> ? decoder(json) : null;
    } catch (_) {
      return null;
    }
  }

  /// Last write queued per key. Progress writes are not awaited, so two can
  /// overlap; one at a time per key keeps the temporary file and the order.
  final _writes = <String, Future<void>>{};

  @override
  Future<void> writeJson<T>(String key, T value, Map<String, dynamic> Function(T value) encoder) {
    // Encoded now, so the file holds the value as it was at this call.
    final String json;
    try {
      json = jsonEncode(encoder(value));
    } catch (e, st) {
      return Future.error(e, st);
    }
    final previous = _writes[key] ?? Future<void>.value();
    final next = previous.catchError((Object _) {}).then((_) => _write(key, json));
    _writes[key] = next;
    return next;
  }

  Future<void> _write(String key, String json) async {
    await directory.create(recursive: true);
    final file = _file(key);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(json, flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> delete(String key) async {
    final file = _file(key);
    if (await file.exists()) await file.delete();
  }
}
