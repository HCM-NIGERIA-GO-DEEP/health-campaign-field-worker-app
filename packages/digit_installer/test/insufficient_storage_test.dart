// QA case "Not enough storage for the download": the card showed "The
// internet connection was lost". A storage failure from the download or
// from Android's install must reach the host as InsufficientStorage.
import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDownloader implements downloads.Downloader {
  _FakeDownloader(this.states);
  final List<downloads.DownloadState> states;
  downloads.DownloadRequest? lastRequest;

  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) {
    lastRequest = request;
    return Stream.fromIterable(states);
  }

  @override
  Future<void> pause(String taskId) async {}

  @override
  Future<void> cancel(String taskId) async {}

  @override
  Future<bool> hasResumableDownload(String taskId) async => false;

  @override
  Future<bool> isComplete(downloads.DownloadRequest request) async => false;
}

/// Android ends every install with [result].
class _InstallPlatform extends DigitInstallerPlatform {
  _InstallPlatform(this.result);
  final InstallProgressEvent result;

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
  }) =>
      Stream.value(result);
}

final _manifest = UpdateManifest(
  version: '2.0.0',
  versionCode: 2,
  downloadUrl: Uri.parse('https://example.com/app.apk'),
  sha256: 'expected-sha',
);

DigitInstaller _installer(_FakeDownloader downloader, {DigitInstallerConfig? config}) =>
    DigitInstaller(
      config ?? DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
      downloader: downloader,
    )..adopt(_manifest);

void main() {
  const mb = 1024 * 1024;

  group('download', () {
    test('asks for 2 APK copies + 100 MB free by default', () async {
      final downloader = _FakeDownloader(const []);
      await _installer(downloader).download();

      final rule = downloader.lastRequest!.freeSpaceRule!;
      expect(rule.fileCopies, 2);
      expect(rule.extraBytes, 100 * mb);
    });

    test('a host can turn the check off', () async {
      final downloader = _FakeDownloader(const []);
      await _installer(
        downloader,
        config: DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/m.json'), freeSpaceRule: null),
      ).download();

      expect(downloader.lastRequest!.freeSpaceRule, isNull);
    });

    test('a storage failure is InsufficientStorage with the amounts, not a NetworkFailure', () async {
      final installer = _installer(_FakeDownloader(const [
        downloads.DownloadStarting(),
        downloads.DownloadFailed(downloads.DownloadInsufficientStorage(neededBytes: 220 * mb, availableBytes: 45 * mb)),
      ]));
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.download();

      final reason = (states.last as UpdateFailed).reason;
      expect(reason, isA<InsufficientStorage>());
      reason as InsufficientStorage;
      expect(reason.neededBytes, 220 * mb);
      expect(reason.availableBytes, 45 * mb);
    });
  });

  group('install', () {
    final originalPlatform = DigitInstallerPlatform.instance;
    late Directory dir;

    setUp(() async => dir = await Directory.systemTemp.createTemp('insufficient_storage_test'));
    tearDown(() async {
      DigitInstallerPlatform.instance = originalPlatform;
      await dir.delete(recursive: true);
    });

    Future<List<UpdateState>> installEndingWith(InstallProgressEvent result) async {
      final apk = File('${dir.path}/update.apk')..writeAsBytesSync([1, 2, 3]);
      DigitInstallerPlatform.instance = _InstallPlatform(result);
      final installer = _installer(_FakeDownloader([downloads.DownloadCompleted(apk.path)]));
      final states = <UpdateState>[];
      installer.updates.listen(states.add);
      await installer.download();
      expect(states.last, isA<UpdateVerified>());
      await installer.install();
      return states;
    }

    test('Android refusing for storage ends in InsufficientStorage, and the verified file stays', () async {
      final states = await installEndingWith(
        const InstallFailed(nativeStatusCode: 6, message: 'INSTALL_FAILED_INSUFFICIENT_STORAGE', userCancelled: false),
      );
      expect((states.last as UpdateFailed).reason, isA<InsufficientStorage>());
      // Try again installs this file once space is free: no new download.
      expect(File('${dir.path}/update.apk').existsSync(), isTrue);
    });

    test('another install error still shows its own text', () async {
      final states = await installEndingWith(
        const InstallFailed(nativeStatusCode: 1, message: 'INSTALL_FAILED_INTERNAL_ERROR', userCancelled: false),
      );
      expect(((states.last as UpdateFailed).reason as InstallerError).message, 'INSTALL_FAILED_INTERNAL_ERROR');
    });
  });

  group('installFailure', () {
    test("Android's STATUS_FAILURE_STORAGE (6) is InsufficientStorage", () {
      expect(installFailure(nativeStatusCode: 6, message: 'INSTALL_FAILED_INSUFFICIENT_STORAGE'),
          isA<InsufficientStorage>());
      expect(installFailure(nativeStatusCode: 6), isA<InsufficientStorage>());
    });

    test('a full disk while the APK is copied into the session is InsufficientStorage', () {
      expect(
        installFailure(
          message: 'PlatformException(session_error, write failed: ENOSPC (No space left on device), null, null)',
        ),
        isA<InsufficientStorage>(),
      );
      // Either wording alone is enough.
      expect(installFailure(message: 'write failed: ENOSPC'), isA<InsufficientStorage>());
      expect(installFailure(message: 'No space left on device'), isA<InsufficientStorage>());
    });

    test('other install failures stay InstallerError with their code and text', () {
      // Status 4, 5 and 7 are refusals (android_install_refusal_test).
      final failure = installFailure(nativeStatusCode: 1, message: 'INSTALL_FAILED_INTERNAL_ERROR');
      expect(failure, isA<InstallerError>());
      failure as InstallerError;
      expect(failure.nativeStatusCode, 1);
      expect(failure.message, 'INSTALL_FAILED_INTERNAL_ERROR');
      expect((installFailure(nativeStatusCode: 1) as InstallerError).message, 'Install failed');
    });
  });
}
