import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../models/byte_range.dart';
import 'ranged_answer.dart';

/// Downloads one [ByteRange] and writes it into its own [RandomAccessFile]
/// handle at the correct offset.
///
/// Ranges never overlap between workers, so each worker owning its own file
/// handle is safe without additional locking.
class ChunkWorker {
  ChunkWorker({
    required this.client,
    required this.url,
    required this.range,
    required this.file,
    required this.wholeFile,
    required this.headersBuilder,
    required this.maxRetries,
    required this.onReceived,
    required this.isPaused,
    required this.isCancelled,
    this.stallTimeout = stallLimit,
  });

  final http.Client client;
  final Uri url;
  final ByteRange range;
  final RandomAccessFile file;

  /// False: a part, asked for with `Range`, that continues after its last
  /// byte. True: the server cannot send parts, so [range] is the whole file
  /// and every request starts again at byte 0.
  final bool wholeFile;

  final Future<Map<String, String>> Function()? headersBuilder;

  /// How many requests may fail without bringing the end closer, before the
  /// worker gives up.
  final int maxRetries;

  /// Called with the bytes of [range] that are in the file now: the count
  /// itself, not a difference. 0 when a whole file starts again.
  final void Function(int receivedInRange) onReceived;

  final bool Function() isPaused;
  final bool Function() isCancelled;

  /// The longest wait for an answer, and between two pieces of it. After that
  /// the connection counts as dropped.
  final Duration stallTimeout;

  /// The next byte to write, as an offset in the file. It moves only after a
  /// finished write, so a new request never counts a byte twice.
  late int _position;

  bool get _stopped => isPaused() || isCancelled();

  /// Resumes from [startFromByte] bytes already received *within this
  /// chunk* (i.e. an offset from [ByteRange.start], not an absolute file
  /// offset). Returns normally both on completion and on pause/cancel — the
  /// caller distinguishes those via [isPaused]/[isCancelled] afterwards.
  Future<void> run({required int startFromByte}) async {
    _position = range.start + startFromByte;
    var failures = 0;

    while (_position <= range.end) {
      if (_stopped) return;
      if (wholeFile && _position > 0) {
        _position = 0;
        onReceived(0);
      }
      final before = _position;
      try {
        await _fetch();
        if (_position <= range.end && !_stopped) {
          throw const HttpException('The connection ended before the last byte');
        }
      } on FileSystemException {
        // A full disk does not get better in a second.
        rethrow;
      } catch (e) {
        if (e is UnexpectedStatusException && e.isFinal) rethrow;
        // A part that moved on may drop as often as it likes. A whole file
        // starts again each time, so there every request counts.
        failures = !wholeFile && _position > before ? 0 : failures + 1;
        if (failures > maxRetries) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 300 * max(1, failures)));
      }
    }
  }

  /// One request, written to the file as far as it comes.
  Future<void> _fetch() async {
    final answer = await sendForBytes(
      client,
      url,
      await headersBuilder?.call(),
      wholeFile ? null : 'bytes=$_position-${range.end}',
      stallTimeout,
    );
    if (answer.statusCode != (wholeFile ? 200 : 206)) {
      await closeUnread(answer);
      throw UnexpectedStatusException(answer.statusCode);
    }
    if (!wholeFile && contentRange(answer.headers)?.start != _position) {
      await closeUnread(answer);
      throw const HttpException('The answer does not start at the byte that was asked for');
    }

    // Leaving this loop closes the connection.
    await for (final bytes in answer.stream.timeout(stallTimeout)) {
      final count = min(bytes.length, range.end + 1 - _position);
      await file.setPosition(_position);
      await file.writeFrom(bytes, 0, count);
      _position += count;
      onReceived(_position - range.start);
      if (_position > range.end || _stopped) return;
    }
  }
}
