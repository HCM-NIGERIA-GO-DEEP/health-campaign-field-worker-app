// QA 2026-12-11: "Installing 2.2.120" stuck at 90% for 5 minutes. Android
// had the whole APK and waited on its confirmation screen, which was not
// visible, and Android reports nothing then. These tests cover the way out:
// the waiting state, showing the screen again, and cancelling.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeDownloader implements downloads.Downloader {
  _FakeDownloader(this.apkPath);
  final String apkPath;

  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) =>
      Stream.fromIterable([downloads.DownloadCompleted(apkPath)]);

  @override
  Future<void> pause(String taskId) async {}

  @override
  Future<void> cancel(String taskId) async {}

  @override
  Future<bool> hasResumableDownload(String taskId) async => false;

  @override
  Future<bool> isComplete(downloads.DownloadRequest request) async => false;
}

/// Install events are pushed by the test through [events].
class _WaitingPlatform extends DigitInstallerPlatform {
  final events = StreamController<InstallProgressEvent>();
  final opened = <int>[];
  final abandoned = <int>[];
  bool openAnswer = true;
  Object? openThrows;
  Object? abandonThrows;
  bool listenerCancelled = false;

  _WaitingPlatform() {
    events.onCancel = () => listenerCancelled = true;
  }

  @override
  bool get supportsInstall => true;

  @override
  bool get supportsSignatureVerification => false;

  @override
  Future<bool> canRequestPackageInstalls() async => true;

  @override
  Stream<InstallProgressEvent> install({
    required String apkFilePath,
    required int sizeBytes,
    required bool silent,
    required bool reopenAfterInstall,
  }) => events.stream;

  @override
  Future<bool> openInstallConfirmation(int sessionId) async {
    opened.add(sessionId);
    if (openThrows != null) throw openThrows!;
    return openAnswer;
  }

  @override
  Future<void> abandonInstall(int sessionId) async {
    abandoned.add(sessionId);
    if (abandonThrows != null) throw abandonThrows!;
  }
}

final _manifest = UpdateManifest(
  version: '2.2.120',
  versionCode: 120,
  downloadUrl: Uri.parse('https://example.com/app.apk'),
  sha256: 'sha',
);

void main() {
  final originalPlatform = DigitInstallerPlatform.instance;
  late Directory tempDir;
  late String apkPath;
  late _WaitingPlatform platform;
  late DigitInstaller installer;
  late List<UpdateState> states;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('install_waiting_test');
    apkPath = '${tempDir.path}/update.apk';
    await File(apkPath).writeAsBytes([1, 2, 3, 4]);
    platform = _WaitingPlatform();
    DigitInstallerPlatform.instance = platform;
    installer = DigitInstaller(
      DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
      httpClient: MockClient((_) async => http.Response(jsonEncode(_manifest.toJson()), 200)),
      downloader: _FakeDownloader(apkPath),
    );
    states = [];
    installer.updates.listen(states.add);
    await installer.checkForUpdate(currentVersionCode: 113, currentVersion: '2.2.113');
    await installer.download();
    expect(states.last, isA<UpdateVerified>());
  });

  tearDown(() async {
    DigitInstallerPlatform.instance = originalPlatform;
    await tempDir.delete(recursive: true);
  });

  /// Starts [DigitInstaller.install]; true in the result once it returned.
  ({Future<void> future, bool Function() ended}) startInstall() {
    var ended = false;
    final future = installer.install().whenComplete(() => ended = true);
    return (future: future, ended: () => ended);
  }

  /// install() reads the file size from disk first (real I/O), so wait
  /// for the state rather than for a number of event-loop turns.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'state not reached in 5 s');
  }

  Future<void> waitingAfterCopy() async {
    platform.events
      ..add(const InstallProgress(0.5))
      ..add(const InstallWaitingForUser(7));
    await until(() => installer.waitingForInstallConfirmation);
  }

  test('Android waits for the user: Installing says so, keeps the fraction, and install() keeps waiting', () async {
    final run = startInstall();
    await waitingAfterCopy();

    final last = states.last as UpdateInstalling;
    expect(last.waitingForUser, isTrue);
    expect(last.fraction, 0.5);
    expect(installer.waitingForInstallConfirmation, isTrue);
    expect(run.ended(), isFalse);
  });

  test('plain progress is not "waiting"', () async {
    startInstall();
    platform.events.add(const InstallProgress(0.3));
    await until(() => states.last is UpdateInstalling);

    expect((states.last as UpdateInstalling).waitingForUser, isFalse);
    expect(installer.waitingForInstallConfirmation, isFalse);
  });

  test('Open install screen shows the screen of the waiting session, and the install keeps waiting', () async {
    final run = startInstall();
    await waitingAfterCopy();

    expect(await installer.openInstallConfirmation(), isTrue);

    expect(platform.opened, [7]);
    expect(platform.abandoned, isEmpty);
    expect((states.last as UpdateInstalling).waitingForUser, isTrue);
    expect(run.ended(), isFalse);
  });

  test('the user confirms: progress shows again, and success ends the install', () async {
    final run = startInstall();
    await waitingAfterCopy();

    platform.events.add(const InstallProgress(0.75));
    await pumpEventQueue();
    expect((states.last as UpdateInstalling).waitingForUser, isFalse);
    expect(installer.waitingForInstallConfirmation, isFalse);
    expect(await installer.openInstallConfirmation(), isFalse, reason: 'nothing waits any more');
    expect(platform.opened, isEmpty);

    platform.events.add(const InstallSucceeded());
    await platform.events.close();
    await run.future;
    expect(states.last, isA<UpdateInstalled>());
  });

  test('the session is gone (Android dropped it): the install ends with an error that can be retried', () async {
    final run = startInstall();
    await waitingAfterCopy();
    platform.openAnswer = false;

    expect(await installer.openInstallConfirmation(), isFalse);
    await run.future;

    expect(states.last, isA<UpdateFailed>());
    expect((states.last as UpdateFailed).reason, isA<InstallerError>());
    expect(platform.abandoned, [7]);
    expect(installer.waitingForInstallConfirmation, isFalse);
    expect(installer.lastFilePath, apkPath, reason: 'the verified file stays for the retry');
  });

  test('opening the screen throws: handled like a session that is gone, never thrown to the card', () async {
    final run = startInstall();
    await waitingAfterCopy();
    platform.openThrows = Exception('channel down');

    expect(await installer.openInstallConfirmation(), isFalse);
    await run.future;

    expect((states.last as UpdateFailed).reason, isA<InstallerError>());
  });

  test('Cancel install drops the session and goes back to Install now', () async {
    final run = startInstall();
    await waitingAfterCopy();

    await installer.cancelInstall();
    await run.future;

    expect(platform.abandoned, [7]);
    expect(platform.listenerCancelled, isTrue);
    final last = states.last as UpdateVerified;
    expect(last.filePath, apkPath);
    expect(last.manifest.version, '2.2.120');
    expect(installer.waitingForInstallConfirmation, isFalse);
  });

  test('Android reports "aborted" for the dropped session after Cancel: the card stays on Install now', () async {
    startInstall();
    await waitingAfterCopy();
    await installer.cancelInstall();
    final count = states.length;

    platform.events.add(const InstallFailed(nativeStatusCode: 2, userCancelled: true));
    await pumpEventQueue();

    expect(states.length, count);
    expect(states.last, isA<UpdateVerified>());
  });

  test('dropping the session fails (already gone): Cancel still goes back to Install now', () async {
    final run = startInstall();
    await waitingAfterCopy();
    platform.abandonThrows = Exception('no session');

    await installer.cancelInstall();
    await run.future;

    expect(states.last, isA<UpdateVerified>());
  });

  test('Cancel and Open do nothing when no install waits', () async {
    await installer.cancelInstall();
    expect(await installer.openInstallConfirmation(), isFalse);

    expect(platform.opened, isEmpty);
    expect(platform.abandoned, isEmpty);
    expect(states.last, isA<UpdateVerified>());
  });

  test('after Cancel a new install starts a new wait', () async {
    final first = startInstall();
    await waitingAfterCopy();
    await installer.cancelInstall();
    await first.future;

    // A new install gets a new event stream from Android.
    final second = _WaitingPlatform();
    DigitInstallerPlatform.instance = second;
    final run = startInstall();
    second.events.add(const InstallWaitingForUser(8));
    await until(() => installer.waitingForInstallConfirmation);

    expect((states.last as UpdateInstalling).waitingForUser, isTrue);
    expect(await installer.openInstallConfirmation(), isTrue);
    expect(second.opened, [8]);
    expect(run.ended(), isFalse);
  });
}
