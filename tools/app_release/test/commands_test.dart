import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_release/src/commands.dart';
import 'package:app_release/src/phone_reader.dart';
import 'package:app_release/src/release_rules.dart';
import 'package:app_release/src/settings.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import 'support/examples.dart';
import 'support/fake_digit_server.dart';

const pw = 'PASSWORD-SECRET', ms = Duration(milliseconds: 1);
const notKnown = 'It is not known what this run changed on the server. A change can have been sent, and it may still '
    'arrive. Run "check" in a few minutes, before anything else.';

class FakeConsole implements Console {
  FakeConsole(this.answers, this.when);
  final List<String> answers; // when it is empty, the input has ended
  final Map<String, void Function()> when; // a line that starts like this is shown: do that
  final lines = <String>[], infos = <String>[], questions = <String>[];
  @override
  void out(String line) => lines.add(line);
  @override
  void info(String line) {
    infos.add(line);
    for (final e in when.entries) {
      if (line.startsWith(e.key)) e.value();
    }
  }

  @override
  String? ask(String question) {
    questions.add(question);
    return answers.isEmpty ? null : answers.removeAt(0);
  }

  String get all => [...lines, ...infos, ...questions].join('\n');
}

class _BrokenSettings extends Settings {
  @override
  Duration get requestLimit => throw StateError('https://x/?Signature=$pw');
}

void main() {
  late FakeDigitServer server;
  var console = FakeConsole([], const {});
  late File apk;
  final dir = Directory.systemTemp.createTempSync('app_release');
  final apkBytes = [0x50, 0x4B, for (var i = 2; i < 5000; i++) i % 251], oldBytes = [1, 2, 3];
  tearDownAll(() => dir.deleteSync(recursive: true));
  String base() => 'http://127.0.0.1:${server.baseUrl.port}';
  setUp(() async {
    server = await FakeDigitServer.start();
    apk = File('${dir.path}/a.apk')..writeAsBytesSync(apkBytes);
    server.putRecord(live({
      'baseUrl': base(),
      'downloadUrl': 'filestore:${server.putFile(oldBytes)}',
      'sha256': '${sha256.convert(oldBytes)}',
      'size': 3
    }).data);
  });
  tearDown(() async {
    expect(
        console.all,
        isNot(
            anyOf(contains('SECRET'), contains('Signature'), contains('?tenantId')))); // password, tokens, signed links
    await server.close();
  });
  String facts({int code = 115, List<int>? bytes, String path = ''}) =>
      'PACKAGE=$app\nVERSION=2.2.$code\nVERSION_CODE=$code\nCERT_SHA256=$cert\nBASE_URL=${base()}/\nTENANT_ID=ng\nMDMS_API_PATH=$path\n'
      'SHA256=${sha256.convert(bytes ?? apkBytes)}\nSIZE=${(bytes ?? apkBytes).length}';
  Map<String, String> environment([Map<String, String> env = const {}]) => {
        'PUBLISHER_USER': 'publisher',
        'PUBLISHER_PASSWORD': pw,
        'APP_RELEASE_FACTS': facts(),
        'APP_RELEASE_APK': apk.path,
        'APP_RELEASE_SERVER': base(),
        'APP_RELEASE_TENANT': 'ng',
        'APP_RELEASE_PACKAGE': app,
        'REQUIRED': 'no',
        'CONFIRM': '127.0.0.1:${server.baseUrl.port}/ng',
        'RELEASE_NOTES_FILE': (File('${dir.path}/notes.txt')..writeAsStringSync('\uFEFFFixes\r\nfor sync\r\n')).path,
        ...env,
      }..removeWhere((_, v) => v == '-');
  Future<int> start(List<String> args,
      {Map<String, String> env = const {},
      List<String> answers = const [],
      Map<String, void Function()> when = const {},
      bool realSettings = false,
      Settings? settings,
      Duration lastPause = ms,
      Duration visible = const Duration(minutes: 1)}) {
    console = FakeConsole([...answers], when);
    return run(args,
        console: console,
        now: () => DateTime.utc(2026, 12, 24, 10, 15),
        settings: realSettings
            ? null
            : settings ??
                Settings(
                    readRetryPause: ms, busyPause: ms, readPause: ms, lastReadPause: lastPause, visibleLimit: visible),
        environment: environment(env));
  }

  // A phone gives up after 500 ms, everything else has time.
  const impatient = Settings(
      phoneLimit: Duration(milliseconds: 500),
      readTries: 2,
      readRetryPause: ms,
      busyPause: ms,
      readPause: ms,
      lastReadPause: ms,
      visibleLimit: Duration(milliseconds: 300));
  const otherPath = 'egov-mdms-service/v1/_search';
  Set<String> phonePaths() => {
        for (final r in server.requests)
          if (r.uri.path.endsWith('/v1/_search')) r.uri.path
      };
  Map<String, dynamic> now() => server.record(app)!;
  List<String> paths() => [for (final r in server.requests) r.uri.path.replaceFirst(RegExp(r'file-\d+$'), 'FILE')];
  int count(String path) => paths().where((p) => p.contains(path)).length;
  void stoppedBeforeChange(int code, String part) {
    expect(code, 1);
    expect(console.all, contains(part));
    expect(count('_update') + count('_create'), 0);
    expect(console.lines, isEmpty);
  }

  // The APK of the live record is our APK.
  void sameApkIsLive({bool fileThere = true, Map<String, Object?> change = const {}}) => server.putRecord(live({
        'baseUrl': '${base()}/',
        'version': '2.2.115',
        'versionCode': 115,
        'highestVersionCode': 115,
        'sha256': '${sha256.convert(apkBytes)}',
        'size': 5000,
        'downloadUrl': fileThere ? 'filestore:${server.putFile(apkBytes)}' : 'filestore:lost',
        ...change
      }).data);

  group('publish', () {
    test('the steps in order: upload, download back, login, read, change once, read as a phone', () async {
      expect(await start(['publish'], env: {'REQUIRED': 'yes', 'LOCK_HOME': 'yes'}), 0);
      const phone = '/mdms-v2/v1/_search';
      expect(paths(), [
        '/user/oauth/token',
        '/mdms-v2/v2/_search',
        '/filestore/v1/files',
        '/filestore/v1/files/url',
        '/storage/FILE',
        '/storage/FILE',
        '/user/oauth/token',
        '/mdms-v2/v2/_search',
        phone,
        '/mdms-v2/v2/_update/HCM-APP-RELEASE.LatestRelease',
        for (var i = 0; i < 6; i++) phone
      ]);
      expect((now()['versionCode'], now()['requiredBelowVersionCode'], now()['lockHome'], now()['releaseNotes']),
          (115, 115, true, 'Fixes\nfor sync'));
      expect(console.lines, [
        '2026-12-24 10:15 UTC | published | $app 2.2.115 (115) | 127.0.0.1/ng | required below 115 | Home locked | by publisher'
      ]);
    });
    test('typed answers: required, lock, notes, server and tenant', () async {
      final typed = {'REQUIRED': '-', 'LOCK_HOME': '-', 'RELEASE_NOTES_FILE': '-', 'CONFIRM': '-'};
      expect(
          await start(['publish'], env: typed, answers: ['y', 'n', 'one line', '127.0.0.1:${server.baseUrl.port}/ng']),
          0);
      expect((now()['requiredBelowVersionCode'], now().containsKey('lockHome'), now()['releaseNotes']),
          (115, false, 'one line'));
      expect(console.all, contains('Server       127.0.0.1:${server.baseUrl.port}\n'));
      expect(console.questions.last, 'Type 127.0.0.1:${server.baseUrl.port}/ng to go on: ');
    });
    for (final (key, answers) in [
      ('REQUIRED', <String>[]),
      ('LOCK_HOME', ['y']),
      ('RELEASE_NOTES_FILE', ['y', 'n']),
      ('CONFIRM', ['y', 'n', 'x'])
    ]) {
      test(
          'the input ends at $key: stops, and says which one is missing',
          () async => stoppedBeforeChange(
              await start(['publish'],
                  env: {'REQUIRED': '-', 'LOCK_HOME': '-', 'RELEASE_NOTES_FILE': '-', 'CONFIRM': '-'},
                  answers: answers),
              '$key is not set'));
    }
    test('an unattended run over a live lock must say what to do with it', () async {
      server.putRecord({...now(), 'lockHome': true, 'requiredBelowVersionCode': 110});
      stoppedBeforeChange(await start(['publish']), 'The live release locks Home. Set LOCK_HOME=yes or LOCK_HOME=no');
    });
    for (final mode in ['publish', 'unlock', 'retire']) {
      test('$mode: a wrong CONFIRM stops before the password goes out; the tenant alone is wrong too', () async {
        for (final wrong in ['ng', '127.0.0.1/ng', 'prod.example.org/ng']) {
          expect(await start([mode], env: {'CONFIRM': wrong}), 2);
          expect(console.all, contains('CONFIRM is not 127.0.0.1:${server.baseUrl.port}/ng'));
        }
        expect(server.requests, isEmpty);
      });
    }
    test('a wrong typed confirmation', () async {
      stoppedBeforeChange(await start(['publish'], env: {'CONFIRM': '-'}, answers: ['ng']), 'Not confirmed');
      expect(count('v1/files'), 0);
    });
    for (final wrong in [
      {'REQUIRED': 'maybe'},
      {'LOCK_HOME': 'maybe'},
      {'REPAIR': '1'},
      {'DOWNLOAD_URL': 'http://files.example.org/a.apk'},
      {'DOWNLOAD_URL': 'https://u@files.example.org/a.apk'},
      {'DOWNLOAD_URL': 'https://files.example.org/a.apk?sig=1'},
      {'DOWNLOAD_URL': 'https://files.example.org/a.apk#1'},
      {'CHECK_INTERVAL': '9'},
      {'RELEASE_NOTES_FILE': 'missing.txt'}
    ]) {
      test('$wrong is wrong use, before any request', () async {
        expect(await start(['publish'], env: wrong), 2);
        expect(console.all,
            contains(wrong.keys.single == 'DOWNLOAD_URL' ? 'an address that does not end' : wrong.keys.single));
        expect(server.requests, isEmpty);
      });
    }
    test('phones are read with the path of the APK; when that fails, the record stays', () async {
      stoppedBeforeChange(await start(['publish'], env: {'APP_RELEASE_FACTS': facts(path: otherPath)}),
          'as a phone: the server answered 401');
      expect(phonePaths(), {'/$otherPath'});
    });
    for (final (inApk, set, code) in [
      (otherPath, 'mdms-v2/v1/_search', 2),
      ('', otherPath, 2),
      ('mdms-v2/v1/_search', '/mdms-v2/v1/_search/', 0),
      ('/mdms-v2/v1/_search', 'mdms-v2/v1/_search', 0),
      ('', '/mdms-v2/v1/_search', 0)
    ]) {
      test("MDMS_API_PATH '$set' with '$inApk' in the APK: exit $code", () async {
        expect(await start(['publish'], env: {'APP_RELEASE_FACTS': facts(path: inApk), 'MDMS_API_PATH': set}), code);
        if (code == 0) return;
        expect(server.requests, isEmpty);
        expect(console.all, allOf(contains('STOP: MDMS_API_PATH'), contains('the APK decides')));
      });
    }
    test('an APK that changed since it was read stops before any request', () async {
      apk.writeAsBytesSync([1]);
      stoppedBeforeChange(await start(['publish']), 'it changed since it was read');
      expect(server.requests, isEmpty);
    });
    for (final (name, change) in [
      ('of the same size', () => apk.writeAsBytesSync([...apkBytes]..[7] ^= 1)),
      ('that is longer', () => apk.writeAsBytesSync([...apkBytes, 1])),
      ('that is not finished', () => apk.deleteSync()),
    ]) {
      test('a build $name replaces the APK while the person answers: nothing is uploaded', () async {
        // The summary starts with the mode. The question comes after it.
        stoppedBeforeChange(
            await start(['publish'], when: {'Mode ': change}), 'changed after the check. Check it again');
        expect(count('v1/files'), 0);
        expect(console.infos.last, 'Nothing was changed on the server.');
      });
    }
    for (final (name, other, text) in [
      ('of the same size', [...apkBytes]..[7] ^= 1, 'another checksum'),
      ('that is longer', [...apkBytes, 1], 'Could not upload the APK'),
      ('that is shorter', apkBytes.sublist(1), 'Could not upload the APK'),
    ]) {
      test('a build $name replaces the APK when the upload starts: the record stays', () async {
        stoppedBeforeChange(await start(['publish'], when: {'Uploading': () => apk.writeAsBytesSync(other)}), text);
      });
    }
    for (final (name, behaviour, text) in [
      ('the file downloaded back differs', ServerBehaviour(changeFile: (b) => [...b]..[7] ^= 1), 'another checksum'),
      ('the file downloaded back is shorter', ServerBehaviour(changeFile: (b) => b.sublist(1)), 'another size'),
      ('the storage sends no parts', ServerBehaviour(supportsParts: false), 'does not send parts'),
      (
        'no link without a login',
        ServerBehaviour(statusFor: {'files/url': 401}),
        'get a download link: the server answered 401'
      ),
    ]) {
      test('$name: the record stays', () async {
        server.behaviour = behaviour;
        stoppedBeforeChange(await start(['publish']), text);
        expect(console.infos.last, startsWith('The APK was uploaded, but the release record was not changed'));
      });
    }
    test('the login is refused after the upload: not tried again, the record stays', () async {
      stoppedBeforeChange(
          await start(['publish'],
              when: {'Downloading': () => server.behaviour = ServerBehaviour(wrongPassword: true)}),
          'log in: the server answered 400');
      expect(count('oauth'), 2);
    });
    test('ended by force during the upload: phones see no change, and the next publish works', () async {
      final before = now();
      final child = await Process.start(Platform.resolvedExecutable, ['bin/app_release.dart', 'publish'],
          environment: environment());
      final said = [child.stdout, child.stderr].map((s) => s.transform(utf8.decoder).join()).toList();
      var ended = false;
      server.onRequest = (r) {
        if (r.uri.path.endsWith('/v1/files')) ended = child.kill(ProcessSignal.sigkill);
      };
      await child.exitCode;
      server.onRequest = null;
      final output = (await Future.wait(said)).join();
      expect(ended, isTrue, reason: output);
      expect(output, isNot(contains('SECRET')));
      expect(paths().last, '/filestore/v1/files');
      expect(count('_update') + count('_create'), 0);
      expect(now(), before);
      expect(await start(['publish']), 0);
      expect(now()['versionCode'], 115);
    });
    test(
        'somebody changes the record during the upload: stops',
        () async => stoppedBeforeChange(
            await start([
              'publish'
            ], when: {
              'Downloading': () => server.putRecord({...now(), 'lockHome': true})
            }),
            'Somebody changed the release record during this run'));
    test('a fault in the tool: only the type of the exception is shown, never its text', () async {
      stoppedBeforeChange(
          await start(['publish'], when: {'Downloading': () => throw StateError('https://x/?Signature=$pw')}),
          'A fault in this tool (StateError).');
    });
    test('the first release is created, an inactive record is changed', () async {
      server.putRecord({...now()}, isActive: false);
      expect(await start(['publish'], env: {'FIRST_RELEASE': 'yes'}), 0);
      expect((count('_create'), count('_update')), (0, 1));
      expect(
          await start(['publish'],
              env: {'APP_RELEASE_FACTS': facts().replaceFirst(app, 'org.new.app'), 'FIRST_RELEASE': 'yes'}),
          0);
      expect(count('_create'), 1);
    });
    test('REPAIR over a broken record, with the same checks', () async {
      server.putRecord({...now()}..remove('sha256'));
      stoppedBeforeChange(await start(['publish']), 'REPAIR=yes');
      expect(await start(['publish'], env: {'REPAIR': 'yes'}), 0);
      expect(console.all, contains('Repairs      sha256'));
    });
    test('DOWNLOAD_URL: no upload, all other checks', () async {
      final url = '${server.publicUrl(server.putFile(apkBytes))}';
      expect(await start(['publish'], env: {'DOWNLOAD_URL': url}), 0);
      expect((count('v1/files'), count('/storage/'), now()['downloadUrl']), (0, 2, url));
      server.behaviour = ServerBehaviour(supportsParts: false);
      expect(
          await start([
            'publish'
          ], env: {
            'DOWNLOAD_URL': '${server.publicUrl(server.putFile(apkBytes))}',
            'APP_RELEASE_FACTS': facts(code: 116)
          }),
          1);
      expect(now()['versionCode'], 115);
    });
  });

  // More rows.
  group('what the person sees before the change', () {
    test('the path that phones of this APK read', () async {
      expect(await start(['publish']), 0);
      expect(console.infos.join('\n'), contains('Phones read  mdms-v2/v1/_search'));
      expect(console.infos.join('\n'), isNot(contains('Upload to')));
    });
    test('another server that gets the APK and the login', () async {
      final settings = Settings(
          uploadBaseUrl: server.baseUrl.replace(host: 'localhost'),
          readRetryPause: ms,
          busyPause: ms,
          readPause: ms,
          lastReadPause: ms);
      await start(['publish'], settings: settings, env: {'CONFIRM': '-'});
      expect(console.infos.join('\n'), contains('Upload to    localhost:${server.baseUrl.port}'));
      expect(count('v1/files'), 0);
    });
  });

  group('publish, before and during the upload', () {
    test('a server that reads no login from the header of an upload: stops before the change', () async {
      server.behaviour = ServerBehaviour(loginInHeader: false);
      stoppedBeforeChange(await start(['publish']), 'Could not upload the APK: the server answered 401');
      expect(console.infos.last, 'Nothing was changed on the server.');
    });
    test('somebody switches the record off during the upload, and its fields stay: stops', () async {
      stoppedBeforeChange(
          await start(['publish'], when: {'Downloading': () => server.putRecord(now(), isActive: false)}),
          'Somebody changed the release record during this run');
    });
    test('LOCK_HOME=yes for a release that is not required is not ignored', () async {
      stoppedBeforeChange(await start(['publish'], env: {'LOCK_HOME': 'yes'}), 'only when it is required');
      expect(count('v1/files'), 0);
    });
    test('the question about the lock says that the live release locks Home', () async {
      server.putRecord({...now(), 'lockHome': true, 'requiredBelowVersionCode': 110});
      expect(await start(['publish'], env: {'LOCK_HOME': '-'}, answers: ['']), 0);
      expect(console.questions.single, startsWith('The live release locks Home. Lock Home on older builds'));
      expect(now().containsKey('lockHome'), isFalse); // an empty answer is "no"
    });
    test('an APK that is not there', () async {
      stoppedBeforeChange(await start(['publish'], env: {'APP_RELEASE_APK': '${dir.path}/none.apk'}), 'is not there');
    });
    for (final key in ['PUBLISHER_USER', 'PUBLISHER_PASSWORD']) {
      test('$key is empty: wrong use, no login is tried', () async {
        for (final mode in ['publish', 'unlock', 'retire']) {
          expect(await start([mode], env: {key: ''}), 2);
          expect(console.infos, ['STOP: $key is not set.', 'Nothing was changed on the server.']);
        }
        expect(server.requests, isEmpty);
      });
    }
    test('a password goes to the server as it is, also with spaces around it', () async {
      expect(await start(['unlock'], env: {'PUBLISHER_PASSWORD': ' $pw '}), 0);
      expect(server.to('oauth').first.text, contains('password=+$pw+&'));
    });
    for (final (name, bytes, text) in [
      ('empty', utf8.encode('\uFEFF \r\n'), 'is empty'),
      ('not UTF-8', [0x46, 0xE9, 0x21], 'is not UTF-8 text'),
    ]) {
      test('notes from a file that is $name: wrong use', () async {
        final file = File('${dir.path}/bad.txt')..writeAsBytesSync(bytes);
        expect(await start(['publish'], env: {'RELEASE_NOTES_FILE': file.path}), 2);
        expect(console.infos.first, 'STOP: RELEASE_NOTES_FILE $text.');
        expect(server.requests, isEmpty);
      });
    }
    test('progress: one line for each 10 %', () async {
      final bytes = [0x50, 0x4B, for (var i = 2; i < 1 << 20; i++) i % 251];
      apk.writeAsBytesSync(bytes);
      expect(await start(['publish'], env: {'APP_RELEASE_FACTS': facts(bytes: bytes)}), 0);
      expect(console.all, contains('(1048576 bytes, 34952433% bigger than the live one, sha256 '));
      expect(console.infos.where((l) => l.endsWith(' %')), [for (var i = 1; i <= 10; i++) '  ${i}0 %']);
    });
  });

  group('the same APK again', () {
    test('another flag: no upload, the file is checked, the notes stay', () async {
      sameApkIsLive();
      expect(await start(['publish'], env: {'REQUIRED': 'yes', 'LOCK_HOME': 'no', 'RELEASE_NOTES_FILE': '-'}), 0);
      expect(
          (count('/filestore/v1/files'), count('/storage/'), now()['requiredBelowVersionCode'], now()['releaseNotes']),
          (1, 2, 115, 'old notes')); // 1: the link
    });
    test('another DOWNLOAD_URL: no upload, and the record gets that address', () async {
      sameApkIsLive();
      final url = '${server.publicUrl(server.putFile(apkBytes))}';
      expect(await start(['publish'], env: {'DOWNLOAD_URL': url}), 0);
      expect((count('v1/files'), count('/storage/'), now()['downloadUrl']), (0, 2, url));
    });
    test('DOWNLOAD_URL is the live address, and the file there is wrong: stops, and uploads nothing', () async {
      final url = '${server.publicUrl(server.putFile(oldBytes))}';
      sameApkIsLive(change: {'downloadUrl': url});
      stoppedBeforeChange(await start(['publish'], env: {'DOWNLOAD_URL': url}), 'another size');
      expect(count('v1/files'), 0);
    });
    test('a live address that ends or has no https is not kept: the APK is uploaded again', () async {
      final signed = '${server.publicUrl(server.putFile(apkBytes))}?X-Amz-Signature=ENDS'; // it works now
      sameApkIsLive(change: {'downloadUrl': signed.replaceFirst('127.0.0.1', 'localhost')});
      expect(await start(['publish']), 0);
      expect(now()['downloadUrl'], startsWith('filestore:file-'));
    });
    test('a live address that phones can use for ever is kept, also when nobody names it again: no upload', () async {
      final url = '${server.publicUrl(server.putFile(apkBytes))}';
      sameApkIsLive(change: {'downloadUrl': url});
      expect(await start(['publish'], env: {'REQUIRED': 'yes', 'LOCK_HOME': 'no'}), 0);
      expect((count('v1/files'), now()['downloadUrl'], now()['requiredBelowVersionCode']), (0, url, 115));
    });
    test('the file service is only slow: stops, because a new upload would be as slow', () async {
      sameApkIsLive();
      server.behaviour = ServerBehaviour(delayFor: {'files/url': const Duration(milliseconds: 1500)});
      stoppedBeforeChange(await start(['publish'], settings: impatient), 'Could not get a download link: no answer');
      expect(server.to('v1/files').where((r) => r.method == 'POST'), isEmpty);
    });
    test('the file service gives no link at all: stops too', () async {
      sameApkIsLive();
      server.behaviour = ServerBehaviour(lostAnswerFor: {'files/url'});
      stoppedBeforeChange(await start(['publish']), 'Could not get a download link: no connection');
      expect(server.to('v1/files').where((r) => r.method == 'POST'), isEmpty);
    });
    test('the file service answers a lost file with an error: the APK is uploaded again', () async {
      sameApkIsLive(fileThere: false);
      server.behaviour = ServerBehaviour(statusFor: {'files/url': 500});
      expect(await start(['publish'], when: {'Uploading': () => server.behaviour = ServerBehaviour()}), 0);
      expect(now()['downloadUrl'], startsWith('filestore:file-'));
    });
    test('the link works, but the storage behind it is gone: the APK is uploaded again', () async {
      sameApkIsLive();
      final old = now()['downloadUrl'];
      server.behaviour = ServerBehaviour(storageReachable: false);
      expect(await start(['publish'], when: {'Uploading': () => server.behaviour = ServerBehaviour()}), 0);
      expect(now()['downloadUrl'], allOf(startsWith('filestore:file-'), isNot(old)));
    });
    test('another host of DOWNLOAD_URL gives no answer: the APK is uploaded to the file service', () async {
      final silent = await ServerSocket.bind('127.0.0.1', 0);
      final open = <Socket>[];
      silent.listen(open.add);
      sameApkIsLive(change: {'downloadUrl': 'http://127.0.0.1:${silent.port}/a.apk'});
      expect(
          await start(['publish'],
              settings: const Settings(
                  requestLimit: Duration(seconds: 3), readTries: 1, busyPause: ms, readPause: ms, lastReadPause: ms)),
          0);
      expect(open, hasLength(1));
      expect(now()['downloadUrl'], startsWith('filestore:file-'));
      for (final socket in open) {
        socket.destroy();
      }
      await silent.close();
    });
    test('the live file is lost: it is uploaded again', () async {
      sameApkIsLive(fileThere: false);
      expect(await start(['publish']), 0);
      expect(now()['downloadUrl'], startsWith('filestore:file-'));
    });
    test('undo of a retire', () async {
      sameApkIsLive();
      expect(await start(['retire']), 0);
      expect(await start(['publish']), 0);
      expect((now()['versionCode'], now()['version'], now()['highestVersionCode'], count('v1/files/url')),
          (115, '2.2.115', 115, 1));
    });
    test('CHECK_INTERVAL for the live APK: no upload, one field changes', () async {
      sameApkIsLive();
      final before = now();
      expect(await start(['publish'], env: {'CHECK_INTERVAL': '60', 'RELEASE_NOTES_FILE': '-'}), 0);
      expect((
        differences(before, now()).toString(),
        now()['checkIntervalMinutes'],
        server.to('v1/files').where((r) => r.method == 'POST').length
      ), (
        '[checkIntervalMinutes]',
        60,
        0
      ));
      expect(console.all, contains('Checks       every 60 minutes'));
    });
    test('nothing differs, but phones do not see it yet: no change is sent, and it is not "done"', () async {
      server.behaviour.oldAnswers = 100000; // from now on every second read of a phone is the record from before
      sameApkIsLive();
      expect(await start(['publish'], env: {'RELEASE_NOTES_FILE': '-'}, visible: const Duration(milliseconds: 200)), 1);
      expect(count('_update'), 0);
      expect(console.infos.last,
          'No change was sent: the record is like this already. It may still arrive. Run "check" in a few minutes, before anything else.');
    });
    test('nothing differs: no change is sent, and phones are read as after a change', () async {
      sameApkIsLive();
      expect(await start(['publish'], env: {'RELEASE_NOTES_FILE': '-'}), 0);
      expect((count('_update'), count('v1/_search')), (0, 7));
      expect(console.infos.last, contains('Nothing to change'));
    });
    test('nothing differs, but somebody switched the record off: it is switched on again', () async {
      sameApkIsLive();
      server.putRecord(now(), isActive: false);
      expect(await start(['publish'], env: {'RELEASE_NOTES_FILE': '-'}), 0);
      expect((count('_update'), server.isActive(app)), (1, true));
    });
  });

  group('after the change was sent', () {
    test('it arrives late: waits, and changes once', () async {
      server.behaviour = ServerBehaviour(storeDelay: const Duration(milliseconds: 100));
      expect(await start(['publish']), 0);
      expect(count('_update'), 1);
    });
    for (final (name, behaviour) in [
      ('it never arrives', ServerBehaviour(storesChanges: false)),
      ('the answer is a web page', ServerBehaviour(webPageFor: {'_update'})),
      for (final s in [408, 502, 503]) ('the server answers $s', ServerBehaviour(statusFor: {'_update': s}))
    ]) {
      test('$name: not done, and says that it may still come', () async {
        server.behaviour = behaviour;
        expect(await start(['publish'], visible: const Duration(milliseconds: 200)),
            1); // short only here: a slow computer must not fail the others
        expect(console.lines, isEmpty);
        expect(count('_update'), 1);
        expect(console.infos, contains('STOP: Phones do not see the change yet.'));
        expect(console.infos.last, contains('It may still arrive. Run "check"'));
      });
    }
    test('reads that fail after the change count as "not seen yet"', () async {
      server.onRequest = (r) {
        if (r.uri.path.endsWith('v1/_search') && count('_update') == 1) {
          server.behaviour = ServerBehaviour(statusFor: {if (count('v1/_search') < 9) 'v1/_search': 500});
        }
      };
      expect(await start(['publish']), 0);
      expect(count('v1/_search'), 14); // 1 before, 7 that failed, 6 equal ones
    });
    test('the record of the second login is an old one too, also when phones saw an older one before the change',
        () async {
      server.behaviour = ServerBehaviour(oldAnswers: 1, storeDelay: const Duration(milliseconds: 100));
      server.putRecord({...now(), 'version': '2.2.114-b'});
      expect(await start(['publish']), 0);
    });
    test("somebody else's record appears: stops, and changes nothing again", () async {
      server.behaviour = ServerBehaviour(storesChanges: false);
      expect(
          await start([
            'publish'
          ], when: {
            'Changing': () => Future.delayed(const Duration(milliseconds: 50),
                () => server.putRecord({...now(), 'versionCode': 130, 'version': '2.2.130', 'x\u001b[2J': 1}))
          }),
          1);
      expect(console.all, allOf(contains('2.2.130 (130)'), contains('Somebody else is changing it')));
      expect(console.all, allOf(contains('x [2J'), isNot(contains('\u001b'))));
      expect(count('_update'), 1);
    });
    test('the answer is lost, but phones see the change: done', () async {
      server.behaviour = ServerBehaviour(lostAnswerFor: {'_update'});
      expect(await start(['publish']), 0); // the fake stores first
      expect(count('_update'), 1);
    });
    test('429 twice: the change is sent again and stored once', () async {
      server.onRequest = (r) {
        if (r.uri.path.contains('_update')) {
          server.behaviour = ServerBehaviour(statusFor: {if (count('_update') <= 2) '_update': 429});
        }
      };
      expect(await start(['publish']), 0);
      expect((count('_update'), now()['versionCode']), (3, 115));
    });
    test('429 three times: stops, and the record is as before', () async {
      server.behaviour = ServerBehaviour(statusFor: {'_update': 429});
      final before = now();
      expect(await start(['publish']), 1);
      expect(count('_update'), 3);
      expect(now(), before);
      expect(console.all, contains('the server answered 429: too many requests. Try again in a few minutes.'));
      expect(console.infos.last, startsWith('The APK was uploaded, but the release record was not changed'));
    });
    test('the server refuses the change: the record was not changed', () async {
      server.behaviour = ServerBehaviour(statusFor: {'_update': 400});
      expect(await start(['publish']), 1);
      expect(console.all, contains('change the release record: the server answered 400 (SOME_CODE)'));
      expect(console.infos.last, startsWith('The APK was uploaded, but the release record was not changed'));
    });
  });

  group('what phones see', () {
    test('only equal reads in a row count', () async {
      server.behaviour = ServerBehaviour(oldAnswers: 3);
      expect(await start(['publish']), 0);
      // 1 before the change. Then old, new, old, new, old, and 6 new ones. The first putRecord() of this test is over.
      expect(count('v1/_search'), 12);
    });
    test('a read that fails starts the row again', () async {
      server.onRequest = (r) {
        if (!r.uri.path.endsWith('v1/_search')) return;
        final n = count('v1/_search');
        server.behaviour = ServerBehaviour(statusFor: {if (n >= 4 && n <= 6) 'v1/_search': 500});
      };
      expect(await start(['publish']), 0);
      expect(count('v1/_search'), 12); // 1 before, 2 equal ones, 1 that failed three times, 6 equal ones
    });
    test('the last read comes after the longer pause, and then somebody else is there', () async {
      server.onRequest = (r) {
        if (r.uri.path.endsWith('v1/_search') && count('v1/_search') == 6) {
          Timer(const Duration(milliseconds: 100), () => server.putRecord({...now(), 'versionCode': 130}));
        }
      };
      expect(await start(['publish'], lastPause: const Duration(seconds: 1)), 1);
      expect(console.all, contains('different in versionCode'));
      expect(count('v1/_search'), 7);
    });
    test('somebody switches the record off after the change: stops', () async {
      server.onRequest = (r) {
        if (r.uri.path.endsWith('v1/_search') && count('v1/_search') == 4) server.putRecord(now(), isActive: false);
      };
      expect(await start(['publish']), 1);
      expect(console.all, contains('not the old one and not this one: none.'));
    });
    for (final (name, readsBefore) in [('nothing', 0), ('the record from before', 1)]) {
      test('an inactive record: phones that are behind see $name, and that is not somebody else', () async {
        server.behaviour = ServerBehaviour(oldAnswers: 1 + readsBefore, storeDelay: const Duration(milliseconds: 100));
        server.putRecord(now(), isActive: false);
        final phone = PhoneReader(const Settings(), baseUrl: Uri.parse(base()), tenantId: 'ng');
        for (var i = 0; i < readsBefore; i++) {
          await phone.readRecord(app);
        }
        expect(await start(['retire']), 0);
      });
    }
    test('phones that still see an even older record after the change are only behind', () async {
      server.behaviour = ServerBehaviour(oldAnswers: 3, storeDelay: const Duration(milliseconds: 100));
      server.putRecord({...now(), 'version': '2.2.114-b'});
      expect(await start(['publish']), 0);
    });
    test('a redirect in place of a change is a refusal', () async {
      server.behaviour = ServerBehaviour(statusFor: {'_update': 302});
      expect(await start(['retire']), 1);
      expect(console.infos.last, 'Nothing was changed on the server.');
      expect(count('v1/_search'), 1);
    });
  });

  group('unlock and retire', () {
    setUp(() => server.putRecord(
        {...server.record(app)!, 'lockHome': true, 'requiredBelowVersionCode': 114, 'checkIntervalMinutes': 30}));
    test('change only their own fields', () async {
      final locked = now();
      expect(await start(['unlock']), 0);
      expect(differences(locked, now()), ['lockHome']);
      expect(console.lines.single, contains('| unlocked | $app 2.2.114 (114) |'));
      expect(await start(['retire']), 0);
      expect(differences(locked, now()), ['lockHome', 'version', 'versionCode']);
      expect(await start(['retire']), 0);
      expect(count('_update'), 2); // the second retire had nothing to change
    });
    test('an inactive record is switched on again, because phones keep a lock while they find no record', () async {
      server.putRecord(now(), isActive: false);
      expect(await start(['retire']), 0);
      expect((server.isActive(app), now()['versionCode']), (true, 0));
      expect(console.all, contains('switched off by hand'));
    });
    for (final (name, env, text) in [
      ('a wrong tenant', {'APP_RELEASE_TENANT': 'sl', 'CONFIRM': '-'}, 'There is no release record'),
      ('a wrong package', {'APP_RELEASE_PACKAGE': 'org.egov.ap'}, 'There is no release record'),
      ('no confirmation', {'CONFIRM': '-'}, 'CONFIRM is not set'),
    ]) {
      for (final mode in ['unlock', 'retire']) {
        test('$mode with $name stops', () async => stoppedBeforeChange(await start([mode], env: env), text));
      }
    }
    for (final mode in ['unlock', 'retire']) {
      test('$mode of a record that phones could not read stops, and names REPAIR', () async {
        server.putRecord({...now()}..remove('sha256'));
        stoppedBeforeChange(await start([mode]), 'cannot read the live record: sha256. Use publish with REPAIR=yes.');
      });
    }
    for (final mode in ['unlock', 'retire']) {
      test('$mode when phones get no answer in time: the change is sent, and it is not "done"', () async {
        server.behaviour = ServerBehaviour(delayFor: {'mdms-v2/v1/_search': const Duration(milliseconds: 1500)});
        expect(await start([mode], settings: impatient), 1);
        expect((count('_update'), now()['lockHome'], console.lines.length), (1, null, 0));
        expect(console.infos.last, contains('The change was sent. It may still arrive.'));
      });
      for (final (key, value) in [('sha256', 'a' * 63), ('downloadUrl', ' '), ('version', ' ')]) {
        test('$mode of a release that phones read but cannot install ($key): the lock goes away', () async {
          server.putRecord({...now(), key: value});
          expect(await start([mode]), 0);
          expect((count('_update'), now()['lockHome']), (1, null));
        });
      }
    }
    test('an address that phones cannot parse: both stop, and check names it, also after a retire', () async {
      server.putRecord({...now(), 'downloadUrl': ' filestore:file-1'});
      const text = 'cannot read the live record: downloadUrl. Use publish with REPAIR=yes.';
      stoppedBeforeChange(await start(['unlock']), text);
      stoppedBeforeChange(await start(['retire']), text);
      server.putRecord(recordForRetire(ReleaseRecord(now())));
      expect(await start(['check']), 1);
      expect(console.lines.single, 'NOT OK $app: phones cannot read the record: downloadUrl.');
    });
    test('unlock takes signingCertSha256 away, because phones obey it', () async {
      server.putRecord({...now(), 'signingCertSha256': 5});
      expect(await start(['check']), 1);
      expect(await start(['unlock']), 0);
      expect(now().containsKey('signingCertSha256'), isFalse);
      expect(await start(['check']), 0);
    });
    test('the record of another server is not touched', () async {
      server.putRecord({...now(), 'baseUrl': 'https://prod.example.org'});
      stoppedBeforeChange(await start(['retire']), 'names another server, tenant or package');
    });
  });

  group('check', () {
    test('healthy: one line, no login, no change', () async {
      expect(await start(['check'], env: {'PUBLISHER_USER': '-', 'PUBLISHER_PASSWORD': '-'}), 0);
      expect(console.lines, [
        'OK $app 2.2.114 (114), not required, Home not locked, file ${'${sha256.convert(oldBytes)}'.substring(0, 12)}'
      ]);
      expect(console.infos, isEmpty);
      expect((count('oauth'), count('/storage/')), (0, 1));
      expect(await start(['check', '--full']), 0);
      expect(count('/storage/'), 4);
    });
    test('signingCertSha256 is the certificate of this APK: phones can install it, so it is healthy', () async {
      server.putRecord({...now(), 'signingCertSha256': now()['publishedCertSha256']});
      expect(await start(['check']), 0);
      expect(console.lines.single, startsWith('OK $app '));
    });
    test('a retired release is healthy', () async {
      server.putRecord(recordForRetire(ReleaseRecord({...now(), 'downloadUrl': 'filestore:lost'})));
      expect(await start(['check']), 0);
      expect(console.lines.single, startsWith('OK $app retired (highest published: 114)'));
    });
    for (final (below, lock, text) in [
      (110, true, 'required below 110, Home locked, file'),
      (110, false, 'required below 110, Home not locked, file'),
      (null, true, 'not required, Home not locked, file'),
      ('110', true, 'requirement not readable, Home not locked, file'),
    ]) {
      test('healthy with requirement $below and lock $lock', () async {
        server.putRecord({...now(), if (below != null) 'requiredBelowVersionCode': below, 'lockHome': lock});
        expect(await start(['check']), 0);
        expect(console.lines.single, contains(text));
      });
    }
    test('a fault in the tool is one line too', () async {
      expect(await start(['check'], settings: _BrokenSettings()), 1);
      expect(console.lines, ['NOT OK $app: A fault in this tool (StateError).']);
      expect(console.infos, isEmpty);
    });
    test('a checksum that is too short: one line, no fault', () async {
      server.putRecord({...now(), 'sha256': 'abc'});
      expect(
          (await start(['check']), console.lines.single), (1, 'NOT OK $app: phones cannot read the record: sha256.'));
    });
    final broken = <(String, void Function(), String)>[
      ('no record', () => server.putRecord(now(), isActive: false), 'phones find no release record'),
      ('reads need a login', () => server.behaviour = ServerBehaviour(openReads: false), 'answered 401'),
      (
        'the link needs a login',
        () => server.behaviour = ServerBehaviour(statusFor: {'files/url': 403}),
        'answered 403'
      ),
      (
        'an unknown file',
        () => server.putRecord({...now(), 'downloadUrl': 'filestore:lost'}),
        'does not know this file (lost)'
      ),
      ('the storage lost the file', () => server.loseFile('${now()['downloadUrl']}'.substring(10)), 'answered 404'),
      ('no parts', () => server.behaviour = ServerBehaviour(supportsParts: false), 'does not send parts'),
      ('another size', () => server.putRecord({...now(), 'size': 4}), 'another size'),
      ('no checksum', () => server.putRecord({...now()}..remove('sha256')), 'cannot read the record: sha256'),
      (
        'version code 114.0',
        () => server.putRecord({...now(), 'versionCode': 114.0}),
        'cannot read the record: versionCode'
      ),
      (
        'another server',
        () => server.putRecord({...now(), 'baseUrl': 'https://prod.example.org'}),
        'another server or tenant'
      ),
      (
        'the server gives no answer',
        () => server.behaviour = ServerBehaviour(lostAnswerFor: {'mdms-v2'}),
        'no connection'
      ),
    ];
    for (final (name, breakIt, text) in broken) {
      test('$name: 1, and one line that says why', () async {
        breakIt();
        expect(await start(['check']), 1);
        expect(console.lines.single, allOf(startsWith('NOT OK $app: '), contains(text)));
      });
    }
    test('one line, whatever the version holds', () async {
      server.putRecord({...now(), 'version': '1\nOK other.app 9.9.9 (999)'});
      expect(await start(['check']), 0);
      expect(console.lines.single, isNot(contains('\n')));
    });
    test('another checksum is found only with --full', () async {
      server.putRecord({...now(), 'sha256': 'c' * 64});
      expect((await start(['check']), await start(['check', '--full'])), (0, 1));
    });
  });

  for (final mode in ['check', 'unlock', 'retire']) {
    test('$mode has no APK: phones are read with MDMS_API_PATH, else with the default', () async {
      server.putRecord({...now(), 'lockHome': true});
      server.behaviour = ServerBehaviour(statusFor: {'_update': 400}); // the phone is read just before the change
      for (final (set, used) in [(otherPath, otherPath), ('-', 'mdms-v2/v1/_search')]) {
        server.requests.clear();
        expect(await start([mode], env: {'MDMS_API_PATH': set}, realSettings: true),
            mode == 'check' && set == '-' ? 0 : 1); // the test server knows only the default
        expect(phonePaths(), {'/$used'});
      }
    });
  }

  test('an error outside of every await: only its type is shown, and the exit code is 1', () async {
    final said = <String>[];
    final code = await guarded(() async {
      scheduleMicrotask(() => throw StateError('https://x/?Signature=$pw'));
      scheduleMicrotask(() => throw ArgumentError('https://x/?Signature=$pw')); // a second one before the end
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return 0;
    }, said.add);
    expect(code, 1);
    expect(said, ['A fault in this tool (StateError).', notKnown, 'A fault in this tool (ArgumentError).']);
    expect(await guarded(() async => 2, said.add), 2);
    expect(said, hasLength(3));
    expect(File('bin/app_release.dart').readAsStringSync(), contains('await guarded('));
  });
  test('an error outside of every await after the change was sent: the last line says to run "check"', () async {
    final said = <String>[], sent = Completer<void>();
    late final Future<int> work;
    server.onRequest = (r) {
      if (count('_update') == 1 && !sent.isCompleted && r.uri.path.endsWith('v1/_search')) sent.complete();
    };
    final code = await guarded(() {
      unawaited(sent.future.then((_) => throw const SocketException('https://x/?Signature=$pw')));
      return work = start(['publish'], lastPause: const Duration(seconds: 1));
    }, said.add);
    expect((code, count('_update'), now()['versionCode']), (1, 1, 115)); // phones get it
    expect(said, ['A fault in this tool (SocketException).', notKnown]);
    await work; // the program ends here, a test does not
  });
  test('a server without https is wrong use in each mode without an APK', () async {
    for (final mode in ['unlock', 'retire', 'check']) {
      expect(await start([mode], env: {'APP_RELEASE_SERVER': 'http://127.0.0.2:1', 'CONFIRM': '-'}), 2);
      expect(console.infos.first, startsWith('STOP: The server must start with https://'));
    }
  });
  test('the program: an input that is closed is no answer, and check gives one line', () async {
    // On Windows a read from such an input throws. Only a shell can start a program with it.
    Future<ProcessResult> shell(String mode, {Map<String, String> env = const {}}) {
      final script = File('${dir.path}/${Platform.isWindows ? 'start.bat' : 'start.sh'}')
        ..writeAsStringSync(Platform.isWindows
            ? '@"${Platform.resolvedExecutable}" bin\\app_release.dart $mode <nul\r\n'
            : '"${Platform.resolvedExecutable}" bin/app_release.dart $mode </dev/null\n');
      return Platform.isWindows
          ? Process.run(script.path, [], environment: environment(env))
          : Process.run('sh', [script.path], environment: environment(env));
    }

    final publish = await shell('publish', env: {'REQUIRED': '-'});
    expect((publish.exitCode, publish.stdout), (1, ''));
    expect(publish.stderr, contains('STOP: REQUIRED is not set, and nobody typed an answer.'));
    final check = await shell('check');
    expect((check.exitCode, check.stderr), (0, ''));
    expect(check.stdout, matches(RegExp('^OK $app .*\r?\n\$')));
  });
  test('wrong use: 2, and no request', () async {
    for (final args in [
      <String>[],
      ['Publish'],
      ['publish', 'x'],
      ['check', '--ful'],
      ['unlock', '--full']
    ]) {
      expect(await start(args), 2, reason: '$args');
    }
    expect(await start(['retire'], env: {'APP_RELEASE_SERVER': 'http://uat.example.org'}), 2);
    expect(server.requests, isEmpty);
  });
}
