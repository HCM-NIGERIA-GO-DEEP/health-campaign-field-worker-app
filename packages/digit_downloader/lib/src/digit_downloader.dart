import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'downloader.dart';
import 'engine/chunk_planner.dart';
import 'engine/chunk_worker.dart';
import 'engine/download_snapshot.dart';
import 'engine/json_key_value_store.dart';
import 'engine/file_json_key_value_store.dart';
import 'engine/native_background_bridge.dart';
import 'engine/ranged_answer.dart';
import 'engine/resumable_download_store.dart';
import 'models/background_download_mode.dart';
import 'models/byte_range.dart';
import 'models/cert_pin.dart';
import 'models/download_request.dart';
import 'security/certificate_pinner.dart';
import 'security/checksum_verifier.dart';
import 'state/download_failure.dart';
import 'state/download_progress.dart';
import 'state/download_state.dart';

/// Generic background resumable/chunked HTTP downloader.
///
/// One [DigitDownloader] instance can drive any number of concurrent
/// downloads, keyed by [DownloadRequest.taskId]. There is no separate
/// "resume" method: calling [start] again with the same `taskId` resumes
/// automatically whenever matching resume state exists on disk.
class DigitDownloader implements Downloader {
  DigitDownloader({
    JsonKeyValueStore? store,
    http.Client Function(CertificatePinSet?)? clientFactory,
    @visibleForTesting Duration stallTimeout = stallLimit,
  }) : _injectedStore = store,
       _clientFactory = clientFactory ?? createPinnedClient,
       _stallTimeout = stallTimeout;

  final JsonKeyValueStore? _injectedStore;
  final http.Client Function(CertificatePinSet?) _clientFactory;

  /// The longest wait for an answer, and between two pieces of one.
  final Duration _stallTimeout;
  JsonKeyValueStore? _resolvedStore;

  final _pauseFlags = <String, bool>{};
  final _cancelFlags = <String, bool>{};

  // Tracks which engine each active taskId actually resolved to — not just
  // what was requested — so pause/cancel (which only take a taskId, not
  // the original request) route correctly even when systemManaged silently
  // fell back to appLifecycle (unsupported platform).
  final _usingNativeEngine = <String, bool>{};
  final _nativeBridge = NativeBackgroundBridge();

  static bool get _nativeEngineAvailable =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  Future<JsonKeyValueStore> _store() async {
    final injected = _injectedStore;
    if (injected != null) return injected;
    if (_resolvedStore != null) return _resolvedStore!;
    final support = await getApplicationSupportDirectory();
    return _resolvedStore = FileJsonKeyValueStore(Directory('${support.path}/digit_downloader/state'));
  }

  @override
  Stream<DownloadState> start(DownloadRequest request) {
    final useNative = request.backgroundMode == BackgroundDownloadMode.systemManaged && _nativeEngineAvailable;
    _usingNativeEngine[request.taskId] = useNative;

    if (useNative) {
      return _nativeBridge.start(request);
    }

    final controller = StreamController<DownloadState>();
    _pauseFlags[request.taskId] = false;
    _cancelFlags[request.taskId] = false;
    unawaited(_run(request, controller));
    return controller.stream;
  }

  /// Cancels in-flight chunk fetches and keeps the persisted offsets so a
  /// future [start] call with the same `taskId` continues from here.
  @override
  Future<void> pause(String taskId) async {
    if (_usingNativeEngine[taskId] == true) {
      await _nativeBridge.pause(taskId);
      return;
    }
    _pauseFlags[taskId] = true;
  }

  /// Cancels in-flight chunk fetches and discards both the partial file and
  /// the resume metadata.
  @override
  Future<void> cancel(String taskId) async {
    if (_usingNativeEngine[taskId] == true) {
      await _nativeBridge.cancel(taskId);
      return;
    }
    _cancelFlags[taskId] = true;
  }

  @override
  Future<bool> hasResumableDownload(String taskId) async {
    final snapshot = await ResumableDownloadStore(await _store()).read(taskId);
    if (snapshot != null) return true;

    // Not tracked by this Dart-side store — might still be a native
    // background download left over from a previous process (e.g. the app
    // was killed and relaunched), so ask the native side too. Any failure
    // to reach it (unsupported platform, no plugin registered, no binding
    // in a plain `test()` environment) just means "not resumable via
    // native", not an error worth surfacing.
    try {
      return await _nativeBridge.hasResumableDownload(taskId);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> isComplete(DownloadRequest request) async {
    final expectedSha256 = request.expectedSha256;
    if (expectedSha256 == null) return false;
    final file = await _fileOf(request);
    if (!await file.exists()) return false;
    // A partial file has its full length from the start, so reading it would
    // only cost time.
    if (await hasResumableDownload(request.taskId)) return false;
    return await ChecksumVerifier.sha256OfFile(file) == expectedSha256;
  }

  Future<void> _run(DownloadRequest request, StreamController<DownloadState> controller) async {
    controller.add(const DownloadStarting());
    final client = _clientFactory(request.certificatePins);
    final store = ResumableDownloadStore(await _store());
    bool isPaused() => _pauseFlags[request.taskId] ?? false;
    bool isCancelled() => _cancelFlags[request.taskId] ?? false;

    try {
      // One byte, with GET: a link can be signed for GET only, and then the
      // storage refuses HEAD. Everything that can be wrong with the answer
      // ends the download here, before a file or snapshot is touched.
      final answer = await sendForBytes(
        client,
        request.url,
        await request.headersBuilder?.call(),
        'bytes=0-0',
        _stallTimeout,
      );
      await closeUnread(answer);
      if (isCancelled()) throw const DownloadCancelled();
      final (:totalBytes, :supportsParts) = readFirstAnswer(answer.statusCode, answer.headers);
      final etag = answer.headers['etag'];

      final file = await _fileOf(request);
      var snapshot = await store.read(request.taskId);
      final canResume = supportsParts &&
          snapshot != null &&
          snapshot.matches(totalBytes: totalBytes, etag: etag) &&
          await file.exists() &&
          await file.length() == totalBytes;

      if (isPaused()) {
        controller.add(_paused(totalBytes, canResume ? snapshot.chunkReceivedBytes : const [0]));
        return;
      }

      await file.parent.create(recursive: true);

      // A prior [start] for this exact request may have already completed
      // (e.g. downloaded but never installed/consumed) and left a valid
      // file sitting at this destination. Skip straight to completion
      // rather than re-fetching every byte over the network again.
      if (request.expectedSha256 != null && await file.exists() && await file.length() == totalBytes) {
        final actual = await ChecksumVerifier.sha256OfFile(file);
        if (actual == request.expectedSha256) {
          await store.delete(request.taskId);
          controller.add(DownloadCompleted(file.path));
          return;
        }
      }

      List<ByteRange> ranges;
      List<int> receivedPerChunk;
      if (canResume) {
        ranges = snapshot.ranges;
        receivedPerChunk = List.of(snapshot.chunkReceivedBytes);
      } else {
        final effectiveChunkCount = supportsParts ? request.chunkCount : 1;
        ranges = ChunkPlanner.plan(
          totalBytes: totalBytes,
          chunkCount: effectiveChunkCount,
          minChunkSize: request.minChunkSize,
        );
        receivedPerChunk = List.filled(ranges.length, 0);
        // The old counts go first: they must never describe an emptied file.
        await store.delete(request.taskId);
        final raf = await file.open(mode: FileMode.write);
        await raf.truncate(totalBytes);
        await raf.close();
        snapshot = DownloadSnapshot(
          taskId: request.taskId,
          totalBytes: totalBytes,
          etag: etag,
          ranges: ranges,
          chunkReceivedBytes: receivedPerChunk,
        );
        await store.write(snapshot);
      }

      // Best effort: counts that are not saved only cost bytes, later.
      Future<void> saveCounts() async {
        try {
          await store.write(snapshot!.copyWith(chunkReceivedBytes: receivedPerChunk));
        } catch (_) {}
      }

      var lastPersist = DateTime.now();
      void reportProgress() {
        final received = receivedPerChunk.fold<int>(0, (a, b) => a + b);
        final completed = [
          for (var i = 0; i < ranges.length; i++)
            if (receivedPerChunk[i] >= ranges[i].length) 1,
        ].length;
        controller.add(
          DownloadInProgress(
            DownloadProgress(
              bytesReceived: received,
              totalBytes: totalBytes,
              bytesPerSecond: 0,
              chunksTotal: ranges.length,
              chunksCompleted: completed,
            ),
          ),
        );
        final now = DateTime.now();
        if (now.difference(lastPersist).inMilliseconds > 250) {
          lastPersist = now;
          unawaited(saveCounts());
        }
      }

      // Set when the server refuses one part for good: the link is dead for
      // the other parts too.
      var refused = false;
      Future<void> download(int i, RandomAccessFile workerFile) async {
        try {
          await ChunkWorker(
            client: client,
            url: request.url,
            range: ranges[i],
            file: workerFile,
            wholeFile: !supportsParts,
            headersBuilder: request.headersBuilder,
            maxRetries: request.maxRetriesPerChunk,
            stallTimeout: _stallTimeout,
            onReceived: (count) {
              receivedPerChunk[i] = count;
              reportProgress();
            },
            isPaused: isPaused,
            isCancelled: () => refused || isCancelled(),
          ).run(startFromByte: receivedPerChunk[i]);
        } on UnexpectedStatusException catch (e) {
          if (e.isFinal) refused = true;
          rethrow;
        }
      }

      final openFiles = <RandomAccessFile>[];
      try {
        for (var i = 0; i < ranges.length; i++) {
          openFiles.add(await file.open(mode: FileMode.append));
        }
        await Future.wait([for (var i = 0; i < ranges.length; i++) download(i, openFiles[i])]);
      } finally {
        for (final f in openFiles) {
          await f.close();
        }
        // Also after a failure: the next start continues from these counts.
        await saveCounts();
      }

      if (isCancelled()) throw const DownloadCancelled();

      if (isPaused()) {
        controller.add(_paused(totalBytes, receivedPerChunk));
        return;
      }

      if (request.expectedSha256 != null) {
        final actual = await ChecksumVerifier.sha256OfFile(file);
        if (actual != request.expectedSha256) {
          await store.delete(request.taskId);
          // It can never be used: free the space instead of keeping a full
          // copy until the next try overwrites it.
          await _deleteQuietly(file);
          controller.add(
            DownloadFailed(
              DownloadChecksumMismatch(
                expectedSha256: request.expectedSha256!,
                actualSha256: actual,
              ),
            ),
          );
          return;
        }
      }

      await store.delete(request.taskId);
      controller.add(DownloadCompleted(file.path));
    } catch (e, st) {
      // A cancel wins over the failure that came with it.
      if (isCancelled()) {
        try {
          await _deleteQuietly(await _fileOf(request));
          await store.delete(request.taskId);
        } catch (_) {}
        controller.add(const DownloadFailed(DownloadCancelled()));
      } else {
        controller.add(DownloadFailed(_mapError(e, st)));
      }
    } finally {
      client.close();
      await controller.close();
    }
  }

  static DownloadPaused _paused(int totalBytes, List<int> receivedPerChunk) => DownloadPaused(
        DownloadProgress(
          bytesReceived: receivedPerChunk.fold<int>(0, (a, b) => a + b),
          totalBytes: totalBytes,
          bytesPerSecond: 0,
          chunksTotal: receivedPerChunk.length,
          chunksCompleted: 0,
        ),
      );

  /// The failure for [e], without the download address: it can hold a
  /// signature. So there is no `cause`, and no `toString()` of the errors that
  /// add the address to it.
  static DownloadFailure _mapError(Object e, StackTrace st) {
    final network = switch (e) {
      http.ClientException(:final message) => message,
      HttpException(:final message) => message,
      // A redirect to an address that cannot be read.
      FormatException(:final message) => message,
      UnexpectedStatusException() || SocketException() || TimeoutException() || TlsException() => '$e',
      _ => null,
    };
    if (network != null) return DownloadNetworkFailure(withoutAddress(network));
    final text = '$e';
    // dart:io refuses another scheme, or no host, with "... in URI <address>".
    final clean = withoutAddress(text.replaceAll(RegExp(r'(?<= in URI )\S+'), '<address>'));
    return DownloadUnknownFailure(clean == text ? e : clean, st);
  }

  /// Best effort: a file that cannot be deleted is overwritten by the next try.
  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<File> _fileOf(DownloadRequest request) async =>
      File(request.destinationPath ?? await _defaultDestinationPath(request.taskId));

  Future<String> _defaultDestinationPath(String taskId) async {
    final dir = await getApplicationSupportDirectory();
    return '${dir.path}${Platform.pathSeparator}digit_downloader${Platform.pathSeparator}$taskId';
  }
}
