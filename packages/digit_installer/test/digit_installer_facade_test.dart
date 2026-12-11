import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';

class _FakeDownloader implements downloads.Downloader {
  _FakeDownloader(this.states);
  final List<downloads.DownloadState> states;
  String? lastPausedTaskId;
  String? lastCancelledTaskId;

  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) => Stream.fromIterable(states);

  @override
  Future<void> pause(String taskId) async => lastPausedTaskId = taskId;

  @override
  Future<void> cancel(String taskId) async => lastCancelledTaskId = taskId;

  @override
  Future<bool> hasResumableDownload(String taskId) async => false;

  @override
  Future<bool> isComplete(downloads.DownloadRequest request) async => false;
}

class _FakePlatform extends DigitInstallerPlatform {
  _FakePlatform({
    this.installSupported = true,
    this.signatureVerificationSupported = true,
    this.apkSigningCertSha256,
    this.canRequestInstalls = true,
    this.installEvents = const [],
    this.apkIdentity = _sameApp,
    this.installedIdentity = _installedApp,
  });

  final bool installSupported;
  final bool signatureVerificationSupported;
  final String? apkSigningCertSha256;
  final bool canRequestInstalls;
  final List<InstallProgressEvent> installEvents;
  final PackageIdentity? apkIdentity;
  final PackageIdentity? installedIdentity;

  @override
  bool get supportsInstall => installSupported;

  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) async =>
      apkFilePath == null ? installedIdentity : apkIdentity;

  @override
  bool get supportsSignatureVerification => signatureVerificationSupported;

  @override
  Future<String?> getApkSigningCertSha256(String apkFilePath) async => apkSigningCertSha256;

  @override
  Future<bool> canRequestPackageInstalls() async => canRequestInstalls;

  @override
  Stream<InstallProgressEvent> install({
    required String apkFilePath,
    required int sizeBytes,
    required bool silent,
    required bool reopenAfterInstall,
  }) => Stream.fromIterable(installEvents);
}

// The installed app, and an APK of the same app at the manifest's version.
const _installedApp = PackageIdentity(packageName: 'org.egov.app', versionCode: 1, signingCertSha256: 'key-a');
const _sameApp = PackageIdentity(packageName: 'org.egov.app', versionCode: 2, signingCertSha256: 'key-a');

UpdateManifest _manifest({String? signingCertSha256}) => UpdateManifest(
  version: '2.0.0',
  versionCode: 2,
  downloadUrl: Uri.parse('https://example.com/app.apk'),
  sha256: 'expected-sha',
  signingCertSha256: signingCertSha256,
);

http.Client _manifestClient(Map<String, dynamic> json, {int statusCode = 200}) {
  return MockClient((request) async => http.Response(jsonEncode(json), statusCode));
}

void main() {
  final originalPlatform = DigitInstallerPlatform.instance;
  tearDown(() => DigitInstallerPlatform.instance = originalPlatform);

  // install() reads the verified file's size from disk (as the real
  // PackageInstaller session needs to), so tests that reach install() need a
  // real file on disk, not just a fake path string.
  late Directory tempDir;
  late String tempApkPath;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('digit_installer_facade_test');
    tempApkPath = '${tempDir.path}/update.apk';
  });

  // A refused APK is deleted, so each test gets its own file.
  setUp(() => File(tempApkPath).writeAsBytes([1, 2, 3, 4]));

  tearDownAll(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('checkForUpdate', () {
    test('emits Checking then Available when versionCode is newer', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(_manifest().toJson()),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');

      expect(states[0], isA<UpdateChecking>());
      expect(states[1], isA<UpdateAvailable>());
      expect((states[1] as UpdateAvailable).manifest.versionCode, 2);
    });

    test('emits UpToDate when the manifest versionCode is not newer', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(_manifest().toJson()),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 5, currentVersion: '5.0.0');

      expect(states.last, isA<UpdateUpToDate>());
    });

    test('emits ManifestParseFailure for invalid JSON', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: MockClient((request) async => http.Response('not json', 200)),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<ManifestParseFailure>());
    });

    test('emits NetworkFailure for a non-200 response', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(_manifest().toJson(), statusCode: 500),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<NetworkFailure>());
    });
  });

  group('fetchLatest', () {
    test('says what is offered without emitting or choosing it for download', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(_manifest().toJson()),
        downloader: _FakeDownloader(const []),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      final result = await installer.fetchLatest(currentVersionCode: 1, currentVersion: '1.0.0');

      expect((result as UpdateAvailable).manifest.versionCode, 2);
      expect(states, isEmpty);
      expect(installer.lastManifest, isNull);
      await installer.download();
      expect(((states.single as UpdateFailed).reason as UnknownFailure).error.toString(),
          contains('before an update was available'));
    });

    test('a server that does not answer in time is a NetworkFailure without a status code', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          checkTimeout: const Duration(milliseconds: 50),
        ),
        httpClient: MockClient((request) => Completer<http.Response>().future),
      );

      final result = await installer.fetchLatest(currentVersionCode: 1, currentVersion: '1.0.0');

      final reason = (result as UpdateFailed).reason;
      expect(reason, isA<NetworkFailure>());
      expect((reason as NetworkFailure).statusCode, isNull);
    });

    test('checkForUpdate gives up after the timeout too', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          checkTimeout: const Duration(milliseconds: 50),
        ),
        httpClient: MockClient((request) => Completer<http.Response>().future),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');

      expect(states.first, isA<UpdateChecking>());
      expect((states.last as UpdateFailed).reason, isA<NetworkFailure>());
    });
  });

  group('download + verify', () {
    test('maps Completed to Verified when no signing cert is pinned', () async {
      DigitInstallerPlatform.instance = _FakePlatform();
      final manifest = _manifest();
      final downloader = _FakeDownloader([
        const downloads.DownloadInProgress(
          downloads.DownloadProgress(bytesReceived: 50, totalBytes: 100, bytesPerSecond: 0, chunksTotal: 1, chunksCompleted: 0),
        ),
        downloads.DownloadCompleted(tempApkPath),
      ]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();

      expect(states.whereType<UpdateDownloading>(), isNotEmpty);
      expect(states.last, isA<UpdateVerified>());
      expect((states.last as UpdateVerified).filePath, tempApkPath);
    });

    test('skips signature verification on platforms that do not support it', () async {
      // e.g. desktop: signatureVerificationSupported is false, so a pinned
      // signingCertSha256 must not block verification even though
      // apkSigningCertSha256 (never called) would mismatch.
      DigitInstallerPlatform.instance = _FakePlatform(
        signatureVerificationSupported: false,
        apkSigningCertSha256: 'wrong-cert',
      );
      final manifest = _manifest(signingCertSha256: 'expected-cert');
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();

      expect(states.last, isA<UpdateVerified>());
    });

    test('verifies signing cert and fails on mismatch', () async {
      DigitInstallerPlatform.instance = _FakePlatform(apkSigningCertSha256: 'wrong-cert');
      final manifest = _manifest(signingCertSha256: 'expected-cert');
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<SignatureMismatch>());
    });

    test('passes when signing cert matches', () async {
      DigitInstallerPlatform.instance = _FakePlatform(apkSigningCertSha256: 'expected-cert');
      final manifest = _manifest(signingCertSha256: 'expected-cert');
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();

      expect(states.last, isA<UpdateVerified>());
    });

    test('maps DownloadFailed(ChecksumMismatch) through to UpdateFailed(ChecksumMismatch)', () async {
      final manifest = _manifest();
      final downloader = _FakeDownloader(const [
        downloads.DownloadFailed(
          downloads.DownloadChecksumMismatch(expectedSha256: 'a', actualSha256: 'b'),
        ),
      ]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<ChecksumMismatch>());
    });

    test('emits UpdatePaused when the downloader reports Paused', () async {
      final manifest = _manifest();
      final downloader = _FakeDownloader(const [
        downloads.DownloadPaused(
          downloads.DownloadProgress(bytesReceived: 20, totalBytes: 100, bytesPerSecond: 0, chunksTotal: 1, chunksCompleted: 0),
        ),
      ]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();

      expect(states.last, isA<UpdatePaused>());
    });

    test('pauseDownload/cancelDownload forward the correct taskId to the downloader', () async {
      final manifest = _manifest();
      final downloader = _FakeDownloader(const []);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.pauseDownload();
      await installer.cancelDownload();

      final expectedTaskId = 'digit_installer.${manifest.versionCode}.${manifest.sha256}';
      expect(downloader.lastPausedTaskId, expectedTaskId);
      expect(downloader.lastCancelledTaskId, expectedTaskId);
    });
  });

  group('server and tenant check (manifest)', () {
    Future<List<UpdateState>> check(Map<String, dynamic> json, {String? baseUrl, String? tenantId}) async {
      final installer = DigitInstaller(
        DigitInstallerConfig(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          expectedBaseUrl: baseUrl,
          expectedTenantId: tenantId,
        ),
        httpClient: _manifestClient(json),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);
      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      expect(installer.lastManifest != null, states.last is UpdateAvailable,
          reason: 'a refused manifest must not be kept for download()');
      return states;
    }

    Map<String, dynamic> withTarget(String? baseUrl, String? tenantId) => {
          ..._manifest().toJson(),
          if (baseUrl != null) 'baseUrl': baseUrl,
          if (tenantId != null) 'tenantId': tenantId,
        };

    IdentityMismatch? mismatchOf(List<UpdateState> states) {
      final last = states.last;
      return last is UpdateFailed && last.reason is IdentityMismatch ? last.reason as IdentityMismatch : null;
    }

    test('offers the update when server and tenant match', () async {
      final states = await check(withTarget('https://uat.example.org/', 'ng'),
          baseUrl: 'https://uat.example.org/', tenantId: 'ng');
      expect(states.last, isA<UpdateAvailable>());
    });

    test('ignores a trailing slash, spaces and letter case in the server', () async {
      final states = await check(withTarget(' HTTPS://UAT.example.org ', 'ng'),
          baseUrl: 'https://uat.example.org//', tenantId: 'ng');
      expect(states.last, isA<UpdateAvailable>());
    });

    test('refuses a manifest for another server', () async {
      final states = await check(withTarget('https://prod.example.org/', 'ng'),
          baseUrl: 'https://uat.example.org/', tenantId: 'ng');
      expect(mismatchOf(states)?.field, IdentityField.baseUrl);
    });

    test('refuses a manifest for another tenant', () async {
      final states = await check(withTarget('https://uat.example.org/', 'sl'),
          baseUrl: 'https://uat.example.org/', tenantId: 'ng');
      expect(mismatchOf(states)?.field, IdentityField.tenantId);
    });

    test('refuses a manifest without a server when the app expects one', () async {
      final states = await check(withTarget(null, 'ng'), baseUrl: 'https://uat.example.org/', tenantId: 'ng');
      expect(mismatchOf(states)?.field, IdentityField.baseUrl);
      expect(mismatchOf(states)?.actual, '');
    });

    test('refuses a manifest without a tenant when the app expects one', () async {
      final states = await check(withTarget('https://uat.example.org/', null),
          baseUrl: 'https://uat.example.org/', tenantId: 'ng');
      expect(mismatchOf(states)?.field, IdentityField.tenantId);
    });

    // Before the first release from the new script, the live manifest names
    // no server; an up-to-date phone must not be told it was refused.
    test('a manifest that is not newer reads as up to date, whatever server it names', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          expectedBaseUrl: 'https://uat.example.org',
        ),
        httpClient: _manifestClient(withTarget('https://prod.example.org', null)),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);
      await installer.checkForUpdate(currentVersionCode: 9, currentVersion: '9.0.0');
      expect(states.last, isA<UpdateUpToDate>());
      expect(installer.lastManifest, isNull, reason: 'only an accepted manifest can be downloaded');
    });

    test('a missing release is a NetworkFailure that carries the 404', () async {
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: MockClient((request) async => http.Response('Not Found', 404)),
      );
      final failures = <UpdateState>[];
      installer.updates.listen(failures.add);
      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      expect(((failures.last as UpdateFailed).reason as NetworkFailure).statusCode, 404);
    });

    test('does not check when the app sets no expected values', () async {
      final states = await check(withTarget(null, null));
      expect(states.last, isA<UpdateAvailable>());
    });
  });

  group('APK identity check (after download)', () {
    Future<(List<UpdateState>, DigitInstaller)> downloadWith({
      PackageIdentity? apk = _sameApp,
      PackageIdentity? installed = _installedApp,
      String? baseUrl,
      String? tenantId,
    }) async {
      DigitInstallerPlatform.instance = _FakePlatform(apkIdentity: apk, installedIdentity: installed);
      final installer = DigitInstaller(
        DigitInstallerConfig(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          expectedBaseUrl: baseUrl,
          expectedTenantId: tenantId,
        ),
        // The manifest always claims the expected server, so these tests reach the APK check.
        httpClient: _manifestClient({
          ..._manifest().toJson(),
          if (baseUrl != null) 'baseUrl': baseUrl,
          if (tenantId != null) 'tenantId': tenantId,
        }),
        downloader: _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);
      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();
      return (states, installer);
    }

    Future<void> expectRefused(
      IdentityField field, {
      PackageIdentity? apk = _sameApp,
      PackageIdentity? installed = _installedApp,
      String? baseUrl,
      String? tenantId,
    }) async {
      final (states, installer) =
          await downloadWith(apk: apk, installed: installed, baseUrl: baseUrl, tenantId: tenantId);
      final last = states.last;
      expect(last, isA<UpdateFailed>());
      final reason = (last as UpdateFailed).reason;
      expect(reason, isA<IdentityMismatch>());
      expect((reason as IdentityMismatch).field, field);
      expect(File(tempApkPath).existsSync(), isFalse, reason: 'a refused APK is deleted');
      expect(installer.lastFilePath, isNull, reason: 'a refused APK cannot be installed');

      // install() after a refusal installs nothing.
      await installer.install();
      final after = (states.last as UpdateFailed).reason;
      expect(after, isA<UnknownFailure>());
      expect((after as UnknownFailure).error.toString(), contains('before an update was verified'));
    }

    test('accepts an APK of the same app, same key, at the manifest version', () async {
      final (states, installer) = await downloadWith();
      expect(states.last, isA<UpdateVerified>());
      expect(installer.lastFilePath, tempApkPath);
    });

    test('refuses an APK of another app', () => expectRefused(IdentityField.packageName,
        apk: const PackageIdentity(packageName: 'org.other.app', versionCode: 2, signingCertSha256: 'key-a')));

    test('refuses an APK signed with another key', () => expectRefused(IdentityField.signingCert,
        apk: const PackageIdentity(packageName: 'org.egov.app', versionCode: 2, signingCertSha256: 'key-b')));

    test('refuses an APK whose version is not the manifest version', () => expectRefused(IdentityField.versionCode,
        apk: const PackageIdentity(packageName: 'org.egov.app', versionCode: 3, signingCertSha256: 'key-a')));

    test('refuses an APK Android cannot read', () => expectRefused(IdentityField.packageName, apk: null));

    test('refuses when the installed app cannot be read',
        () => expectRefused(IdentityField.packageName, installed: null));

    // Android 9 may return no signer for a downloaded APK; Android still
    // refuses an update signed with another key at install time.
    test('leaves the key check to Android when it shows no signer for the APK', () async {
      final (states, _) = await downloadWith(
          apk: const PackageIdentity(packageName: 'org.egov.app', versionCode: 2, signingCertSha256: null));
      expect(states.last, isA<UpdateVerified>());
    });

    test('leaves the key check to Android when it shows no signer for the installed app', () async {
      final (states, _) = await downloadWith(
          installed: const PackageIdentity(packageName: 'org.egov.app', versionCode: 1, signingCertSha256: null));
      expect(states.last, isA<UpdateVerified>());
    });

    const uatApk = PackageIdentity(
      packageName: 'org.egov.app',
      versionCode: 2,
      signingCertSha256: 'key-a',
      env: {'BASE_URL': 'https://uat.example.org/', 'TENANT_ID': 'ng'},
    );

    test('accepts an APK whose own .env names this server and tenant', () async {
      final (states, _) = await downloadWith(apk: uatApk, baseUrl: 'https://uat.example.org', tenantId: 'ng');
      expect(states.last, isA<UpdateVerified>());
    });

    // The manifest can claim anything; the APK's .env is what the app will use.
    test("refuses an APK whose own .env names another server, whatever the manifest says",
        () => expectRefused(IdentityField.baseUrl,
            apk: uatApk, baseUrl: 'https://prod.example.org', tenantId: 'ng'));

    test("refuses an APK whose own .env names another tenant",
        () => expectRefused(IdentityField.tenantId,
            apk: uatApk, baseUrl: 'https://uat.example.org', tenantId: 'sl'));

    test('refuses an APK without a .env when the app expects a server',
        () => expectRefused(IdentityField.baseUrl, apk: _sameApp, baseUrl: 'https://uat.example.org'));

    test('a native error while reading the APK fails the update and keeps the file', () async {
      DigitInstallerPlatform.instance = _ThrowingIdentityPlatform();
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(_manifest().toJson()),
        downloader: _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]),
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);
      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();
      expect((states.last as UpdateFailed).reason, isA<UnknownFailure>());
      expect(installer.lastFilePath, isNull);
      expect(File(tempApkPath).existsSync(), isTrue, reason: 'not a refusal, so the next try can reuse it');
    });

    test('a new download forgets the file verified for the previous one', () async {
      final (_, installer) = await downloadWith();
      expect(installer.lastFilePath, tempApkPath);
      DigitInstallerPlatform.instance = _FakePlatform(
          apkIdentity: const PackageIdentity(packageName: 'org.other.app', versionCode: 2, signingCertSha256: 'key-a'));
      await installer.download();
      expect(installer.lastFilePath, isNull);
    });

    test('a check that finds another release forgets the verified file, so install() cannot use it', () async {
      final (states, installer) = await downloadWith();
      expect(installer.lastFilePath, tempApkPath);
      installer.adopt(UpdateManifest(
        version: '3.0.0',
        versionCode: 3,
        downloadUrl: Uri.parse('https://example.com/app3.apk'),
        sha256: 'other-sha',
      ));
      expect(installer.lastFilePath, isNull);
      await installer.install();
      expect(((states.last as UpdateFailed).reason as UnknownFailure).error.toString(),
          contains('before an update was verified'));
    });

    test('adopting the same release keeps the verified file', () async {
      final (_, installer) = await downloadWith();
      installer.adopt(_manifest());
      expect(installer.lastFilePath, tempApkPath);
    });

    test('install() reports a verified file that disappeared instead of throwing', () async {
      final (states, installer) = await downloadWith();
      await File(tempApkPath).delete();
      await installer.install();
      expect((states.last as UpdateFailed).reason, isA<UnknownFailure>());
      expect(installer.lastFilePath, isNull);
    });
  });

  group('install', () {
    test('emits Installing then Installed on success', () async {
      DigitInstallerPlatform.instance = _FakePlatform(
        installEvents: const [InstallProgress(0.5), InstallSucceeded()],
      );
      final manifest = _manifest();
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();
      await installer.install();

      expect(states.any((s) => s is UpdateInstalling), isTrue);
      expect(states.last, isA<UpdateInstalled>());
      expect((states.last as UpdateInstalled).installedVersion, manifest.version);
    });

    test('maps a cancelled install to UserCancelled', () async {
      DigitInstallerPlatform.instance = _FakePlatform(
        installEvents: const [InstallFailed(nativeStatusCode: 2, userCancelled: true)],
      );
      final manifest = _manifest();
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();
      await installer.install();

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<UserCancelled>());
    });

    test('emits UnsupportedPlatform when the platform does not support install', () async {
      DigitInstallerPlatform.instance = _FakePlatform(installSupported: false);
      final manifest = _manifest();
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();
      await installer.install();

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<UnsupportedPlatform>());
    });

    test('emits InstallUnknownAppsNotPermitted when permission is not granted', () async {
      DigitInstallerPlatform.instance = _FakePlatform(canRequestInstalls: false);
      final manifest = _manifest();
      final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
      final installer = DigitInstaller(
        DigitInstallerConfig(manifestUrl: Uri.parse('https://example.com/manifest.json')),
        httpClient: _manifestClient(manifest.toJson()),
        downloader: downloader,
      );
      final states = <UpdateState>[];
      installer.updates.listen(states.add);

      await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
      await installer.download();
      await installer.install();

      expect(states.last, isA<UpdateFailed>());
      expect((states.last as UpdateFailed).reason, isA<InstallUnknownAppsNotPermitted>());
    });

    test(
      'silentDeviceOwner mode falls back to non-silent install when not eligible',
      () async {
        final receivedSilentArgs = <bool>[];
        DigitInstallerPlatform.instance = _RecordingInstallPlatform(
          silentEligibility: const SilentInstallNotDeviceOwner(),
          onInstall: receivedSilentArgs.add,
        );
        final manifest = _manifest();
        final downloader = _FakeDownloader([downloads.DownloadCompleted(tempApkPath)]);
        final installer = DigitInstaller(
          DigitInstallerConfig(
            manifestUrl: Uri.parse('https://example.com/manifest.json'),
            installMode: InstallMode.silentDeviceOwner,
          ),
          httpClient: _manifestClient(manifest.toJson()),
          downloader: downloader,
        );

        await installer.checkForUpdate(currentVersionCode: 1, currentVersion: '1.0.0');
        await installer.download();
        await installer.install();

        expect(receivedSilentArgs, [false]);
      },
    );
  });
}

class _RecordingInstallPlatform extends DigitInstallerPlatform {
  _RecordingInstallPlatform({required this.silentEligibility, required this.onInstall});
  final SilentInstallEligibility silentEligibility;
  final void Function(bool silent) onInstall;

  @override
  bool get supportsInstall => true;

  @override
  Future<bool> canRequestPackageInstalls() async => true;

  @override
  Future<SilentInstallEligibility> checkSilentInstallEligibility() async => silentEligibility;

  @override
  Stream<InstallProgressEvent> install({
    required String apkFilePath,
    required int sizeBytes,
    required bool silent,
    required bool reopenAfterInstall,
  }) {
    onInstall(silent);
    return Stream.fromIterable(const [InstallSucceeded()]);
  }
}

class _ThrowingIdentityPlatform extends DigitInstallerPlatform {
  @override
  bool get supportsSignatureVerification => true;

  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) async => throw Exception('identity_error');
}
