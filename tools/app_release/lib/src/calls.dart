import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'failures.dart';
import 'settings.dart';

/// Runs [work] with its own client and one time [limit] for all of it. [detail] is asked for after a failure.
///
/// The exceptions of `dart:io` end here: their texts can hold the whole address, with its signature.
Future<T> call<T>(String what, Duration limit, Future<T> Function(HttpClient client) work,
    {String Function()? detail}) async {
  final client = HttpClient();
  try {
    return await work(client).timeout(limit);
  } on TimeoutException {
    throw NoAnswer(what, limit: limit, detail: detail?.call() ?? '');
  } on IOException {
    throw NoAnswer(what, detail: detail?.call() ?? '');
  } finally {
    client.close(force: true);
  }
}

/// A request that follows no redirect, because it could take a login along. `dart:io` asks for gzip by itself, and then
/// the size of a file is lost.
Future<HttpClientRequest> open(HttpClient client, String method, Uri uri) async => await client.openUrl(method, uri)
  ..followRedirects = false
  ..headers.set('accept-encoding', 'identity');

/// Sends [body] and reads the answer as UTF-8, whatever its header says.
Future<({int status, String body})> send(HttpClientRequest request, [Object? body]) async {
  if (body != null) {
    final bytes = utf8.encode(body is String ? body : jsonEncode(body));
    request
      ..contentLength = bytes.length
      ..add(bytes);
  }
  final answer = await request.close();
  return (status: answer.statusCode, body: await const Utf8Decoder(allowMalformed: true).bind(answer).join());
}

/// The JSON object in an answer. For a phone only status 200 has content.
Map<String, dynamic> jsonOf(String what, int status, String body, {bool withLogin = false, bool asPhone = false}) {
  if (asPhone ? status != 200 : status < 200 || status > 299) {
    throw Refused(what, status, code: _code(_json(body)), withLogin: withLogin);
  }
  final json = _json(body);
  return json is Map<String, dynamic> ? json : throw Unreadable(what);
}

Object? _json(String body) {
  try {
    return jsonDecode(body);
  } on FormatException {
    return null;
  }
}

/// `Errors[0].code`, when it looks like a code. Everything else in an error answer is free text of the server.
String? _code(Object? answer) => switch (answer) {
      {'Errors': [{'code': final String code}, ...]} when RegExp(r'^[A-Z][A-Z0-9_]{1,60}$').hasMatch(code) => code,
      _ => null,
    };

/// For reads: a second request can do no harm.
Future<T> retried<T>(int tries, Duration pause, Future<T> Function() read) => _again(tries, pause, read,
    (e) => e is NoAnswer || (e is Refused && (e.status >= 500 || e.status == 408 || e.status == 429)));

/// For writes: only after 429, because then nothing was done with the request.
Future<T> whenBusy<T>(Duration pause, Future<T> Function() write) =>
    _again(Settings.busyTries, pause, write, (e) => e is Refused && e.status == 429);

Future<T> _again<T>(int tries, Duration pause, Future<T> Function() work, bool Function(ServerFailure) canPass) async {
  for (var n = 1;; n++) {
    try {
      return await work();
    } on ServerFailure catch (e) {
      if (n >= tries || !canPass(e)) rethrow;
      await Future<void>.delayed(pause);
    }
  }
}
