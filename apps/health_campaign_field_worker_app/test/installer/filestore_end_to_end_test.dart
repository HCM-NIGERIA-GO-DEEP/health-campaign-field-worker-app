// ignore_for_file: avoid_relative_lib_imports, depend_on_referenced_packages
//
// No testWidgets and no TestWidgetsFlutterBinding in this file: both replace the HTTP client of the whole file by one
// that answers every request with 400.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/app_update_controller.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../tools/app_release/lib/src/commands.dart';
import '../../../../tools/app_release/lib/src/settings.dart';
import '../../../../tools/app_release/test/support/fake_digit_server.dart';

const _package = 'com.example.hcm', _otherApp = 'com.example.hcm.itn';
final _key = 'c' * 64;

/// 3 MB that look like a zip file. The build number makes each file different.
List<int> _apk(int code) {
  final random = Random(code);
  return [0x50, 0x4B, 3, 4, for (var i = 0; i < 3 * 1024 * 1024; i++) random.nextInt(256)];
}

/// The person at the keyboard: every question that has no answer in the environment is a failure of the test.
class _Console implements Console {
  final lines = <String>[];
  @override
  void out(String line) => lines.add(line);
  @override
  void info(String line) => lines.add(line);
  @override
  String? ask(String question) => fail('The tool asked: $question\n${lines.join('\n')}');
}

/// The phone's Android side: it reads the identity of the file by its checksum, and counts installs.
class _Phone extends DigitInstallerPlatform {
  final identities = <String, PackageIdentity>{};
  int installs = 0;

  @override
  bool get supportsInstall => true;
  @override
  bool get supportsSignatureVerification => true;
  @override
  Future<bool> canRequestPackageInstalls() async => true;
  @override
  Future<bool> ensureNotificationPermission() async => true;
  @override
  Future<String?> getApkSigningCertSha256(String apkFilePath) async => _key;
  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) async => apkFilePath == null
      ? PackageIdentity(packageName: _package, versionCode: 113, signingCertSha256: _key)
      : identities['${sha256.convert(File(apkFilePath).readAsBytesSync())}'];
  @override
  Stream<InstallProgressEvent> install(
      {required String apkFilePath, required int sizeBytes, required bool silent, required bool reopenAfterInstall}) {
    installs++;
    return Stream.value(const InstallSucceeded());
  }
}

class _Folders extends PathProviderPlatform {
  _Folders(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory folder;
  late FakeDigitServer server;
  late _Phone phone;
  final said = <String>[]; // every line that the app prints, and every failure text
  final printed = debugPrint;
  final apks = {for (final code in [115, 116]) code: _apk(code)};

  setUp(() async {
    expect(HttpOverrides.current, isNull, reason: 'something in this file replaced the HTTP client');
    said.clear();
    debugPrint = (line, {wrapWidth}) => said.add('$line');
    folder = await Directory.systemTemp.createTemp('filestore_end_to_end');
    PathProviderPlatform.instance = _Folders(folder.path);
    SharedPreferences.setMockInitialValues({});
    server = await FakeDigitServer.start(behaviour: ServerBehaviour(storeDelay: const Duration(milliseconds: 50)));
    // A test runs as "Android", and there the download goes to the Android service. Any desktop name gives the Dart engine.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    DigitInstallerPlatform.instance = phone = _Phone();
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    debugPrint = printed;
    await server.close();
    await folder.delete(recursive: true);
    // No signed link and no login in the app's log or in a failure text.
    expect(said.join('\n'), isNot(anyOf(contains('Signature='), contains('SECRET'))));
  });

  /// Runs the real tool. The lines of the APK reader are made here. [visible] is how long it waits until phones see the
  /// change: long, because on a busy computer a few reads take more than 3 seconds.
  Future<(int, List<String>)> tool(List<String> args,
      {int code = 116, String package = _package, Map<String, String> env = const {}, Duration visible = const Duration(minutes: 1)}) async {
    final bytes = apks[code]!, file = File('${folder.path}/release-$code.apk')..writeAsBytesSync(apks[code]!);
    final digest = '${sha256.convert(bytes)}';
    phone.identities[digest] = PackageIdentity(
        packageName: package,
        versionCode: code,
        signingCertSha256: _key,
        env: {'BASE_URL': '${server.baseUrl}', 'TENANT_ID': FakeDigitServer.tenant});
    final console = _Console();
    final exit = await run(args,
        environment: {
          'APP_RELEASE_FACTS': 'PACKAGE=$package\nVERSION=2.2.$code\nVERSION_CODE=$code\nCERT_SHA256=$_key\n'
              'BASE_URL=${server.baseUrl}\nTENANT_ID=${FakeDigitServer.tenant}\nMDMS_API_PATH=\nSHA256=$digest\nSIZE=${bytes.length}\n',
          'APP_RELEASE_APK': file.path,
          'APP_RELEASE_SERVER': '${server.baseUrl}',
          'APP_RELEASE_TENANT': FakeDigitServer.tenant,
          'APP_RELEASE_PACKAGE': package,
          'PUBLISHER_USER': 'publisher',
          'PUBLISHER_PASSWORD': 'PASSWORD-SECRET',
          'CONFIRM': '127.0.0.1:${server.baseUrl.port}/${FakeDigitServer.tenant}',
          'RELEASE_NOTES_FILE': (File('${folder.path}/notes.txt')..writeAsStringSync('Ẹ kú iṣẹ́')).path,
          if (server.record(package) == null) 'FIRST_RELEASE': 'yes',
          'REQUIRED': 'no',
          'LOCK_HOME': 'no',
          ...env,
        },
        console: console,
        settings: Settings(
          readRetryPause: const Duration(milliseconds: 20),
          busyPause: const Duration(milliseconds: 20),
          readPause: const Duration(milliseconds: 20),
          lastReadPause: const Duration(milliseconds: 40),
          visibleLimit: visible,
        ));
    // No password, no token and no signed link in anything that the tool shows.
    expect(console.lines.join('\n'), isNot(anyOf(contains('SECRET'), contains('Signature'))));
    return (exit, console.lines);
  }

  Future<void> publish({int code = 116, String package = _package, Map<String, String> env = const {}}) async {
    final (exit, lines) = await tool(['publish'], code: code, package: package, env: env);
    expect(exit, 0, reason: lines.join('\n'));
  }

  int uploads() => server.requests.where((r) => r.uri.path == '/filestore/v1/files').length;
  List<RecordedRequest> links([int from = 0]) => [for (final r in server.requests.skip(from)) if (r.uri.path == '/filestore/v1/files/url') r];

  const locking = {'REQUIRED': 'yes', 'LOCK_HOME': 'yes'};

  /// The app starts: the real controller, installer, release source and Dart download engine.
  Future<AppUpdateController> startApp() async {
    final base = '${server.baseUrl}';
    final c = AppUpdateController.test(
      installer: DigitInstaller(AppUpdateController.installerConfigFor(
          baseUrl: base, mdmsPath: 'mdms-v2/v1/_search', tenantId: FakeDigitServer.tenant, packageName: _package)),
      packageInfo: PackageInfo(appName: 'HCM', packageName: _package, version: '2.2.113', buildNumber: '113'),
      isConnected: () async => true,
      expectedBaseUrl: base,
      expectedTenantId: FakeDigitServer.tenant,
      connectivityChanges: () => const Stream.empty(),
      resumeDelays: const [Duration(milliseconds: 20)],
    );
    c.addListener(() {
      if (c.state case UpdateFailed(:final reason)) said.add('$reason ${reason is NetworkFailure ? '${reason.message} ${reason.cause}' : ''}');
    });
    await c.start();
    return c;
  }

  Future<ActionResult> tap(AppUpdateController c, UpdateAction action) =>
      c.runAction(action, pendingRecords: () async => 0, userId: 'worker', shownAtTap: c.manifest, mayInstallNow: () => true);

  Future<void> until(bool Function() done, AppUpdateController c) async {
    final watch = Stopwatch()..start();
    while (!done()) {
      if (watch.elapsed > const Duration(minutes: 1)) fail('Still ${c.state} after a minute');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> update(AppUpdateController c) async {
    expect((await tap(c, UpdateAction.update)).outcome, UpdateOutcome.done);
    await until(() => c.readyToContinue || (c.state is UpdateFailed && !c.resumingByItself), c);
    if (c.state case UpdateFailed(:final reason)) fail('The update failed: ${reason is NetworkFailure ? reason.message : reason}');
    expect((await tap(c, UpdateAction.continueUpdate)).outcome, UpdateOutcome.done);
  }

  /// The parts of the APK that storage sent to the phone, from the given request on.
  List<RecordedRequest> parts([int from = 0]) =>
      [for (final r in server.requests.skip(from)) if (r.toStorage && r.method == 'GET' && r.headers['range'] != 'bytes=0-0') r];

  int asked(Iterable<RecordedRequest> parts) => parts.fold(0, (sum, r) {
        final range = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(r.headers['range']!)!;
        return sum + int.parse(range[2]!) - int.parse(range[1]!) + 1;
      });

  test('a published release is found, downloaded, checked and installed', () async {
    final before = await startApp();
    await before.checkForUpdate();
    expect((before.isVisible, before.homeLock.value), (false, false));

    await publish();
    final from = server.requests.length;
    final c = await startApp();
    await c.checkForUpdate();
    expect((c.manifest!.version, c.manifest!.releaseNotes, c.homeLock.value), ('2.2.116', 'Ẹ kú iṣẹ́', false));
    await update(c);
    expect(phone.installs, 1);
    final file = File('${folder.path}/digit_downloader/${DigitInstaller.taskIdFor(c.manifest!)}');
    expect(sha256.convert(file.readAsBytesSync()), sha256.convert(apks[116]!));
    // The phone never sends a login, not to the server and not to storage.
    for (final r in server.requests.skip(from)) {
      expect(r.headers.keys, isNot(anyOf(contains('authorization'), contains('auth-token'))));
      expect(r.text, isNot(contains('authToken')));
    }
  });

  test('a release that locks Home; unlock opens Home and keeps the card, on a phone that runs', () async {
    await publish(env: locking);
    final c = await startApp();
    await c.checkForUpdate();
    expect((c.homeLock.value, c.requiredNow), (true, true));
    final (exit, lines) = await tool(['unlock']);
    expect(exit, 0, reason: lines.join('\n'));
    await c.checkForUpdate();
    expect((c.homeLock.value, c.isVisible, c.requiredNow), (false, true, true));
    // The saved copy changed too: the next start without a network does not lock Home.
    expect((await startApp()).homeLock.value, isFalse);
  });

  test('retire takes the card and the lock away; the same APK can be published again', () async {
    await publish(env: locking);
    final c = await startApp();
    await c.checkForUpdate();
    expect((await tool(['retire'])).$1, 0);
    await c.checkForUpdate();
    expect((c.isVisible, c.homeLock.value), (false, false));
    final before = uploads();
    // Undo: the same APK again. Without an upload, because the file is still there.
    await publish(env: locking);
    expect(uploads(), before);
    await c.checkForUpdate();
    expect((c.isVisible, c.homeLock.value), (true, true));
  });

  test('a link that ends half-way: a new link, and only the missing bytes', () async {
    await publish(env: locking);
    final c = await startApp();
    await c.checkForUpdate();
    final from = server.requests.length;
    server.behaviour.cutAfter = 400 * 1024;
    server.onCut = () => server.advance(const Duration(hours: 2));
    await update(c);
    expect(links(from), hasLength(2));
    final signatures = [for (final r in parts(from)) r.uri.queryParameters['X-Amz-Signature']];
    expect(signatures.toSet(), hasLength(2));
    final again = parts(from).where((r) => r.uri.queryParameters['X-Amz-Signature'] == signatures.last);
    expect(asked(again), lessThanOrEqualTo(apks[116]!.length - 400 * 1024));
    expect(phone.installs, 1);
  });

  test('the app ends in the middle of a download: the next start goes on from there', () async {
    await publish(env: locking);
    final first = await startApp();
    await first.checkForUpdate();
    // The connection breaks, the link ends, and no new link comes: every restart of this run fails.
    server.behaviour.cutAfter = 400 * 1024;
    server.onCut = () {
      server.advance(const Duration(hours: 2));
      server.behaviour.statusFor = {'files/url': 503};
    };
    await tap(first, UpdateAction.update);
    await until(() => first.state is UpdateFailed && !first.resumingByItself, first);
    server.behaviour.statusFor = {};

    final from = server.requests.length;
    final c = await startApp();
    expect(c.homeLock.value, isTrue, reason: 'locked from the saved copy, before any request');
    expect(server.requests.length, from);
    await update(c);
    expect(asked(parts(from)), lessThanOrEqualTo(apks[116]!.length - 400 * 1024));
    expect(links(from), hasLength(1));
    expect(phone.installs, 1);
  });

  test('a login that the server does not accept any more changes nothing for phones', () async {
    await publish(code: 115, env: locking);
    final c = await startApp();
    await c.checkForUpdate();
    // The login of the start ends during the upload: the tool logs in again before it changes the record.
    server.onRequest = (r) {
      if (r.uri.path == '/filestore/v1/files/url') server.endLogins();
    };
    await publish(env: locking);
    server.onRequest = null;
    await c.checkForUpdate();
    expect(c.manifest!.versionCode, 116);

    server.behaviour.mayWrite = false;
    final (exit, lines) = await tool(['unlock']);
    expect(exit, 1);
    expect(lines.join('\n'), contains('401'));
    await c.checkForUpdate();
    expect((c.homeLock.value, c.manifest!.versionCode), (true, 116));
  });

  test('a record that somebody switched off, or one of another server, keeps the card and the lock', () async {
    await publish(env: locking);
    final c = await startApp();
    await c.checkForUpdate();
    final good = server.record(_package)!;
    server.putRecord(good, isActive: false);
    await c.checkForUpdate();
    expect((c.isVisible, c.homeLock.value), (true, true));
    expect((await tap(c, UpdateAction.update)).outcome, UpdateOutcome.notFound);

    server.putRecord({...good, 'baseUrl': 'https://other.example.org/', 'versionCode': 117});
    await c.checkForUpdate();
    expect((c.isVisible, c.homeLock.value, c.manifest!.versionCode), (true, true, 116));
    expect((await tap(c, UpdateAction.update)).outcome, UpdateOutcome.refused);

    SharedPreferences.setMockInitialValues({});
    final fresh = await startApp();
    await fresh.checkForUpdate();
    expect((fresh.isVisible, fresh.homeLock.value), (false, false));
    expect(phone.installs, 0);
  });

  test('another app of the same tenant: its release, lock and retire change nothing here', () async {
    // The other app comes first, so its record is also the first one in every answer.
    await publish(code: 115, package: _otherApp, env: locking);
    final early = await startApp();
    await early.checkForUpdate();
    expect((early.isVisible, early.homeLock.value), (false, false), reason: 'only the other app has a release');

    await publish();
    expect(server.record(_otherApp)!['lockHome'], isTrue);
    final c = await startApp();
    await c.checkForUpdate();
    expect((c.manifest!.versionCode, c.isVisible, c.requiredNow, c.homeLock.value), (116, true, false, false));

    final ours = jsonEncode(server.record(_package)), theirs = jsonEncode(server.record(_otherApp));
    final (exit, lines) = await tool(['retire'], code: 115, package: _otherApp);
    expect(exit, 0, reason: lines.join('\n'));
    expect(jsonEncode(server.record(_otherApp)), isNot(theirs));
    expect(jsonEncode(server.record(_package)), ours);
    await c.checkForUpdate();
    expect((c.manifest!.versionCode, c.isVisible, c.homeLock.value), (116, true, false));
    await update(c);
    expect(phone.installs, 1);
  });

  test('publish, the gateway refuses the first upload and the first change: the tool sends them again', () async {
    final seen = <String>{};
    server.onRequest = (r) {
      final write = r.uri.path == '/filestore/v1/files' || r.uri.path.contains('_create');
      server.behaviour.statusFor = {if (write && seen.add(r.uri.path)) r.uri.path: 429};
    };
    await publish();
    expect((seen.length, uploads()), (2, 2));
    expect(server.requests.where((r) => r.uri.path.contains('_create')), hasLength(2));
    expect(server.record(_package)!['versionCode'], 116);
  });

  // One row for each assumed answer: what the tool and a phone do when the real answer is another one.
  const uploaded = 'The APK was uploaded, but the release record was not changed.', nothing = 'Nothing was changed on the server.';
  final toolRows = <(String, void Function(ServerBehaviour), int, List<String>)>[
    ('.apk is not allowed', (b) => b.apkContentTypes = {}, 1, ['400 (EG_FILESTORE_INVALID_INPUT)', nothing]),
    ('the upload ends in 502', (b) => b.statusFor = {'v1/files': 502}, 1, ['502', nothing]),
    ('uploads are limited to 1 MB', (b) => b.maxUploadBytes = 1 << 20, 1, ['413', nothing]),
    ('the reads need a login', (b) => b.openReads = false, 1, ['401', uploaded]),
    ('the account may not write', (b) => b.mayWrite = false, 1, ['401', nothing]),
    ('never stored', (b) => b.storesChanges = false, 1, ['Phones do not see the change yet.', 'It may still arrive.']),
    ('stored late', (b) => b.storeDelay = const Duration(seconds: 1), 0, ['published']),
    ('old answers between new ones', (b) => b.oldAnswers = 6, 0, ['published']),
    ('storage is not reachable', (b) => b.storageReachable = false, 1, ['no connection', uploaded]),
    ('no parts', (b) => b.supportsParts = false, 1, ['does not send parts', uploaded]),
    ('only the list', (b) => b.linkAnswer = LinkAnswer.listOnly, 0, ['published']),
    ('only the id', (b) => b.linkAnswer = LinkAnswer.idOnly, 0, ['published']),
    ('no schema', (b) => b.schemaExists = false, 1, ['SCHEMA_DEFINITION_NOT_FOUND_ERR', uploaded]),
    ('every upload is refused', (b) => b.statusFor = {'v1/files': 429}, 1, ['too many requests', nothing]),
    ('the login ends at once', (b) => b.loginLifetime = Duration.zero, 1, ['401', nothing]),
    ('the answer to the change is lost', (b) => b.lostAnswerFor = {'_create'}, 0, ['published']),
    ('the stored file is another one', (b) => b.changeFile = (x) => [...x]..[100] ^= 1, 1, ['another checksum', uploaded]),
  ];
  for (final (name, change, exit, texts) in toolRows) {
    test('publish, $name', () async {
      change(server.behaviour);
      // Only "never stored" waits until the end of this time.
      final (got, lines) = await tool(['publish'], visible: Duration(seconds: exit == 0 ? 60 : 1));
      expect((got, texts.where((t) => !lines.join('\n').contains(t)).toList().toString()), (exit, '[]'), reason: lines.join('\n'));
      expect(server.record(_package) != null, exit == 0);
    });
  }

  final phoneRows = <(String, void Function(ServerBehaviour), UpdateOutcome, String?, int)>[
    // name, change, answer to the tap, failure (null: verified), requests for a link
    ('the reads need a login', (b) => b.openReads = false, UpdateOutcome.unreachable, null, 0),
    ('storage is not reachable', (b) => b.storageReachable = false, UpdateOutcome.done, 'refused', 4),
    ('no parts', (b) => b.supportsParts = false, UpdateOutcome.done, null, 1),
    ('every link has ended', (b) => b.linkLifetime = Duration.zero, UpdateOutcome.done, 'Unexpected status 403', 4),
    ('only the list', (b) => b.linkAnswer = LinkAnswer.listOnly, UpdateOutcome.done, null, 1),
    ('only the id', (b) => b.linkAnswer = LinkAnswer.idOnly, UpdateOutcome.done, null, 1),
    ('another MDMS path', (b) => b.mdmsPath = '/other', UpdateOutcome.unreachable, null, 0),
    ('the check is refused', (b) => b.requestsPerSecond = 0, UpdateOutcome.unreachable, null, 0),
    ('the link is refused', (b) => b.statusFor = {'files/url': 429}, UpdateOutcome.done, 'Unexpected status 429', 4),
    ('a page of the wifi', (b) => b.webPageFor = {'v1/_search'}, UpdateOutcome.unreachable, null, 0),
  ];
  for (final (name, change, outcome, failure, linkCount) in phoneRows) {
    test('a phone with Home locked, $name', () async {
      await publish(env: locking);
      final c = await startApp();
      await c.checkForUpdate();
      change(server.behaviour);
      await c.checkForUpdate();
      expect((c.isVisible, c.homeLock.value), (true, true));
      final from = server.requests.length;
      expect((await tap(c, UpdateAction.update)).outcome, outcome);
      if (outcome == UpdateOutcome.done) {
        await until(() => c.readyToContinue || (c.state is UpdateFailed && !c.resumingByItself), c);
        final state = c.state;
        if (failure == null) {
          expect(state, isA<UpdateVerified>());
        } else {
          expect(((state as UpdateFailed).reason as NetworkFailure).message, contains(failure));
        }
      }
      expect(links(from), hasLength(linkCount));
      expect((c.isVisible, c.homeLock.value, phone.installs), (true, true, 0));
    });
  }
}
