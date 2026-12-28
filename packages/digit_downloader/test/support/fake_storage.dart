import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Storage behind a signed link, as the download engine sees it.
class FakeStorage {
  FakeStorage(this.bytes, {this.etag = '"v1"', this.parts = true});

  List<int> bytes;
  String? etag;

  /// False: it ignores `Range` and always sends the whole file with 200.
  bool parts;

  /// Answers a request in place of [normal] when it returns an answer.
  FutureOr<http.StreamedResponse?> Function(http.BaseRequest request, String? range)? answer;

  final requests = <http.BaseRequest>[];

  /// The `Range` header of each request; null for a request without one.
  List<String?> get ranges => [for (final request in requests) request.headers['Range']];

  late final http.Client client = MockClient.streaming((request, _) async {
    requests.add(request);
    final range = request.headers['Range'];
    return await answer?.call(request, range) ?? normal(range);
  });

  http.StreamedResponse normal(String? range) => cut(range, null);

  /// The normal answer, but the body ends after [count] bytes: with [error],
  /// or silently.
  http.StreamedResponse cut(String? range, int? count, {Object? error}) {
    final asked = parts && range != null;
    final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range ?? '');
    final start = asked ? int.parse(match!.group(1)!) : 0;
    final end = asked ? int.parse(match!.group(2)!) : bytes.length - 1;
    Stream<List<int>> body() async* {
      yield bytes.sublist(start, count == null ? end + 1 : start + count);
      if (error != null) throw error;
    }

    return http.StreamedResponse(body(), asked ? 206 : 200, headers: {
      'content-length': '${end - start + 1}',
      if (asked) 'content-range': 'bytes $start-$end/${bytes.length}',
      if (etag != null) 'etag': etag!,
    });
  }
}

/// An answer with exactly this status and these headers.
http.StreamedResponse plainAnswer(int status, {Map<String, String> headers = const {}, List<int> body = const [1]}) =>
    http.StreamedResponse(Stream.value(body), status, headers: headers);
