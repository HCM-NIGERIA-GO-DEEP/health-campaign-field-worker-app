import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:digit_downloader/digit_downloader.dart';
import 'package:digit_downloader/src/engine/download_snapshot.dart';
import 'package:digit_downloader/src/engine/json_key_value_store.dart';
import 'package:digit_downloader/src/engine/resumable_download_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/fake_storage.dart';

/// Keeps JSON text, as the real store does. A store that keeps the objects
/// would share the engine's live list of counts, and hide a missing save.
class _JsonStore implements JsonKeyValueStore {
  final values = <String, String>{};
  bool failWrites = false;
  void Function()? onDelete;

  @override
  Future<T?> readJson<T>(String key, T Function(Map<String, dynamic> json) decoder) async =>
      values[key] == null ? null : decoder(jsonDecode(values[key]!) as Map<String, dynamic>);

  @override
  Future<void> writeJson<T>(String key, T value, Map<String, dynamic> Function(T value) encoder) async {
    if (failWrites) throw const FileSystemException('No space left on device');
    values[key] = jsonEncode(encoder(value));
  }

  @override
  Future<void> delete(String key) async {
    onDelete?.call();
    values.remove(key);
  }
}

class _ClosableClient extends http.BaseClient {
  _ClosableClient(this.inner);
  final http.Client inner;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => inner.send(request);

  @override
  void close() => closed = true;
}

void main() {
  const link = 'https://storage.example/a/file.apk?X-Signature=secret';
  const dropped = SocketException('connection reset');
  final bytes = List<int>.generate(1000, (i) => i * 7 % 251 + 1);
  final sha = sha256.convert(bytes).toString();

  late Directory tempDir;
  late _JsonStore store;
  late FakeStorage storage;
  late DigitDownloader downloader;
  late File file;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('first_request_test');
    file = File('${tempDir.path}/out.bin');
    store = _JsonStore();
    storage = FakeStorage(bytes);
    downloader = DigitDownloader(store: store, clientFactory: (_) => storage.client);
  });

  tearDown(() => tempDir.delete(recursive: true));

  DownloadRequest request({String url = link, int chunkCount = 1, int maxRetries = 0, String? expected}) =>
      DownloadRequest(
        url: Uri.parse(url),
        taskId: 'task',
        destinationPath: file.path,
        chunkCount: chunkCount,
        minChunkSize: 100,
        maxRetriesPerChunk: maxRetries,
        expectedSha256: expected ?? sha,
      );

  Future<DownloadState> lastState([DownloadRequest? of]) => downloader.start(of ?? request()).last;

  Future<DownloadFailure> failure([DownloadRequest? of]) async => (await lastState(of) as DownloadFailed).reason;

  ResumableDownloadStore snapshots() => ResumableDownloadStore(store);

  /// Leaves a partial download: the first [count] bytes are in the file.
  Future<void> partial(int count, {int? saved, String? etag = '"v1"'}) async {
    await file.writeAsBytes([...bytes.take(count), ...List.filled(1000 - count, 0)]);
    await snapshots().write(DownloadSnapshot(
      taskId: 'task',
      totalBytes: 1000,
      etag: etag,
      ranges: const [ByteRange(0, 999)],
      chunkReceivedBytes: [saved ?? count],
    ));
  }

  Future<void> expectPartialKept(int count) async {
    expect(file.readAsBytesSync(), [...bytes.take(count), ...List.filled(1000 - count, 0)]);
    expect((await snapshots().read('task'))?.chunkReceivedBytes, [count]);
  }

  group('the first request', () {
    test('is a GET for one byte, with the caller\'s headers and pins', () async {
      const pins = CertificatePinSet([]);
      CertificatePinSet? used;
      downloader = DigitDownloader(
        store: store,
        clientFactory: (pins) {
          used = pins;
          return storage.client;
        },
      );
      await downloader
          .start(DownloadRequest(
            url: Uri.parse(link),
            taskId: 'task',
            destinationPath: file.path,
            headersBuilder: () async => const {'X-Key': 'k'},
            certificatePins: pins,
          ))
          .last;
      final first = storage.requests.first;
      expect(first.method, 'GET');
      expect(first.headers['Range'], 'bytes=0-0');
      expect(first.headers['Accept-Encoding'], 'identity');
      expect(first.headers['X-Key'], 'k');
      expect(used, same(pins));
      expect(storage.requests.map((r) => r.method), everyElement('GET'));
    });

    test('206 allows parts', () async {
      expect(await lastState(request(chunkCount: 4)), isA<DownloadCompleted>());
      expect(storage.ranges,
          unorderedEquals(['bytes=0-0', 'bytes=0-249', 'bytes=250-499', 'bytes=500-749', 'bytes=750-999']));
      expect(file.readAsBytesSync(), bytes);
    });

    test('a 200 answer is closed without reading it', () async {
      var closed = false;
      storage
        ..parts = false
        ..answer = (_, range) => range == null
            ? null
            : http.StreamedResponse(
                // Never ends: an engine that reads it to the end hangs here.
                StreamController<List<int>>(onCancel: () => closed = true).stream,
                200,
                headers: {'content-length': '1000', 'etag': '"v1"'},
              );
      expect(await lastState(request(chunkCount: 4)), isA<DownloadCompleted>());
      expect(closed, isTrue);
      expect(storage.ranges, ['bytes=0-0', null]);
      expect(file.readAsBytesSync(), bytes);
    });

    for (final (name, status, headers) in <(String, int, Map<String, String>)>[
      ('206 without Content-Range', 206, {'content-length': '1'}),
      ('206 with an unknown size', 206, {'content-range': 'bytes 0-0/*'}),
      ('206 with size 0', 206, {'content-range': 'bytes 0-0/0'}),
      ('206 from another start', 206, {'content-range': 'bytes 5-5/1000'}),
      ('200 without Content-Length', 200, {}),
      ('200 with Content-Length 0', 200, {'content-length': '0'}),
      ('200 packed with gzip', 200, {'content-length': '500', 'content-encoding': 'gzip'}),
      ('200 with a web page', 200, {'content-length': '500', 'content-type': 'text/html; charset=utf-8'}),
    ]) {
      test('$name: fails, and the partial file is kept', () async {
        await partial(600);
        storage.answer = (_, __) => plainAnswer(status, headers: headers);
        final reason = await failure() as DownloadNetworkFailure;
        expect(reason.message, isNot(contains('Unexpected status')));
        expect(storage.requests, hasLength(1));
        await expectPartialKept(600);
      });
    }

    for (final status in [204, 304, 403, 404, 416, 429, 503]) {
      test('$status: ends with the status, and the partial file is kept', () async {
        await partial(600);
        storage.answer = (_, __) => plainAnswer(status, headers: {'content-length': '320'});
        final reason = await failure() as DownloadNetworkFailure;
        expect(reason.message, 'Unexpected status $status for ranged request');
        expect(storage.requests, hasLength(1));
        await expectPartialKept(600);
      });
    }

    test('a redirect is followed, for the first request and for each part', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final asked = <String>[];
      server.listen((request) async {
        final range = request.headers.value('range')!;
        asked.add('${request.uri.path} $range');
        if (request.uri.path == '/link') {
          request.response.statusCode = 302;
          request.response.headers.set('location', '/file');
        } else {
          final [start, end] = range.substring('bytes='.length).split('-').map(int.parse).toList();
          request.response.statusCode = 206;
          request.response.headers.set('content-range', 'bytes $start-$end/1000');
          request.response.add(bytes.sublist(start, end + 1));
        }
        await request.response.close();
      });
      downloader = DigitDownloader(store: store);
      expect(await lastState(request(url: 'http://127.0.0.1:${server.port}/link')), isA<DownloadCompleted>());
      expect(asked, ['/link bytes=0-0', '/file bytes=0-0', '/link bytes=0-999', '/file bytes=0-999']);
    });

    test('a broken secure connection is a network failure', () async {
      storage.answer = (_, __) => throw const HandshakeException('Connection terminated during handshake');
      expect(await failure(), isA<DownloadNetworkFailure>());
    });

    test('ends when no answer comes', () async {
      downloader = DigitDownloader(
        store: store,
        clientFactory: (_) => storage.client,
        stallTimeout: const Duration(milliseconds: 100),
      );
      storage.answer = (_, __) => Completer<http.StreamedResponse>().future;
      expect(await failure(), isA<DownloadNetworkFailure>());
    });
  });

  test('the first request is sent once, whatever maxRetriesPerChunk says', () async {
    storage.answer = (_, __) => plainAnswer(503);
    await failure(request(maxRetries: 3));
    expect(storage.requests, hasLength(1));
  });

  test('a part that stays silent ends too', () async {
    downloader = DigitDownloader(
      store: store,
      clientFactory: (_) => storage.client,
      stallTimeout: const Duration(milliseconds: 100),
    );
    storage.answer = (_, range) => range == 'bytes=0-0' ? null : Completer<http.StreamedResponse>().future;
    expect(await failure(), isA<DownloadNetworkFailure>());
  });

  group('continue', () {
    test('a link that expires half-way continues at the same byte with a new link', () async {
      storage.answer = (_, range) => switch (storage.requests.length) {
            2 => storage.cut(range, 400, error: dropped),
            3 => plainAnswer(403),
            _ => null,
          };
      final reason = await failure(request(maxRetries: 3)) as DownloadNetworkFailure;
      expect(reason.message, 'Unexpected status 403 for ranged request');
      await expectPartialKept(400);

      expect(await lastState(request(url: 'https://storage.example/a/file.apk?X-Signature=new')),
          isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999', 'bytes=400-999', 'bytes=0-0', 'bytes=400-999']);
      expect(file.readAsBytesSync(), bytes);
      expect(await snapshots().read('task'), isNull);
    });

    test('a refused part stops the other parts', () async {
      storage.answer = (_, range) {
        if (range == 'bytes=0-499') return plainAnswer(403);
        if (range != 'bytes=500-999') return null;
        Stream<List<int>> slowly() async* {
          for (var i = 500; i < 1000; i += 10) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            yield bytes.sublist(i, i + 10);
          }
        }

        return http.StreamedResponse(slowly(), 206, headers: {'content-range': 'bytes 500-999/1000'});
      };
      final reason = await failure(request(chunkCount: 2)) as DownloadNetworkFailure;
      expect(reason.message, 'Unexpected status 403 for ranged request');
      final saved = (await snapshots().read('task'))!.chunkReceivedBytes;
      expect(saved.first, 0);
      expect(saved.last, lessThan(500));
    });

    test('a part that ran out of attempts does not stop the other parts', () async {
      storage.answer = (_, range) {
        if (range == 'bytes=0-499') return plainAnswer(503);
        if (range != 'bytes=500-999') return null;
        Stream<List<int>> slowly() async* {
          for (var i = 500; i < 1000; i += 100) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            yield bytes.sublist(i, i + 100);
          }
        }

        return http.StreamedResponse(slowly(), 206, headers: {'content-range': 'bytes 500-999/1000'});
      };
      final reason = await failure(request(chunkCount: 2)) as DownloadNetworkFailure;
      expect(reason.message, 'Unexpected status 503 for ranged request');
      expect((await snapshots().read('task'))!.chunkReceivedBytes, [0, 500]);
    });

    test('another size starts clean', () async {
      await partial(600);
      storage.bytes = bytes.sublist(0, 900);
      expect(await lastState(request(expected: sha256.convert(storage.bytes).toString())), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-899']);
      expect(file.readAsBytesSync(), storage.bytes);
    });

    test('another size starts clean, also when the file has that size already', () async {
      await partial(600);
      storage.bytes = bytes.sublist(0, 900);
      await file.writeAsBytes([...bytes.take(600), ...List.filled(300, 0)]);
      expect(await lastState(request(expected: sha256.convert(storage.bytes).toString())), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-899']);
    });

    test('a snapshot without a count for each part starts clean', () async {
      await partial(600);
      await snapshots().write(const DownloadSnapshot(
        taskId: 'task',
        totalBytes: 1000,
        etag: '"v1"',
        ranges: [ByteRange(0, 499), ByteRange(500, 999)],
        chunkReceivedBytes: [500],
      ));
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999']);
    });

    test('another ETag starts clean', () async {
      await partial(600, etag: '"v0"');
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999']);
    });

    test('a clean start forgets the old counts before it cuts the file', () async {
      await partial(600, etag: '"v0"');
      store.failWrites = true;
      await lastState();
      expect(await snapshots().read('task'), isNull);
    });

    test('a clean start deletes the old counts while the file is still whole', () async {
      await partial(600, etag: '"v0"');
      final old = file.readAsBytesSync();
      List<int>? atDelete;
      store.onDelete = () => atDelete ??= file.readAsBytesSync();
      expect(await lastState(), isA<DownloadCompleted>());
      expect(atDelete, old);
    });

    test('a new download whose counts cannot be saved ends', () async {
      store.failWrites = true;
      expect(await lastState(), isA<DownloadFailed>());
      expect(storage.requests, hasLength(1));
    });

    test('no ETag before and after counts as the same', () async {
      await partial(600, etag: null);
      storage.etag = null;
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=600-999']);
    });

    test('a file with another length starts clean', () async {
      await partial(600);
      await file.writeAsBytes(bytes.sublist(0, 600));
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999']);
    });

    test('a missing file starts clean', () async {
      await partial(600);
      await file.delete();
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999']);
    });

    test('a count below 0 starts clean', () async {
      await partial(600, saved: -1);
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999']);
    });

    test('a finished file is found without another request', () async {
      await file.writeAsBytes(bytes);
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0']);
    });

    test('200 with a partial file starts clean, in one stream', () async {
      await partial(600);
      storage.parts = false;
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', null]);
      expect(file.readAsBytesSync(), bytes);
    });

    test('a count above the size of its part starts clean', () async {
      await partial(600, saved: 1200);
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=0-999']);
    });

    test('a count that is too high but possible fails the checksum once', () async {
      await partial(600, saved: 800);
      expect(await failure(), isA<DownloadChecksumMismatch>());
      expect(await lastState(), isA<DownloadCompleted>());
      expect(storage.ranges, ['bytes=0-0', 'bytes=800-999', 'bytes=0-0', 'bytes=0-999']);
    });

    test('counts are saved while bytes arrive, for an app that is ended half-way', () async {
      final rest = Completer<void>();
      storage.answer = (_, range) {
        if (range != 'bytes=0-999') return null;
        Stream<List<int>> slowly() async* {
          yield bytes.sublist(0, 100);
          // Longer than the 250 ms between two saves.
          await Future<void>.delayed(const Duration(milliseconds: 300));
          yield bytes.sublist(100, 200);
          await rest.future;
          yield bytes.sublist(200);
        }

        return http.StreamedResponse(slowly(), 206, headers: {'content-range': 'bytes 0-999/1000'});
      };
      final half = Completer<void>();
      final done = downloader.start(request()).map((state) {
        if (state is DownloadInProgress && state.progress.bytesReceived == 200) half.complete();
        return state;
      }).last;
      await half.future;
      await pumpEventQueue();
      final saved = (await snapshots().read('task'))!.chunkReceivedBytes;
      rest.complete();
      expect(await done, isA<DownloadCompleted>());
      expect(saved, [200]);
    });

    test('counts that cannot be saved do not end a download', () async {
      await partial(600);
      store.failWrites = true;
      // Longer than the 250 ms between two saves.
      storage.answer = (_, range) {
        if (range == 'bytes=0-0') return null;
        Stream<List<int>> slowly() async* {
          for (var i = 600; i < 1000; i += 100) {
            yield bytes.sublist(i, i + 100);
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
        }

        return http.StreamedResponse(slowly(), 206, headers: {'content-range': 'bytes 600-999/1000'});
      };
      expect(await lastState(), isA<DownloadCompleted>());
    });
  });

  group('pause and cancel while the first request is open', () {
    late Completer<void> open;

    /// Starts, calls [act] while the first request is open, then lets
    /// [answer] through (by default the normal one).
    Future<DownloadState> during(Future<void> Function(String) act, {http.StreamedResponse Function()? answer}) async {
      open = Completer<void>();
      final asked = Completer<void>();
      storage.answer = (_, __) async {
        asked.complete();
        await open.future;
        return answer?.call();
      };
      final last = lastState();
      await asked.future;
      await act('task');
      open.complete();
      return last;
    }

    test('pause keeps the partial file and reports its bytes', () async {
      await partial(600);
      final state = await during(downloader.pause) as DownloadPaused;
      expect(state.progress.bytesReceived, 600);
      expect(state.progress.totalBytes, 1000);
      expect(storage.requests, hasLength(1));
      await expectPartialKept(600);
    });

    test('pause with counts that cannot be used reports 0 and deletes nothing', () async {
      await partial(600, etag: '"v0"');
      final state = await during(downloader.pause) as DownloadPaused;
      expect(state.progress.bytesReceived, 0);
      await expectPartialKept(600);
    });

    test('pause with a server that has no parts reports 0', () async {
      await partial(600);
      storage.parts = false;
      final state = await during(downloader.pause) as DownloadPaused;
      expect(state.progress.bytesReceived, 0);
      await expectPartialKept(600);
    });

    test('a refused request wins over pause', () async {
      await partial(600);
      expect(await during(downloader.pause, answer: () => plainAnswer(403)), isA<DownloadFailed>());
      await expectPartialKept(600);
    });

    test('cancel wins when no answer comes', () async {
      await partial(600);
      downloader = DigitDownloader(
        store: store,
        clientFactory: (_) => storage.client,
        stallTimeout: const Duration(milliseconds: 100),
      );
      final asked = Completer<void>();
      storage.answer = (_, __) {
        asked.complete();
        return Completer<http.StreamedResponse>().future;
      };
      final last = lastState();
      await asked.future;
      await downloader.cancel('task');
      expect((await last as DownloadFailed).reason, isA<DownloadCancelled>());
      expect(file.existsSync(), isFalse);
      expect(store.values, isEmpty);
    });

    test('pause of a new download creates nothing', () async {
      final state = await during(downloader.pause) as DownloadPaused;
      expect(state.progress.bytesReceived, 0);
      expect(file.existsSync(), isFalse);
      expect(store.values, isEmpty);
    });

    for (final (name, answer) in <(String, http.StreamedResponse Function()?)>[
      ('cancel deletes the partial file', null),
      ('cancel wins over a refused request', () => plainAnswer(403)),
    ]) {
      test(name, () async {
        await partial(600);
        final state = await during(downloader.cancel, answer: answer) as DownloadFailed;
        expect(state.reason, isA<DownloadCancelled>());
        expect(file.existsSync(), isFalse);
        expect(store.values, isEmpty);
      });
    }
  });

  test('cancel while the first request is open also deletes a finished file', () async {
    await file.writeAsBytes(bytes);
    storage.answer = (_, __) async {
      await downloader.cancel('task');
      return null;
    };
    expect(await failure(), isA<DownloadCancelled>());
    expect(file.existsSync(), isFalse);
  });

  test('cancel while bytes arrive deletes the file and the counts', () async {
    storage.answer = (_, range) {
      if (range == 'bytes=0-0') return null;
      Stream<List<int>> body() async* {
        yield bytes.sublist(0, 400);
        await downloader.cancel('task');
        yield bytes.sublist(400, 700);
        yield bytes.sublist(700);
      }

      return http.StreamedResponse(body(), 206, headers: {'content-range': 'bytes 0-999/1000'});
    };
    expect(await failure(), isA<DownloadCancelled>());
    expect(file.existsSync(), isFalse);
    expect(store.values, isEmpty);
  });

  test('cancel wins over a part that was refused', () async {
    storage.answer = (_, range) async {
      if (range == 'bytes=0-0') return null;
      await downloader.cancel('task');
      return plainAnswer(403);
    };
    expect(await failure(), isA<DownloadCancelled>());
    expect(file.existsSync(), isFalse);
    expect(store.values, isEmpty);
  });

  test('a cancel that cannot delete still ends as a cancel', () async {
    store.onDelete = () => throw const FileSystemException('denied');
    storage.answer = (_, __) async {
      await downloader.cancel('task');
      return null;
    };
    expect(await failure(), isA<DownloadCancelled>());
  });

  group('failure texts', () {
    for (final (error, text) in <(Object, String)>[
      (http.ClientException('dropped', Uri.parse(link)), 'dropped'),
      (HttpException('Redirect loop', uri: Uri.parse('/a/file.apk?X-Signature=secret')), 'Redirect loop'),
      (const FormatException('Invalid port', link, 8), 'Invalid port'),
      (const HttpException('No answer from $link in time'), 'No answer from <address> in time'),
      (const HttpException('No answer from HTTP://storage.example/a'), 'No answer from <address>'),
    ]) {
      test('${error.runtimeType}, "$text", is a network failure without a cause', () async {
        storage.answer = (_, __) => throw error;
        final reason = await failure() as DownloadNetworkFailure;
        expect(reason.message, text);
        expect(reason.cause, isNull);
      });
    }

    test('an unknown error without an address is passed on as it is', () async {
      final error = StateError('odd');
      storage.answer = (_, __) => throw error;
      expect((await failure() as DownloadUnknownFailure).error, same(error));
    });
  });

  group('failure texts name no address', () {
    for (final (name, error) in <(String, Object)>[
      ('a dropped connection', http.ClientException('Connection closed while receiving data', Uri.parse(link))),
      ('a redirect loop', http.ClientException('Redirect loop detected', Uri.parse('/a/file.apk?X-Signature=secret'))),
      ('an address inside the text', const HttpException('No answer from $link in time')),
      ('a broken address', const FormatException('Invalid port', link, 8)),
      ('an unknown error', ArgumentError('Unsupported scheme in $link')),
    ]) {
      test(name, () async {
        storage.answer = (_, __) => throw error;
        final reason = await failure();
        final text = switch (reason) {
          DownloadNetworkFailure(:final message, :final cause) => '$message $cause',
          DownloadUnknownFailure(:final error) => '$error',
          _ => fail('$reason'),
        };
        expect(text, allOf(isNot(contains('secret')), isNot(contains('://'))));
      });
    }
  });

  // The real client writes these texts: it refuses the address before it sends.
  test('a redirect to another scheme names no address', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.statusCode = 302;
      request.response.headers.set('location', 'ftp://storage.example/a/file.apk?X-Signature=secret');
      await request.response.close();
    });
    downloader = DigitDownloader(store: store);
    final reason = await failure(request(url: 'http://127.0.0.1:${server.port}/link')) as DownloadUnknownFailure;
    expect('${reason.error}', "Invalid argument(s): Unsupported scheme 'ftp' in URI <address>");
  });

  test('an address without a host is not named', () async {
    downloader = DigitDownloader(store: store);
    final reason = await failure(request(url: '/a/file.apk?X-Signature=secret')) as DownloadUnknownFailure;
    expect('${reason.error}', 'Invalid argument(s): No host specified in URI <address>');
  });

  test('a partial file with the right content is not complete', () async {
    await partial(1000, saved: 600);
    expect(await downloader.isComplete(request()), isFalse);
    await snapshots().delete('task');
    expect(await downloader.isComplete(request()), isTrue);
  });

  test('a file is not complete without a checksum, and not without a file', () async {
    await file.writeAsBytes(bytes);
    final open = DownloadRequest(url: Uri.parse(link), taskId: 'task', destinationPath: file.path);
    expect(await downloader.isComplete(open), isFalse);
    await file.delete();
    expect(await downloader.isComplete(request()), isFalse);
  });

  test('the client is closed when the download ends', () async {
    final client = _ClosableClient(storage.client);
    downloader = DigitDownloader(store: store, clientFactory: (_) => client);
    await lastState();
    expect(client.closed, isTrue);
  });

  test('the client is closed when the download fails', () async {
    final client = _ClosableClient(storage.client);
    downloader = DigitDownloader(store: store, clientFactory: (_) => client);
    storage.answer = (_, __) => plainAnswer(403);
    await lastState();
    expect(client.closed, isTrue);
  });
}
