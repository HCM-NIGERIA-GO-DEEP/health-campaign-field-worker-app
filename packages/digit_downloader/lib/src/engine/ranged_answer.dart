import 'dart:io';

import 'package:http/http.dart' as http;

/// The longest wait for an answer, and between two pieces of one. The Android
/// engine has the same number (`STALL_MILLIS`), and a test compares them.
const stallLimit = Duration(seconds: 30);

/// The server answered with a status that this request cannot use.
///
/// The app reads the number out of this text, and the Android engine uses the
/// same text: do not change it.
class UnexpectedStatusException implements Exception {
  const UnexpectedStatusException(this.statusCode);

  final int statusCode;

  /// Asking again does not help: "not allowed", "not found" and the like.
  /// 408 (too slow) and 429 (too many requests) can pass.
  bool get isFinal => statusCode >= 400 && statusCode < 500 && statusCode != 408 && statusCode != 429;

  @override
  String toString() => 'Unexpected status $statusCode for ranged request';
}

/// Sends a GET for [range], or for the whole file when [range] is null, and
/// waits at most [limit] for the answer.
///
/// `identity`, because dart:io asks for gzip by itself and unpacks it, while
/// `Content-Length` still names the packed size. Both headers win over the
/// caller's [headers]; that map is copied, not changed.
Future<http.StreamedResponse> sendForBytes(
  http.Client client,
  Uri url,
  Map<String, String>? headers,
  String? range,
  Duration limit,
) {
  final request = http.Request('GET', url);
  if (headers != null) request.headers.addAll(headers);
  request.headers.remove('Range');
  if (range != null) request.headers['Range'] = range;
  request.headers['Accept-Encoding'] = 'identity';
  return client.send(request).timeout(limit);
}

/// Ends [answer] without reading its body. `drain()` would load the whole
/// file, and not listening at all would keep the connection open.
Future<void> closeUnread(http.StreamedResponse answer) => answer.stream.listen((_) {}, onError: (_) {}).cancel();

/// What the answer to the first request, for one byte, says about the file.
/// Throws when it is not an answer about a file with a known size.
({int totalBytes, bool supportsParts}) readFirstAnswer(int statusCode, Map<String, String> headers) {
  if (statusCode != 200 && statusCode != 206) throw UnexpectedStatusException(statusCode);
  // The login page of a public Wi-Fi comes with 200, like a file.
  if ((headers['content-type'] ?? '').toLowerCase().startsWith('text/html')) {
    throw const HttpException('The server sent a web page instead of the file');
  }

  final int? size;
  if (headers['content-encoding']?.toLowerCase() == 'gzip') {
    // The size of the packed file. It can still happen: after a redirect,
    // dart:io asks for gzip again.
    size = null;
  } else if (statusCode == 206) {
    final range = contentRange(headers);
    size = range?.start == 0 ? range?.total : null;
  } else {
    size = int.tryParse(headers['content-length'] ?? '');
  }
  if (size == null || size <= 0) throw const HttpException('The answer names no usable file size');
  return (totalBytes: size, supportsParts: statusCode == 206);
}

/// The `Content-Range` header; null when it is missing or not readable. The
/// total is null when the server does not know it (`*`).
({int start, int? total})? contentRange(Map<String, String> headers) {
  final match = RegExp(r'^bytes (\d+)-\d+/(\d+|\*)$').firstMatch(headers['content-range'] ?? '');
  final start = int.tryParse(match?.group(1) ?? '');
  return start == null ? null : (start: start, total: int.tryParse(match!.group(2)!));
}

/// [text] with every web address replaced: a download address can hold a
/// signature, and failure texts are shown and logged.
String withoutAddress(String text) => text.replaceAll(RegExp(r'https?://\S*', caseSensitive: false), '<address>');
