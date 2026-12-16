// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/app_update_controller.dart';
import 'package:health_campaign_field_worker_app/installer/installer_card.dart';
import 'package:health_campaign_field_worker_app/installer/update_decisions.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Installed build 113; the server and tenant every manifest names.
const _repo = 'owner/hcm-update-test';
const _server = 'https://uat.example.org/';
const _tenant = 'ba';

UpdateManifest _release(int versionCode, [String sha = 'sha']) => UpdateManifest(
      version: '2.2.$versionCode',
      versionCode: versionCode,
      downloadUrl: Uri.parse('https://example.com/$versionCode.apk'),
      sha256: '$sha-$versionCode',
      baseUrl: _server,
      tenantId: _tenant,
    );

/// What the release server answers next.
sealed class _Answer {}

class _Offers extends _Answer {
  _Offers(this.manifest);
  final UpdateManifest manifest;
}

class _Status extends _Answer {
  _Status(this.code);
  final int code;
}

class _Drops extends _Answer {}

/// The server answers only when [reply] completes.
class _Waits extends _Answer {
  final reply = Completer<_Answer>();
}

/// A downloader whose next [start] replays [nextStates]; [completeTaskIds]
/// are files already downloaded on the phone.
class _FakeDownloader implements downloads.Downloader {
  _FakeDownloader(this.apkPath);
  final String apkPath;
  final started = <String>[];
  final completeTaskIds = <String>{};
  List<downloads.DownloadState>? nextStates;

  /// Streams for the next starts, in order, before [nextStates].
  final queued = <Stream<downloads.DownloadState>>[];

  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) {
    started.add(request.taskId);
    if (queued.isNotEmpty) return queued.removeAt(0);
    return Stream.fromIterable(
      nextStates ?? [downloads.DownloadCompleted(apkPath)],
    );
  }

  @override
  Future<bool> isComplete(downloads.DownloadRequest request) async =>
      completeTaskIds.contains(request.taskId);

  @override
  Future<void> pause(String taskId) async {}

  @override
  Future<void> cancel(String taskId) async {}

  @override
  Future<bool> hasResumableDownload(String taskId) async => false;
}

class _FakePlatform extends DigitInstallerPlatform {
  /// The APK identity read after download; null skips the check.
  PackageIdentity? apkIdentity;
  int installs = 0;

  /// When set, installs report these events instead of succeeding at once
  /// (Android waiting on its confirmation screen).
  StreamController<InstallProgressEvent>? installEvents;
  final opened = <int>[];
  final abandoned = <int>[];
  bool openAnswer = true;

  @override
  bool get supportsInstall => true;

  @override
  bool get supportsSignatureVerification => apkIdentity != null;

  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) async =>
      apkFilePath == null
          ? const PackageIdentity(packageName: 'com.digit.hcm', versionCode: 113, signingCertSha256: null)
          : apkIdentity;

  /// "Install unknown apps" for this app.
  bool installPermitted = true;

  @override
  Future<bool> canRequestPackageInstalls() async => installPermitted;

  @override
  Stream<InstallProgressEvent> install({
    required String apkFilePath,
    required int sizeBytes,
    required bool silent,
    required bool reopenAfterInstall,
  }) {
    installs++;
    return installEvents?.stream ??
        Stream.fromIterable(const [InstallSucceeded()]);
  }

  @override
  Future<bool> openInstallConfirmation(int sessionId) async {
    opened.add(sessionId);
    return openAnswer;
  }

  @override
  Future<void> abandonInstall(int sessionId) async => abandoned.add(sessionId);
}

void main() {
  late Directory tempDir;
  late String apkPath;
  late _FakePlatform platform;
  late _FakeDownloader downloader;
  late bool connected;
  late _Answer answer;
  late int requests;
  late StreamController<bool> connectivity;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('app_update_controller_test');
    apkPath = '${tempDir.path}/update.apk';
  });

  tearDownAll(() => tempDir.delete(recursive: true));

  setUp(() async {
    await File(apkPath).writeAsBytes([1, 2, 3]);
    SharedPreferences.setMockInitialValues({});
    platform = _FakePlatform();
    DigitInstallerPlatform.instance = platform;
    downloader = _FakeDownloader(apkPath);
    connected = true;
    answer = _Offers(_release(116));
    requests = 0;
    connectivity = StreamController<bool>.broadcast();
  });

  Future<AppUpdateController> controller() async {
    final client = MockClient((request) async {
      requests++;
      var next = answer;
      if (next is _Waits) next = await next.reply.future;
      return switch (next) {
        _Offers(:final manifest) => http.Response(jsonEncode(manifest.toJson()), 200),
        _Status(:final code) => http.Response('', code),
        _Drops() || _Waits() => throw const SocketException('Network is unreachable'),
      };
    });
    final c = AppUpdateController.test(
      installer: DigitInstaller(
        DigitInstallerConfig(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          expectedBaseUrl: _server,
          expectedTenantId: _tenant,
        ),
        httpClient: client,
        downloader: downloader,
      ),
      packageInfo: PackageInfo(
        appName: 'HCM',
        packageName: 'com.digit.hcm',
        version: '2.2.113',
        buildNumber: '113',
      ),
      isConnected: () async => connected,
      repo: _repo,
      expectedBaseUrl: _server,
      expectedTenantId: _tenant,
      connectivityChanges: () => connectivity.stream,
      resumeDelays: const [Duration.zero],
    );
    await c.start();
    return c;
  }

  Future<void> saveUpdate(UpdateManifest manifest) async {
    SharedPreferences.setMockInitialValues({
      AppUpdateController.savedUpdateKey:
          encodeSavedUpdate(repo: _repo, manifest: manifest),
    });
  }

  Future<String?> savedVersion() async {
    final raw = (await SharedPreferences.getInstance())
        .getString(AppUpdateController.savedUpdateKey);
    if (raw == null) return null;
    return ((jsonDecode(raw) as Map)['manifest'] as Map)['version'] as String;
  }

  Future<ActionResult> tap(AppUpdateController c, UpdateAction action,
          {int pending = 0, UpdateManifest? shownAtTap}) =>
      c.runAction(action,
          pendingRecords: () async => pending, shownAtTap: shownAtTap);

  // Let unawaited downloads and saves finish.
  Future<void> settle() => pumpEventQueue();

  /// A card with [release] confirmed in this run (found online).
  Future<AppUpdateController> confirmedCard(UpdateManifest release) async {
    answer = _Offers(release);
    final c = await controller();
    expect(await c.checkForUpdate(), UpdateOutcome.newer);
    await settle();
    expect(c.fromSaved, isFalse);
    return c;
  }

  group('offline start (QA: no card after an offline restart)', () {
    test('shows the update found in the last online run', () async {
      await saveUpdate(_release(116));
      connected = false;
      final c = await controller();

      expect(c.isVisible, isTrue);
      expect(c.fromSaved, isTrue);
      expect(c.manifest!.version, '2.2.116');
      expect(await c.checkForUpdate(), UpdateOutcome.noInternet);
      expect(c.isVisible, isTrue, reason: 'a failed offline check keeps the card');
      expect(requests, 0);
    });

    test('any tap offline says internet is needed and does nothing else', () async {
      await saveUpdate(_release(116));
      connected = false;
      final c = await controller();

      for (final action in UpdateAction.values) {
        expect((await tap(c, action)).outcome, UpdateOutcome.noInternet, reason: '$action');
      }
      expect(requests, 0);
      expect(downloader.started, isEmpty);
      expect(platform.installs, 0);
      expect(c.state, isA<UpdateAvailable>());
    });

    test('says when the saved update is already downloaded on the phone', () async {
      await saveUpdate(_release(116));
      downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
      connected = false;
      final c = await controller();
      expect(c.savedFileReady, isTrue);
    });

    test('a check that fails while connected (server down) keeps the card', () async {
      await saveUpdate(_release(116));
      answer = _Drops();
      final c = await controller();
      expect(await c.checkForUpdate(), UpdateOutcome.unreachable);
      expect(c.isVisible, isTrue);
      expect(c.fromSaved, isTrue);
    });
  });

  group('a tap online asks the server first', () {
    test('same release: downloads it, and the card is confirmed', () async {
      await saveUpdate(_release(116));
      final c = await controller();

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.done);
      await settle();
      expect(downloader.started, [DigitInstaller.taskIdFor(_release(116))]);
      expect(c.fromSaved, isFalse);
      expect(c.state, isA<UpdateVerified>());
    });

    test('newer release: shows it and asks again, downloads nothing', () async {
      await saveUpdate(_release(116));
      answer = _Offers(_release(117));
      final c = await controller();

      final result = await tap(c, UpdateAction.download);
      expect(result.outcome, UpdateOutcome.newer);
      expect(actionMessage(result.outcome, version: c.manifest!.version), contains('2.2.117'));
      expect(downloader.started, isEmpty);
      expect((c.state as UpdateAvailable).manifest.versionCode, 117);
      expect(c.fromSaved, isFalse);
      expect(await savedVersion(), '2.2.117');
    });

    test('release no longer offered (up to date): hides the card and forgets it', () async {
      await saveUpdate(_release(116));
      answer = _Offers(_release(113));
      final c = await controller();

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.upToDate);
      expect(c.isVisible, isFalse);
      expect(await savedVersion(), isNull);
      expect(downloader.started, isEmpty);
    });

    test('no release found (404): hides the card and forgets it', () async {
      await saveUpdate(_release(116));
      answer = _Status(404);
      final c = await controller();

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.notFound);
      expect(c.isVisible, isFalse);
      expect(await savedVersion(), isNull);
    });

    test('connection drops during the check: keeps the card, does nothing', () async {
      await saveUpdate(_release(116));
      answer = _Drops();
      final c = await controller();

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.unreachable);
      expect(c.isVisible, isTrue);
      expect(downloader.started, isEmpty);
    });

    test('an older answer (GitHub lag) keeps a confirmed card and does nothing', () async {
      final c = await confirmedCard(_release(116));
      answer = _Offers(_release(115));

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.older);
      expect((c.state as UpdateAvailable).manifest.versionCode, 116);
      expect(downloader.started, isEmpty);
    });

    test('the same version published again: shows the new file, downloads nothing', () async {
      final c = await confirmedCard(_release(116, 'first'));
      answer = _Offers(_release(116, 'second'));

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.replaced);
      expect(c.manifest!.sha256, 'second-116');
      expect(downloader.started, isEmpty);
    });

    test('two quick taps: one check, one download', () async {
      final c = await confirmedCard(_release(116));
      final before = requests;

      final results = await Future.wait([
        tap(c, UpdateAction.download),
        tap(c, UpdateAction.download),
      ]);
      await settle();

      expect(results.map((r) => r.outcome), [UpdateOutcome.done, UpdateOutcome.busy]);
      expect(requests - before, 1);
      expect(downloader.started, hasLength(1));
    });
  });

  group('downloads that stop', () {
    test('a lost connection mid-download: Try again offline needs internet, online resumes the same file',
        () async {
      final c = await confirmedCard(_release(116));
      downloader.nextStates = [
        const downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset')),
      ];
      await tap(c, UpdateAction.download);
      await settle();
      expect((c.state as UpdateFailed).reason, isA<NetworkFailure>());
      expect(c.isVisible, isTrue);

      connected = false;
      expect((await tap(c, UpdateAction.retry)).outcome, UpdateOutcome.noInternet);
      expect(downloader.started, hasLength(1));

      connected = true;
      downloader.nextStates = null;
      expect((await tap(c, UpdateAction.retry)).outcome, UpdateOutcome.done);
      await settle();
      final task = DigitInstaller.taskIdFor(_release(116));
      expect(downloader.started, [task, task], reason: 'same task id, so the download resumes');
      expect(c.state, isA<UpdateVerified>());
    });

    test('a partial v116, then v117 is live: Try again shows v117 and does not resume v116',
        () async {
      final c = await confirmedCard(_release(116));
      downloader.nextStates = [
        const downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset')),
      ];
      await tap(c, UpdateAction.download);
      await settle();
      answer = _Offers(_release(117));
      downloader.nextStates = null;

      expect((await tap(c, UpdateAction.retry)).outcome, UpdateOutcome.newer);
      expect(downloader.started, hasLength(1));
      expect((c.state as UpdateAvailable).manifest.versionCode, 117);

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.done);
      await settle();
      expect(downloader.started.last, DigitInstaller.taskIdFor(_release(117)));
    });
  });

  // QA case: "Not enough storage for the download". The card said the
  // internet connection was lost.
  group('not enough storage', () {
    const mb = 1024 * 1024;

    test('the download stops for storage: the card says so, and Try again downloads again', () async {
      final c = await confirmedCard(_release(116));
      downloader.nextStates = [
        const downloads.DownloadStarting(),
        const downloads.DownloadFailed(
          downloads.DownloadInsufficientStorage(neededBytes: 220 * mb, availableBytes: 45 * mb),
        ),
      ];
      await tap(c, UpdateAction.download);
      await settle();

      final reason = (c.state as UpdateFailed).reason;
      expect(reason, isA<InsufficientStorage>());
      expect(c.isVisible, isTrue);
      expect(platform.installs, 0, reason: 'nothing is installed');

      // Space was freed.
      downloader.nextStates = null;
      expect((await tap(c, UpdateAction.retry)).outcome, UpdateOutcome.done);
      await settle();
      expect(downloader.started, hasLength(2));
      expect(c.state, isA<UpdateVerified>());
      expect(platform.installs, 0);
    });

    test('Android refuses the install for storage: the card says so, and Try again installs the same file',
        () async {
      final c = await confirmedCard(_release(116));
      await tap(c, UpdateAction.download);
      await settle();
      expect(c.state, isA<UpdateVerified>());

      platform.installEvents = StreamController<InstallProgressEvent>()
        ..add(const InstallFailed(
          nativeStatusCode: 6,
          message: 'INSTALL_FAILED_INSUFFICIENT_STORAGE',
          userCancelled: false,
        ))
        ..close();
      await tap(c, UpdateAction.install);
      await settle();
      expect((c.state as UpdateFailed).reason, isA<InsufficientStorage>());

      platform.installEvents = null;
      await tap(c, UpdateAction.retry);
      await settle();
      expect(platform.installs, 2);
      expect(downloader.started, hasLength(1), reason: 'the verified file is installed, not downloaded again');
    });

    test('the card text names both amounts, what to do, and that records are safe', () {
      expect(
        insufficientStorageMessage(neededBytes: 220 * mb, availableBytes: 45 * mb),
        'The update needs 220.0 MB of free space. This phone has 45.0 MB free. '
        'Delete files or apps you do not need, then tap Try again. '
        'Your saved records are not affected.',
      );
    });

    test('without the amounts (Android install refusal) the card still says what to do', () {
      for (final text in [
        insufficientStorageMessage(),
        insufficientStorageMessage(neededBytes: 220 * mb),
      ]) {
        expect(
          text,
          'This phone does not have enough free space for the update. '
          'Delete files or apps you do not need, then tap Try again. '
          'Your saved records are not affected.',
        );
      }
    });
  });

  group('install', () {
    Future<AppUpdateController> verified(UpdateManifest release) async {
      final c = await confirmedCard(release);
      await tap(c, UpdateAction.download);
      await settle();
      expect(c.state, isA<UpdateVerified>());
      return c;
    }

    test('same release and nothing to sync: installs', () async {
      final c = await verified(_release(116));
      expect((await tap(c, UpdateAction.install)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    test('a newer release appeared: does not install the old file', () async {
      final c = await verified(_release(116));
      answer = _Offers(_release(117));

      expect((await tap(c, UpdateAction.install)).outcome, UpdateOutcome.newer);
      expect(platform.installs, 0);
      expect(c.installer!.lastFilePath, isNull, reason: 'the v116 file cannot be installed as v117');
    });

    test('records waiting: asks first; Install anyway checks again', () async {
      final c = await verified(_release(116));
      final shown = c.manifest;

      final first = await tap(c, UpdateAction.install, pending: 2);
      expect(first, (outcome: UpdateOutcome.recordsWaiting, pending: 2));
      expect(platform.installs, 0);

      expect((await tap(c, UpdateAction.installAnyway, shownAtTap: shown)).outcome,
          UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    test('Install anyway after the popup, when a newer release appeared meanwhile: installs nothing',
        () async {
      final c = await verified(_release(116));
      final shownAtPopup = c.manifest;
      await tap(c, UpdateAction.install, pending: 2);
      answer = _Offers(_release(117));

      expect((await tap(c, UpdateAction.installAnyway, shownAtTap: shownAtPopup)).outcome,
          UpdateOutcome.newer);
      expect(platform.installs, 0);
    });

    test('offline: Install needs internet too (Amit: block until online)', () async {
      final c = await verified(_release(116));
      connected = false;
      expect((await tap(c, UpdateAction.install)).outcome, UpdateOutcome.noInternet);
      expect(platform.installs, 0);
    });

    test('saved and already on the phone: Install checks, verifies the file and installs',
        () async {
      await saveUpdate(_release(116));
      downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
      final c = await controller();
      expect(c.savedFileReady, isTrue);

      expect((await tap(c, UpdateAction.install)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    // QA 2026-12-11: "Installing 2.2.120" stayed at 90% for 5 minutes with
    // no button: Android waited on its confirmation screen, out of sight.
    group('Android waits for the user to confirm', () {
      Future<(AppUpdateController, Future<ActionResult>)> waiting() async {
        final c = await verified(_release(116));
        platform.installEvents = StreamController<InstallProgressEvent>();
        final install = tap(c, UpdateAction.install);
        platform.installEvents!
          ..add(const InstallProgress(0.5))
          ..add(const InstallWaitingForUser(7));
        for (var i = 0; i < 500; i++) {
          final s = c.state;
          if (s is UpdateInstalling && s.waitingForUser) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return (c, install);
      }

      test('the card stays shown and says it waits, not a stuck percentage', () async {
        final (c, _) = await waiting();
        expect((c.state as UpdateInstalling).waitingForUser, isTrue);
        expect(c.isVisible, isTrue);
      });

      test('Open install screen shows the Android screen again, offline too', () async {
        final (c, install) = await waiting();
        connected = false;

        await c.openInstallConfirmation();

        expect(platform.opened, [7]);
        expect((c.state as UpdateInstalling).waitingForUser, isTrue);
        var ended = false;
        unawaited(install.whenComplete(() => ended = true));
        await settle();
        expect(ended, isFalse, reason: 'the install still waits for the user');
      });

      test('Cancel install goes back to Install now, and Install works again', () async {
        final (c, install) = await waiting();

        await c.cancelInstall();
        expect((await install).outcome, UpdateOutcome.done);

        expect(platform.abandoned, [7]);
        expect(c.state, isA<UpdateVerified>());
        expect(c.busy, isFalse);
        platform.installEvents = null;
        expect((await tap(c, UpdateAction.install)).outcome, UpdateOutcome.done);
        expect(platform.installs, 2);
      });

      test('the session is gone: the card shows a failure, and Try again installs again', () async {
        final (c, install) = await waiting();
        platform.openAnswer = false;

        await c.openInstallConfirmation();
        await install;

        expect(c.state, isA<UpdateFailed>());
        expect(c.isVisible, isTrue);
        expect(c.busy, isFalse);
        platform.installEvents = null;
        expect((await tap(c, UpdateAction.retry)).outcome, UpdateOutcome.done);
        expect(platform.installs, 2, reason: 'retried as an install, not a new download');
        expect(downloader.started.length, 1);
      });

      test('a background check while it waits changes nothing', () async {
        final (c, _) = await waiting();
        final before = requests;
        answer = _Offers(_release(117));

        expect(await c.checkForUpdate(), UpdateOutcome.busy);
        expect(requests, before);
        expect((c.state as UpdateInstalling).waitingForUser, isTrue);
      });
    });
  });

  group('background checks', () {
    test('leave a confirmed card alone (only a tap re-checks it)', () async {
      final c = await confirmedCard(_release(116));
      final before = requests;
      answer = _Offers(_release(117));

      expect(await c.checkForUpdate(), UpdateOutcome.skipped);
      expect(requests, before);
      expect((c.state as UpdateAvailable).manifest.versionCode, 116);
    });

    test('confirm a saved card when back online; a file on the phone goes to Install now',
        () async {
      await saveUpdate(_release(116));
      downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
      final c = await controller();

      expect(await c.checkForUpdate(), UpdateOutcome.done);
      await settle();
      expect(c.fromSaved, isFalse);
      expect(c.state, isA<UpdateVerified>());
    });

    test('the side menu re-checks a confirmed card and shows a newer release', () async {
      final c = await confirmedCard(_release(116));
      answer = _Offers(_release(117));
      expect(await c.checkNow(), UpdateOutcome.newer);
      expect((c.state as UpdateAvailable).manifest.versionCode, 117);
    });
  });

  group('refused releases', () {
    test('a release refused after download is not offered again after a restart', () async {
      final c = await confirmedCard(_release(116));
      platform.apkIdentity =
          const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
      await tap(c, UpdateAction.download);
      await settle();
      expect(c.isRefused, isTrue);
      expect(await savedVersion(), isNull);

      // Restart, same prefs: nothing saved to show offline.
      final prefs = await SharedPreferences.getInstance();
      final values = {for (final k in prefs.getKeys()) k: prefs.get(k)!};
      SharedPreferences.setMockInitialValues(values);
      connected = false;
      final restarted = await controller();
      expect(restarted.isVisible, isFalse);

      // Online, the server still offers it: shown as refused, not downloadable.
      connected = true;
      final startsBefore = downloader.started.length;
      expect(await restarted.checkForUpdate(), UpdateOutcome.newer);
      expect(restarted.isRefused, isTrue);
      expect(restarted.isVisible, isTrue);
      expect(downloader.started.length, startsBefore);
    });
  });

  // QA sheet "Verification / install errors" (2026-12-14).
  group('verification and install errors', () {
    Future<AppUpdateController> refusedByAndroid() async {
      final c = await confirmedCard(_release(116));
      await tap(c, UpdateAction.download);
      await settle();
      expect(c.state, isA<UpdateVerified>());
      platform.installEvents = StreamController<InstallProgressEvent>()
        ..add(const InstallProgress(0.6))
        ..add(const InstallFailed(
          nativeStatusCode: 5,
          message: 'INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match',
          userCancelled: false,
        ))
        ..close();
      await tap(c, UpdateAction.install);
      await settle();
      return c;
    }

    test('Android refuses the install (another key): refused, file deleted, not offered again after a restart',
        () async {
      final c = await refusedByAndroid();

      expect(c.isRefused, isTrue, reason: 'no Try again: the same file can never install');
      expect(((c.state as UpdateFailed).reason as IdentityMismatch).field, IdentityField.installRefused);
      expect(File(apkPath).existsSync(), isFalse);
      expect(await savedVersion(), isNull);

      final prefs = await SharedPreferences.getInstance();
      SharedPreferences.setMockInitialValues({for (final k in prefs.getKeys()) k: prefs.get(k)!});
      final restarted = await controller();
      final startsBefore = downloader.started.length;
      expect(await restarted.checkForUpdate(), UpdateOutcome.newer);
      expect(restarted.isRefused, isTrue);
      expect(downloader.started.length, startsBefore);
      expect(platform.installs, 1);
    });

    test('a corrected release (new file) replaces the refusal', () async {
      final c = await refusedByAndroid();
      answer = _Offers(_release(117));
      expect(await c.checkForUpdate(), UpdateOutcome.newer);
      expect(c.isRefused, isFalse);
      expect((c.state as UpdateAvailable).manifest.versionCode, 117);
    });

    group('side menu while the card shows a refusal', () {
      test('says the update was refused, not that it is available', () async {
        final c = await refusedByAndroid();
        final message = menuCheckMessage(await c.checkNow(), c);
        expect(message, startsWith('An update was found but refused. Android refused to install it over this app'));
        expect(message, isNot(contains('is available')));
      });

      test('refused after download (another app): same', () async {
        final c = await confirmedCard(_release(116));
        platform.apkIdentity =
            const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
        await tap(c, UpdateAction.download);
        await settle();
        expect(menuCheckMessage(await c.checkNow(), c), 'An update was found but refused. It is for another app.');
      });

      test('server not reached: says so', () async {
        final c = await refusedByAndroid();
        answer = _Drops();
        expect(menuCheckMessage(await c.checkNow(), c), "Couldn't reach the update server. Try again later.");
      });

      test('offline: asks for internet', () async {
        final c = await refusedByAndroid();
        connected = false;
        expect(
          menuCheckMessage(await c.checkNow(), c),
          'Internet needed to check for updates. Connect to the internet and try again.',
        );
      });
    });

    test('a normal card still gets "available" from the side menu', () async {
      final c = await confirmedCard(_release(116));
      expect(menuCheckMessage(await c.checkNow(), c), 'Version 2.2.116 is available. Open Home to update.');
    });

    test('a file that fails the checksum: "Verification failed", says it was deleted, Try again stays', () async {
      final c = await confirmedCard(_release(116));
      downloader.nextStates = [
        const downloads.DownloadStarting(),
        const downloads.DownloadFailed(downloads.DownloadChecksumMismatch(expectedSha256: 'a', actualSha256: 'b')),
      ];
      await tap(c, UpdateAction.download);
      await settle();
      final reason = (c.state as UpdateFailed).reason;
      expect(c.isRefused, isFalse);
      expect(updateFailureTitle(reason), 'Verification failed');
      expect(
        updateFailureMessage(reason),
        'The downloaded file does not match the published update, so it was deleted. '
        'Tap Try again to download it again. If this happens again, tell the team that publishes updates.',
      );
    });

    test('card text for an Android refusal names Android and its reason', () {
      const reason = IdentityMismatch(
        field: IdentityField.installRefused,
        expected: '5',
        actual: 'INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match',
      );
      expect(updateFailureTitle(reason), 'Update refused');
      expect(
        updateFailureMessage(reason),
        'Android refused to install it over this app (INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match). '
        'Tell the team that publishes updates. The app checks again for a corrected update.',
      );
      expect(
        updateFailureMessage(const IdentityMismatch(field: IdentityField.installRefused, expected: '5', actual: '')),
        startsWith('Android refused to install it over this app. Tell'),
      );
    });

    test('a wrong signing certificate is also "Verification failed"', () {
      expect(updateFailureTitle(const SignatureMismatch(expectedSha256: 'a', actualSha256: 'b')), 'Verification failed');
    });
  });

  // Amit 2026-12-16: download and install in one tap, with every check of
  // the two-tap flow kept. Answers: Q1 (a) the install starts when Home is
  // next on screen, Q2 records are asked about at the tap, Q3 (a) a dropped
  // download continues by itself, a few tries.
  group('one tap: Update now', () {
    const amit = 'user-a';

    Future<ActionResult> update(
      AppUpdateController c, {
      int? pending = 0,
      UpdateAction action = UpdateAction.update,
      String? user = amit,
      int? agreed,
      bool Function()? mayInstallNow,
    }) =>
        c.runAction(action,
            pendingRecords: () async => pending,
            userId: user,
            agreedPending: agreed,
            mayInstallNow: mayInstallNow);

    downloads.DownloadState progressAt(int bytes) => downloads.DownloadInProgress(
          downloads.DownloadProgress(
            bytesReceived: bytes,
            totalBytes: 100,
            bytesPerSecond: 1,
            chunksTotal: 1,
            chunksCompleted: 0,
          ),
        );
    const dropped = downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset'));

    /// A card whose one-tap update has its file verified (Home not yet seen).
    Future<AppUpdateController> waitingForHome({int? pending = 0}) async {
      final c = await confirmedCard(_release(116));
      final first = await update(c, pending: pending);
      if (first.outcome == UpdateOutcome.recordsWaiting) {
        await update(c, pending: pending, action: UpdateAction.updateAnyway, agreed: first.pending);
      }
      await settle();
      expect(c.readyToContinue, isTrue);
      return c;
    }

    test('downloads, waits for Home, then installs once', () async {
      final c = await confirmedCard(_release(116));

      expect((await update(c)).outcome, UpdateOutcome.done);
      await settle();
      expect(c.state, isA<UpdateVerified>());
      expect(platform.installs, 0, reason: 'the card starts the install when Home is on screen');
      expect(c.readyToContinue, isTrue);

      expect(c.continueAllowedFor(amit), isTrue);
      expect((await update(c, action: UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
      expect(c.readyToContinue, isFalse);
      expect((await update(c, action: UpdateAction.continueUpdate)).outcome, UpdateOutcome.skipped);
      expect(platform.installs, 1, reason: 'one install per tap');
    });

    test('records waiting at the tap: asks before downloading; the same count later installs without asking again',
        () async {
      final c = await confirmedCard(_release(116));

      expect(await update(c, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
      await settle();
      expect(downloader.started, isEmpty, reason: 'no data spent before the user agrees');
      expect(c.readyToContinue, isFalse);

      expect((await update(c, pending: 2, action: UpdateAction.updateAnyway, agreed: 2)).outcome,
          UpdateOutcome.done);
      await settle();
      expect(c.readyToContinue, isTrue);
      expect((await update(c, pending: 2, action: UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    test('"Update anyway" agrees to the count the popup showed, not to records saved while it was open',
        () async {
      final c = await confirmedCard(_release(116));
      await update(c, pending: 2);
      // 3 records by the time the user taps "Update anyway" on a popup that said 2.
      await update(c, pending: 3, action: UpdateAction.updateAnyway, agreed: 2);
      await settle();
      expect((await update(c, pending: 3, action: UpdateAction.continueUpdate)).outcome,
          UpdateOutcome.recordsWaiting);
      expect(platform.installs, 0);
    });

    test('a record saved during the download asks again before installing', () async {
      final c = await waitingForHome();

      expect(await update(c, pending: 1, action: UpdateAction.continueUpdate),
          (outcome: UpdateOutcome.recordsWaiting, pending: 1));
      expect(platform.installs, 0);
      expect(c.readyToContinue, isFalse, reason: 'the popup decides now, not the timer');

      expect((await update(c, pending: 1, action: UpdateAction.installAnyway)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    test('more records than agreed to at the tap asks again', () async {
      final c = await waitingForHome(pending: 2);
      expect((await update(c, pending: 3, action: UpdateAction.continueUpdate)).outcome,
          UpdateOutcome.recordsWaiting);
      expect(platform.installs, 0);
    });

    test('an unknown count at the tap asks', () async {
      final c = await confirmedCard(_release(116));
      expect(await update(c, pending: null), (outcome: UpdateOutcome.recordsWaiting, pending: null));
      expect(downloader.started, isEmpty);
    });

    test('an unknown count before installing asks', () async {
      final c = await waitingForHome();
      expect((await update(c, pending: null, action: UpdateAction.continueUpdate)).outcome,
          UpdateOutcome.recordsWaiting);
      expect(platform.installs, 0);
    });

    test('a file verified without a tap (background check) is never installed by itself', () async {
      await saveUpdate(_release(116));
      downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
      final c = await controller();

      await c.checkForUpdate();
      await settle();
      expect(c.state, isA<UpdateVerified>());
      expect(c.readyToContinue, isFalse);
      expect((await update(c, action: UpdateAction.continueUpdate)).outcome, UpdateOutcome.skipped);
      expect(platform.installs, 0);
    });

    test('Cancel install on the Android screen does not start the install again', () async {
      final c = await waitingForHome();
      platform.installEvents = StreamController<InstallProgressEvent>();
      final install = update(c, action: UpdateAction.continueUpdate);
      platform.installEvents!.add(const InstallWaitingForUser(7));
      for (var i = 0; i < 500; i++) {
        final s = c.state;
        if (s is UpdateInstalling && s.waitingForUser) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      await c.cancelInstall();
      await install;
      expect(c.state, isA<UpdateVerified>());
      expect(c.readyToContinue, isFalse, reason: 'back to "Install now", no loop');
      expect(platform.installs, 1);
    });

    test('offline when Home comes back: no install, the card keeps Install now', () async {
      final c = await waitingForHome();
      connected = false;

      expect((await update(c, action: UpdateAction.continueUpdate)).outcome, UpdateOutcome.noInternet);
      expect(platform.installs, 0);
      expect(c.state, isA<UpdateVerified>());
      expect(c.readyToContinue, isFalse);
    });

    test('a newer release when Home comes back: shows it and installs nothing', () async {
      final c = await waitingForHome();
      answer = _Offers(_release(117));

      expect((await update(c, action: UpdateAction.continueUpdate)).outcome, UpdateOutcome.newer);
      expect(platform.installs, 0);
      expect((c.state as UpdateAvailable).manifest.versionCode, 117);
      expect(downloader.started, hasLength(1), reason: 'the newer release is not downloaded unasked');
    });

    test('another user when Home comes back: the update stops at Install now', () async {
      final c = await waitingForHome();
      expect(c.continueAllowedFor('user-b'), isFalse);
      expect(c.readyToContinue, isFalse);
      expect(c.continueAllowedFor(amit), isFalse, reason: 'dropped, not paused');
      expect(c.state, isA<UpdateVerified>());
    });

    test('no one logged in when Home comes back: the update stops at Install now', () async {
      final c = await waitingForHome();
      expect(c.continueAllowedFor(null), isFalse);
      expect(c.readyToContinue, isFalse);
    });

    test('a tap with no known user never continues by itself', () async {
      final c = await confirmedCard(_release(116));
      await update(c, user: null);
      await settle();
      expect(c.continueAllowedFor(null), isFalse);
    });

    test('"Install unknown apps" off: says so before downloading anything; on again, the update runs',
        () async {
      final c = await confirmedCard(_release(116));
      platform.installPermitted = false;

      expect((await update(c)).outcome, UpdateOutcome.permissionNeeded);
      expect(downloader.started, isEmpty);
      expect((c.state as UpdateFailed).reason, isA<InstallUnknownAppsNotPermitted>());
      expect(c.isVisible, isTrue);
      expect(c.canRetryInstall, isFalse, reason: 'Try again runs the whole update');

      platform.installPermitted = true;
      expect((await update(c)).outcome, UpdateOutcome.done);
      await settle();
      expect(c.readyToContinue, isTrue);
    });

    test('a dropped download continues by itself when online, then waits for Home', () async {
      final c = await confirmedCard(_release(116));
      downloader.queued.add(Stream.fromIterable([progressAt(10), dropped]));

      await update(c);
      await settle();
      await settle();
      final task = DigitInstaller.taskIdFor(_release(116));
      expect(downloader.started, [task, task], reason: 'same task id: it resumes');
      expect(c.readyToContinue, isTrue);
    });

    test('offline when it drops: waits for the connection, then continues', () async {
      final c = await confirmedCard(_release(116));
      final first = StreamController<downloads.DownloadState>();
      downloader.queued.add(first.stream);

      await update(c);
      connected = false;
      first
        ..add(progressAt(10))
        ..add(dropped);
      await first.close();
      await settle();
      expect(c.resumingByItself, isTrue);
      expect(downloader.started, hasLength(1), reason: 'no try while offline');

      connected = true;
      connectivity.add(true);
      await settle();
      await settle();
      expect(downloader.started, hasLength(2));
      expect(c.readyToContinue, isTrue);
    });

    test('three drops in a row without progress: stops; Try again runs the whole update', () async {
      final c = await confirmedCard(_release(116));
      for (var i = 0; i < 4; i++) {
        downloader.queued.add(Stream.fromIterable([dropped]));
      }

      await update(c);
      for (var i = 0; i < 6; i++) {
        await settle();
      }
      expect(downloader.started, hasLength(4), reason: 'the first try and 3 restarts');
      expect(c.resumingByItself, isFalse);
      expect(c.readyToContinue, isFalse);
      expect(c.state, isA<UpdateFailed>());

      expect((await update(c)).outcome, UpdateOutcome.done);
      await settle();
      expect(downloader.started, hasLength(5));
      expect(c.readyToContinue, isTrue);
    });

    test('drops that each get more bytes keep going past 3 tries', () async {
      final c = await confirmedCard(_release(116));
      for (var i = 1; i <= 4; i++) {
        downloader.queued.add(Stream.fromIterable([progressAt(i * 10), dropped]));
      }

      await update(c);
      for (var i = 0; i < 8; i++) {
        await settle();
      }
      expect(downloader.started, hasLength(5));
      expect(c.readyToContinue, isTrue);
    });

    test('a failure that trying again cannot fix (checksum) ends the update: no restart', () async {
      final c = await confirmedCard(_release(116));
      downloader.queued.add(Stream.fromIterable([
        const downloads.DownloadFailed(
          downloads.DownloadChecksumMismatch(expectedSha256: 'a', actualSha256: 'b'),
        ),
      ]));

      await update(c);
      await settle();
      await settle();
      expect(downloader.started, hasLength(1));
      expect(c.resumingByItself, isFalse);
      expect(c.readyToContinue, isFalse);
    });

    test('a newer release found while it waits to restart ends the wait', () async {
      final c = await confirmedCard(_release(116));
      final first = StreamController<downloads.DownloadState>();
      downloader.queued.add(first.stream);
      await update(c);
      connected = false;
      first.add(dropped);
      await first.close();
      await settle();
      expect(c.resumingByItself, isTrue);

      connected = true;
      answer = _Offers(_release(117));
      expect(await c.checkNow(), UpdateOutcome.newer);
      expect(c.resumingByItself, isFalse);
      connectivity.add(true);
      await settle();
      expect(downloader.started, hasLength(1), reason: 'v116 is not resumed');
    });

    test('nothing installs by itself after a restart: the request is not saved', () async {
      await waitingForHome();
      final restarted = await controller();
      await settle();
      expect(restarted.readyToContinue, isFalse);
      expect(platform.installs, 0);
    });

    test('Update now on a file already verified installs with the records check of Install now', () async {
      final c = await confirmedCard(_release(116));
      await tap(c, UpdateAction.download);
      await settle();
      expect(c.state, isA<UpdateVerified>());

      expect(await update(c, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
      expect(platform.installs, 0);
      expect((await update(c, pending: 2, action: UpdateAction.updateAnyway)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
      expect(downloader.started, hasLength(1), reason: 'not downloaded again');
    });

    test('Install now tapped before Home is checked, then Cancel install: no install by itself', () async {
      final c = await waitingForHome();
      platform.installEvents = StreamController<InstallProgressEvent>();
      final install = tap(c, UpdateAction.install);
      platform.installEvents!.add(const InstallWaitingForUser(7));
      for (var i = 0; i < 500; i++) {
        final s = c.state;
        if (s is UpdateInstalling && s.waitingForUser) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await c.cancelInstall();
      await install;

      expect(c.state, isA<UpdateVerified>());
      expect(c.readyToContinue, isFalse, reason: 'the manual tap ended the one-tap update');
    });

    test('Install now with records waiting, Cancel on the popup: no install by itself', () async {
      final c = await waitingForHome();
      expect((await tap(c, UpdateAction.install, pending: 2)).outcome, UpdateOutcome.recordsWaiting);
      expect(c.readyToContinue, isFalse);
      expect(platform.installs, 0);
    });

    test('Home covered while the server is asked: no install, it waits for Home again', () async {
      final c = await waitingForHome();
      expect((await update(c, action: UpdateAction.continueUpdate, mayInstallNow: () => false)).outcome,
          UpdateOutcome.skipped);
      expect(platform.installs, 0);
      expect(c.readyToContinue, isTrue);

      expect((await update(c, action: UpdateAction.continueUpdate, mayInstallNow: () => true)).outcome,
          UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    test('Try again offline while it waits to restart: the restart still runs when the connection is back',
        () async {
      final c = await confirmedCard(_release(116));
      final first = StreamController<downloads.DownloadState>();
      downloader.queued.add(first.stream);
      await update(c);
      connected = false;
      first.add(dropped);
      await first.close();
      await settle();
      expect(c.resumingByItself, isTrue);

      expect((await update(c)).outcome, UpdateOutcome.noInternet);
      expect(c.resumingByItself, isTrue, reason: 'the tap started nothing');

      connected = true;
      connectivity.add(true);
      await settle();
      await settle();
      expect(downloader.started, hasLength(2));
      expect(c.readyToContinue, isTrue);
    });

    test('the APK is gone from the server (404): no restart by itself', () async {
      final c = await confirmedCard(_release(116));
      downloader.queued.add(Stream.fromIterable([
        const downloads.DownloadFailed(
          downloads.DownloadNetworkFailure('Unexpected status 404 for ranged request'),
        ),
      ]));
      await update(c);
      await settle();
      await settle();
      expect(downloader.started, hasLength(1));
      expect(c.resumingByItself, isFalse);
    });

    test('a failed install with the file kept: Install anyway after the popup installs it', () async {
      final c = await confirmedCard(_release(116));
      await tap(c, UpdateAction.download);
      await settle();
      platform.installEvents = StreamController<InstallProgressEvent>();
      final install = tap(c, UpdateAction.install);
      platform.installEvents!
          .add(const InstallFailed(userCancelled: false, nativeStatusCode: 1, message: 'boom'));
      await platform.installEvents!.close();
      await install;
      expect(c.state, isA<UpdateFailed>());
      expect(c.canRetryInstall, isTrue);

      platform.installEvents = null;
      expect((await tap(c, UpdateAction.retry, pending: 2)).outcome, UpdateOutcome.recordsWaiting);
      expect((await tap(c, UpdateAction.installAnyway, pending: 2)).outcome, UpdateOutcome.done);
      expect(platform.installs, 2, reason: 'the failed one, then the one agreed to');
    });

    test('a restart due while a tap asks the server waits for the tap, then runs if the tap started nothing',
        () async {
      final c = await confirmedCard(_release(116));
      final first = StreamController<downloads.DownloadState>();
      downloader.queued.add(first.stream);
      await update(c);
      connected = false;
      first.add(dropped);
      await first.close();
      await settle();
      expect(c.resumingByItself, isTrue);

      connected = true;
      final waits = _Waits();
      answer = waits;
      final tapped = update(c);
      connectivity.add(true);
      await settle();
      expect(downloader.started, hasLength(1), reason: 'nothing starts under a running tap');

      waits.reply.complete(_Drops());
      expect((await tapped).outcome, UpdateOutcome.unreachable);
      answer = _Offers(_release(116));
      await settle();
      await settle();
      expect(downloader.started, hasLength(2), reason: 'the tap started nothing, so the restart runs');
    });

    test('a failed install whose file is gone: Try again runs the whole update, not an install', () async {
      final c = await confirmedCard(_release(116));
      await tap(c, UpdateAction.download);
      await settle();
      await File(apkPath).delete();

      await tap(c, UpdateAction.install);
      expect(c.state, isA<UpdateFailed>());
      expect(c.canRetryInstall, isFalse);
    });
  });
}
