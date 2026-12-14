// QA cases "Build signed with a different key" / "same or lower version
// code": when Android itself refuses the APK (PackageInstaller status
// INVALID 4, CONFLICT 5, INCOMPATIBLE 7), the card showed the raw Android
// text with a "Try again" that installed the same file again, forever.
// Such a refusal is final for this file: it reaches the host as an
// IdentityMismatch (installRefused) and the file is deleted.
import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDownloader implements downloads.Downloader {
  _FakeDownloader(this.states);
  final List<downloads.DownloadState> states;

  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) => Stream.fromIterable(states);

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
      Stream.fromIterable([const InstallProgress(0.4), result]);
}

final _manifest = UpdateManifest(
  version: '2.0.0',
  versionCode: 2,
  downloadUrl: Uri.parse('https://example.com/app.apk'),
  sha256: 'expected-sha',
);

void main() {
  group('installFailure', () {
    // Values from android-35 android.jar (javap -constants PackageInstaller).
    for (final (status, name) in [(4, 'INVALID'), (5, 'CONFLICT'), (7, 'INCOMPATIBLE')]) {
      test('status $status ($name) is a refusal that keeps the status and Android\'s text', () {
        final failure = installFailure(nativeStatusCode: status, message: 'INSTALL_FAILED_X: details');
        expect(failure, isA<IdentityMismatch>());
        failure as IdentityMismatch;
        expect(failure.field, IdentityField.installRefused);
        expect(failure.expected, '$status');
        expect(failure.actual, 'INSTALL_FAILED_X: details');
      });
    }

    test('a refusal without a message keeps an empty text', () {
      final failure = installFailure(nativeStatusCode: 5) as IdentityMismatch;
      expect(failure.actual, '');
    });

    for (final status in [1, 2, 8, null]) {
      test('status $status is not a refusal: Try again can still help', () {
        expect(installFailure(nativeStatusCode: status, message: 'm'), isA<InstallerError>());
      });
    }

    test('storage still wins over a refusal status when the text says the disk is full', () {
      expect(installFailure(nativeStatusCode: 4, message: 'write failed: ENOSPC'), isA<InsufficientStorage>());
    });
  });

  group('install', () {
    final originalPlatform = DigitInstallerPlatform.instance;
    late Directory dir;
    late File apk;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('android_install_refusal_test');
      apk = File('${dir.path}/update.apk')..writeAsBytesSync([1, 2, 3]);
    });
    tearDown(() async {
      DigitInstallerPlatform.instance = originalPlatform;
      await dir.delete(recursive: true);
    });

    Future<(DigitInstaller, List<UpdateState>)> installEndingWith(InstallProgressEvent result) async {
      DigitInstallerPlatform.instance = _InstallPlatform(result);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        downloader: _FakeDownloader([downloads.DownloadCompleted(apk.path)]),
      )..adopt(_manifest);
      final states = <UpdateState>[];
      installer.updates.listen(states.add);
      await installer.download();
      expect(states.last, isA<UpdateVerified>());
      // No pump: install() itself waits until a refused file is gone, so
      // the card never offers a file that is still being deleted.
      await installer.install();
      return (installer, states);
    }

    test('Android refusing another key: the file is deleted and cannot be installed again', () async {
      final (installer, states) = await installEndingWith(const InstallFailed(
        nativeStatusCode: 5,
        message: 'INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match',
        userCancelled: false,
      ));

      final reason = (states.last as UpdateFailed).reason as IdentityMismatch;
      expect(reason.field, IdentityField.installRefused);
      expect(apk.existsSync(), isFalse);
      expect(installer.lastFilePath, isNull);
    });

    test('an install error that is not a refusal keeps the verified file for Try again', () async {
      final (installer, states) = await installEndingWith(
        const InstallFailed(nativeStatusCode: 1, message: 'INSTALL_FAILED_INTERNAL_ERROR', userCancelled: false),
      );

      expect((states.last as UpdateFailed).reason, isA<InstallerError>());
      expect(apk.existsSync(), isTrue);
      expect(installer.lastFilePath, apk.path);
    });
  });
}
