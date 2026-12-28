import 'dart:async';
import 'dart:io';

import 'package:digit_downloader/src/engine/chunk_worker.dart';
import 'package:digit_downloader/src/engine/ranged_answer.dart';
import 'package:digit_downloader/src/models/byte_range.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../support/fake_storage.dart';

class _FullDisk implements RandomAccessFile {
  @override
  Future<RandomAccessFile> setPosition(int position) async => this;

  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer, [int start = 0, int? end]) async =>
      throw const FileSystemException('writeFrom failed', 'out.bin', OSError('No space left on device', 28));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final bytes = List<int>.generate(1000, (i) => i * 7 % 251 + 1);
  const dropped = SocketException('connection reset');
  late Directory tempDir;
  late FakeStorage storage;
  late File file;

  /// Every count the worker reported.
  late List<int> received;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('chunk_worker_test');
    file = File('${tempDir.path}/out.bin');
    await file.writeAsBytes(List.filled(1000, 0));
    storage = FakeStorage(bytes);
    received = [];
  });

  tearDown(() => tempDir.delete(recursive: true));

  /// Runs one worker to its end; returns what it threw, or null.
  Future<Object?> work({
    ByteRange range = const ByteRange(200, 799),
    int from = 0,
    int maxRetries = 1,
    bool wholeFile = false,
    Duration stallTimeout = stallLimit,
    Future<Map<String, String>> Function()? headersBuilder,
    RandomAccessFile? disk,
  }) async {
    final open = disk ?? await file.open(mode: FileMode.append);
    try {
      await ChunkWorker(
        client: storage.client,
        url: Uri.parse('https://storage.example/file.bin'),
        range: wholeFile ? const ByteRange(0, 999) : range,
        file: open,
        wholeFile: wholeFile,
        headersBuilder: headersBuilder,
        maxRetries: maxRetries,
        stallTimeout: stallTimeout,
        onReceived: received.add,
        isPaused: () => false,
        isCancelled: () => false,
      ).run(startFromByte: from);
      return null;
    } catch (e) {
      return e;
    } finally {
      if (disk == null) await open.close();
    }
  }

  List<int> onDisk([int start = 200, int end = 800]) => file.readAsBytesSync().sublist(start, end);

  group('a part', () {
    test('that drops continues after the last byte, and counts each byte once', () async {
      storage.answer = (_, range) => storage.requests.length == 1 ? storage.cut(range, 250, error: dropped) : null;
      expect(await work(), isNull);
      expect(storage.ranges, ['bytes=200-799', 'bytes=450-799']);
      expect(received, [250, 600]);
      expect(onDisk(), bytes.sublist(200, 800));
    });

    test('that ends early without an error is continued', () async {
      storage.answer = (_, range) => storage.requests.length == 1 ? storage.cut(range, 250) : null;
      expect(await work(), isNull);
      expect(storage.ranges, ['bytes=200-799', 'bytes=450-799']);
      expect(onDisk(), bytes.sublist(200, 800));
    });

    test('uses up no attempt while bytes arrive', () async {
      storage.answer = (_, range) => storage.requests.length <= 4 ? storage.cut(range, 100, error: dropped) : null;
      expect(await work(maxRetries: 1), isNull);
      expect(storage.requests, hasLength(5));
      expect(received.last, 600);
    });

    test('ends after maxRetries + 1 requests in a row without a new byte', () async {
      storage.answer = (_, range) => storage.cut(range, 0);
      expect(await work(maxRetries: 2), isA<HttpException>());
      expect(storage.requests, hasLength(3));
    });

    test('resumes inside its range', () async {
      expect(await work(from: 500), isNull);
      expect(storage.ranges, ['bytes=700-799']);
      expect(received, [600]);
    });

    test('refuses the whole file (200)', () async {
      storage.parts = false;
      final error = await work();
      expect(error, isA<UnexpectedStatusException>());
      expect('$error', 'Unexpected status 200 for ranged request');
      expect(received, isEmpty);
      expect(onDisk(0, 1000), everyElement(0));
    });

    for (final contentRange in [null, 'bytes 0-599/1000', 'bytes */1000']) {
      test('refuses 206 with Content-Range $contentRange', () async {
        storage.answer = (_, __) => plainAnswer(206,
            headers: {if (contentRange != null) 'content-range': contentRange}, body: bytes.sublist(0, 600));
        expect(await work(maxRetries: 0), isA<HttpException>());
        expect(onDisk(0, 1000), everyElement(0));
      });
    }

    test('never writes past its end', () async {
      storage.answer =
          (_, __) => plainAnswer(206, headers: {'content-range': 'bytes 200-999/1000'}, body: bytes.sublist(200));
      expect(await work(), isNull);
      expect(received, [600]);
      expect(onDisk(800, 1000), everyElement(0));
    });

    test('continues when the connection stays open but nothing arrives', () async {
      storage.answer = (_, range) {
        if (storage.requests.length > 1) return null;
        final silent = StreamController<List<int>>()..add(bytes.sublist(200, 300));
        return http.StreamedResponse(silent.stream, 206, headers: {'content-range': 'bytes 200-799/1000'});
      };
      expect(await work(stallTimeout: const Duration(milliseconds: 100)), isNull);
      expect(storage.ranges, ['bytes=200-799', 'bytes=300-799']);
    });

    test('tries again when no answer comes', () async {
      storage.answer = (_, __) => storage.requests.length == 1 ? Completer<http.StreamedResponse>().future : null;
      expect(await work(stallTimeout: const Duration(milliseconds: 100)), isNull);
      expect(storage.requests, hasLength(2));
    });

    test('ends at once when the disk is full', () async {
      expect(await work(maxRetries: 3, disk: _FullDisk()), isA<FileSystemException>());
      expect(storage.requests, hasLength(1));
      expect(received, isEmpty);
    });

    test('sends the caller\'s headers, but its own Range and Accept-Encoding', () async {
      await work(headersBuilder: () async => const {'X-Key': 'k', 'range': 'bytes=0-1', 'accept-encoding': 'gzip'});
      final headers = storage.requests.single.headers;
      expect(headers['X-Key'], 'k');
      expect(headers['Range'], 'bytes=200-799');
      expect(headers['Accept-Encoding'], 'identity');
    });

    for (final (name, status, contentRange) in [
      ('the whole file', 200, null),
      ('a redirect without an address', 304, null),
      ('another start', 206, 'bytes 0-599/1000'),
    ]) {
      test('closes an answer with $name unread, and asks again', () async {
        var closed = 0;
        storage.answer = (_, __) => http.StreamedResponse(
              // Never ends: a worker that reads it to the end hangs here.
              StreamController<List<int>>(onCancel: () => closed++).stream,
              status,
              headers: {if (contentRange != null) 'content-range': contentRange},
            );
        expect(await work(maxRetries: 1), isNotNull);
        expect(closed, 2);
        expect(storage.requests, hasLength(2));
      });
    }

    test('waits 300 ms x the requests without a new byte, and at least 300 ms', () async {
      final waits = <int>[];
      storage.answer = (_, range) => switch (storage.requests.length) {
            1 || 2 || 5 => storage.cut(range, 0),
            3 || 4 => storage.cut(range, 100),
            _ => null,
          };
      await runZoned(
        () => work(maxRetries: 2),
        zoneSpecification: ZoneSpecification(createTimer: (_, parent, zone, duration, callback) {
          // The other timers are the time limit of 30 seconds.
          final isWait = duration < const Duration(seconds: 30);
          if (isWait) waits.add(duration.inMilliseconds);
          return parent.createTimer(zone, isWait ? Duration.zero : duration, callback);
        }),
      );
      expect(waits.where((ms) => ms > 0), [300, 600, 300, 300, 300]);
      expect(onDisk(), bytes.sublist(200, 800));
    });
  });

  group('status', () {
    for (final (status, requests) in [
      (400, 1), (401, 1), (403, 1), (404, 1), (416, 1), //
      (408, 2), (429, 2), (500, 2), (503, 2),
    ]) {
      test('$status: $requests request(s) with maxRetries 1', () async {
        storage.answer = (_, __) => plainAnswer(status);
        final error = await work(maxRetries: 1);
        expect('$error', 'Unexpected status $status for ranged request');
        expect(storage.requests, hasLength(requests));
      });
    }
  });

  group('one stream', () {
    setUp(() => storage.parts = false);

    test('that drops starts again at 0, and its count goes back to 0', () async {
      storage.answer = (_, range) => storage.requests.length == 1 ? storage.cut(range, 400, error: dropped) : null;
      expect(await work(wholeFile: true), isNull);
      expect(storage.ranges, [null, null]);
      expect(received, [400, 0, 1000]);
      expect(onDisk(0, 1000), bytes);
    });

    test('that always breaks half-way ends after maxRetries + 1 requests', () async {
      storage.answer = (_, range) => storage.cut(range, 400);
      expect(await work(wholeFile: true, maxRetries: 1), isA<HttpException>());
      expect(storage.requests, hasLength(2));
    });

    test('sends no Range, also not the one of the caller', () async {
      expect(await work(wholeFile: true, headersBuilder: () async => const {'range': 'bytes=0-1'}), isNull);
      expect(storage.ranges, [null]);
      expect(storage.requests.single.headers['Accept-Encoding'], 'identity');
    });

    test('accepts only 200', () async {
      storage.answer = (_, __) => plainAnswer(206, headers: {'content-range': 'bytes 0-999/1000'}, body: bytes);
      expect('${await work(wholeFile: true, maxRetries: 0)}', 'Unexpected status 206 for ranged request');
      expect(received, isEmpty);
    });
  });
}
