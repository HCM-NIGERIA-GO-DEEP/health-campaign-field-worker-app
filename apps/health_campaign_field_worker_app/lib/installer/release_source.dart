import 'dart:convert';

import 'package:digit_installer/digit_installer.dart';
import 'package:http/http.dart' as http;

/// Finds this app's release record in MDMS and the download address of its
/// file. Neither request sends a login: an expired one must not stop an
/// update.
///
/// Only [NetworkFailure] and [ManifestParseFailure] leave this class. Their
/// texts never hold an address, an answer or the text of an exception,
/// because a download link is signed.
class ReleaseSource {
  const ReleaseSource({
    required this.baseUrl,
    required this.mdmsPath,
    required this.tenantId,
    required this.packageName,
    this.onCheckInterval,
  });

  final String baseUrl;
  final String mdmsPath;
  final String tenantId;
  final String packageName;

  /// Gets the raw `checkIntervalMinutes` of each record that is returned,
  /// null when the record has none.
  final void Function(Object? minutes)? onCheckInterval;

  static const _module = 'HCM-APP-RELEASE';
  static const _master = 'LatestRelease';

  /// The release record of this app, or null when nothing is published.
  /// An answer that cannot be read is a failure, never null.
  Future<Map<String, dynamic>?> loadRecord(http.Client client) async {
    final text = await _ask(
      'the release record',
      () => client.post(
        _address(mdmsPath),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonEncode({
          // The values that the app sends before login.
          'RequestInfo': {
            'apiId': 'hcm',
            'ver': '.01',
            'ts': DateTime.now().millisecondsSinceEpoch,
            'action': '_search',
            'did': '1',
            'key': '1',
            'tenantId': tenantId,
          },
          'MdmsCriteria': {
            'tenantId': tenantId,
            'moduleDetails': [
              {
                'moduleName': _module,
                'masterDetails': [
                  {'name': _master},
                ],
              },
            ],
          },
        }),
      ),
    );

    final record = _ownRecord(text);
    if (record != null) onCheckInterval?.call(record['checkIntervalMinutes']);
    return record;
  }

  /// The address to download [downloadUrl] from. A `filestore:<id>` becomes
  /// a new signed link, any other usable address stays as it is.
  Future<Uri> resolveDownloadUrl(http.Client client, Uri downloadUrl) async {
    if (!downloadUrl.isScheme('filestore')) {
      if (_isUsable(downloadUrl)) return downloadUrl;
      throw const ManifestParseFailure('The download address is not usable');
    }
    final id =
        RegExp(r'^filestore:([\w-]+)$').firstMatch('$downloadUrl')?.group(1);
    if (id == null) {
      throw const ManifestParseFailure('The file id is not usable');
    }

    final text = await _ask(
      'the download link',
      () => client.get(
        _address('filestore/v1/files/url?tenantId=$tenantId&fileStoreIds=$id'),
        headers: {'Accept': 'application/json'},
      ),
    );

    final Object? answer;
    try {
      answer = jsonDecode(text);
    } on FormatException {
      // For example the sign-in page of a wifi: it passes by itself.
      throw const NetworkFailure(
          'The answer for the download link is not JSON');
    }
    final link = Uri.tryParse(_linkIn(answer, id) ?? '');
    if (link == null || !_isUsable(link)) {
      throw const ManifestParseFailure('No usable download link');
    }
    return link;
  }

  /// Sends one request and returns the text of its answer. [what] names the
  /// request in a failure.
  Future<String> _ask(
    String what,
    Future<http.Response> Function() send,
  ) async {
    final http.Response response;
    try {
      response = await send();
    } catch (e) {
      // The text of the exception can hold the address.
      throw NetworkFailure('No answer for $what (${e.runtimeType})');
    }
    final status = response.statusCode;
    if (status != 200) {
      throw NetworkFailure('Unexpected status $status for $what', null, status);
    }
    // Not `body`: it reads latin1 when the header names no charset, and it
    // throws on a broken header.
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Map<String, dynamic>? _ownRecord(String text) {
    final Object? answer;
    try {
      answer = jsonDecode(text);
    } on FormatException {
      throw const ManifestParseFailure('The release record is not JSON');
    }
    final modules = answer is Map ? answer['MdmsRes'] : null;
    if (modules is! Map) {
      throw const ManifestParseFailure('The answer has no MdmsRes');
    }
    final module = modules[_module] ?? const {};
    if (module is! Map) {
      throw const ManifestParseFailure('$_module is not a map');
    }
    final records = module[_master] ?? const [];
    if (records is! List) {
      throw const ManifestParseFailure('$_master is not a list');
    }
    final own = [
      for (final record in records)
        if (record is Map<String, dynamic> &&
            record['packageName'] == packageName)
          record,
    ];
    if (own.length > 1) {
      // A guess could lock or unlock a whole state.
      throw const ManifestParseFailure('Two release records for this app');
    }
    return own.firstOrNull;
  }

  /// The first text that is not empty: of `fileStoreIds[0].url`, then of the
  /// value under the id itself.
  static String? _linkIn(Object? answer, String id) {
    if (answer is! Map) return null;
    final files = answer['fileStoreIds'];
    final first = files is List ? files.firstOrNull : null;
    for (final link in [first is Map ? first['url'] : null, answer[id]]) {
      if (link is String && link.trim().isNotEmpty) return link.trim();
    }
    return null;
  }

  Uri _address(String path) => Uri.parse(
        '${baseUrl.trim().replaceFirst(RegExp(r'/+$'), '')}'
        '/${path.trim().replaceFirst(RegExp(r'^/+'), '')}',
      );

  /// `https`, or `http` when the server of this build is `http` itself.
  bool _isUsable(Uri address) =>
      address.host.isNotEmpty &&
      (address.isScheme('https') ||
          address.isScheme('http') &&
              (Uri.tryParse(baseUrl.trim())?.isScheme('http') ?? false));
}
