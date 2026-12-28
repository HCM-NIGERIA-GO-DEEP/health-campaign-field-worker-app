import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import 'calls.dart';
import 'failures.dart';
import 'settings.dart';

/// Reads the server as a phone does, and is as strict. Nothing here takes a login, so none can get into a request.
class PhoneReader {
  /// [recordPath] is the path in the APK. Null: [Settings.phoneRecordPath].
  PhoneReader(this._settings, {required this.baseUrl, required this.tenantId, this.recordPath});
  final Settings _settings;
  final Uri baseUrl;
  final String tenantId;
  final String? recordPath;

  static const getLink = 'get a download link';

  /// The release that phones of [packageName] see. Null: none.
  Future<Map<String, dynamic>?> readRecord(String packageName) => _retried(() {
        const what = 'read the release record as a phone';
        return call(what, _settings.phoneLimit, (client) async {
          final request = await open(client, 'POST', join(baseUrl, recordPath ?? _settings.phoneRecordPath));
          request.headers.contentType = ContentType.json;
          final answer = await send(request, {
            'RequestInfo': <String, Object>{},
            'MdmsCriteria': {
              'tenantId': tenantId,
              'moduleDetails': [
                {
                  'moduleName': Settings.schemaModule,
                  'masterDetails': [
                    {'name': Settings.schemaMaster}
                  ],
                }
              ],
            },
          });
          final modules = jsonOf(what, answer.status, answer.body, asPhone: true)['MdmsRes'];
          if (modules is! Map) throw const Unreadable(what);
          final module = modules[Settings.schemaModule] ?? const <String, Object>{};
          if (module is! Map) throw const Unreadable(what);
          final list = module[Settings.schemaMaster] ?? const <Object>[];
          if (list is! List) throw const Unreadable(what);
          final ours = [
            for (final r in list)
              if (r is Map<String, dynamic> && r['packageName'] == packageName) r
          ];
          if (ours.length > 1) throw const Unreadable(what);
          return ours.firstOrNull;
        });
      });

  /// Gets a link for [downloadUrl] and reads the first byte. [size] null: not known, so not compared.
  Future<void> probeFile(String downloadUrl, {required int? size}) => _retried(() async {
        final id = _fileId(downloadUrl);
        await _firstByte(await _link(downloadUrl, id), id, size);
      });

  /// The same, and then the whole file. Each try gets a new link, because a link can expire.
  Future<void> verifyFile(String downloadUrl, {required int? size, required String sha256}) => _retried(() async {
        final id = _fileId(downloadUrl);
        final link = await _link(downloadUrl, id);
        await _firstByte(link, id, size);
        if (await _checksum(link, id, size) != sha256.toLowerCase()) {
          throw FileProblem(FileFault.checksum, fileId: id);
        }
      });

  Future<T> _retried<T>(Future<T> Function() read) => retried(_settings.readTries, _settings.readRetryPause, read);

  /// Empty for an address that is no `filestore:` address.
  String _fileId(String downloadUrl) {
    if (!downloadUrl.startsWith('filestore:')) return '';
    return RegExp(r'^filestore:([\w-]+)$').firstMatch(downloadUrl)?[1] ??
        (throw const FileProblem(FileFault.address, fileId: ''));
  }

  /// `http` only when the server itself has it: a test server on this computer. A redirect can be relative to [from].
  Uri _accepted(String address, String id, {Uri? from}) {
    final parsed = Uri.tryParse(address);
    final uri = parsed == null ? null : from?.resolveUri(parsed) ?? parsed;
    if (uri != null && (uri.scheme == 'https' || (uri.scheme == 'http' && baseUrl.scheme == 'http'))) return uri;
    throw FileProblem(FileFault.address, fileId: id);
  }

  Future<Uri> _link(String downloadUrl, String id) async {
    if (id.isEmpty) return _accepted(downloadUrl, id);
    const what = getLink;
    return call(what, _settings.phoneLimit, (client) async {
      final uri = join(baseUrl, Settings.linkPath).replace(queryParameters: {'tenantId': tenantId, 'fileStoreIds': id});
      final answer = await send(await open(client, 'GET', uri));
      final json = jsonOf(what, answer.status, answer.body, asPhone: true);
      final list = json['fileStoreIds'];
      final inList = switch (list) { [{'url': final url}, ...] => url, _ => null };
      for (final link in [inList, json[id]]) {
        if (link is String && link.trim().isNotEmpty) return _accepted(link.trim(), id);
      }
      if (list is List && list.isEmpty) throw FileProblem(FileFault.unknown, fileId: id);
      throw const Unreadable(what);
    });
  }

  Future<void> _firstByte(Uri link, String id, int? size) {
    const what = 'read the first byte of the APK';
    return call(what, _settings.requestLimit, (client) async {
      final answer = await _file(what, client, link, id, range: 'bytes=0-0');
      if (answer.statusCode != 200 && answer.statusCode != 206) throw Refused(what, answer.statusCode);
      String header(String name) => (answer.headers[name]?.join(',') ?? '').toLowerCase();
      if (header('content-type').startsWith('text/html')) throw FileProblem(FileFault.webPage, fileId: id);
      if (header('content-encoding') == 'gzip') throw FileProblem(FileFault.packed, fileId: id);
      final range = answer.statusCode == 206 ? answer.headers.value('content-range') : null;
      final total = RegExp(r'^bytes 0-0/(\d+)$').firstMatch(range ?? '')?[1];
      if (total == null) throw FileProblem(FileFault.noParts, fileId: id);
      if (size != null && total != '$size') throw FileProblem(FileFault.size, fileId: id);
    });
  }

  /// Reads the file as a stream: an APK can have more than 100 MB.
  Future<String> _checksum(Uri link, String id, int? size) {
    const what = 'download the APK';
    return call(what, _settings.downloadLimit, (client) async {
      final answer = await _file(what, client, link, id);
      if (answer.statusCode != 200) throw Refused(what, answer.statusCode);
      var bytes = 0;
      final sum = await crypto.sha256.bind(answer.map((piece) {
        bytes += piece.length;
        return piece;
      })).first;
      if (size != null && bytes != size) throw FileProblem(FileFault.size, fileId: id);
      return '$sum';
    });
  }

  /// Only storage may redirect, and at most 5 times. Not left to `dart:io`: it also goes from `https` to `http`, which
  /// Android does not, and then asks for gzip again.
  Future<HttpClientResponse> _file(String what, HttpClient client, Uri link, String id, {String? range}) async {
    client.autoUncompress = false;
    for (var uri = link, redirects = 0;; redirects++) {
      final HttpClientRequest request;
      try {
        request = await open(client, 'GET', uri);
      } on IOException {
        rethrow; // for call()
      } on Object {
        // Nobody can open this address: it has no host, or a wrong port.
        throw FileProblem(FileFault.address, fileId: id);
      }
      if (range != null) request.headers.set('range', range);
      final answer = await request.close();
      final to = answer.isRedirect ? answer.headers.value('location') : null;
      if (to == null || redirects == 5) return answer;
      uri = _accepted(to, id, from: uri);
    }
  }
}
