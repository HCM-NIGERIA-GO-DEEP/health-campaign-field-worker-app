import 'dart:convert';
import 'dart:io';

import 'calls.dart';
import 'failures.dart';
import 'settings.dart';

class Login {
  Login._(this._token);
  final String _token;

  @override
  String toString() => 'Login(hidden)';
}

/// A record as MDMS keeps it: [data], and around it what MDMS needs back for a change.
class StoredRecord {
  const StoredRecord(this.envelope);
  final Map<String, dynamic> envelope;
  Map<String, dynamic> get data => envelope['data'] as Map<String, dynamic>;
  bool get isActive => envelope['isActive'] == true;
}

/// Everything that needs a login.
class ServerClient {
  ServerClient(this._settings, {required this.baseUrl, required this.tenantId});
  final Settings _settings;
  final Uri baseUrl;
  final String tenantId;

  /// One attempt, because wrong passwords lock an account.
  Future<Login> login(String user, String password) => _write(() => call(logIn, _settings.requestLimit, (client) async {
        final request = await open(client, 'POST', join(baseUrl, Settings.loginPath));
        request.headers
          ..set('authorization', Settings.loginClient)
          ..contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
        final form = Uri(queryParameters: {
          'username': user,
          'password': password,
          'userType': 'EMPLOYEE',
          'tenantId': tenantId,
          'scope': 'read',
          'grant_type': 'password',
        });
        final answer = await send(request, form.query);
        final token = jsonOf(logIn, answer.status, answer.body)['access_token'];
        // A token that is no header value would be in the text of the exception of `dart:io`.
        if (token is! String || !RegExp(r'^[\x21-\x7E]+$').hasMatch(token)) throw const Unreadable(logIn);
        return Login._(token);
      }));

  /// The record of [packageName], also an inactive one. Null: there is none for this tenant.
  Future<StoredRecord?> findRecord(Login login, String packageName) =>
      retried(_settings.readTries, _settings.readRetryPause, () async {
        const what = 'read the release record';
        final answer = await _post(what, Settings.searchPath, login, {
          'MdmsCriteria': {
            'tenantId': tenantId,
            'schemaCode': Settings.schemaCode,
            'uniqueIdentifiers': [packageName],
          },
        });
        final found = answer['mdms'];
        if (found is! List || found.any((r) => r is! Map<String, dynamic>)) throw const Unreadable(what);
        // MDMS answers with the records of the tenant above when this one has none.
        final ours = [
          for (final Map<String, dynamic> r in found)
            if (r['tenantId'] == tenantId) r
        ];
        if (ours.isEmpty) return null;
        if (ours.length > 1 || ours.single['data'] is! Map<String, dynamic>) throw const Unreadable(what);
        return StoredRecord(ours.single);
      });

  Future<void> createRecord(Login login, Map<String, dynamic> data) =>
      _write(() => _post('create the release record', Settings.createPath, login, {
            'Mdms': {'tenantId': tenantId, 'schemaCode': Settings.schemaCode, 'data': data, 'isActive': true},
          }));

  /// Sends the whole envelope of [old] back: MDMS refuses a change without its `id` and `auditDetails`.
  Future<void> updateRecord(Login login, StoredRecord old, Map<String, dynamic> data) =>
      _write(() => _post('change the release record', Settings.updatePath, login, {
            'Mdms': {...old.envelope, 'data': data, 'isActive': true},
          }));

  /// Uploads [apk] and gives its file id. [size] is its length in bytes.
  Future<String> upload(Login login, File apk, {required int size, void Function(int bytes)? onProgress}) =>
      _write(() => _uploadOnce(login, apk, size, onProgress));

  Future<T> _write<T>(Future<T> Function() write) => whenBusy(_settings.busyPause, write);

  Future<Map<String, dynamic>> _post(String what, String path, Login login, Map<String, dynamic> body) =>
      call(what, _settings.requestLimit, (client) async {
        final request = await open(client, 'POST', join(baseUrl, path));
        request.headers.contentType = ContentType.json;
        final info = {'authToken': login._token};
        final answer = await send(request, {'RequestInfo': info, ...body});
        return jsonOf(what, answer.status, answer.body, withLogin: true);
      });

  Future<String> _uploadOnce(Login login, File apk, int size, void Function(int bytes)? onProgress) {
    const boundary = 'app-release-5b0c1f6e2d';
    var sent = 0;
    // Not File.openRead(): after a broken upload that keeps the file open until the program ends. Read without a
    // Future, because a file cannot be closed while such a read is running.
    RandomAccessFile? file;
    Stream<List<int>> pieces() async* {
      while (true) {
        final piece = file!.readSync(64 << 10);
        if (piece.isEmpty) return;
        sent += piece.length;
        onProgress?.call(sent);
        yield piece;
      }
    }

    return call(uploadApk, _settings.uploadLimit, (client) async {
      file = apk.openSync();
      String field(String name, String value) =>
          '--$boundary\r\nContent-Disposition: form-data; name="$name"\r\n\r\n$value\r\n';
      // The file always has the same name, so a private one does not leave the computer.
      final head = utf8.encode('${field('tenantId', tenantId)}${field('module', Settings.uploadModule)}--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="app-release.apk"\r\n'
          'Content-Type: ${Settings.apkType}\r\n\r\n');
      final tail = utf8.encode('\r\n--$boundary--\r\n');
      final request = await open(client, 'POST', join(_settings.uploadBaseUrl ?? baseUrl, Settings.uploadPath));
      request.headers
        ..set('content-type', 'multipart/form-data; boundary=$boundary')
        ..set(Settings.tokenHeader, login._token);
      request
        ..contentLength = head.length + size + tail.length
        ..add(head);
      await request.addStream(pieces());
      request.add(tail);
      final answer = await send(request);
      final files = jsonOf(uploadApk, answer.status, answer.body, withLogin: true)['files'];
      return switch (files) {
        [{'fileStoreId': final String id}] when RegExp(r'^[\w-]+$').hasMatch(id) => id,
        _ => throw const Unreadable(uploadApk),
      };
    },
            // A server that refuses the size can close the connection before its 413 arrives.
            detail: () => ' ${sent >> 20} of ${size >> 20} MB were sent. The server may not accept files of this size.')
        .whenComplete(() => file?.closeSync());
  }
}
