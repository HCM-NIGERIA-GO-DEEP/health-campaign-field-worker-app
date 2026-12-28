// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';
import 'package:digit_ui_components/digit_components.dart' show DigitButton, ToastType;
import 'package:digit_ui_components/theme/digit_extended_theme.dart';
import 'package:digit_ui_components/widgets/atoms/digit_tag.dart';
import 'package:digit_ui_components/widgets/atoms/pop_up_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/blocs/auth/auth.dart';
import 'package:health_campaign_field_worker_app/installer/app_update_controller.dart';
import 'package:health_campaign_field_worker_app/installer/installer_card.dart';
import 'package:health_campaign_field_worker_app/installer/required_update_layer.dart';
import 'package:health_campaign_field_worker_app/installer/update_decisions.dart';
import 'package:health_campaign_field_worker_app/models/auth/auth_model.dart';
import 'package:health_campaign_field_worker_app/models/role_actions/role_actions_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sync_service/blocs/sync/sync.dart';

// Installed build 113; the server and tenant every manifest names.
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

/// [_release], required for every build below [below]; [lockHome] locks
/// Home on those builds.
UpdateManifest _requiredRelease(int versionCode, {required int below, bool lockHome = false}) => UpdateManifest(
      version: '2.2.$versionCode',
      versionCode: versionCode,
      downloadUrl: Uri.parse('https://example.com/$versionCode.apk'),
      sha256: 'sha-$versionCode',
      baseUrl: _server,
      tenantId: _tenant,
      requiredBelowVersionCode: below,
      lockHome: lockHome,
    );

/// [m] published again under the same key, with other content.
UpdateManifest _with(UpdateManifest m, Map<String, Object?> changes) =>
    UpdateManifest.fromJson({...m.toJson(), ...changes});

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

  /// The address of each start.
  final urls = <Uri>[];
  final completeTaskIds = <String>{};
  List<downloads.DownloadState>? nextStates;

  /// Streams for the next starts, in order, before [nextStates].
  final queued = <Stream<downloads.DownloadState>>[];

  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) {
    started.add(request.taskId);
    urls.add(request.url);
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

  /// The signing key of the downloaded file; null when it cannot be read.
  String? fileKey;

  @override
  Future<String?> getApkSigningCertSha256(String apkFilePath) async => fileKey;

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

/// The "install unknown apps" read answers only when [answer] completes.
class _HeldPermissionPlatform extends _FakePlatform {
  final answer = Completer<bool>();
  bool asked = false;

  @override
  Future<bool> canRequestPackageInstalls() {
    asked = true;
    return answer.future;
  }
}

/// The identity read of a downloaded file answers only when [answer]
/// completes: the update stays in "verifying".
class _HeldIdentityPlatform extends _FakePlatform {
  _HeldIdentityPlatform() {
    apkIdentity = const PackageIdentity(packageName: 'com.digit.hcm', versionCode: 116, signingCertSha256: null);
  }
  final answer = Completer<PackageIdentity?>();
  bool asked = false;

  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) {
    if (apkFilePath == null) return super.getPackageIdentity();
    asked = true;
    return answer.future;
  }
}

/// The look for a file already on the phone answers only when [hold]
/// completes (when set).
class _HeldFileCheckDownloader extends _FakeDownloader {
  _HeldFileCheckDownloader(super.apkPath);
  Completer<bool>? hold;

  @override
  Future<bool> isComplete(downloads.DownloadRequest request) =>
      hold?.future ?? super.isComplete(request);
}

/// An installer whose cancel has not landed: it still waits on Android's
/// screen after the controller dropped the install.
class _CancelNotLandedInstaller extends DigitInstaller {
  _CancelNotLandedInstaller(super.config, {super.downloader, super.httpClient});

  @override
  Future<void> cancelInstall() async {}
}

/// The phone's folder for app files, answered only when [hold] completes
/// (when set).
class _SupportFolder extends PathProviderPlatform {
  _SupportFolder(this.path);
  final String path;
  Completer<void>? hold;

  @override
  Future<String?> getApplicationSupportPath() async {
    await hold?.future;
    return path;
  }
}

class _UnreadableFolder extends Fake implements Directory {
  @override
  Future<bool> exists() => throw const FileSystemException('unreadable');
}

class _MockAuthBloc extends MockBloc<AuthEvent, AuthState> implements AuthBloc {}

class _MockSyncBloc extends MockBloc<SyncEvent, SyncState> implements SyncBloc {}

/// Counts the popups opened on the root navigator.
class _Popups extends NavigatorObserver {
  int opened = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute) opened++;
  }
}

/// A screen that holds a value of its own.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  var _count = 0;

  @override
  Widget build(BuildContext context) =>
      TextButton(onPressed: () => setState(() => _count++), child: Text('count $_count'));
}

void main() {
  late Directory tempDir;
  late String apkPath;
  late _FakePlatform platform;
  late _FakeDownloader downloader;
  late bool connected;

  /// When set, the connection look-up answers only when it completes.
  Completer<void>? connectionHold;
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
    connectionHold = null;
    answer = _Offers(_release(116));
    requests = 0;
    connectivity = StreamController<bool>.broadcast();
  });

  /// A controller whose start (reading the saved update) may still run.
  AppUpdateController unstarted({
    Duration? stopWaitingAfter,
    DateTime Function()? now,
    String buildNumber = '113',
    DigitInstaller Function(DigitInstallerConfig, {downloads.Downloader? downloader, http.Client? httpClient})
        newInstaller = DigitInstaller.new,
  }) {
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
    return AppUpdateController.test(
      installer: newInstaller(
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
        buildNumber: buildNumber,
      ),
      isConnected: () => connectionHold?.future.then((_) => connected) ?? Future.value(connected),
      expectedBaseUrl: _server,
      expectedTenantId: _tenant,
      connectivityChanges: () => connectivity.stream,
      resumeDelays: const [Duration.zero],
      stopWaitingAfter: stopWaitingAfter,
      now: now,
    );
  }

  Future<AppUpdateController> controller({Duration? stopWaitingAfter, DateTime Function()? now}) async {
    final c = unstarted(stopWaitingAfter: stopWaitingAfter, now: now);
    await c.start();
    return c;
  }

  Future<void> saveUpdate(UpdateManifest manifest) async {
    SharedPreferences.setMockInitialValues({
      AppUpdateController.savedUpdateKey:
          encodeSavedUpdate(manifest: manifest),
    });
  }

  Future<String?> savedVersion() async {
    final raw = (await SharedPreferences.getInstance())
        .getString(AppUpdateController.savedUpdateKey);
    if (raw == null) return null;
    return ((jsonDecode(raw) as Map)['manifest'] as Map)['version'] as String;
  }

  Future<String?> savedRaw() async =>
      (await SharedPreferences.getInstance()).getString(AppUpdateController.savedUpdateKey);

  /// [field] of the saved release.
  Future<Object?> saved(String field) async =>
      ((jsonDecode((await savedRaw())!) as Map)['manifest'] as Map)[field];

  /// Everything a worker sees or that lasts. The same state object, not only
  /// the same kind.
  Future<List<Object?>> all(AppUpdateController c) async => [
        c.state, c.manifest, c.isVisible, c.homeLock.value, c.requiredNow, c.fromSaved, c.savedFileReady,
        c.updateRequested, c.readyToContinue, await savedRaw(),
      ];

  Future<ActionResult> tap(AppUpdateController c, UpdateAction action,
          {int pending = 0, UpdateManifest? shownAtTap}) =>
      c.runAction(action,
          pendingRecords: () async => pending, shownAtTap: shownAtTap);

  // Let unawaited downloads and saves finish.
  Future<void> settle() => pumpEventQueue();

  /// Waits in real time until [holds]: for real file work, which [settle]
  /// does not wait for (a refused file is deleted from the disk).
  Future<void> until(bool Function() holds) async {
    for (var i = 0; i < 500 && !holds(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(holds(), isTrue, reason: 'waited 5 s');
  }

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

    test('a saved release for another server or tenant is not offered', () async {
      for (final (field, other) in [('baseUrl', 'https://prod.example.org/'), ('tenantId', 'kb')]) {
        await saveUpdate(UpdateManifest.fromJson({..._release(116).toJson(), field: other}));
        connected = false;
        final c = await controller();
        expect(c.isVisible, isFalse, reason: field);
        expect(await savedVersion(), isNull, reason: field);
      }
    });

    test('a saved release that this phone refused is not offered, and locks nothing', () async {
      final locking = _requiredRelease(116, below: 116, lockHome: true);
      SharedPreferences.setMockInitialValues({
        AppUpdateController.savedUpdateKey: encodeSavedUpdate(manifest: locking),
        AppUpdateController.refusalKey: encodeRefusal(manifestKey(locking),
            const IdentityMismatch(field: IdentityField.packageName, expected: 'a', actual: 'b')),
      });
      connected = false;
      final c = await controller();
      expect([c.isVisible, c.homeLock.value, await savedRaw()], [false, false, null]);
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

    test('no release found (404): keeps the card and the saved copy, downloads nothing', () async {
      await saveUpdate(_release(116));
      answer = _Status(404);
      final c = await controller();

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.notFound);
      expect(c.isVisible, isTrue);
      expect(await savedVersion(), '2.2.116');
      expect(downloader.started, isEmpty);
    });

    test('connection drops during the check: keeps the card, does nothing', () async {
      await saveUpdate(_release(116));
      answer = _Drops();
      final c = await controller();

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.unreachable);
      expect(c.isVisible, isTrue);
      expect(downloader.started, isEmpty);
    });

    test('an older release: shows it, downloads nothing', () async {
      final c = await confirmedCard(_release(116));
      answer = _Offers(_release(115));

      expect((await tap(c, UpdateAction.download)).outcome, UpdateOutcome.older);
      expect((c.state as UpdateAvailable).manifest.versionCode, 115);
      expect(await savedVersion(), '2.2.115');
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

  group('a background look for the finished file', () {
    /// What the card was told, in order.
    late List<UpdateState> told;

    /// After a restart with the finished file: the first check finds the
    /// release again, and the card looks for its file.
    Future<AppUpdateController> looked({
      DigitInstaller Function(DigitInstallerConfig, {downloads.Downloader? downloader, http.Client? httpClient})
          newInstaller = DigitInstaller.new,
    }) async {
      await saveUpdate(_release(116));
      downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
      final c = unstarted(newInstaller: newInstaller);
      await c.start();
      expect(c.savedFileReady, isTrue);
      told = [];
      c.addListener(() => told.add(c.state));
      expect(await c.checkForUpdate(), UpdateOutcome.done);
      await settle();
      return c;
    }

    test('no link: the card stays, and a tap shows the failure', () async {
      final c = await looked(
        newInstaller: (config, {downloader, httpClient}) => DigitInstaller(
          DigitInstallerConfig(
            manifestUrl: config.manifestUrl,
            expectedBaseUrl: _server,
            expectedTenantId: _tenant,
            downloadUrlResolver: (_, __) async => throw const NetworkFailure('no link', null, 404),
          ),
          downloader: downloader,
          httpClient: httpClient,
        ),
      );
      expect([c.state, c.busy, c.savedFileReady], [isA<UpdateAvailable>(), isFalse, isTrue]);
      expect(told.last, same(c.state), reason: 'the card does not stay on "Preparing download"');
      expect(told.whereType<UpdateFailed>(), isEmpty);
      expect(downloader.started, isEmpty);

      expect((await tap(c, UpdateAction.update)).outcome, UpdateOutcome.done);
      await settle();
      expect(c.state, isA<UpdateFailed>());
      expect((await tap(c, UpdateAction.retry)).outcome, UpdateOutcome.done, reason: 'not stuck');
    });

    test('the storage refuses the first request: the card stays', () async {
      downloader.nextStates = [
        const downloads.DownloadStarting(),
        const downloads.DownloadFailed(
            downloads.DownloadNetworkFailure('Unexpected status 403 for ranged request')),
      ];
      final c = await looked();
      expect(downloader.started, hasLength(1));
      expect((c.state as UpdateAvailable).manifest.versionCode, 116);
      downloader.nextStates = null;
      expect((await tap(c, UpdateAction.install)).outcome, UpdateOutcome.done);
      expect(platform.installs, 1);
    });

    test('a file that this phone refuses is shown', () async {
      platform.apkIdentity =
          const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
      final c = await looked();
      await until(() => c.isRefused);
    });

    test('a transfer that began and then stopped is shown', () async {
      downloader.nextStates = [
        const downloads.DownloadStarting(),
        const downloads.DownloadInProgress(downloads.DownloadProgress(
            bytesReceived: 10, totalBytes: 100, bytesPerSecond: 1, chunksTotal: 1, chunksCompleted: 0)),
        const downloads.DownloadStarting(),
        const downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset')),
      ];
      final c = await looked();
      expect(c.state, isA<UpdateFailed>());
      expect(c.isVisible, isTrue);
    });
  });

  group('how often a sync tick checks', () {
    late DateTime clock;
    late AppUpdateController c;

    /// Requests that a tick makes [minutes] after the last one.
    Future<int> tickAfter(int minutes) async {
      clock = clock.add(Duration(minutes: minutes));
      final before = requests;
      c.onServiceRunning({'enablesManualSync': false});
      await settle();
      return requests - before;
    }

    Future<void> start(UpdateManifest offered) async {
      clock = DateTime(2026, 1, 1, 8);
      answer = _Offers(offered);
      c = await controller(now: () => clock);
      await c.checkForUpdate();
      await settle();
    }

    test('nothing shown: the number of the record, 10 when it has none', () async {
      await start(_release(113));
      expect([await tickAfter(0), await tickAfter(9), await tickAfter(1)], [1, 0, 1]);
      c.setCheckInterval(60);
      expect([await tickAfter(59), await tickAfter(1)], [0, 1]);
      c.setCheckInterval(null);
      expect(await tickAfter(10), 1);
    });

    test('Home locked: 10 minutes, whatever the record says; after the lock the number of the record', () async {
      await start(_requiredRelease(116, below: 116, lockHome: true));
      c.setCheckInterval(120);
      expect([await tickAfter(0), await tickAfter(9), await tickAfter(1)], [1, 0, 1]);

      answer = _Offers(_release(113));
      expect(await tickAfter(10), 1);
      expect(c.homeLock.value, isFalse);
      expect([await tickAfter(119), await tickAfter(1)], [0, 1]);
    });

    test('the clock is set back a day: the next tick checks, and the count starts from there', () async {
      await start(_release(113));
      c.setCheckInterval(60);
      expect(await tickAfter(0), 1);
      expect([await tickAfter(-24 * 60), await tickAfter(59), await tickAfter(1)], [1, 0, 1]);
    });

    test('a tick without internet does not count', () async {
      await start(_release(113));
      c.setCheckInterval(120);
      expect(await tickAfter(0), 1);
      connected = false;
      expect(await tickAfter(120), 0);
      connected = true;
      expect(await tickAfter(1), 1);
    });

    test('a tick that the server did not answer counts', () async {
      await start(_release(113));
      answer = _Status(503);
      expect([await tickAfter(0), await tickAfter(9), await tickAfter(1)], [1, 0, 1]);
    });
  });

  test('not on Android: the updater never starts, and a check does nothing', () async {
    expect(AppUpdateController.isSupported, isFalse, reason: 'this test runs on a computer');
    expect(await AppUpdateController.instance.checkForUpdate(), UpdateOutcome.skipped);
    expect(AppUpdateController.instance.installer, isNull);
  });

  group('files of earlier updates, at start', () {
    late _SupportFolder folder;
    setUp(() {
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = folder = _SupportFolder(tempDir.path);
      addTearDown(() => PathProviderPlatform.instance = original);
    });

    File file(String path) => File('${tempDir.path}/$path')..createSync(recursive: true);

    test('the old download folder goes, the files of today stay', () async {
      final old = file('app_flutter/digit_downloader/a');
      final today = file('digit_downloader/b');
      await (await controller()).deleteStaleDownloads();
      expect([old.existsSync(), today.existsSync()], [false, true]);
    });

    test('the folder of today cannot be read: the old one still goes', () async {
      final old = file('app_flutter/digit_downloader/a');
      final c = await controller();
      await IOOverrides.runZoned(
        c.deleteStaleDownloads,
        createDirectory: (path) => path.endsWith('digit_downloader') && !path.contains('app_flutter')
            ? _UnreadableFolder()
            : Zone.root.run(() => Directory(path)),
      );
      expect(old.existsSync(), isFalse);
    });

    test('the file of the saved release stays, also when a check confirms the release meanwhile', () async {
      final anHourAgo = DateTime.now().subtract(const Duration(hours: 1));
      final [kept, stale] = [
        for (final m in [_release(116), _release(115)])
          file('digit_downloader/${DigitInstaller.taskIdFor(m)}')..setLastModifiedSync(anHourAgo),
      ];
      await saveUpdate(_release(116));
      final c = await controller();
      folder.hold = Completer<void>();
      final deleting = c.deleteStaleDownloads();
      await c.checkForUpdate();
      expect(c.fromSaved, isFalse);
      folder.hold!.complete();
      await deleting;
      expect([kept.existsSync(), stale.existsSync()], [true, false]);
    });
  });

  group('refused releases', () {
    test('a release refused after download is not offered again after a restart', () async {
      final c = await confirmedCard(_release(116));
      platform.apkIdentity =
          const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
      await tap(c, UpdateAction.download);
      await until(() => c.isRefused);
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

    // The refused card has no button for this. A tap made just before the
    // card changed can still come through.
    test('offered after another release: a download on its card is for it, not for the other one', () async {
      for (final action in [UpdateAction.update, UpdateAction.download, UpdateAction.retry, UpdateAction.install]) {
        SharedPreferences.setMockInitialValues({
          AppUpdateController.refusalKey: encodeRefusal(manifestKey(_release(117)),
              const IdentityMismatch(field: IdentityField.packageName, expected: 'a', actual: 'b')),
        });
        final c = await confirmedCard(_release(116));
        answer = _Offers(_release(117));
        await c.checkNow();
        expect([c.isRefused, c.manifest!.versionCode], [true, 117]);

        downloader.started.clear();
        await tap(c, action);
        await settle();
        expect([downloader.started.single, c.manifest!.versionCode, await savedVersion()],
            [DigitInstaller.taskIdFor(_release(117)), 117, '2.2.117'], reason: '$action');
      }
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
        await until(() => c.isRefused);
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

    test('a failed download: the connection is named only when the server gave no answer', () {
      const noFile = 'The update file cannot be reached on the server. Try again later. If this happens again, '
          'tell the team that publishes updates.';
      const offline = 'The internet connection was lost. Tap Try again to continue the download from where it stopped.';
      for (final (reason, text) in [
        (const NetworkFailure('Unexpected status 404 for ranged request'), noFile),
        (const NetworkFailure('Unexpected status 403 for ranged request'), noFile),
        (const NetworkFailure('Unexpected status 503 for ranged request'), noFile),
        (const NetworkFailure('no link', null, 400), noFile),
        (const NetworkFailure('The answer names no usable file size'), noFile),
        (const ManifestParseFailure('No usable download link'), noFile),
        (const NetworkFailure('Connection refused'), offline),
        (const NetworkFailure('Network error (SocketTimeoutException)'), offline),
        // The sign-in page of a wifi: the connection it is.
        (const NetworkFailure('The server sent a web page instead of the file'), offline),
      ]) {
        expect(updateFailureMessage(reason), text, reason: '$reason');
      }
      // The words of both download engines, which the card looks for.
      for (final engine in [
        'lib/src/engine/ranged_answer.dart',
        'android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt',
      ]) {
        final code = File('../../packages/digit_downloader/$engine').readAsStringSync();
        expect(code, contains("The answer names no usable file size"), reason: engine);
        expect(code, contains('Unexpected status '), reason: engine);
      }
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

    test('"Install unknown apps" off, then on again: Try again downloads', () async {
      final c = await confirmedCard(_release(116));
      platform.installPermitted = false;
      expect((await update(c)).outcome, UpdateOutcome.permissionNeeded);
      platform.installPermitted = true;
      expect((await update(c, action: UpdateAction.retry)).outcome, UpdateOutcome.done);
      await settle();
      expect(c.state, isA<UpdateVerified>());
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

    test('restarts that each stop at the same byte: only 3 of them', () async {
      final c = await confirmedCard(_release(116));
      for (var i = 0; i < 6; i++) {
        downloader.queued.add(Stream.fromIterable([progressAt(10), dropped]));
      }

      await update(c);
      for (var i = 0; i < 10; i++) {
        await settle();
      }
      expect(downloader.started, hasLength(4), reason: 'the first try and 3 restarts');
      expect([c.resumingByItself, c.readyToContinue, c.state], [false, false, isA<UpdateFailed>()]);
    });

    test('restarts that each begin at zero and never get past the first stop: only 3 of them', () async {
      final c = await confirmedCard(_release(116));
      for (final bytes in [10, 6, 8, 6, 8, 6]) {
        downloader.queued.add(Stream.fromIterable([progressAt(bytes), dropped]));
      }

      await update(c);
      for (var i = 0; i < 10; i++) {
        await settle();
      }
      expect(downloader.started, hasLength(4), reason: 'the first try and 3 restarts');
      expect([c.resumingByItself, c.readyToContinue, c.state], [false, false, isA<UpdateFailed>()]);

      // A new tap counts from zero again: these all get more bytes.
      downloader.queued.clear();
      for (final bytes in [2, 4, 6, 8]) {
        downloader.queued.add(Stream.fromIterable([progressAt(bytes), dropped]));
      }
      await update(c);
      for (var i = 0; i < 8; i++) {
        await settle();
      }
      expect(downloader.started, hasLength(4 + 5));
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

  // A required update: the manifest names a version code, and every build
  // below it must take the update. The installed build is 113.
  group('required update', () {
    const amit = 'user-a';
    final release = _requiredRelease(116, below: 116);
    const dropped = downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset'));
    const skipped = (outcome: UpdateOutcome.skipped, pending: null);

    downloads.DownloadState progressAt(int bytes) => downloads.DownloadInProgress(
          downloads.DownloadProgress(
            bytesReceived: bytes,
            totalBytes: 100,
            bytesPerSecond: 1,
            chunksTotal: 1,
            chunksCompleted: 0,
          ),
        );

    Future<ActionResult> act(
      AppUpdateController c,
      UpdateAction action, {
      int? pending = 0,
      String? user = amit,
      bool Function()? mayInstallNow,
      PendingRecordCount? count,
    }) =>
        c.runAction(action,
            pendingRecords: count ?? () async => pending,
            userId: user,
            mayInstallNow: mayInstallNow);

    /// A count that answers only when the test says so.
    ({PendingRecordCount count, Completer<int?> answer, bool Function() asked}) heldCount() {
      final answer = Completer<int?>();
      var asked = false;
      return (
        count: () {
          asked = true;
          return answer.future;
        },
        answer: answer,
        asked: () => asked,
      );
    }

    /// A card with the required release, found online.
    Future<AppUpdateController> card({Duration? stopWaitingAfter}) async {
      // A fresh phone: some tests build more than one card.
      SharedPreferences.setMockInitialValues({});
      answer = _Offers(release);
      final c = await controller(stopWaitingAfter: stopWaitingAfter);
      expect(await c.checkForUpdate(), UpdateOutcome.newer);
      await settle();
      return c;
    }

    /// A run whose download is open: the returned feed sends its states.
    Future<(AppUpdateController, StreamController<downloads.DownloadState>)> downloading() async {
      final c = await card();
      final feed = StreamController<downloads.DownloadState>();
      downloader.queued.add(feed.stream);
      expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
      feed.add(progressAt(10));
      await settle();
      expect(c.requiredPhase, RequiredPhase.downloading);
      return (c, feed);
    }

    /// A run whose file is verified: the card's install step is next.
    Future<AppUpdateController> verifiedRun({Duration? stopWaitingAfter}) async {
      final c = await card(stopWaitingAfter: stopWaitingAfter);
      expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
      await settle();
      expect(c.readyToContinue, isTrue);
      expect(c.blocked, isTrue);
      return c;
    }

    /// The install step of a run; the test sends Android's events.
    Future<(AppUpdateController, Future<ActionResult>)> installing({Duration? stopWaitingAfter}) async {
      final c = await verifiedRun(stopWaitingAfter: stopWaitingAfter);
      platform.installEvents = StreamController<InstallProgressEvent>();
      final step = act(c, UpdateAction.continueUpdate);
      await until(() => platform.installs == 1);
      return (c, step);
    }

    /// The install step, with Android waiting on its confirmation screen.
    Future<(AppUpdateController, Future<ActionResult>)> onAndroidScreen({Duration? stopWaitingAfter}) async {
      final (c, step) = await installing(stopWaitingAfter: stopWaitingAfter);
      platform.installEvents!
        ..add(const InstallProgress(0.5))
        ..add(const InstallWaitingForUser(7));
      await until(() => c.requiredPhase == RequiredPhase.confirm);
      return (c, step);
    }

    /// The verified file on the card with no run: the worker cancelled.
    Future<AppUpdateController> installNowCard() async {
      final c = await verifiedRun();
      c.endRequiredRunUnlessUser('user-b');
      expect(c.blocked, isFalse);
      expect(c.state, isA<UpdateVerified>());
      return c;
    }

    /// A failed install with the file kept, and no run: "Try again" installs.
    Future<AppUpdateController> failedInstallCard() async {
      final (c, step) = await installing();
      platform.installEvents!.add(const InstallFailed(userCancelled: false, nativeStatusCode: 1, message: 'boom'));
      await platform.installEvents!.close();
      expect((await step).outcome, UpdateOutcome.done);
      expect(c.blocked, isFalse);
      expect(c.canRetryInstall, isTrue);
      return c;
    }

    group('the run', () {
      test('a required update on the card with no tap blocks nothing (D2)', () async {
        final c = await card();
        expect(c.requiredNow, isTrue);
        expect(c.blocked, isFalse);
        expect(c.requiredPhase, isNull);
      });

      test('starts at the tap, before anything is awaited', () async {
        final c = await card();
        final waits = _Waits();
        answer = waits;

        final tapped = act(c, UpdateAction.update);
        // Nothing awaited since the tap: the block is there in the same frame.
        expect(c.blocked, isTrue);
        expect(c.requiredPhase, RequiredPhase.checking);

        waits.reply.complete(_Offers(release));
        expect((await tapped).outcome, UpdateOutcome.done);
        expect(c.blocked, isTrue);
        await settle();
        expect(c.requiredPhase, RequiredPhase.verifying);
      });

      test('a normal release never starts one, and works as today', () async {
        final c = await confirmedCard(_release(116));
        expect(c.requiredNow, isFalse);

        final tapped = act(c, UpdateAction.update);
        expect(c.blocked, isFalse);
        expect((await tapped).outcome, UpdateOutcome.done);
        await settle();
        expect(c.blocked, isFalse);
        expect(c.requiredPhase, isNull);
        expect(c.readyToContinue, isTrue);
        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
        expect(c.blocked, isFalse);
      });

      test('a release required only below this build is a normal one', () async {
        final c = await confirmedCard(_requiredRelease(116, below: 113));
        expect(c.requiredNow, isFalse);
        final tapped = act(c, UpdateAction.update);
        expect(c.blocked, isFalse);
        await tapped;
        expect(c.blocked, isFalse);
      });

      test('a tap with no known user starts none: nothing is asked or downloaded', () async {
        final c = await card();
        final before = requests;
        // Before the internet check: offline, the answer is still about records.
        connected = false;

        expect(await act(c, UpdateAction.update, user: null), (outcome: UpdateOutcome.recordsWaiting, pending: null));
        expect(c.blocked, isFalse);
        expect(c.busy, isFalse);
        expect(requests, before);
        expect(downloader.started, isEmpty);
      });

      test('a tap while another is handled is busy and starts none', () async {
        final c = await card();
        final waits = _Waits();
        answer = waits;
        final first = tap(c, UpdateAction.download);
        await settle();
        expect(c.busy, isTrue);

        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.busy);
        expect(c.blocked, isFalse);

        waits.reply.complete(_Offers(release));
        await first;
      });

      test('one tap downloads, verifies and installs, with no second tap (D5)', () async {
        final c = await verifiedRun();
        expect(c.requiredPhase, RequiredPhase.verifying);
        expect(platform.installs, 0);

        expect(c.continueAllowedFor(amit), isTrue);
        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
        expect(c.blocked, isTrue, reason: 'Android closes the app: the block stays until then');
        expect(c.requiredPhase, RequiredPhase.installing);
      });

      test('the install step waits again when the app is not in front, and the block stays', () async {
        final c = await verifiedRun();
        expect((await act(c, UpdateAction.continueUpdate, mayInstallNow: () => false)).outcome, UpdateOutcome.skipped);
        expect(c.blocked, isTrue);
        expect(c.readyToContinue, isTrue);
        expect(platform.installs, 0);

        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
      });

      test('"Install now" and "Try again" each start one', () async {
        var c = await installNowCard();
        var tapped = act(c, UpdateAction.install);
        expect(c.blocked, isTrue);
        await tapped;
        expect(platform.installs, 1);

        platform.installs = 0;
        c = await failedInstallCard();
        platform.installEvents = null;
        tapped = act(c, UpdateAction.retry);
        expect(c.blocked, isTrue);
        await tapped;
        expect(platform.installs, 2, reason: 'the failed one, then this one');
      });
    });

    group('the run, at its edges', () {
      test('a tap while the saved update is still read waits for it, then goes on', () async {
        final held = _HeldFileCheckDownloader(apkPath)..hold = Completer<bool>();
        downloader = held;
        await saveUpdate(release);
        answer = _Offers(release);
        final c = unstarted();
        await until(() => c.state is UpdateAvailable);

        final tapped = act(c, UpdateAction.update);
        expect(c.blocked, isTrue);
        await settle();
        expect(requests, 0, reason: 'the saved file is still looked for');
        expect(c.requiredPhase, RequiredPhase.checking);

        held.hold!.complete(false);
        expect((await tapped).outcome, UpdateOutcome.done);
        expect(requests, 1);
      });

      test('an unreadable build number: the release is a normal one', () async {
        SharedPreferences.setMockInitialValues({});
        answer = _Offers(release);
        final c = unstarted(buildNumber: '');
        await c.start();
        expect(await c.checkForUpdate(), UpdateOutcome.newer);
        await settle();
        expect(c.requiredNow, isFalse);
        expect(c.reminderDue(amit), isFalse);
      });

      test('after the worker confirmed, every further report from Android still reads "installing"', () async {
        final (c, step) = await onAndroidScreen();
        platform.installEvents!.add(const InstallProgress(0.6));
        await until(() => c.requiredPhase == RequiredPhase.installing);
        final first = (c.state as UpdateInstalling).fraction;

        platform.installEvents!.add(const InstallProgress(0.7));
        await until(() => c.state is UpdateInstalling && (c.state as UpdateInstalling).fraction != first);
        expect(c.requiredPhase, RequiredPhase.installing);

        platform.installEvents!.add(const InstallSucceeded());
        await platform.installEvents!.close();
        await step;
      });
    });

    group('ends, and the worker is back on Home', () {
      test('no internet at the tap', () async {
        final c = await card();
        connected = false;
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.noInternet);
        expect(c.blocked, isFalse);
        expect(downloader.started, isEmpty);
      });

      test('the server is not reached', () async {
        final c = await card();
        answer = _Drops();
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.unreachable);
        expect(c.blocked, isFalse);
        expect(downloader.started, isEmpty);
      });

      test('a newer release is offered: the card shows it', () async {
        final c = await card();
        final covered = <int?>[];
        c.addListener(() {
          if (c.blocked) covered.add(c.manifest?.versionCode);
        });
        answer = _Offers(_requiredRelease(117, below: 116));
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.newer);
        expect(covered, isNotEmpty);
        expect(covered, everyElement(116), reason: 'the block never covers a release other than its own');
        expect(c.blocked, isFalse);
        expect(c.manifest!.versionCode, 117);
        expect(downloader.started, isEmpty);
      });

      test('the release is no longer offered', () async {
        final c = await card();
        answer = _Offers(_release(113));
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.upToDate);
        expect(c.blocked, isFalse);
        expect(c.isVisible, isFalse);
      });

      test('"Install unknown apps" is off: the card says so, nothing downloads', () async {
        final c = await card();
        platform.installPermitted = false;
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.permissionNeeded);
        expect(c.blocked, isFalse);
        expect((c.state as UpdateFailed).reason, isA<InstallUnknownAppsNotPermitted>());
        expect(downloader.started, isEmpty);
      });

      test('records wait at the tap: nothing downloads (D3)', () async {
        final c = await card();
        expect(await act(c, UpdateAction.update, pending: 1), (outcome: UpdateOutcome.recordsWaiting, pending: 1));
        expect(c.blocked, isFalse);
        expect(downloader.started, isEmpty);
        expect(c.updateRequested, isFalse);
      });

      test('the count is unknown at the tap: nothing downloads (D3)', () async {
        final c = await card();
        expect(await act(c, UpdateAction.update, pending: null), (outcome: UpdateOutcome.recordsWaiting, pending: null));
        expect(c.blocked, isFalse);
        expect(downloader.started, isEmpty);
      });

      test('the count cannot be read at the tap: as unknown', () async {
        final c = await card();
        expect(await act(c, UpdateAction.update, count: () async => throw StateError('no user')),
            (outcome: UpdateOutcome.recordsWaiting, pending: null));
        expect(c.blocked, isFalse);
        expect(downloader.started, isEmpty);
      });

      test('a download failure that does not restart by itself: the card shows it', () async {
        final c = await card();
        downloader.queued.add(Stream.fromIterable([
          const downloads.DownloadFailed(
            downloads.DownloadNetworkFailure('Unexpected status 404 for ranged request'),
          ),
        ]));
        await act(c, UpdateAction.update);
        await settle();
        await settle();
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateFailed>());
        expect(c.isVisible, isTrue);
        expect(downloader.started, hasLength(1));
      });

      test('a dropped download restarts by itself 3 times under the block; the fourth drop ends it', () async {
        final c = await card();
        for (var i = 0; i < 4; i++) {
          downloader.queued.add(Stream.fromIterable([dropped]));
        }
        await act(c, UpdateAction.update);
        for (var i = 0; i < 6; i++) {
          await settle();
        }
        expect(downloader.started, hasLength(4), reason: 'the first try and 3 restarts');
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateFailed>());
      });

      test('a restart that works keeps the block, and the install step follows', () async {
        final c = await card();
        downloader.queued.add(Stream.fromIterable([progressAt(10), dropped]));
        await act(c, UpdateAction.update);
        await settle();
        await settle();
        expect(downloader.started, hasLength(2));
        expect(c.blocked, isTrue);
        expect(c.readyToContinue, isTrue);
      });

      test('the install step is offline', () async {
        final c = await verifiedRun();
        connected = false;
        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.noInternet);
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateVerified>());
        expect(platform.installs, 0);
      });

      test('the install step finds a newer release', () async {
        final c = await verifiedRun();
        answer = _Offers(_requiredRelease(117, below: 116));
        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.newer);
        expect(c.blocked, isFalse);
        expect(platform.installs, 0);
      });

      test('a record saved during the download: the install step installs nothing (D3)', () async {
        final c = await verifiedRun();
        expect(await act(c, UpdateAction.continueUpdate, pending: 1), (outcome: UpdateOutcome.recordsWaiting, pending: 1));
        expect(c.blocked, isFalse);
        expect(platform.installs, 0);
        expect(c.readyToContinue, isFalse);
      });

      test('the count is unknown at the install step (D3)', () async {
        final c = await verifiedRun();
        expect((await act(c, UpdateAction.continueUpdate, pending: null)).outcome, UpdateOutcome.recordsWaiting);
        expect(c.blocked, isFalse);
        expect(platform.installs, 0);
      });

      test('another user, or no one, is logged in at the install step', () async {
        var c = await verifiedRun();
        expect(c.continueAllowedFor('user-b'), isFalse);
        expect(c.blocked, isFalse);
        expect(c.readyToContinue, isFalse);

        c = await verifiedRun();
        expect(c.continueAllowedFor(null), isFalse);
        expect(c.blocked, isFalse);
      });

      test('the logged-in user changes: the same user keeps the run, anyone else ends it', () async {
        final (c, feed) = await downloading();
        c.endRequiredRunUnlessUser(amit);
        expect(c.blocked, isTrue);

        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);
        expect(c.updateRequested, isFalse, reason: 'nothing installs without a new tap');
        await feed.close();

        final (again, feed2) = await downloading();
        again.endRequiredRunUnlessUser(null);
        expect(again.blocked, isFalse);
        await feed2.close();
      });

      test('Android reports an install failure: the card shows it with Try again', () async {
        final c = await failedInstallCard();
        expect(c.state, isA<UpdateFailed>());
        expect(c.isVisible, isTrue);
        expect(c.busy, isFalse);
      });

      test('the worker cancels on the Android screen', () async {
        final (c, step) = await onAndroidScreen();
        platform.installEvents!.add(const InstallFailed(userCancelled: true));
        await platform.installEvents!.close();
        await step;
        expect(c.blocked, isFalse);
        expect((c.state as UpdateFailed).reason, isA<UserCancelled>());
        expect(c.canRetryInstall, isTrue);
        expect(platform.abandoned, isEmpty);
      });

      test('"Open install screen" brings the Android screen back while blocked', () async {
        final (c, _) = await onAndroidScreen();
        await c.openInstallConfirmation();
        expect(platform.opened, [7]);
        expect(c.requiredPhase, RequiredPhase.confirm);
      });

      test('"Open install screen" when Android dropped the install: the card shows the failure', () async {
        final (c, step) = await onAndroidScreen();
        platform.openAnswer = false;
        await c.openInstallConfirmation();
        await step;
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateFailed>());
        expect(c.isVisible, isTrue);
      });

      test('an install that ends with an error', () async {
        final (c, step) = await installing();
        expect(c.requiredPhase, RequiredPhase.copying);
        platform.installEvents!.addError(StateError('channel'));
        await expectLater(step, throwsStateError);
        expect(c.blocked, isFalse);
        expect(c.busy, isFalse);

        // The "install was called" mark is gone: a new tap is not yet copying.
        platform.installEvents = null;
        final waits = _Waits();
        answer = waits;
        final again = act(c, UpdateAction.install);
        expect(c.requiredPhase, RequiredPhase.verifying);
        waits.reply.complete(_Offers(release));
        await again;
        expect(platform.installs, 2);
      });

      test('an install that ends with an error after Android reported progress', () async {
        final (c, step) = await installing();
        platform.installEvents!.add(const InstallProgress(0.3));
        await until(() => c.state is UpdateInstalling);
        expect(c.requiredPhase, RequiredPhase.copying);

        platform.installEvents!.addError(StateError('channel'));
        await expectLater(step, throwsStateError);
        expect(c.blocked, isFalse, reason: 'not covered with no Cancel until "Stop waiting"');
        expect(c.busy, isFalse);
      });
    });

    group('a run that ends part-way', () {
      test('while the connection is looked up: the tap ends with nothing to show', () async {
        final c = await card();
        final before = requests;
        connected = false;
        connectionHold = Completer<void>();
        final tapped = act(c, UpdateAction.update);
        await settle();
        expect(c.requiredPhase, RequiredPhase.checking);

        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);
        connectionHold!.complete();
        expect(await tapped, skipped, reason: 'no "No internet" message after Cancel');
        expect(requests, before);
        expect(c.busy, isFalse);
      });

      test('right at the tap: the block ends at once, the server is not asked', () async {
        final c = await card();
        final before = requests;
        // Offline too: the cancelled tap says nothing about the internet.
        connected = false;

        final tapped = act(c, UpdateAction.update);
        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse, reason: 'in the same frame (D2)');

        expect(await tapped, skipped);
        expect(requests, before);
        expect(c.busy, isFalse);
      });

      test('while the server is asked: the tap does nothing more (no permission, no count, no download)',
          () async {
        final c = await card();
        final waits = _Waits();
        answer = waits;
        platform.installPermitted = false;
        var counted = 0;

        final tapped = act(c, UpdateAction.update, count: () async {
          counted++;
          return 2;
        });
        await settle();
        expect(c.requiredPhase, RequiredPhase.checking);
        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);

        // A second tap while the first still waits is refused, and changes nothing.
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.busy);
        expect(c.blocked, isFalse);

        waits.reply.complete(_Offers(release));
        expect(await tapped, skipped);
        await settle();
        expect(c.state, isA<UpdateAvailable>(), reason: 'no "Permission needed" view after Cancel');
        expect(counted, 0);
        expect(downloader.started, isEmpty);
        expect(c.busy, isFalse);
      });

      test('while the server is asked, and it then offers a newer release: nothing is shown', () async {
        final c = await card();
        final waits = _Waits();
        answer = waits;
        final tapped = act(c, UpdateAction.update);
        await settle();
        c.endRequiredRunUnlessUser('user-b');

        waits.reply.complete(_Offers(_requiredRelease(117, below: 116)));
        expect(await tapped, skipped, reason: 'no "a newer version is available" popup after Cancel');
        expect(c.manifest!.versionCode, 116);
      });

      test('while the install permission is read: no "Permission needed" view', () async {
        final held = _HeldPermissionPlatform();
        platform = held;
        DigitInstallerPlatform.instance = held;
        final c = await card();

        final tapped = act(c, UpdateAction.update);
        await until(() => held.asked);
        c.endRequiredRunUnlessUser('user-b');
        held.answer.complete(false);

        expect(await tapped, skipped);
        expect(c.state, isA<UpdateAvailable>());
        expect(downloader.started, isEmpty);
      });

      test('while records are counted at the tap: no download and no popup', () async {
        for (final pending in [0, 2]) {
          downloader.started.clear();
          final c = await card();
          final held = heldCount();
          final tapped = act(c, UpdateAction.update, count: held.count);
          await until(held.asked);
          c.endRequiredRunUnlessUser('user-b');
          held.answer.complete(pending);

          expect(await tapped, skipped, reason: 'count $pending');
          await settle();
          expect(downloader.started, isEmpty, reason: 'count $pending');
          expect(c.updateRequested, isFalse);
        }
      });

      test('while the download is prepared: it goes on, nothing installs', () async {
        final c = await card();
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        expect(c.requiredPhase, RequiredPhase.preparing);

        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);
        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
        expect(c.state, isA<UpdateVerified>());
        expect(c.readyToContinue, isFalse);
        expect(platform.installs, 0);
      });

      test('during the download: it goes on and ends at "Install now", nothing installs', () async {
        final (c, feed) = await downloading();

        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);
        expect(c.updateRequested, isFalse);
        expect(c.state, isA<UpdateDownloading>(), reason: 'the download is not stopped (ruling 1)');

        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
        expect(c.state, isA<UpdateVerified>());
        expect(c.readyToContinue, isFalse);
        expect(platform.installs, 0);
        expect(downloader.started, hasLength(1));
      });

      test('while a stopped download waits to restart: it does not restart', () async {
        final (c, feed) = await downloading();
        connected = false;
        feed.add(dropped);
        await feed.close();
        await settle();
        expect(c.requiredPhase, RequiredPhase.waiting);

        c.cancelRequiredUpdate();
        expect(c.blocked, isFalse);
        expect(c.resumingByItself, isFalse);

        connected = true;
        connectivity.add(true);
        await settle();
        await settle();
        expect(downloader.started, hasLength(1));
        expect(c.state, isA<UpdateFailed>());
      });

      test('with the file verified: "Install now" is left, and the install step does nothing', () async {
        final c = await installNowCard();
        expect(c.readyToContinue, isFalse);
        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.skipped);
        expect(platform.installs, 0);
      });

      test('while records are counted at the install step: nothing installs, no popup', () async {
        for (final pending in [0, 1]) {
          platform.installs = 0;
          final c = await verifiedRun();
          final held = heldCount();
          final step = act(c, UpdateAction.continueUpdate, count: held.count);
          await until(held.asked);
          expect(c.requiredPhase, RequiredPhase.verifying);
          c.endRequiredRunUnlessUser('user-b');
          held.answer.complete(pending);

          expect(await step, skipped, reason: 'count $pending');
          expect(platform.installs, 0, reason: 'count $pending');
          expect(c.readyToContinue, isFalse);
        }
      });

      test('while records are counted after "Install now": nothing installs, no popup', () async {
        for (final pending in [0, 2]) {
          platform.installs = 0;
          final c = await installNowCard();
          final held = heldCount();
          final tapped = act(c, UpdateAction.install, count: held.count);
          await until(held.asked);
          c.endRequiredRunUnlessUser('user-b');
          held.answer.complete(pending);

          expect(await tapped, skipped, reason: 'count $pending');
          expect(platform.installs, 0, reason: 'count $pending');
        }
      });

      test('"Back to Home" does nothing in checking, preparing, downloading or verifying (D9)', () async {
        // checking
        var c = await card();
        final waits = _Waits();
        answer = waits;
        final tapped = act(c, UpdateAction.update);
        await settle();
        expect(c.requiredPhase, RequiredPhase.checking);
        c.cancelRequiredUpdate();
        expect(c.blocked, isTrue, reason: 'checking');
        waits.reply.complete(_Offers(release));
        await tapped;

        // preparing
        c = await card();
        downloader.queued.add(StreamController<downloads.DownloadState>().stream);
        await act(c, UpdateAction.update);
        expect(c.requiredPhase, RequiredPhase.preparing);
        c.cancelRequiredUpdate();
        expect(c.blocked, isTrue, reason: 'preparing');

        // downloading
        final (d, _) = await downloading();
        d.cancelRequiredUpdate();
        expect(d.blocked, isTrue, reason: 'downloading');

        // verifying
        final v = await verifiedRun();
        expect(v.requiredPhase, RequiredPhase.verifying);
        v.cancelRequiredUpdate();
        expect(v.blocked, isTrue, reason: 'verifying');
      });

      test('does nothing while the file is copied, on the Android screen, or while it installs', () async {
        final (c, step) = await installing();
        expect(c.requiredPhase, RequiredPhase.copying);
        c.cancelRequiredUpdate();
        expect(c.blocked, isTrue);

        platform.installEvents!.add(const InstallProgress(0.2));
        await until(() => c.state is UpdateInstalling);
        expect(c.requiredPhase, RequiredPhase.copying);
        c.cancelRequiredUpdate();
        expect(c.blocked, isTrue);

        platform.installEvents!.add(const InstallWaitingForUser(7));
        await until(() => c.requiredPhase == RequiredPhase.confirm);
        c.cancelRequiredUpdate();
        expect(c.blocked, isTrue);
        expect(platform.abandoned, isEmpty, reason: 'ruling 5: the worker cancels on the Android screen');

        platform.installEvents!.add(const InstallProgress(0.9));
        await until(() => c.requiredPhase == RequiredPhase.installing);
        c.cancelRequiredUpdate();
        expect(c.blocked, isTrue);

        platform.installEvents!.add(const InstallSucceeded());
        await platform.installEvents!.close();
        await step;
        expect(c.blocked, isTrue);
      });

      test('with no run does nothing', () async {
        final c = await card();
        var notified = 0;
        c.addListener(() => notified++);
        c.cancelRequiredUpdate();
        c.stopWaitingForInstall();
        c.endRequiredRunUnlessUser('user-b');
        expect(notified, 0);
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
      });
    });

    group('rules on every button', () {
      test('"Update anyway" and "Install anyway" do nothing, and ask the server nothing', () async {
        final c = await card();
        final before = requests;
        var notified = 0;
        c.addListener(() => notified++);
        expect(await act(c, UpdateAction.updateAnyway, pending: 2), skipped);
        expect(notified, 0, reason: 'nothing is changed: the card does not even show "checking"');
        expect(requests, before);
        expect(c.busy, isFalse);
        expect(downloader.started, isEmpty);

        final v = await installNowCard();
        final asked = requests;
        expect(await act(v, UpdateAction.installAnyway, pending: 2), skipped);
        expect(await act(v, UpdateAction.updateAnyway, pending: 2), skipped);
        expect(requests, asked);
        expect(platform.installs, 0);

        final f = await failedInstallCard();
        expect(await act(f, UpdateAction.installAnyway, pending: 2), skipped);
        expect(platform.installs, 1, reason: 'only the install that failed');
      });

      test('"Install now" needs a count of 0', () async {
        final c = await installNowCard();
        expect(await act(c, UpdateAction.install, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
        expect(await act(c, UpdateAction.install, pending: null), (outcome: UpdateOutcome.recordsWaiting, pending: null));
        expect(c.blocked, isFalse);
        expect(platform.installs, 0);

        expect((await act(c, UpdateAction.install)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
      });

      test('"Update now" on a verified file installs only with a count of 0', () async {
        final c = await installNowCard();
        expect(await act(c, UpdateAction.update, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
        expect(platform.installs, 0);
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
      });

      test('"Try again" after a failed install needs a count of 0', () async {
        final c = await failedInstallCard();
        platform.installEvents = null;
        expect(await act(c, UpdateAction.retry, pending: 1), (outcome: UpdateOutcome.recordsWaiting, pending: 1));
        expect(c.blocked, isFalse);
        expect(platform.installs, 1);

        expect((await act(c, UpdateAction.retry)).outcome, UpdateOutcome.done);
        expect(platform.installs, 2);
      });

      test('"Try again" when the verified file is gone counts first, then runs the whole update', () async {
        final c = await installNowCard();
        await File(apkPath).delete();
        await act(c, UpdateAction.install);
        expect(c.state, isA<UpdateFailed>());
        expect(c.canRetryInstall, isFalse);
        expect(c.blocked, isFalse);
        final started = downloader.started.length;

        expect(await act(c, UpdateAction.retry, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
        expect(downloader.started, hasLength(started), reason: 'the count comes before the download');

        await File(apkPath).writeAsBytes([1, 2, 3]);
        expect((await act(c, UpdateAction.retry)).outcome, UpdateOutcome.done);
        await settle();
        expect(downloader.started, hasLength(started + 1));
        expect(c.blocked, isTrue);
        expect(c.readyToContinue, isTrue, reason: 'the card installs it, as after "Update now"');
      });

      test('"Install now" on a file not checked yet counts first, restarts after a drop, and the card installs',
          () async {
        await saveUpdate(release);
        answer = _Offers(release);
        downloader.completeTaskIds.add(DigitInstaller.taskIdFor(release));
        final c = await controller();
        expect(c.savedFileReady, isTrue);
        expect(c.requiredNow, isTrue);

        expect(await act(c, UpdateAction.install, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
        expect(downloader.started, isEmpty, reason: 'the count comes before the file is checked or fetched');
        expect(c.blocked, isFalse);

        downloader.queued.add(Stream.fromIterable([progressAt(10), dropped]));
        expect((await act(c, UpdateAction.install)).outcome, UpdateOutcome.done);
        expect(c.updateRequested, isTrue, reason: 'the tap does not wait for the download');
        await settle();
        await settle();
        expect(downloader.started, hasLength(2), reason: 'a drop restarts by itself');
        expect(c.blocked, isTrue);
        expect(c.readyToContinue, isTrue);
        expect(platform.installs, 0);

        expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
      });

      test('a one-tap update that becomes required while it downloads stops at its install step', () async {
        final c = await confirmedCard(_release(116));
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
        feed.add(progressAt(10));
        await settle();
        answer = _Offers(release);
        expect(await c.checkNow(), UpdateOutcome.busy, reason: 'a running download is never interrupted');
        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
        expect(c.blocked, isFalse);
        expect(c.requiredNow, isFalse, reason: 'no answer was read since');
        expect(c.readyToContinue, isTrue);
        final before = requests;

        expect(await act(c, UpdateAction.continueUpdate), (outcome: UpdateOutcome.becameRequired, pending: null));
        expect(requests, before + 1);
        expect(c.requiredNow, isTrue);
        expect(c.blocked, isFalse);
        expect(c.updateRequested, isFalse);
        expect(c.readyToContinue, isFalse, reason: "the card's timer stops asking");
        expect(platform.installs, 0);

        // "Install now" then follows the required rules.
        expect((await act(c, UpdateAction.install, pending: 2)).outcome, UpdateOutcome.recordsWaiting);
        expect(platform.installs, 0);
      });

      test(
          '"Install now" on a saved copy with no number, when the server\'s copy has one: '
          'nothing installs, and the next tap is the required update', () async {
        // Found earlier as a normal release, with its file on the phone; the
        // server now marks the same file required. The number arrives with
        // the server's answer, inside the tap.
        await saveUpdate(_release(116));
        downloader.completeTaskIds.add(DigitInstaller.taskIdFor(release));
        answer = _Offers(release);
        final c = await controller();
        expect(c.requiredNow, isFalse);
        expect(c.state, isNot(isA<UpdateVerified>()));
        final blockedSeen = <bool>[];
        c.addListener(() => blockedSeen.add(c.blocked));

        final first = await act(c, UpdateAction.install);
        expect(first, (outcome: UpdateOutcome.becameRequired, pending: null));
        expect(platform.installs, 0, reason: 'a required update installs only under its block');
        expect(blockedSeen, isNot(contains(true)), reason: 'the block starts at a tap, not half-way through one');
        expect(c.busy, isFalse);
        expect(c.state, isA<UpdateAvailable>());
        expect(downloader.started, isEmpty, reason: 'it stops before the file check');
        expect(c.requiredNow, isTrue, reason: 'the card now shows it as required');

        // The next tap is a required update from its first step.
        expect(await act(c, UpdateAction.install, pending: 2), (outcome: UpdateOutcome.recordsWaiting, pending: 2));
        expect(platform.installs, 0);
        expect((await act(c, UpdateAction.install)).outcome, UpdateOutcome.done);
        await settle();
        expect(c.readyToContinue, isTrue);
        expect(c.blocked, isTrue);
        expect(platform.installs, 0, reason: 'the card starts the install step');
        platform.installEvents = StreamController<InstallProgressEvent>();
        final step = act(c, UpdateAction.continueUpdate);
        await until(() => platform.installs == 1);
        expect(c.blocked, isTrue);
        platform.installEvents!.add(const InstallSucceeded());
        await platform.installEvents!.close();
        expect((await step).outcome, UpdateOutcome.done);
      });

      test('"Install now" on a saved copy with no number installs when the server\'s copy has none either',
          () async {
        await saveUpdate(_release(116));
        downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
        answer = _Offers(_release(116));
        final c = await controller();

        expect((await act(c, UpdateAction.install)).outcome, UpdateOutcome.done);
        expect(platform.installs, 1);
        expect(c.blocked, isFalse);
      });

      test('the install step needs a count of 0, whatever an older request agreed to', () async {
        // A normal one-tap update whose worker agreed to 3 unsynced records;
        // with the file verified, a check in the menu finds it required.
        final c = await confirmedCard(_release(116));
        expect((await act(c, UpdateAction.update, pending: 3)).outcome, UpdateOutcome.recordsWaiting);
        final anyway = await c.runAction(UpdateAction.updateAnyway,
            pendingRecords: () async => 3, userId: amit, agreedPending: 3);
        expect(anyway.outcome, UpdateOutcome.done);
        await settle();
        answer = _Offers(release);
        expect(await c.checkNow(), UpdateOutcome.done);
        expect(c.requiredNow, isTrue);
        expect(c.readyToContinue, isTrue);

        // "Install now" with no internet starts a run and leaves that request.
        connected = false;
        expect((await act(c, UpdateAction.install)).outcome, UpdateOutcome.noInternet);
        expect(c.readyToContinue, isTrue);
        connected = true;

        final step = await act(c, UpdateAction.continueUpdate, pending: 2);
        expect(platform.installs, 0, reason: '2 records are not synced');
        expect(step, (outcome: UpdateOutcome.recordsWaiting, pending: 2));
        expect(c.blocked, isFalse);
      });

      test('"Install now" shows "Preparing to install" before Android reports anything', () async {
        final c = await installNowCard();
        platform.installEvents = StreamController<InstallProgressEvent>();
        final tapped = act(c, UpdateAction.install);
        await until(() => platform.installs == 1);

        expect(c.state, isA<UpdateVerified>());
        expect(c.requiredPhase, RequiredPhase.copying);

        platform.installEvents!.add(const InstallSucceeded());
        await platform.installEvents!.close();
        await tapped;
      });

      test('so does "Try again" after a failed install', () async {
        final c = await failedInstallCard();
        platform.installEvents = StreamController<InstallProgressEvent>();
        final tapped = act(c, UpdateAction.retry);
        await until(() => platform.installs == 2);

        expect(c.state, isA<UpdateFailed>());
        expect(c.requiredPhase, RequiredPhase.copying);

        platform.installEvents!.add(const InstallSucceeded());
        await platform.installEvents!.close();
        await tapped;
      });
    });

    group('"Stop waiting"', () {
      const quiet = Duration(milliseconds: 150);

      /// Runs [body] with the quiet time in the test's hand: it ends only at
      /// [timeUp]. For tests that check that the button is NOT there yet: on a
      /// busy machine, 150 real milliseconds are over before the check.
      late List<_HandTimer> quietTimes;
      Future<void> byHand(Future<void> Function() body) {
        quietTimes = [];
        return runZoned(body, zoneSpecification: ZoneSpecification(createTimer: (_, parent, zone, duration, callback) {
          if (duration != quiet) return parent.createTimer(zone, duration, callback);
          quietTimes.add(_HandTimer(callback));
          return quietTimes.last;
        }));
      }

      _HandTimer running() => quietTimes.singleWhere((t) => t.isActive);
      void timeUp(AppUpdateController c) {
        running().end();
        expect(c.canStopWaiting, isTrue);
      }

      test('is offered only after a quiet time: in the copy, on the Android screen and while installing',
          () => byHand(() async {
        final (c, step) = await installing(stopWaitingAfter: quiet);
        expect(c.canStopWaiting, isFalse);
        c.stopWaitingForInstall();
        expect(c.blocked, isTrue, reason: 'not offered yet: does nothing');

        timeUp(c);
        expect(c.requiredPhase, RequiredPhase.copying);

        platform.installEvents!.add(const InstallWaitingForUser(7));
        await until(() => c.requiredPhase == RequiredPhase.confirm);
        expect(c.canStopWaiting, isFalse, reason: 'a report from Android starts the wait again');
        timeUp(c);

        platform.installEvents!.add(const InstallProgress(0.9));
        await until(() => c.requiredPhase == RequiredPhase.installing);
        expect(c.canStopWaiting, isFalse);
        timeUp(c);

        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        expect(c.canStopWaiting, isFalse);
        expect(platform.abandoned, isEmpty, reason: 'nothing waits for a confirmation');

        platform.installEvents!.add(const InstallSucceeded());
        await platform.installEvents!.close();
        await step;
      }));

      test('is offered while a verified file waits for the install step (D9), and leaves "Install now"',
          () async {
        final c = await verifiedRun(stopWaitingAfter: quiet);
        expect(c.requiredPhase, RequiredPhase.verifying);
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateVerified>(), reason: 'a verified file is kept: no failure is set');
      });

      test('is offered in checking when the server does not answer, and ends the run', () async {
        final c = await card(stopWaitingAfter: quiet);
        final waits = _Waits();
        answer = waits;
        final tapped = act(c, UpdateAction.update);
        await settle();
        expect(c.requiredPhase, RequiredPhase.checking);
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        waits.reply.complete(_Offers(release));
        expect(await tapped, skipped);
      });

      test('a new phase with no report from the installer starts the wait again', () => byHand(() async {
        final c = await card(stopWaitingAfter: quiet);
        final waits = _Waits();
        answer = waits;
        downloader.queued.add(StreamController<downloads.DownloadState>().stream);
        final tapped = act(c, UpdateAction.update);
        await settle();
        expect(c.requiredPhase, RequiredPhase.checking);
        timeUp(c);

        waits.reply.complete(_Offers(release));
        await tapped;
        expect(c.requiredPhase, RequiredPhase.preparing);
        expect(c.canStopWaiting, isFalse, reason: 'checking -> preparing is progress');
      }));

      test('preparing with no report from the downloader: "Stop waiting" sets a failure', () async {
        final c = await card(stopWaitingAfter: quiet);
        downloader.queued.add(StreamController<downloads.DownloadState>().stream);
        await act(c, UpdateAction.update);
        expect(c.requiredPhase, RequiredPhase.preparing);
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        final failed = c.state;
        expect(failed, isA<UpdateFailed>(), reason: 'the installer says "initializing" at once');
        expect(((failed as UpdateFailed).reason as UnknownFailure).error, 'No progress for 5 minutes');
      });

      test('preparing after the start reported: "Stop waiting" sets a failure, so the card is not left busy',
          () async {
        final c = await card(stopWaitingAfter: quiet);
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        feed.add(const downloads.DownloadStarting());
        await until(() => c.state is UpdateInitializing);
        await until(() => c.canStopWaiting);

        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        final failed = c.state;
        expect(failed, isA<UpdateFailed>());
        final reason = (failed as UpdateFailed).reason;
        expect(reason, isA<UnknownFailure>());
        expect((reason as UnknownFailure).error, 'No progress for 5 minutes');
        expect(await c.checkForUpdate(), isNot(UpdateOutcome.busy), reason: 'nothing works any more');
      });

      test('verifying with no end: "Stop waiting" sets a failure', () async {
        final held = _HeldIdentityPlatform();
        platform = held;
        DigitInstallerPlatform.instance = held;
        final c = await card(stopWaitingAfter: quiet);
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        feed.add(downloads.DownloadCompleted(apkPath));
        await until(() => held.asked);
        expect(c.state, isA<UpdateVerifying>());
        await until(() => c.canStopWaiting);

        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateFailed>());
        expect(((c.state as UpdateFailed).reason as UnknownFailure).error, 'No progress for 5 minutes');
      });

      test('a download held at the same bytes gets the button; one that moves does not', () => byHand(() async {
        final c2 = await card(stopWaitingAfter: quiet);
        final feed2 = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed2.stream);
        await act(c2, UpdateAction.update);
        feed2.add(progressAt(10));
        await until(() => c2.requiredPhase == RequiredPhase.downloading);

        // A report with more bytes starts the quiet time again.
        for (var bytes = 11; bytes < 20; bytes++) {
          final before = running();
          feed2.add(progressAt(bytes));
          await settle();
          expect(running(), isNot(same(before)), reason: 'bytes $bytes');
          expect(c2.canStopWaiting, isFalse, reason: 'bytes $bytes');
        }
        // A report with the same bytes does not.
        final last = running();
        feed2.add(progressAt(19));
        await settle();
        expect(running(), same(last));
        timeUp(c2);
        // New bytes take the button away again.
        feed2.add(progressAt(25));
        await settle();
        expect(c2.canStopWaiting, isFalse);
        expect(c2.blocked, isTrue);
      }));

      test('is not offered while the download waits to restart ("Back to Home" is there)', () async {
        final c = await card(stopWaitingAfter: quiet);
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        feed.add(progressAt(10));
        await settle();
        connected = false;
        feed.add(dropped);
        await feed.close();
        await settle();
        expect(c.requiredPhase, RequiredPhase.waiting);
        await Future<void>.delayed(quiet * 3);
        expect(c.canStopWaiting, isFalse);
      });

      test('during the copy: a confirmation that arrives later is dropped', () => byHand(() async {
        final (c, step) = await installing(stopWaitingAfter: quiet);
        platform.installEvents!.add(const InstallProgress(0.2));
        await settle();
        timeUp(c);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);

        platform.installEvents!.add(const InstallWaitingForUser(7));
        await until(() => platform.abandoned.isNotEmpty);
        expect(platform.abandoned, [7]);
        await step;
        expect(c.state, isA<UpdateVerified>());
        expect(c.busy, isFalse);
        expect(platform.opened, isEmpty);
      }));

      test(
          'during the copy, and the check of the tap lifted the requirement: '
          'a confirmation that arrives later is dropped', () => byHand(() async {
        final c = await card(stopWaitingAfter: quiet);
        answer = _Offers(_release(116));
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
        await settle();
        expect([c.requiredNow, c.blocked, c.readyToContinue], [false, true, true]);
        platform.installEvents = StreamController<InstallProgressEvent>();
        final step = act(c, UpdateAction.continueUpdate);
        await until(() => platform.installs == 1);
        platform.installEvents!.add(const InstallProgress(0.2));
        await settle();
        timeUp(c);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);

        platform.installEvents!.add(const InstallWaitingForUser(7));
        await until(() => platform.abandoned.isNotEmpty);
        expect(platform.abandoned, [7]);
        await step;
        expect(c.state, isA<UpdateVerified>());
        expect(c.busy, isFalse);
        expect(platform.opened, isEmpty);

        // That install is over: the next one is a normal update's, and its
        // wait on the Android screen is left alone.
        platform.installEvents = StreamController<InstallProgressEvent>();
        unawaited(act(c, UpdateAction.install));
        await until(() => platform.installs == 2);
        platform.installEvents!.add(const InstallWaitingForUser(8));
        await until(() => c.state is UpdateInstalling);
        await settle();
        expect(platform.abandoned, [7]);
        await c.openInstallConfirmation();
        expect(platform.opened, [8]);
      }));

      test('on the Android screen: the install that waits is dropped', () async {
        final (c, step) = await onAndroidScreen(stopWaitingAfter: quiet);
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);

        await step;
        expect(platform.abandoned, [7]);
        expect(c.state, isA<UpdateVerified>());
      });

      test('a user change on the Android screen drops it too', () async {
        final (c, step) = await onAndroidScreen();
        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);

        await step;
        expect(platform.abandoned, [7]);
        expect(c.state, isA<UpdateVerified>());
        expect(c.readyToContinue, isFalse);
      });

      test("a normal update's wait on the Android screen is left alone", () async {
        final c = await confirmedCard(_release(116));
        await tap(c, UpdateAction.download);
        await settle();
        platform.installEvents = StreamController<InstallProgressEvent>();
        unawaited(tap(c, UpdateAction.install));
        platform.installEvents!.add(const InstallWaitingForUser(7));
        await until(() => c.state is UpdateInstalling);
        await settle();

        expect((c.state as UpdateInstalling).waitingForUser, isTrue);
        expect(platform.abandoned, isEmpty);
        await c.openInstallConfirmation();
        expect(platform.opened, [7]);
      });
    });

    group('an old download ends after "Stop waiting"', () {
      final locking = _requiredRelease(116, below: 116, lockHome: true);
      final retired = _with(locking, {'versionCode': 0});

      /// Home is locked, and the worker stopped waiting for a download that
      /// said nothing. It still runs: the feed sends the rest of it.
      Future<(AppUpdateController, StreamController<downloads.DownloadState>)> stoppedWaiting() async {
        answer = _Offers(locking);
        final c = await controller(stopWaitingAfter: const Duration(milliseconds: 150));
        await c.checkForUpdate();
        await settle();
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        expect(c.homeLock.value, isTrue);
        return (c, feed);
      }

      Future<void> end(StreamController<downloads.DownloadState> feed) async {
        feed
          ..add(progressAt(50))
          ..add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
      }

      for (final (name, next, visible) in [
        ('the lock was lifted', _release(116), true),
        ('the release was retired', retired, false),
        ('another release is offered', _release(117), true),
      ]) {
        test('$name: Home stays open', () async {
          final (c, feed) = await stoppedWaiting();
          answer = _Offers(next);
          await c.checkNow();
          expect(c.homeLock.value, isFalse);

          await end(feed);
          expect([c.homeLock.value, c.isVisible, c.busy], [false, visible, false]);
          expect(c.manifest!.lockHome, next.versionCode == 0);
          if (visible) expect([await savedVersion(), await saved('lockHome')], [next.version, null]);
          if (!visible) expect(await savedRaw(), isNull);
          if (next.versionCode == 116) expect((c.state as UpdateVerified).manifest.lockHome, isFalse);
          if (next.versionCode == 117) expect(c.state, isA<UpdateAvailable>());
        });
      }

      test('the release was retired, then a record of another server came: Home stays open', () async {
        final (c, feed) = await stoppedWaiting();
        answer = _Offers(retired);
        await c.checkNow();
        answer = _Offers(_with(locking, {'baseUrl': 'https://other.example.org/'}));
        expect(await c.checkNow(), UpdateOutcome.refused);
        expect([c.state, c.isVisible], [isA<UpdateFailed>(), isFalse]);

        await end(feed);
        expect([c.homeLock.value, c.isVisible, await savedRaw()], [false, false, null]);
      });

      test('a release that this phone refused before is offered: it stays refused, and Home stays open', () async {
        SharedPreferences.setMockInitialValues({
          AppUpdateController.refusalKey: encodeRefusal(manifestKey(_release(117)),
              const IdentityMismatch(field: IdentityField.packageName, expected: 'a', actual: 'b')),
        });
        final (c, feed) = await stoppedWaiting();
        answer = _Offers(_release(117));
        await c.checkNow();
        expect([c.isRefused, c.homeLock.value], [true, false]);

        await end(feed);
        expect([c.isRefused, c.manifest!.versionCode, c.homeLock.value], [true, 117, false]);
        expect(await savedRaw(), isNull);
      });

      test('another release, then the first one again: the card does not say "cancelled"', () async {
        final (c, feed) = await stoppedWaiting();
        for (final next in [_release(117), locking]) {
          answer = _Offers(next);
          await c.checkNow();
        }
        expect([c.manifest!.versionCode, c.homeLock.value], [116, true]);

        await end(feed);
        expect([c.state, c.homeLock.value], [isA<UpdateAvailable>(), true]);
      });

      test('a retire that was taken back: it is the release on the card, so its file is ready', () async {
        final (c, feed) = await stoppedWaiting();
        for (final next in [retired, locking]) {
          answer = _Offers(next);
          await c.checkNow();
        }
        expect([c.state, c.homeLock.value], [isA<UpdateAvailable>(), true]);

        await end(feed);
        expect([c.state, c.homeLock.value], [isA<UpdateVerified>(), true]);
      });

      test('a second try installed the update meanwhile: the card does not come back', () async {
        final (c, feed) = await stoppedWaiting();
        await act(c, UpdateAction.retry);
        await until(() => c.readyToContinue);
        await act(c, UpdateAction.continueUpdate);
        expect([c.state, c.isVisible], [isA<UpdateInstalled>(), isFalse]);

        await end(feed);
        expect([c.state, c.isVisible, c.homeLock.value], [isA<UpdateInstalled>(), isFalse, isTrue]);
      });

      test('Android refused the file of a second try meanwhile: it stays refused, and Home stays open', () async {
        final (c, feed) = await stoppedWaiting();
        await act(c, UpdateAction.retry);
        await until(() => c.readyToContinue);
        platform.installEvents = StreamController<InstallProgressEvent>()
          ..add(const InstallFailed(userCancelled: false, nativeStatusCode: 5, message: 'another key'))
          ..close();
        await act(c, UpdateAction.continueUpdate);
        expect([c.isRefused, c.homeLock.value], [true, false]);

        await end(feed);
        expect([c.isRefused, c.homeLock.value, await savedRaw()], [true, false, null]);
      });

      test('the same release: the file is ready, as before', () async {
        final (c, feed) = await stoppedWaiting();
        await end(feed);
        expect([c.state, c.homeLock.value, platform.installs], [isA<UpdateVerified>(), true, 0]);
        expect(await saved('lockHome'), isTrue);
      });
    });

    group('Home lock (D8)', () {
      final locking = _requiredRelease(116, below: 116, lockHome: true);

      Future<AppUpdateController> lockedCard() async {
        SharedPreferences.setMockInitialValues({});
        answer = _Offers(locking);
        final c = await controller();
        expect(await c.checkForUpdate(), UpdateOutcome.newer);
        await settle();
        return c;
      }

      test('locks Home with no tap, and blocks nothing (D2)', () async {
        final c = await lockedCard();
        expect(c.homeLock.value, isTrue);
        expect(c.blocked, isFalse);
      });

      test('no lock without the switch, or for a build not below N', () async {
        final c = await card();
        expect(c.homeLock.value, isFalse, reason: 'switch off');

        SharedPreferences.setMockInitialValues({});
        answer = _Offers(_requiredRelease(116, below: 113, lockHome: true));
        final d = await controller();
        await d.checkForUpdate();
        await settle();
        expect(d.homeLock.value, isFalse, reason: 'build 113 is not below 113');
      });

      test('after a restart: locked from the saved copy before the file check ends, with no notify',
          () async {
        await saveUpdate(locking);
        final held = _HeldFileCheckDownloader(apkPath)..hold = Completer<bool>();
        downloader = held;
        final c = unstarted();
        var notified = 0;
        c.addListener(() => notified++);
        await until(() => c.homeLock.value);
        expect(notified, 0, reason: 'the card and the reminder do not change during the file check');
        held.hold!.complete(false);
        await c.start();
        expect(c.homeLock.value, isTrue);
      });

      test('a newer release without the switch ends the lock', () async {
        final c = await lockedCard();
        answer = _Offers(_requiredRelease(117, below: 117));
        await c.checkNow();
        await settle();
        expect(c.homeLock.value, isFalse);
      });

      test('a 404 keeps the lock', () async {
        final c = await lockedCard();
        answer = _Status(404);
        await c.checkNow();
        expect(c.homeLock.value, isTrue);
      });

      test('an "up to date" answer ends the lock', () async {
        final c = await lockedCard();
        answer = _Offers(_release(113));
        await c.checkNow();
        expect(c.homeLock.value, isFalse);
      });

      test('a release refused after download ends the lock', () async {
        final c = await lockedCard();
        platform.apkIdentity =
            const PackageIdentity(packageName: 'com.other.app', versionCode: 116, signingCertSha256: null);
        await act(c, UpdateAction.update);
        await until(() => c.isRefused);
        expect(c.homeLock.value, isFalse);
      });

      // The file is ours, but the record names another key: no download can
      // ever pass, so Home must not wait for it.
      test('a record with a wrong signing key is a refusal: no lock, not offered again after a restart', () async {
        final wrongKey = _with(locking, {'signingCertSha256': 'aa'});
        platform.apkIdentity = const PackageIdentity(
            packageName: 'com.digit.hcm', versionCode: 116, signingCertSha256: null,
            env: {'BASE_URL': _server, 'TENANT_ID': _tenant});
        platform.fileKey = 'bb';
        await saveUpdate(wrongKey);
        answer = _Offers(wrongKey);
        final c = await controller();
        expect(c.homeLock.value, isTrue);
        await act(c, UpdateAction.update);
        await until(() => c.state is UpdateFailed);
        await settle();
        final reason = (c.state as UpdateFailed).reason as IdentityMismatch;
        expect([reason.field, reason.expected, reason.actual], [IdentityField.signingCert, 'aa', 'bb']);
        expect([c.isRefused, c.homeLock.value, await savedRaw()], [true, false, null]);
        expect(updateFailureMessage(reason), startsWith('It is signed with another key than expected. Tell the team'));

        final prefs = await SharedPreferences.getInstance();
        SharedPreferences.setMockInitialValues({for (final k in prefs.getKeys()) k: prefs.get(k)!});
        final starts = downloader.started.length;
        final restarted = await controller();
        await restarted.checkForUpdate();
        expect([restarted.isRefused, restarted.homeLock.value, downloader.started.length], [true, false, starts]);
      });

      // The APK was right all the time, so the correction must reach the
      // phones that refused it.
      for (final (name, corrected) in [('takes the key away', null), ('names the right key', 'bb')]) {
        for (final restart in [false, true]) {
          test('the publisher $name: offered and locked again${restart ? ', also after a restart' : ''}', () async {
            final wrongKey = _with(locking, {'signingCertSha256': 'aa'});
            platform.apkIdentity = const PackageIdentity(
                packageName: 'com.digit.hcm', versionCode: 116, signingCertSha256: null,
                env: {'BASE_URL': _server, 'TENANT_ID': _tenant});
            platform.fileKey = 'bb';
            await saveUpdate(wrongKey);
            answer = _Offers(wrongKey);
            var c = await controller();
            Future<void> restarted() async {
              final prefs = await SharedPreferences.getInstance();
              SharedPreferences.setMockInitialValues({for (final k in prefs.getKeys()) k: prefs.get(k)!});
              c = await controller();
            }

            await act(c, UpdateAction.update);
            await until(() => c.isRefused);
            await settle();
            // Another text with the same wrong key: nothing to try again.
            answer = _Offers(_with(wrongKey, {'releaseNotes': 'New text'}));
            await c.checkNow();
            await settle();
            expect([c.isRefused, c.homeLock.value], [true, false]);

            final right = _with(locking, {'signingCertSha256': corrected});
            answer = _Offers(right);
            if (restart) await restarted();
            await c.checkNow();
            await settle();
            expect([c.isRefused, c.homeLock.value, c.requiredNow], [false, true, true]);

            // The correction is saved: an offline start still offers it.
            answer = _Drops();
            await restarted();
            expect([c.isRefused, c.homeLock.value, c.manifest?.signingCertSha256], [false, true, corrected]);

            // The wrong key again: refused without another download.
            final starts = downloader.started.length;
            answer = _Offers(wrongKey);
            await c.checkNow();
            await settle();
            expect([c.isRefused, c.homeLock.value, downloader.started.length], [true, false, starts]);

            answer = _Offers(right);
            await c.checkNow();
            await settle();
            await act(c, UpdateAction.update);
            await until(() => c.state is UpdateVerified);
            expect(c.isRefused, isFalse);
          });
        }
      }

      test('the record is corrected while the old download still runs: its end is no refusal of the new one', () async {
        platform.apkIdentity = const PackageIdentity(
            packageName: 'com.digit.hcm', versionCode: 116, signingCertSha256: null,
            env: {'BASE_URL': _server, 'TENANT_ID': _tenant});
        platform.fileKey = 'bb';
        SharedPreferences.setMockInitialValues({});
        answer = _Offers(_with(locking, {'signingCertSha256': 'aa'}));
        final c = await controller(stopWaitingAfter: const Duration(milliseconds: 150));
        await c.checkForUpdate();
        await settle();
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        answer = _Offers(locking);
        await c.checkNow();
        await settle();
        expect(c.manifest?.signingCertSha256, isNull);

        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await until(() => switch (c.state) {
              UpdateFailed(reason: SignatureMismatch() || IdentityMismatch()) => true,
              _ => false,
            });
        await settle();
        expect([c.isRefused, c.homeLock.value], [false, true]);
        await act(c, UpdateAction.retry);
        await until(() => c.state is UpdateVerified);
      });

      test('a tap whose own check brings the refused record again downloads nothing', () async {
        platform.apkIdentity = const PackageIdentity(
            packageName: 'com.digit.hcm', versionCode: 116, signingCertSha256: null,
            env: {'BASE_URL': _server, 'TENANT_ID': _tenant});
        platform.fileKey = 'bb';
        final wrongKey = _with(locking, {'signingCertSha256': 'aa'});
        answer = _Offers(wrongKey);
        final c = await controller();
        await c.checkForUpdate();
        await act(c, UpdateAction.update);
        await until(() => c.isRefused);
        await settle();
        final starts = downloader.started.length;
        for (final action in [UpdateAction.update, UpdateAction.retry]) {
          answer = _Offers(locking);
          await c.checkNow();
          await settle();
          expect(c.isRefused, isFalse);
          answer = _Offers(wrongKey);
          expect((await act(c, action)).outcome, UpdateOutcome.refused, reason: '$action');
          await settle();
          expect([c.isRefused, c.blocked, downloader.started.length], [true, false, starts], reason: '$action');
        }
      });

      test('a file of another app stays refused, also when the record names another signing key', () async {
        platform.apkIdentity =
            const PackageIdentity(packageName: 'com.other.app', versionCode: 116, signingCertSha256: null);
        answer = _Offers(locking);
        final c = await controller();
        await c.checkForUpdate();
        await act(c, UpdateAction.update);
        await until(() => c.isRefused);
        await settle();
        for (final key in ['bb', 'BB', null]) {
          answer = _Offers(_with(locking, {'signingCertSha256': key}));
          await c.checkNow();
          await settle();
          expect([c.isRefused, c.homeLock.value], [true, false], reason: '$key');
        }
      });

      test('a file whose signing key cannot be read is not a refusal: it stays locked, with "Try again"', () async {
        final named = _with(locking, {'signingCertSha256': 'aa'});
        platform.apkIdentity = const PackageIdentity(
            packageName: 'com.digit.hcm', versionCode: 116, signingCertSha256: null,
            env: {'BASE_URL': _server, 'TENANT_ID': _tenant});
        await saveUpdate(named);
        answer = _Offers(named);
        final c = await controller();
        await act(c, UpdateAction.update);
        await until(() => c.state is UpdateFailed);
        await settle();
        expect((c.state as UpdateFailed).reason, isA<SignatureMismatch>());
        expect([c.isRefused, c.homeLock.value], [false, true]);
      });

      test('stays locked after "Back to Home" and after "Stop waiting"', () async {
        SharedPreferences.setMockInitialValues({});
        answer = _Offers(locking);
        final c = await controller(stopWaitingAfter: const Duration(milliseconds: 150));
        await c.checkForUpdate();
        await settle();
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        feed.add(progressAt(10));
        await settle();
        await until(() => c.canStopWaiting);
        c.stopWaitingForInstall();
        expect(c.blocked, isFalse);
        expect(c.homeLock.value, isTrue, reason: 'after "Stop waiting"');

        connected = false;
        feed.add(dropped);
        await feed.close();
        await settle();
        expect(c.homeLock.value, isTrue, reason: 'after the download stopped');
      });

      test('homeLock tells its listeners only when the value flips', () async {
        final c = await lockedCard();
        var flips = 0;
        c.homeLock.addListener(() => flips++);
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        for (var bytes = 10; bytes < 15; bytes++) {
          feed.add(progressAt(bytes));
          await settle();
        }
        expect(flips, 0);
      });

      test('while locked with no run, every background check asks the server', () async {
        final c = await lockedCard();
        final before = requests;
        expect(await c.checkForUpdate(), isNot(UpdateOutcome.skipped));
        expect(await c.checkForUpdate(), isNot(UpdateOutcome.skipped));
        expect(requests, before + 2);
      });

      test('without the lock, a background check with a confirmed card still asks nothing', () async {
        final c = await card();
        final before = requests;
        expect(await c.checkForUpdate(), UpdateOutcome.skipped);
        expect(requests, before);
      });

      test('while locked and a run is active, a background check asks nothing', () async {
        final c = await lockedCard();
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        feed.add(progressAt(10));
        await settle();
        final before = requests;
        expect(await c.checkForUpdate(), anyOf(UpdateOutcome.busy, UpdateOutcome.skipped));
        expect(requests, before);
        expect(c.blocked, isTrue);
      });

      test('while locked and the download waits to restart, a background check asks nothing', () async {
        final c = await lockedCard();
        final feed = StreamController<downloads.DownloadState>();
        downloader.queued.add(feed.stream);
        await act(c, UpdateAction.update);
        feed.add(progressAt(10));
        await settle();
        connected = false;
        feed.add(dropped);
        await feed.close();
        await settle();
        expect(c.requiredPhase, RequiredPhase.waiting);
        final before = requests;
        expect(await c.checkForUpdate(), UpdateOutcome.skipped,
            reason: 'a check during a run must not end it part-way');
        expect(requests, before);
        expect(c.blocked, isTrue);
      });

      test('the last "enablesManualSync" of the background service is kept', () async {
        final c = await card();
        expect(c.lastEnablesManualSync, isNull);
        c.onServiceRunning({'enablesManualSync': true});
        expect(c.lastEnablesManualSync, isTrue);
        c.onServiceRunning({'other': 1});
        expect(c.lastEnablesManualSync, isTrue, reason: 'an event without the value changes nothing');
        c.onServiceRunning({'enablesManualSync': false});
        expect(c.lastEnablesManualSync, isFalse);
      });

      test('the start of a background sync still runs a check, as before', () async {
        final c = await lockedCard();
        final before = requests;
        c.onServiceRunning({'enablesManualSync': false});
        await until(() => requests > before);
      });
    });

    group('what a server answer changes', () {
      final locking = _requiredRelease(116, below: 116, lockHome: true);
      final foreign = {'baseUrl': 'https://other.example.org/'};
      final retired = _Offers(_with(locking, {'versionCode': 0}));
      const required = (outcome: UpdateOutcome.becameRequired, pending: null);

      /// A card whose file turned out to be another app's.
      Future<AppUpdateController> refusedCard() async {
        final c = await confirmedCard(_release(116));
        platform.apkIdentity =
            const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
        await tap(c, UpdateAction.download);
        await until(() => c.isRefused);
        await settle();
        return c;
      }

      final answers = <String, (_Answer, UpdateOutcome)>{
        'no record': (_Status(404), UpdateOutcome.notFound),
        'another server': (_Offers(_with(_release(117), foreign)), UpdateOutcome.refused),
        'another server, lower version': (_Offers(_with(_release(100), foreign)), UpdateOutcome.refused),
        for (final code in [401, 403, 500]) 'status $code': (_Status(code), UpdateOutcome.unreachable),
        'not readable': (_Status(200), UpdateOutcome.unreachable),
        'no answer': (_Drops(), UpdateOutcome.unreachable),
      };
      final phones = <String, Future<AppUpdateController> Function()>{
        'found online': () => confirmedCard(locking),
        'saved before a restart': () async {
          await saveUpdate(locking);
          return controller();
        },
        'normal update, file ready, waits for Home': () async {
          final c = await confirmedCard(_release(116));
          await act(c, UpdateAction.update);
          await settle();
          expect(c.readyToContinue, isTrue);
          return c;
        },
        'installed, but this app still runs': () async {
          final c = await confirmedCard(locking);
          await act(c, UpdateAction.update);
          await settle();
          await act(c, UpdateAction.continueUpdate);
          expect([c.state, c.homeLock.value], [isA<UpdateInstalled>(), isTrue]);
          return c;
        },
        'refused by this phone': refusedCard,
      };
      for (final MapEntry(key: phone, value: build) in phones.entries) {
        for (final MapEntry(key: name, value: (reply, outcome)) in answers.entries) {
          test('$phone; $name: nothing changes', () async {
            final c = await build();
            final before = await all(c);
            var told = 0;
            c.addListener(() => told++);
            answer = reply;
            expect(await c.checkNow(), outcome);
            expect(await all(c), before);
            expect(told, 0);
          });
        }
      }

      test('the same release with the same content: nothing changes', () async {
        final c = await confirmedCard(locking);
        final before = await all(c);
        var told = 0;
        c.addListener(() => told++);
        expect(await c.checkNow(), UpdateOutcome.done);
        expect(await all(c), before);
        expect(told, 0);
      });

      test('nothing shown: no record closes, another server names the reason; no lock, nothing saved', () async {
        for (final (reply, text) in [
          (_Offers(_with(locking, foreign)), 'An update was found but refused'),
          (_Status(404), 'No update is offered now.'),
        ]) {
          answer = reply;
          final c = await controller();
          expect(menuCheckMessage(await c.checkNow(), c), startsWith(text));
          expect([c.isVisible, c.homeLock.value, await savedRaw()], [false, false, null]);
        }
      });

      test('a tap on a locked card that finds no record: the block ends, the lock stays', () async {
        final c = await confirmedCard(locking);
        answer = _Status(404);
        expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.notFound);
        expect([c.blocked, c.homeLock.value, c.state, c.busy], [false, true, isA<UpdateAvailable>(), false]);
        expect(downloader.started, isEmpty);
      });

      // The lock is not a reason to skip the space rule, and a full phone is
      // no reason to unlock.
      test('Home locked and not enough storage: the lock stays, and the same release downloads once space is freed',
          () async {
        const mb = 1024 * 1024;
        final c = await confirmedCard(locking);
        downloader.nextStates = [
          const downloads.DownloadStarting(),
          const downloads.DownloadFailed(
              downloads.DownloadInsufficientStorage(neededBytes: 330 * mb, availableBytes: 45 * mb)),
        ];
        await act(c, UpdateAction.update);
        await settle();
        expect((c.state as UpdateFailed).reason, isA<InsufficientStorage>());
        expect([c.homeLock.value, c.isVisible, platform.installs], [true, true, 0]);
        downloader.nextStates = null;
        expect((await act(c, UpdateAction.retry)).outcome, UpdateOutcome.done);
        await settle();
        expect([c.state, downloader.started.length], [isA<UpdateVerified>(), 2]);
      });

      test('older, retired: the lock follows our own record', () async {
        final c = await confirmedCard(locking);
        answer = _Offers(_release(115));
        expect(await c.checkNow(), UpdateOutcome.older);
        expect([c.manifest!.versionCode, c.homeLock.value, await savedVersion()], [115, false, '2.2.115']);
        final d = await confirmedCard(locking);
        answer = retired;
        expect(await d.checkForUpdate(), UpdateOutcome.upToDate);
        expect([d.isVisible, d.homeLock.value, await savedRaw()], [false, false, null]);
      });

      test('a retire is taken back with the same APK: card and lock return, the file is found', () async {
        downloader.completeTaskIds.add(DigitInstaller.taskIdFor(locking));
        final c = await confirmedCard(locking);
        answer = retired;
        await c.checkForUpdate();
        answer = _Offers(locking);
        expect(await c.checkForUpdate(), UpdateOutcome.newer);
        await settle();
        expect([c.homeLock.value, c.state, await saved('lockHome')], [isTrue, isA<UpdateVerified>(), isTrue]);
      });

      group('the same release with other content', () {
        final edited =
            _with(_release(116), {'releaseNotes': 'New', 'size': 7, 'downloadUrl': 'https://example.com/new.apk'});

        test('a lock is added, then lifted', () async {
          final c = await confirmedCard(_release(116));
          for (final (next, locked) in [(locking, true), (_release(116), false)]) {
            answer = _Offers(next);
            expect(await c.checkNow(), UpdateOutcome.done);
            expect([c.homeLock.value, c.requiredNow, await saved('lockHome')],
                [locked, locked, locked ? isTrue : isNull]);
          }
        });

        test('new notes on a required release: who said OK to the reminder is not asked again', () async {
          final c = await confirmedCard(locking);
          c.markReminded('user-a');
          answer = _Offers(_with(locking, {'releaseNotes': 'New'}));
          expect(await c.checkNow(), UpdateOutcome.done);
          expect([c.manifest!.releaseNotes, c.reminderDue('user-a'), c.reminderDue('user-b')], ['New', false, true]);
        });

        test('saved before a restart: the first check lifts the lock, also for the next offline start', () async {
          await saveUpdate(locking);
          answer = _Offers(_release(116));
          final c = await controller();
          expect(c.homeLock.value, isTrue);
          final looksForFile = <bool>[];
          c.addListener(() => looksForFile.add(c.checkingExistingDownload));
          expect(await c.checkForUpdate(), UpdateOutcome.done);
          expect([c.homeLock.value, c.fromSaved], [false, false]);
          expect(looksForFile, isNot(contains(true)), reason: 'there was no file at the start');
          connected = false;
          expect((await controller()).homeLock.value, isFalse);
        });

        test('saved before a restart, with its file: a background check goes on to Install now, with the new text',
            () async {
          await saveUpdate(_release(116));
          downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
          answer = _Offers(edited);
          final c = await controller();
          expect(await c.checkForUpdate(), UpdateOutcome.done);
          await settle();
          expect((c.state as UpdateVerified).manifest.releaseNotes, 'New');
        });

        test('the same, confirmed by a tap that stopped: only the text changes', () async {
          await saveUpdate(_release(116));
          downloader.completeTaskIds.add(DigitInstaller.taskIdFor(_release(116)));
          final c = await controller();
          expect((await act(c, UpdateAction.update, pending: 2)).outcome, UpdateOutcome.recordsWaiting);
          expect([c.fromSaved, c.savedFileReady], [false, true]);
          answer = _Offers(edited);
          expect(await c.checkNow(), UpdateOutcome.done);
          await settle();
          expect((c.state as UpdateAvailable).manifest.releaseNotes, 'New');
          expect(downloader.started, isEmpty);
        });

        test('nothing asked for: the card has the new text at once, and nothing is fetched', () async {
          final c = await confirmedCard(_release(116));
          answer = _Offers(edited);
          await c.checkNow();
          await settle();
          expect((c.state as UpdateAvailable).manifest.releaseNotes, 'New');
          expect(downloader.started, isEmpty);
        });

        test('file ready, waits for Home: new text on the card, the file and the request stay', () async {
          final c = await confirmedCard(_release(116));
          expect((c.state as UpdateAvailable).manifest.releaseNotes, isNull);
          await act(c, UpdateAction.update);
          await settle();
          answer = _Offers(edited);
          await c.checkNow();
          final state = c.state as UpdateVerified;
          expect([state.manifest.releaseNotes, state.manifest.size, state.filePath], ['New', 7, apkPath]);
          expect(c.readyToContinue, isTrue);
          expect((await act(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
          expect([platform.installs, downloader.started.length], [1, 1]);
        });

        test('a restart that waits for the connection goes on, with the new address', () async {
          final c = await confirmedCard(_release(116));
          final feed = StreamController<downloads.DownloadState>();
          downloader.queued.add(feed.stream);
          await act(c, UpdateAction.update);
          connected = false;
          feed.add(dropped);
          await feed.close();
          await settle();
          connected = true; // The phone has not told the app yet.
          answer = _Offers(edited);
          expect(await c.checkNow(), UpdateOutcome.done);
          expect(c.resumingByItself, isTrue);
          connectivity.add(true);
          await until(() => c.readyToContinue);
          expect(downloader.urls, [_release(116).downloadUrl, edited.downloadUrl]);
        });

        test('refused on this phone: stays refused, no lock, not saved', () async {
          final c = await refusedCard();
          answer = _Offers(locking);
          await c.checkNow();
          expect([c.isRefused, c.manifest!.lockHome, c.homeLock.value, await savedRaw()], [true, true, false, null]);
        });

        test('an answer that arrives while the file downloads changes nothing', () async {
          final c = await confirmedCard(_release(116));
          final hold = connectionHold = Completer<void>();
          final check = c.checkNow();
          await settle();
          connectionHold = null;
          final feed = StreamController<downloads.DownloadState>();
          downloader.queued.add(feed.stream);
          await tap(c, UpdateAction.download);
          feed.add(progressAt(10));
          await settle();
          final before = await all(c);
          answer = _Offers(locking);
          hold.complete();
          await check;
          expect(await all(c), before);
          await feed.close();
        });
      });

      test('a release refused earlier is offered again: the saved one is forgotten', () async {
        SharedPreferences.setMockInitialValues({
          AppUpdateController.savedUpdateKey: encodeSavedUpdate(manifest: locking),
          AppUpdateController.refusalKey: encodeRefusal(manifestKey(_release(117)),
              const IdentityMismatch(field: IdentityField.packageName, expected: 'a', actual: 'b')),
        });
        answer = _Offers(_release(117));
        final c = await controller();
        await c.checkForUpdate();
        expect([c.isRefused, c.homeLock.value, await savedRaw()], [true, false, null]);
      });

      group('a normal update has become required', () {
        for (final action in UpdateAction.values.where((a) => a != UpdateAction.continueUpdate)) {
          test('$action: stops and says so', () async {
            await saveUpdate(_release(116));
            answer = _Offers(release);
            final c = await controller();
            final blocked = <bool>[];
            c.addListener(() => blocked.add(c.blocked));
            expect(await act(c, action, pending: 3), required);
            await settle();
            expect([c.requiredNow, c.busy, c.state], [isTrue, isFalse, isA<UpdateAvailable>()]);
            expect([downloader.started, platform.installs, blocked.contains(true)], [isEmpty, 0, false]);
          });
        }

        test('a download of a release that was required at the tap goes on', () async {
          final c = await card();
          expect((await act(c, UpdateAction.download)).outcome, UpdateOutcome.done);
          await settle();
          expect([c.state, downloader.started.length], [isA<UpdateVerified>(), 1]);
        });

        test('a tap while the download waits to restart: that restart ends too', () async {
          final c = await confirmedCard(_release(116));
          final feed = StreamController<downloads.DownloadState>();
          downloader.queued.add(feed.stream);
          await act(c, UpdateAction.update);
          connected = false;
          feed.add(dropped);
          await feed.close();
          await settle();
          expect(c.resumingByItself, isTrue);
          connected = true;
          answer = _Offers(release);
          final started = downloader.started.length;
          expect(await act(c, UpdateAction.retry), required);
          connectivity.add(true);
          await settle();
          await settle();
          expect([c.resumingByItself, c.updateRequested, downloader.started.length], [false, false, started]);
        });

        for (final (name, reply, online, outcome) in [
          ('no internet', _Offers(release), false, UpdateOutcome.noInternet),
          ('no answer', _Drops(), true, UpdateOutcome.unreachable),
          ('no record', _Status(404), true, UpdateOutcome.notFound),
        ]) {
          test('the menu found it while the download waits to restart, and the tap ends with $name: '
              'no block stays, and nothing downloads before the records are counted', () async {
            final c = await confirmedCard(_release(116));
            final feed = StreamController<downloads.DownloadState>();
            downloader.queued.add(feed.stream);
            await act(c, UpdateAction.update);
            connected = false;
            feed.add(dropped);
            await feed.close();
            await settle();
            connected = true; // The phone has not told the app yet.
            answer = _Offers(release);
            expect(await c.checkNow(), UpdateOutcome.done);
            expect([c.requiredNow, c.resumingByItself], [true, true]);

            var counted = 0;
            Future<int?> count() async {
              counted++;
              return 5;
            }

            answer = reply;
            connected = online;
            expect((await act(c, UpdateAction.retry, count: count)).outcome, outcome);
            expect([c.blocked, c.resumingByItself], [false, false]);
            connected = true;
            answer = _Offers(release);
            connectivity.add(true);
            await settle();
            expect([counted, downloader.started.length], [0, 1]);

            expect(await act(c, UpdateAction.retry, count: count), (outcome: UpdateOutcome.recordsWaiting, pending: 5));
            expect([counted, downloader.started.length, c.blocked], [1, 1, false]);
          });
        }

        test('a check under way finds it during the count of the records: the Android screen is dropped', () async {
          final c = await confirmedCard(_release(116));
          await act(c, UpdateAction.download);
          await settle();
          final hold = connectionHold = Completer<void>();
          final check = c.checkNow();
          await settle();
          connectionHold = null;
          platform.installEvents = StreamController<InstallProgressEvent>();
          final held = heldCount();
          final step = act(c, UpdateAction.install, count: held.count);
          await until(held.asked);
          answer = _Offers(release);
          hold.complete();
          await check;
          expect([c.requiredNow, c.blocked], [true, false]);
          held.answer.complete(0);
          await until(() => platform.installs == 1);
          platform.installEvents!.add(const InstallWaitingForUser(7));
          await until(() => platform.abandoned.isNotEmpty);
          await step;
          expect([platform.abandoned, platform.opened, c.state], [[7], isEmpty, isA<UpdateVerified>()]);
        });

        test('the menu found it before the install step: that step says so, and asks nothing', () async {
          final c = await confirmedCard(_release(116));
          await act(c, UpdateAction.update);
          await settle();
          answer = _Offers(release);
          await c.checkNow();
          final before = requests;
          final busySeen = <bool>[];
          c.addListener(() => busySeen.add(c.busy));
          expect(await act(c, UpdateAction.continueUpdate), required);
          expect(busySeen, [false], reason: 'told once, and never shown as "checking"');
          expect([requests, platform.installs, c.updateRequested], [before, 0, false]);
        });
      });

      group('a required update is not required any more, seen at its own tap', () {
        test('the run keeps its rules: another user ends it, and nothing installs', () async {
          final c = await card();
          answer = _Offers(_release(116));
          expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
          await settle();
          expect([c.requiredNow, c.blocked], [false, true]);
          final held = heldCount();
          final step = act(c, UpdateAction.continueUpdate, count: held.count);
          await until(held.asked);
          c.endRequiredRunUnlessUser('user-b');
          held.answer.complete(0);
          expect(await step, skipped);
          expect(platform.installs, 0);
        });

        test('records wait: "Update anyway" works with the content that is on the card now', () async {
          final c = await card();
          answer = _Offers(_release(116));
          expect((await act(c, UpdateAction.update, pending: 2)).outcome, UpdateOutcome.recordsWaiting);
          expect([c.requiredNow, c.blocked], [false, false]);
          final anyway = await c.runAction(UpdateAction.updateAnyway,
              pendingRecords: () async => 2, userId: 'user-a', agreedPending: 2, shownAtTap: c.manifest);
          expect(anyway.outcome, UpdateOutcome.done);
        });
      });
    });

    group('the messages of the side menu and of a tap', () {
      test('side menu: a card, a locked Home with no card, and a refused card, when our record is not there', () async {
        const confirm = "Couldn't confirm this update. Try again in a few minutes.";
        final foreign = _Offers(_with(_release(117), {'baseUrl': 'https://other.example.org/'}));
        final c = await confirmedCard(_requiredRelease(116, below: 116, lockHome: true));
        answer = _Status(404);
        expect(menuCheckMessage(await c.checkNow(), c), confirm);
        expect(menuToastTypeOf(UpdateOutcome.notFound, c), ToastType.error);
        answer = foreign;
        expect(menuCheckMessage(await c.checkNow(), c), startsWith('The update offered now is not for this app.'));
        answer = _Offers(c.manifest!);
        await act(c, UpdateAction.update);
        await settle();
        await act(c, UpdateAction.continueUpdate);
        expect([c.isVisible, c.homeLock.value], [false, true]);
        answer = _Status(404);
        expect(menuCheckMessage(await c.checkNow(), c), confirm);
        expect(menuToastTypeOf(UpdateOutcome.notFound, c), ToastType.error);

        SharedPreferences.setMockInitialValues({});
        final d = await confirmedCard(_release(116));
        platform.apkIdentity =
            const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
        await tap(d, UpdateAction.download);
        await until(() => d.isRefused);
        answer = _Status(404);
        expect(menuCheckMessage(await d.checkNow(), d), 'No update is offered now.');
        expect([d.isRefused, menuToastTypeOf(UpdateOutcome.notFound, d)], [true, ToastType.info]);
      });

      test('the colour of the message in the side menu, for every outcome', () async {
        List<UpdateOutcome> shownAs(ToastType type, AppUpdateController c) =>
            [for (final o in UpdateOutcome.values) if (menuToastTypeOf(o, c) == type) o];
        const failures = [UpdateOutcome.noInternet, UpdateOutcome.unreachable, UpdateOutcome.refused];

        final nothingShown = await controller();
        expect(shownAs(ToastType.success, nothingShown), [UpdateOutcome.upToDate]);
        expect(shownAs(ToastType.error, nothingShown), unorderedEquals(failures));

        final withCard = await confirmedCard(_release(116));
        expect(shownAs(ToastType.success, withCard), [UpdateOutcome.upToDate]);
        expect(shownAs(ToastType.error, withCard), unorderedEquals([...failures, UpdateOutcome.notFound]));

        platform.apkIdentity =
            const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
        await tap(withCard, UpdateAction.download);
        await until(() => withCard.isRefused);
        expect(menuToastTypeOf(await withCard.checkNow(), withCard), ToastType.error, reason: 'the refusal is shown');
      });

      test('the colour of the message after a tap', () {
        final info = [for (final o in UpdateOutcome.values) if (toastTypeOf(o) == ToastType.info) o];
        expect(
          info,
          unorderedEquals([
            UpdateOutcome.newer,
            UpdateOutcome.replaced,
            UpdateOutcome.older,
            UpdateOutcome.upToDate,
            UpdateOutcome.becameRequired,
          ]),
        );
        final error = [for (final o in UpdateOutcome.values) if (toastTypeOf(o) == ToastType.error) o];
        expect(info.length + error.length, UpdateOutcome.values.length);
      });
    });

    group('a download that throws', () {
      test('during a required run: the run ends with a failure, and nothing is left busy', () async {
        final c = await card();
        downloader.queued.add(Stream<downloads.DownloadState>.error(StateError('stream broke')));
        await act(c, UpdateAction.update);
        await until(() => !c.blocked);
        final failed = c.state;
        expect(failed, isA<UpdateFailed>());
        expect((failed as UpdateFailed).reason, isA<UnknownFailure>());
        expect(await c.checkForUpdate(), isNot(UpdateOutcome.busy));
      });

      test('on its automatic restart, during a required run: the run ends with a failure', () async {
        final (c, feed) = await downloading();
        downloader.queued.add(Stream<downloads.DownloadState>.error(StateError('stream broke')));
        feed.add(dropped);
        await feed.close();
        await until(() => !c.blocked);
        expect(downloader.started, hasLength(2), reason: 'the restart ran');
        final failed = c.state;
        expect(failed, isA<UpdateFailed>());
        expect((failed as UpdateFailed).reason, isA<UnknownFailure>());
      });

      test('during a normal update: the failure is shown', () async {
        final c = await confirmedCard(_release(116));
        final errors = <Object>[];
        await runZonedGuarded(() async {
          downloader.queued.add(Stream<downloads.DownloadState>.error(StateError('stream broke')));
          await tap(c, UpdateAction.update);
          await settle();
        }, (e, _) => errors.add(e));
        final failed = c.state;
        expect(failed, isA<UpdateFailed>());
        expect((failed as UpdateFailed).reason, isA<UnknownFailure>());
        expect(errors, isEmpty);
        expect(await c.checkForUpdate(), isNot(UpdateOutcome.busy), reason: 'the card can be used again');
      });
    });

    group('background checks during a run', () {
      test('ask the server nothing, and the run goes on', () async {
        final (c, feed) = await downloading();
        final before = requests;
        answer = _Offers(_requiredRelease(117, below: 116));

        expect(await c.checkForUpdate(), UpdateOutcome.busy);
        expect(c.blocked, isTrue);

        connected = false;
        feed.add(dropped);
        await feed.close();
        await settle();
        expect(c.requiredPhase, RequiredPhase.waiting);
        connected = true;
        // Asked before the restart's own check of the connection can run.
        expect(await c.checkForUpdate(), UpdateOutcome.skipped);
        expect(c.blocked, isTrue);
        expect(requests, before);
      });

      test('on the Android screen too', () async {
        final (c, _) = await onAndroidScreen();
        final before = requests;
        expect(await c.checkForUpdate(), UpdateOutcome.busy);
        expect(requests, before);
        expect(c.requiredPhase, RequiredPhase.confirm);
      });

      test('one still running at the tap, looking for the file on the phone: busy, nothing installs', () async {
        final held = _HeldFileCheckDownloader(apkPath)
          ..completeTaskIds.add(DigitInstaller.taskIdFor(release));
        downloader = held;
        await saveUpdate(release);
        final c = await controller();
        expect(c.savedFileReady, isTrue);
        held.hold = Completer<bool>();
        final waits = _Waits();
        answer = waits;

        final check = c.checkForUpdate();
        await settle();
        final tapped = act(c, UpdateAction.install);
        expect(c.blocked, isTrue);
        waits.reply.complete(_Offers(release));

        expect((await tapped).outcome, UpdateOutcome.busy);
        expect(c.blocked, isFalse);
        held.hold!.complete(false);
        await check;
        await settle();
        expect(platform.installs, 0);
        expect(downloader.started, isEmpty);
      });
    });

    group('tag and reminder', () {
      test('requiredNow holds in every state of a required update', () async {
        final (c, feed) = await downloading();
        expect(c.requiredNow, isTrue);
        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
        expect(c.state, isA<UpdateVerified>());
        expect(c.requiredNow, isTrue);

        final f = await failedInstallCard();
        expect(f.requiredNow, isTrue);
      });

      test('requiredNow is false for a refused release, a normal one, and no card', () async {
        final c = await card();
        platform.apkIdentity =
            const PackageIdentity(packageName: 'org.other.app', versionCode: 116, signingCertSha256: null);
        await act(c, UpdateAction.update);
        // The refused file is deleted from the disk: real time.
        await until(() => c.isRefused);
        expect(c.requiredNow, isFalse);
        expect(c.reminderDue(amit), isFalse);
        expect(c.blocked, isFalse);

        platform.apkIdentity = null;
        expect((await confirmedCard(_release(117))).requiredNow, isFalse);

        answer = _Offers(_release(113));
        final none = await controller();
        await none.checkForUpdate();
        expect(none.requiredNow, isFalse);
      });

      test('the reminder is due once per user', () async {
        final c = await card();
        expect(c.reminderDue(amit), isTrue);
        expect(c.reminderDue(null), isFalse);

        var notified = 0;
        c.addListener(() => notified++);
        c.markReminded(amit);
        expect(notified, 1, reason: "the card's timer stops");
        expect(c.reminderDue(amit), isFalse);
        expect(c.reminderDue('user-b'), isTrue);
      });

      test('the reminder waits while the update runs, and is due again at "Install now"', () async {
        final (c, feed) = await downloading();
        expect(c.reminderDue(amit), isFalse, reason: 'blocked');

        c.endRequiredRunUnlessUser('user-b');
        expect(c.reminderDue(amit), isFalse, reason: 'downloading');

        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
        expect(c.state, isA<UpdateVerified>());
        expect(c.reminderDue(amit), isTrue);

        final waits = _Waits();
        answer = waits;
        final tapped = tap(c, UpdateAction.download);
        await settle();
        expect(c.busy, isTrue);
        expect(c.reminderDue(amit), isFalse, reason: 'a tap is handled');
        waits.reply.complete(_Drops());
        await tapped;
      });

      test('no reminder under the block while the verified file waits for its install step', () async {
        final c = await verifiedRun();
        expect(c.state, isA<UpdateVerified>());
        expect(c.busy, isFalse);
        expect(c.reminderDue(amit), isFalse);
      });

      test('no reminder over a failure view, nor while the saved file is looked for', () async {
        final f = await failedInstallCard();
        expect(f.reminderDue(amit), isFalse);

        final held = _HeldFileCheckDownloader(apkPath)..hold = Completer<bool>();
        downloader = held;
        SharedPreferences.setMockInitialValues({});
        answer = _Offers(release);
        final c = await controller();
        final check = c.checkForUpdate();
        await until(() => c.checkingExistingDownload);
        expect(c.state, isA<UpdateAvailable>());
        expect(c.requiredNow, isTrue);
        expect(c.reminderDue(amit), isFalse);

        held.hold!.complete(false);
        await check;
        expect(c.reminderDue(amit), isTrue);
      });

      test('a normal release has no reminder', () async {
        final c = await confirmedCard(_release(116));
        expect(c.reminderDue(amit), isFalse);
      });
    });

    group('required update layer', () {
      /// The layer where the app builds it: around the navigator. [seen]
      /// gets every navigation notification that passes the layer.
      Future<void> pumpLayer(
        WidgetTester tester,
        AppUpdateController c,
        Widget home, {
        List<NavigationNotification>? seen,
      }) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          theme: DigitExtendedTheme.instance.getLightTheme(),
          builder: (context, child) => NotificationListener<NavigationNotification>(
            onNotification: (notification) {
              seen?.add(notification);
              return true;
            },
            child: RequiredUpdateLayer(controller: c, child: child!),
          ),
          home: Scaffold(body: home),
        ));
        await tester.pump();
      }

      /// A tap on the layer runs in the test's fake time and the controller
      /// in real time: lets both go on until [done].
      Future<void> bothClocks(WidgetTester tester, bool Function() done) async {
        for (var i = 0; i < 300 && !done(); i++) {
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        }
        expect(done(), isTrue, reason: 'waited 3 s');
      }

      testWidgets('a tap under the layer does nothing while blocked, and works after "Back to Home"', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async {
          late StreamController<downloads.DownloadState> feed;
          (c, feed) = await downloading();
          connected = false;
          feed.add(dropped);
          await feed.close();
          await settle();
          expect(c.requiredPhase, RequiredPhase.waiting);
        });
        var taps = 0;
        await pumpLayer(
          tester,
          c,
          Align(
            alignment: Alignment.topLeft,
            child: TextButton(onPressed: () => taps++, child: const Text('Register')),
          ),
        );

        expect(find.byType(RequiredUpdatePage), findsOneWidget);
        await tester.tap(find.text('Register'), warnIfMissed: false);
        expect(taps, 0);
        expect(find.text('Cancel'), findsNothing);

        await tester.tap(find.text('Back To Home'));
        await tester.pump();
        expect(c.blocked, isFalse);
        expect(find.byType(RequiredUpdatePage), findsNothing);
        await tester.tap(find.text('Register'));
        expect(taps, 1);
      });

      testWidgets('while blocked the app below takes no pointer, no focus and is not read out', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        final semantics = tester.ensureSemantics();
        final focus = FocusNode();
        addTearDown(focus.dispose);
        await pumpLayer(
          tester,
          c,
          Column(children: [
            TextField(focusNode: focus, autofocus: true),
            const Text('Register'),
          ]),
        );
        IgnorePointer cover() => tester.widget<IgnorePointer>(find
            .descendant(of: find.byType(RequiredUpdateLayer), matching: find.byType(IgnorePointer))
            .first);

        expect(focus.hasFocus, isTrue);
        expect(find.semantics.byLabel('Register'), findsOne);
        expect(cover().ignoring, isFalse);

        await tester.runAsync(() async {
          downloader.queued.add(StreamController<downloads.DownloadState>().stream);
          await act(c, UpdateAction.update);
        });
        await tester.pump();
        expect(c.blocked, isTrue);
        expect(focus.hasFocus, isFalse);
        expect(find.semantics.byLabel('Register'), findsNothing);
        expect(cover().ignoring, isTrue);

        c.endRequiredRunUnlessUser('user-b');
        await tester.pump();
        expect(find.semantics.byLabel('Register'), findsOne);
        expect(cover().ignoring, isFalse);
        semantics.dispose();
      });

      testWidgets('a screen with its own state keeps it when the block comes and goes', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        await pumpLayer(tester, c, const _Counter());
        await tester.tap(find.text('count 0'));
        await tester.pump();
        expect(find.text('count 1'), findsOneWidget);
        final before = tester.state(find.byType(_Counter));

        await tester.runAsync(() async {
          downloader.queued.add(StreamController<downloads.DownloadState>().stream);
          await act(c, UpdateAction.update);
        });
        await tester.pump();
        expect(c.blocked, isTrue);
        expect(find.byType(RequiredUpdatePage), findsOneWidget);
        expect(tester.state(find.byType(_Counter)), same(before));

        c.endRequiredRunUnlessUser('user-b');
        await tester.pump();
        expect(find.byType(RequiredUpdatePage), findsNothing);
        expect(tester.state(find.byType(_Counter)), same(before));
        expect(find.text('count 1'), findsOneWidget);
      });

      testWidgets('the page follows the run: progress, then nothing when the run ends', (tester) async {
        late AppUpdateController c;
        late StreamController<downloads.DownloadState> feed;
        await tester.runAsync(() async => (c, feed) = await downloading());
        await pumpLayer(tester, c, const Text('Home'));
        expect(find.text('10%'), findsOneWidget);

        await tester.runAsync(() async {
          feed.add(progressAt(60));
          await settle();
        });
        await tester.pump();
        expect(find.text('60%'), findsOneWidget);

        await tester.runAsync(() async {
          feed.add(const downloads.DownloadFailed(
              downloads.DownloadChecksumMismatch(expectedSha256: 'a', actualSha256: 'b')));
          await feed.close();
          await until(() => !c.blocked);
        });
        await tester.pump();
        expect(find.byType(RequiredUpdatePage), findsNothing);
      });

      testWidgets('"Open install screen" and "Stop waiting" on the layer reach the controller', (tester) async {
        late AppUpdateController c;
        late Future<ActionResult> step;
        await tester.runAsync(
            () async => (c, step) = await onAndroidScreen(stopWaitingAfter: const Duration(milliseconds: 150)));
        await pumpLayer(tester, c, const Text('Home'));
        expect(find.text('Cancel'), findsNothing);

        await tester.tap(find.text('Open Install Screen'));
        await bothClocks(tester, () => platform.opened.isNotEmpty);
        expect(platform.opened, [7]);

        await tester.runAsync(() => until(() => c.canStopWaiting));
        await tester.pump();
        await tester.tap(find.text('Stop Waiting'));
        await tester.pump();
        expect(c.blocked, isFalse);
        expect(find.byType(RequiredUpdatePage), findsNothing);
        var stepEnded = false;
        unawaited(step.whenComplete(() => stepEnded = true));
        await bothClocks(tester, () => stepEnded);
        expect(platform.abandoned, [7]);
      });

      testWidgets('a navigation notification from below stops at the layer while blocked, and passes when not',
          (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        final handlesBack = <Object?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.setFrameworkHandlesBack') handlesBack.add(call.arguments);
          return null;
        });
        addTearDown(
            () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
        final seen = <NavigationNotification>[];
        late BuildContext below;
        await pumpLayer(
          tester,
          c,
          Builder(builder: (context) {
            below = context;
            return const Text('Home');
          }),
          seen: seen,
        );

        seen.clear();
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(seen, hasLength(1), reason: 'not blocked: passes, as today');
        expect(handlesBack, isEmpty);

        await tester.runAsync(() async {
          downloader.queued.add(StreamController<downloads.DownloadState>().stream);
          await act(c, UpdateAction.update);
        });
        await tester.pump();
        expect(c.blocked, isTrue);
        seen.clear();
        handlesBack.clear();
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(seen, isEmpty, reason: 'blocked: the app must not hear "nothing handles Back"');
        expect(handlesBack, [true]);

        c.endRequiredRunUnlessUser('user-b');
        await tester.pump();
        seen.clear();
        handlesBack.clear();
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(seen, hasLength(1));
        expect(handlesBack, isEmpty);
      });

      /// Android's install screen is in front: the app is not "resumed".
      Future<List<Object?>> backReports(WidgetTester tester) async {
        final handlesBack = <Object?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.setFrameworkHandlesBack') handlesBack.add(call.arguments);
          return null;
        });
        addTearDown(
            () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
        addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        return handlesBack;
      }

      testWidgets("a run that ends behind Android's screen: Back on Home is as before once the app is in front",
          (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => (c, _) = await downloading());
        final handlesBack = await backReports(tester);
        late BuildContext below;
        await pumpLayer(
          tester,
          c,
          Builder(builder: (context) {
            below = context;
            return const Text('Home');
          }),
        );
        // Under the block the layer told Android that Flutter handles Back.
        handlesBack.clear();
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(handlesBack, [true]);
        handlesBack.clear();

        // The run ends while the app is behind Android's screen. Flutter
        // drops what Home reports then.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        c.endRequiredRunUnlessUser('user-b');
        await tester.pump();
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(handlesBack, isEmpty);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        expect(handlesBack, isEmpty, reason: 'only when the app is in front again');

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(handlesBack, [false], reason: 'else Back on Home would close the app');

        // Once only.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(handlesBack, [false]);
      });

      testWidgets('with no required update the layer never reports Back to Android', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        final handlesBack = await backReports(tester);
        late BuildContext below;
        await pumpLayer(
          tester,
          c,
          Builder(builder: (context) {
            below = context;
            return const Text('Home');
          }),
        );
        handlesBack.clear();

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        const NavigationNotification(canHandlePop: true).dispatch(below);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(handlesBack, isEmpty, reason: 'as before this change');
      });

      testWidgets('a report made while the app is in front is left to Flutter', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => (c, _) = await downloading());
        final handlesBack = await backReports(tester);
        late BuildContext below;
        await pumpLayer(
          tester,
          c,
          Builder(builder: (context) {
            below = context;
            return const Text('Home');
          }),
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        const NavigationNotification(canHandlePop: false).dispatch(below);
        c.endRequiredRunUnlessUser('user-b');
        await tester.pump();
        handlesBack.clear();

        // In front: Flutter's own handler passes this one on.
        const NavigationNotification(canHandlePop: false).dispatch(below);
        handlesBack.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(handlesBack, isEmpty, reason: 'nothing was missed');
      });

      testWidgets('a run that ends while the app is detached: the missed report is sent when it is in front again',
          (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => (c, _) = await downloading());
        final handlesBack = await backReports(tester);
        late BuildContext below;
        await pumpLayer(
          tester,
          c,
          Builder(builder: (context) {
            below = context;
            return const Text('Home');
          }),
        );
        handlesBack.clear();
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(handlesBack, [true]);
        handlesBack.clear();

        // Flutter drops a report in "detached" too (widgets/app.dart).
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);
        const NavigationNotification(canHandlePop: false).dispatch(below);
        expect(handlesBack, isEmpty);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(handlesBack, [false], reason: 'else Back on Home would close the app');
      });
    });

    group('more edges of the run', () {
      test('"Stop waiting" is offered after 5 minutes when no other time is given (design 6.4)', () {
        expect(AppUpdateController.defaultStopWaitingAfter, const Duration(minutes: 5));
      });

      test('a tap while the cancelled download still runs is refused, and does not cover the app again', () async {
        final (c, feed) = await downloading();
        c.endRequiredRunUnlessUser('user-b');
        expect(c.blocked, isFalse);
        expect(c.state, isA<UpdateDownloading>(), reason: 'the download goes on in the background (ruling 1)');
        final before = requests;

        for (final action in [UpdateAction.update, UpdateAction.install, UpdateAction.retry]) {
          var covered = false;
          void watch() => covered = covered || c.blocked;
          c.addListener(watch);
          expect((await act(c, action)).outcome, UpdateOutcome.busy, reason: '$action');
          c.removeListener(watch);
          expect(covered, isFalse, reason: '$action: not even for a moment');
          expect(c.blocked, isFalse, reason: '$action');
        }
        expect(requests, before, reason: 'refused before the server is asked');
        expect(platform.installs, 0);

        feed.add(downloads.DownloadCompleted(apkPath));
        await feed.close();
        await settle();
      });

      for (final (name, atTap) in [
        ('a required release', release),
        ('a release that was required until its own tap', _release(116)),
      ]) {
        test('with no run, "Open install screen" of $name does not reach Android, '
            'even when the installer still waits (rule 6)', () async {
          SharedPreferences.setMockInitialValues({});
          answer = _Offers(release);
          final c = unstarted(newInstaller: _CancelNotLandedInstaller.new);
          await c.start();
          expect(await c.checkForUpdate(), UpdateOutcome.newer);
          await settle();
          answer = _Offers(atTap);
          expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
          await until(() => c.readyToContinue);
          platform.installEvents = StreamController<InstallProgressEvent>();
          final step = act(c, UpdateAction.continueUpdate);
          await until(() => platform.installs == 1);
          platform.installEvents!
            ..add(const InstallProgress(0.5))
            ..add(const InstallWaitingForUser(7));
          await until(() => c.requiredPhase == RequiredPhase.confirm);

          // Under the block the screen opens.
          await c.openInstallConfirmation();
          expect(platform.opened, [7]);

          // Another user logs in: the run ends, and this installer's cancel
          // has not landed, so it still waits on Android's screen.
          c.endRequiredRunUnlessUser('user-b');
          expect(c.blocked, isFalse);
          expect(c.installer!.waitingForInstallConfirmation, isTrue, reason: 'what this test needs');

          await c.openInstallConfirmation();
          expect(platform.opened, [7], reason: 'not opened again over records saved since');

          platform.installEvents!.add(const InstallFailed(userCancelled: true, nativeStatusCode: 3, message: 'aborted'));
          await platform.installEvents!.close();
          await step;
        });
      }
    });

    group('the card on Home', () {
      late _MockSyncBloc sync;
      late _Popups popups;

      Finder button(String label) => find.byWidgetPredicate((w) => w is DigitButton && w.label == label);
      Finder requiredTag() => find.byWidgetPredicate((w) => w is Tag && w.label == 'Required');
      Finder popup(String title) => find.byWidgetPredicate((w) => w is Popup && w.title == title);

      /// The card where Home builds it, under the layer, with [user] logged
      /// in and [pending] of their records waiting to sync.
      ///
      /// With [inRoute], the card (one State, moved by its key) is above the
      /// navigator while that is false, where no popup can open, and on the
      /// home route once it is true.
      Future<void> pumpCard(
        WidgetTester tester,
        AppUpdateController c, {
        String user = amit,
        int? pending = 0,
        ValueNotifier<bool>? inRoute,
      }) async {
        final movable = InstallerCard(key: GlobalObjectKey(c), controller: c);
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        final auth = _MockAuthBloc();
        when(() => auth.state).thenReturn(AuthState.authenticated(
          accessToken: 'access',
          refreshToken: 'refresh',
          userModel: UserRequestModel(uuid: user),
          actionsWrapper: const RoleActionsWrapperModel(),
        ));
        sync = _MockSyncBloc();
        when(() => sync.state).thenReturn(const SyncState.loading());
        when(() => sync.pendingSyncCount(any())).thenAnswer((_) async => pending);
        popups = _Popups();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AuthBloc>.value(value: auth),
            BlocProvider<SyncBloc>.value(value: sync),
          ],
          child: MaterialApp(
            theme: DigitExtendedTheme.instance.getLightTheme(),
            navigatorObservers: [popups],
            builder: (context, child) => inRoute == null
                ? RequiredUpdateLayer(controller: c, child: child!)
                : ValueListenableBuilder<bool>(
                    valueListenable: inRoute,
                    builder: (_, there, __) => there ? child! : Material(child: movable),
                  ),
            home: inRoute == null
                ? Scaffold(
                    body: SingleChildScrollView(child: InstallerCard(key: ObjectKey(c), controller: c)),
                  )
                : ValueListenableBuilder<bool>(
                    valueListenable: inRoute,
                    builder: (_, there, __) =>
                        there ? Scaffold(body: SingleChildScrollView(child: movable)) : const SizedBox(),
                  ),
          ),
        ));
        await tester.pump();
      }

      /// The card's timer runs in the test's fake time and the controller in
      /// real time: lets both go on until [done].
      Future<void> bothClocks(WidgetTester tester, bool Function() done, {String? what}) async {
        for (var i = 0; i < 300 && !done(); i++) {
          await tester.pump(const Duration(milliseconds: 250));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        }
        expect(done(), isTrue, reason: 'waited 75 s of the card\'s time${what == null ? '' : ' for $what'}');
      }

      /// Lets [seconds] of the card's time pass, with the controller going on.
      Future<void> pass(WidgetTester tester, int seconds) async {
        for (var i = 0; i < seconds * 4; i++) {
          await tester.pump(const Duration(milliseconds: 250));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        }
      }

      /// Something else on top of Home, as "No internet" or "Sync failed".
      void coverHome(WidgetTester tester) {
        showDialog<void>(
          context: tester.element(find.byType(InstallerCard)),
          builder: (_) => const AlertDialog(title: Text('No internet')),
        );
      }

      testWidgets('the "Required" tag shows for a required release (ruling 4)', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        c.markReminded(amit);
        await pumpCard(tester, c);

        expect(find.text('Version 2.2.116 is available'), findsOneWidget);
        expect(requiredTag(), findsOneWidget);
      });

      testWidgets('a normal release has no "Required" tag', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await confirmedCard(_release(116)));
        await pumpCard(tester, c);

        expect(find.text('Version 2.2.116 is available'), findsOneWidget);
        expect(requiredTag(), findsNothing);
      });

      testWidgets('records waiting, required update: "Sync first", with no way to go on (ruling 2)', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        c.markReminded(amit);
        await pumpCard(tester, c, pending: 2);

        await tester.tap(button('Update now'));
        await bothClocks(tester, () => popups.opened == 1, what: 'the popup');
        await tester.pump(const Duration(milliseconds: 500));

        expect(popup('Sync first'), findsOneWidget);
        expect(tester.widget<Popup>(popup('Sync first')).description, requiredRecordsMessage(2));
        expect(popup('Records not synced'), findsNothing);
        expect(button('Update anyway'), findsNothing);
        expect(button('Install anyway'), findsNothing);
        expect(c.blocked, isFalse, reason: 'the worker must reach Sync');
        expect(downloader.started, isEmpty);
        verify(() => sync.add(const SyncRefreshEvent(amit))).called(1);
      });

      testWidgets('records waiting, normal update: "Records not synced" still offers "Update anyway"',
          (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await confirmedCard(_release(116)));
        await pumpCard(tester, c, pending: 2);

        await tester.tap(button('Update now'));
        await bothClocks(tester, () => popups.opened == 1, what: 'the popup');
        await tester.pump(const Duration(milliseconds: 500));

        expect(popup('Records not synced'), findsOneWidget);
        expect(button('Update anyway'), findsOneWidget);
        expect(popup('Sync first'), findsNothing);
        expect(downloader.started, isEmpty);
      });

      testWidgets('new notes appear on the open card; an older release says so, with its capitals', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await confirmedCard(_release(116)));
        await pumpCard(tester, c);
        answer = _Offers(_with(_release(116), {'releaseNotes': 'Text of today'}));
        await tester.runAsync(c.checkNow);
        await tester.pump();
        expect(find.textContaining('Text of today', findRichText: true), findsWidgets);
        // The card grows to its new size first: the button is not there before.
        await tester.pump(const Duration(milliseconds: 500));

        answer = _Offers(_release(115));
        await tester.tap(button('Update now'));
        await bothClocks(tester, () => c.manifest!.versionCode == 115 && !c.busy);
        await tester.pump(const Duration(milliseconds: 500));
        final message = find.text('Version 2.2.115 is offered now. Tap Update now to continue.');
        expect(message, findsOneWidget);
        expect(tester.widget<Text>(message).maxLines, 4);
        expect(find.byIcon(Icons.info), findsOneWidget, reason: 'information, not an error');
        await tester.pump(const Duration(seconds: 5));
      });

      testWidgets('the requirement is lifted at the tap and records wait: "Update anyway" goes on', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        c.markReminded('user-a');
        await pumpCard(tester, c, pending: 2);
        answer = _Offers(_release(116));
        await tester.tap(button('Update now'));
        await bothClocks(tester, () => popups.opened == 1, what: 'the popup');
        await tester.pump(const Duration(milliseconds: 500));
        expect(popup('Records not synced'), findsOneWidget);
        await tester.tap(button('Update anyway'));
        await bothClocks(tester, () => platform.installs == 1 && !c.busy, what: 'the install');
      });

      testWidgets('another release arrives while "Records not synced" is open: "Update anyway" does not take it',
          (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await confirmedCard(_release(116)));
        await pumpCard(tester, c, pending: 2);
        await tester.tap(button('Update now'));
        await bothClocks(tester, () => popups.opened == 1, what: 'the popup');
        await tester.pump(const Duration(milliseconds: 500));

        answer = _Offers(_release(117));
        await tester.runAsync(c.checkNow);
        expect(c.manifest!.versionCode, 117);
        await tester.tap(button('Update anyway'));
        final message = find.text('A newer version (2.2.117) is available. Tap Update now to continue.');
        await bothClocks(tester, () => message.evaluate().isNotEmpty, what: 'the message');
        await tester.pump(const Duration(milliseconds: 500));
        expect(downloader.started, isEmpty);
        await tester.pump(const Duration(seconds: 5));
      });

      testWidgets('the install step of a required update starts under a popup that covers Home', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await verifiedRun());
        platform.installEvents = StreamController<InstallProgressEvent>();
        await pumpCard(tester, c);
        coverHome(tester);
        await tester.pump();
        expect(find.text('No internet'), findsOneWidget);
        expect(c.blocked, isTrue);

        await bothClocks(tester, () => platform.installs == 1, what: 'the install');

        platform.installEvents!.add(const InstallFailed(userCancelled: true, nativeStatusCode: 3, message: 'aborted'));
        await tester.runAsync(() => platform.installEvents!.close());
        await bothClocks(tester, () => !c.busy, what: 'the end of the install');
      });

      testWidgets('the install step of a normal update waits while a popup covers Home', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await confirmedCard(_release(116)));
        platform.installEvents = StreamController<InstallProgressEvent>();
        // The download ends before the card is built: the card then starts
        // its every-second check in the test's time, where [pass] can move
        // it. Started inside runAsync it would tick in real time only, and
        // "no install" below would hold whatever the card did.
        await tester.runAsync(() async {
          expect((await act(c, UpdateAction.update)).outcome, UpdateOutcome.done);
          await until(() => c.readyToContinue);
        });
        await pumpCard(tester, c);
        coverHome(tester);
        await tester.pump();
        expect(find.text('No internet'), findsOneWidget);
        expect(c.blocked, isFalse);

        await pass(tester, 4);
        expect(c.readyToContinue, isTrue, reason: 'still waiting to install');
        expect(platform.installs, 0, reason: 'never over a popup');

        Navigator.of(tester.element(find.text('No internet'))).pop();
        await bothClocks(tester, () => platform.installs == 1, what: 'the install');

        platform.installEvents!.add(const InstallFailed(userCancelled: true, nativeStatusCode: 3, message: 'aborted'));
        await tester.runAsync(() => platform.installEvents!.close());
        await bothClocks(tester, () => !c.busy, what: 'the end of the install');
      });

      testWidgets('the reminder comes back when it is closed without OK, and OK ends it (ruling 4)', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        await pumpCard(tester, c);

        await bothClocks(tester, () => popups.opened == 1, what: 'the reminder');
        await tester.pump(const Duration(milliseconds: 500));
        expect(popup('Update required'), findsOneWidget);
        expect(tester.widget<Popup>(popup('Update required')).description,
            startsWith('Version 2.2.116 must be installed on this phone.'));

        // Closed by other code, not by OK.
        Navigator.of(tester.element(popup('Update required')), rootNavigator: true).pop();
        await bothClocks(tester, () => popups.opened == 2, what: 'the reminder to open again');
        await tester.pump(const Duration(milliseconds: 500));
        expect(c.reminderDue(amit), isTrue);

        await tester.tap(button('OK'));
        await bothClocks(tester, () => !c.reminderDue(amit), what: 'OK to be taken');
        await pass(tester, 4);
        expect(popups.opened, 2, reason: 'once seen, not shown again');
        expect(popup('Update required'), findsNothing);
      });

      testWidgets('a reminder that could not open is tried again, and opens', (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => c = await card());
        // No navigator above the card: opening the popup throws.
        final inRoute = ValueNotifier(false);
        addTearDown(inRoute.dispose);
        // The card's timer starts in this zone, so what its tick throws
        // arrives here and not at the test as a failure.
        final thrown = <Object>[];
        await runZonedGuarded(() => pumpCard(tester, c, inRoute: inRoute), (e, _) => thrown.add(e));
        final state = tester.state(find.byType(InstallerCard));

        await tester.pump(const Duration(milliseconds: 1100));
        expect(thrown.single, isFlutterError, reason: 'the popup had no navigator to open on');
        expect(popups.opened, 0);

        // The same card, now where a popup can open.
        inRoute.value = true;
        await tester.pump();
        expect(tester.state(find.byType(InstallerCard)), same(state), reason: 'the card that failed, not a new one');

        await bothClocks(tester, () => popups.opened == 1, what: 'the reminder');
        await tester.pump(const Duration(milliseconds: 500));
        expect(popup('Update required'), findsOneWidget);

        await tester.tap(button('OK'));
        await bothClocks(tester, () => !c.reminderDue(amit), what: 'OK to be taken');
      });

      testWidgets('the card keeps Back with Flutter while the app is covered, and gives it back after',
          (tester) async {
        late AppUpdateController c;
        await tester.runAsync(() async => (c, _) = await downloading());
        await pumpCard(tester, c);
        bool canPop() => tester
            .widget<PopScope>(find.descendant(of: find.byType(InstallerCard), matching: find.byType(PopScope)))
            .canPop;

        expect(c.blocked, isTrue);
        expect(canPop(), isFalse);

        c.endRequiredRunUnlessUser('user-b');
        await tester.pump();
        expect(canPop(), isTrue);
      });
    });
  });
}

/// A timer that ends when the test says so.
class _HandTimer implements Timer {
  _HandTimer(this._callback);
  final void Function() _callback;

  @override
  bool isActive = true;
  @override
  int get tick => 0;
  @override
  void cancel() => isActive = false;

  void end() {
    isActive = false;
    _callback();
  }
}
