import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The border between Dart and the download service of Android: what goes
/// over it, and the names that both sides use.
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const methods = MethodChannel('com.egov.digit_downloader'), events = EventChannel('com.egov.digit_downloader/events');
  // Also run from the app folder.
  final folder = ['.', '../../packages/digit_downloader'].firstWhere((f) => File('$f/lib/digit_downloader.dart').existsSync());
  String kotlin(String name) =>
      File('$folder/android/src/main/kotlin/com/egov/digit_downloader/$name.kt').readAsStringSync();
  Set<String?> names(String pattern, String text) => {for (final m in RegExp(pattern).allMatches(text)) m[1]};

  test('Android gets the link, the checksum and the space rule, and its reports become states', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final calls = <MethodCall>[];
    late MockStreamHandlerEventSink phone;
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return call.method == 'ensureNotificationPermission' ? true : null;
    });
    messenger.setMockStreamHandler(events, MockStreamHandler.inline(onListen: (_, sink) => phone = sink));

    // The last report of each run, and the state that it must become.
    final ends = <(Map<String, Object?>, Matcher)>[
      ({'kind': 'completed', 'filePath': '/a.apk'}, isA<DownloadCompleted>().having((s) => s.filePath, 'file', '/a.apk')),
      for (final (report, reason) in <(Map<String, Object?>, Matcher)>[
        (
          {'failureKind': 'network', 'message': 'Unexpected status 403 for ranged request'},
          isA<DownloadNetworkFailure>().having((f) => f.message, 'text', 'Unexpected status 403 for ranged request'),
        ),
        (
          {'failureKind': 'checksumMismatch', 'expectedSha256': 'a', 'actualSha256': 'b'},
          isA<DownloadChecksumMismatch>().having((f) => '${f.expectedSha256} ${f.actualSha256}', 'sums', 'a b'),
        ),
        ({'failureKind': 'cancelled'}, isA<DownloadCancelled>()),
        (
          {'failureKind': 'insufficientStorage', 'neededBytes': 9, 'availableBytes': 5},
          isA<DownloadInsufficientStorage>().having((f) => '${f.neededBytes} ${f.availableBytes}', 'bytes', '9 5'),
        ),
      ])
        ({'kind': 'failed', ...report}, isA<DownloadFailed>().having((s) => s.reason, 'reason', reason)),
    ];
    for (final (i, (report, end)) in ends.indexed) {
      calls.clear();
      final states = <DownloadState>[];
      final run = DigitDownloader()
          .start(DownloadRequest(
            url: Uri.parse('https://storage.example.org/a.apk?sig=1'),
            taskId: 't$i',
            expectedSha256: 'abc',
            backgroundMode: BackgroundDownloadMode.systemManaged,
            freeSpaceRule: const FreeSpaceRule(fileCopies: 2, extraBytes: 100),
          ))
          .forEach(states.add);
      await pumpEventQueue();

      final sent = calls.singleWhere((c) => c.method == 'start').arguments as Map;
      expect([sent['taskId'], sent['url'], sent['expectedSha256'], sent['freeSpaceCopies'], sent['freeSpaceExtraBytes']],
          ['t$i', 'https://storage.example.org/a.apk?sig=1', 'abc', 2, 100]);
      expect(names(r'argument<.+?>\("(\w+)"\)', kotlin('DigitDownloaderPlugin')), sent.keys.toSet());

      phone.success({'taskId': 'other', 'kind': 'completed', 'filePath': '/x'});
      phone.success({'taskId': 't$i', 'kind': 'progress', 'bytesReceived': 5, 'totalBytes': 9});
      phone.success({'taskId': 't$i', 'kind': 'paused', 'bytesReceived': 6, 'totalBytes': 9});
      phone.success({'taskId': 't$i', ...report});
      await run.timeout(const Duration(seconds: 5));
      expect(states, [
        isA<DownloadStarting>(),
        isA<DownloadInProgress>().having((s) => s.progress.bytesReceived, 'bytes', 5),
        isA<DownloadPaused>().having((s) => s.progress.bytesReceived, 'bytes', 6),
        end,
      ]);
    }
  });

  test('the service reads what the plugin wrote for it, and Dart knows every report of the service', () {
    final service = kotlin('BackgroundDownloadService');
    final written = names(r'putExtra\(\s*"(\w+)"', service);
    expect(written, containsAll(['url', 'expectedSha256', 'freeSpaceCopies', 'freeSpaceExtraBytes']));
    expect(names(r'get\w+Extra\("(\w+)"', service), written);

    final bridge = File('$folder/lib/src/engine/native_background_bridge.dart').readAsStringSync();
    final known = names(r"case '(\w+)'", bridge);
    final reported = {...names(r'"kind" to "(\w+)"', service), ...names(r'"failureKind" to "(\w+)"', service)};
    expect(reported, containsAll(['completed', 'failed', 'progress', 'checksumMismatch', 'network']));
    expect(known, containsAll(reported));
  });
}
