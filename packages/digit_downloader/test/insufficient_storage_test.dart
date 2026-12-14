// QA case "Not enough storage for the download": the update must stop with
// a clear storage failure, not a lost-internet one.
import 'package:digit_downloader/digit_downloader.dart';
import 'package:digit_downloader/src/engine/native_background_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mb = 1024 * 1024;

  group('FreeSpaceRule.neededBytes', () {
    const rule = FreeSpaceRule(fileCopies: 2, extraBytes: 100 * mb);

    test('is copies x size + extra', () {
      expect(rule.neededBytes(totalBytes: 60 * mb), 220 * mb);
    });

    test('counts the bytes already downloaded', () {
      expect(rule.neededBytes(totalBytes: 60 * mb, bytesOnDisk: 40 * mb), 180 * mb);
    });

    test('is 0 when the size is not known, and never negative', () {
      expect(rule.neededBytes(totalBytes: 0), 0);
      expect(rule.neededBytes(totalBytes: -1), 0);
      expect(const FreeSpaceRule().neededBytes(totalBytes: 10, bytesOnDisk: 50), 0);
    });
  });

  group('native failed event', () {
    test('insufficientStorage is a storage failure with both amounts', () {
      final failure = NativeBackgroundBridge.failureFromEvent({
        'kind': 'failed',
        'failureKind': 'insufficientStorage',
        'neededBytes': 220 * mb,
        'availableBytes': 45 * mb,
      });
      expect(failure, isA<DownloadInsufficientStorage>());
      failure as DownloadInsufficientStorage;
      expect(failure.neededBytes, 220 * mb);
      expect(failure.availableBytes, 45 * mb);
    });

    test('insufficientStorage without amounts keeps them null', () {
      final failure = NativeBackgroundBridge.failureFromEvent({
        'kind': 'failed',
        'failureKind': 'insufficientStorage',
        'neededBytes': null,
        'availableBytes': 0,
      }) as DownloadInsufficientStorage;
      expect(failure.neededBytes, isNull);
      expect(failure.availableBytes, 0);
    });

    test('a network failure stays a network failure', () {
      expect(
        NativeBackgroundBridge.failureFromEvent({'kind': 'failed', 'failureKind': 'network', 'message': 'reset'}),
        isA<DownloadNetworkFailure>(),
      );
    });
  });
}
