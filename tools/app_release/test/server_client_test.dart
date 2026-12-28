import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import 'package:app_release/src/failures.dart';
import 'package:app_release/src/phone_reader.dart';
import 'package:app_release/src/server_client.dart';
import 'package:app_release/src/settings.dart';
import 'support/fake_digit_server.dart';

const app = 'org.egov.app', pw = 'pa ss&=%+ü"/', soon = Duration(milliseconds: 1);
const quick = Settings(readRetryPause: soon, busyPause: soon);
final record = {
  ...jsonDecode(
      FakeDigitServer.repoFile('apps/health_campaign_field_worker_app/test/installer/fixtures/release_record.json')
          .readAsStringSync()) as Map<String, dynamic>,
  'packageName': app
};

void main() {
  late FakeDigitServer server;
  late ServerClient client;
  late PhoneReader phone;
  setUp(() async {
    server = await FakeDigitServer.start();
    client = ServerClient(quick, baseUrl: server.baseUrl, tenantId: 'ng');
    phone = PhoneReader(quick, baseUrl: server.baseUrl, tenantId: 'ng');
  });
  tearDown(() => server.close());

  /// The first [times] requests to [path] get 429.
  void busy(String path, int times) => server.onRequest = (r) {
        if (r.uri.path.contains(path)) {
          server.behaviour = ServerBehaviour(statusFor: {if (server.to(path).length <= times) path: 429});
        }
      };
  final dir = Directory.systemTemp.createTempSync('app_release');
  tearDownAll(() => dir.deleteSync(recursive: true)); // fails on Windows when an upload leaves the file open
  File apk(List<int> bytes) => File('${dir.path}/a.apk')..writeAsBytesSync(bytes);
  Future<Login> login() => client.login('user@x', pw);
  Matcher refused(int status) => throwsA(isA<Refused>().having((e) => e.status, 'status', status));
  Matcher fault(FileFault f) => throwsA(isA<FileProblem>().having((e) => e.fault, 'fault', f));

  Matcher says(String text) => throwsA(isA<ServerFailure>().having((e) => '$e', 'text', text));
  final unreadable = throwsA(isA<Unreadable>());

  /// A server for one test, for answers that the test server does not give.
  Future<Uri> serve(FutureOr<void> Function(HttpRequest) answer) async {
    final s = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => s.close(force: true));
    s.listen((r) async {
      await answer(r);
      await r.response.close();
    });
    return Uri.parse('http://127.0.0.1:${s.port}/');
  }

  group('login', () {
    test('sends the form of the app, and the login prints nothing', () async {
      final l = await login();
      final r = server.requests.single;
      expect(Uri.splitQueryString(r.text), {
        'username': 'user@x',
        'password': pw,
        'userType': 'EMPLOYEE',
        'tenantId': 'ng',
        'scope': 'read',
        'grant_type': 'password'
      });
      expect(r.headers['content-type'], startsWith('application/x-www-form-urlencoded'));
      expect(r.uri.query, isEmpty);
      expect('$l', 'Login(hidden)');
    });
    test('a refused login is sent once', () async {
      server.behaviour = ServerBehaviour(wrongPassword: true);
      await expectLater(login(), refused(400));
      expect(server.requests, hasLength(1));
    });
    test('an answer without a token is unreadable', () async {
      server.behaviour = ServerBehaviour(statusFor: {'oauth': 200});
      await expectLater(login(), throwsA(isA<Unreadable>()));
    });
    test('400 and 401 tell what to do', () async {
      const text = 'wrong user or password, or the account is locked. After too many wrong passwords, '
          'wait one hour.';
      server.behaviour = ServerBehaviour(wrongPassword: true);
      await expectLater(login(), says('Could not log in: the server answered 400: $text'));
      server.behaviour = ServerBehaviour(statusFor: {'oauth': 401});
      await expectLater(login(), says('Could not log in: the server answered 401 (SOME_CODE): $text'));
      expect(server.requests, hasLength(2));
      server.behaviour = ServerBehaviour(statusFor: {'oauth': 403});
      await expectLater(login(), says('Could not log in: the server answered 403 (SOME_CODE).'));
    });
    for (final status in [408, 500]) {
      test('status $status: the login is not sent again', () async {
        server.behaviour = ServerBehaviour(statusFor: {'oauth': status});
        await expectLater(login(), refused(status));
        expect(server.requests, hasLength(1));
      });
    }
    test('a token that does not fit into a header is unreadable, and nobody sees it', () async {
      final url = await serve((r) => r.response.write(jsonEncode({'access_token': 'SECRET\nvalue'})));
      await expectLater(ServerClient(quick, baseUrl: url, tenantId: 'ng').login('user@x', pw),
          says('Could not log in: the answer of the server is not readable.'));
    });
  });

  group('record', () {
    test('an inactive record is found, a missing one is null', () async {
      server.putRecord(record, isActive: false);
      final found = await client.findRecord(await login(), app);
      expect(found!.isActive, isFalse);
      expect(found.data, record); // also the letters outside English in the notes
      expect(await client.findRecord(await login(), 'org.other'), isNull);
    });
    test('the record of the tenant above is not ours', () async {
      server.putRecord(record);
      final town = ServerClient(quick, baseUrl: server.baseUrl, tenantId: 'ng.town');
      expect(await town.findRecord(await town.login('user@x', pw), app), isNull);
    });
    test('update sends the whole record back, active, with the token in the body', () async {
      server.putRecord(record, isActive: false);
      final l = await login();
      final old = (await client.findRecord(l, app))!;
      await client.updateRecord(l, old, {...record, 'version': '2'});
      final sent = jsonDecode(server.to('_update').single.text) as Map<String, dynamic>;
      expect(sent['RequestInfo']['authToken'], server.token);
      expect(sent['Mdms'], {
        ...old.envelope,
        'data': {...record, 'version': '2'},
        'isActive': true
      });
    });
    test('create sends tenant, schema code and data', () async {
      await client.createRecord(await login(), record);
      expect(jsonDecode(server.to('_create').single.text)['Mdms'],
          {'tenantId': 'ng', 'schemaCode': 'HCM-APP-RELEASE.LatestRelease', 'data': record, 'isActive': true});
    });
    for (final (status, reads, writes) in [
      (500, 3, 1),
      (502, 3, 1),
      (503, 3, 1),
      (408, 3, 1),
      (429, 3, 3),
      (401, 1, 1),
      (404, 1, 1)
    ]) {
      test('status $status: a read is sent $reads times, a write $writes times', () async {
        final l = await login();
        server.behaviour = ServerBehaviour(statusFor: {'mdms-v2': status});
        await expectLater(client.findRecord(l, app), refused(status));
        expect(server.to('v2/_search'), hasLength(reads));
        await expectLater(client.createRecord(l, {'packageName': app}), refused(status));
        expect(server.to('_create'), hasLength(writes));
        expect(server.record(app), isNull);
      });
    }
    test('429 twice, then it works: login, create, change and upload are done once', () async {
      busy('oauth/token', 2);
      final l = await login();
      busy('_create', 2);
      await client.createRecord(l, record);
      final old = (await client.findRecord(l, app))!;
      busy('_update', 2);
      await client.updateRecord(l, old, {...record, 'version': '2'});
      expect((await phone.readRecord(app))!['version'], '2');
      busy('v1/files', 2);
      final bytes = [0x50, 0x4B, 3, 4];
      final id = await client.upload(l, apk(bytes), size: 4);
      expect(id, 'file-1'); // the first file: nothing was stored before
      expect(server.fileBytes(id), bytes);
      for (final path in ['oauth/token', '_create', '_update', 'v1/files']) {
        expect(server.to(path), hasLength(3), reason: path);
      }
      expect(server.lostWrites, 0);
    });
    test('401 with a login names both reasons, without a login it does not', () async {
      final l = await login();
      server.putRecord(record);
      final old = (await client.findRecord(l, app))!;
      server.behaviour = ServerBehaviour(mayWrite: false);
      final both = throwsA(isA<Refused>().having((e) => e.text, 'text',
          endsWith('answered 401: the login has ended, or this account has no right to do this.')));
      await expectLater(client.updateRecord(l, old, record), both);
      await expectLater(client.upload(l, apk([0x50, 0x4B, 3, 4]), size: 4), both);
      server.behaviour = ServerBehaviour(openReads: false);
      await expectLater(
          phone.readRecord(app), throwsA(isA<Refused>().having((e) => e.text, 'text', endsWith('answered 401.'))));
    });
    test('403 with a login says "no right", and nothing is stored', () async {
      final l = await login();
      server.putRecord(record);
      final old = (await client.findRecord(l, app))!;
      server.behaviour = ServerBehaviour(mayWrite: false, noRightStatus: 403);
      final noRight = throwsA(isA<Refused>()
          .having((e) => e.text, 'text', endsWith('answered 403: this account has no right to do this.')));
      await expectLater(client.updateRecord(l, old, {...record, 'version': '2'}), noRight);
      await expectLater(client.upload(l, apk([0x50, 0x4B, 3, 4]), size: 4), noRight);
      expect(server.record(app), record);
      expect(server.fileBytes('file-1'), isNull);
      server.behaviour = ServerBehaviour(statusFor: {'v1/': 403});
      await expectLater(phone.readRecord(app),
          says('Could not read the release record as a phone: the server answered 403 (SOME_CODE).'));
    });
    test('429 is told in words', () async {
      server.behaviour = ServerBehaviour(statusFor: {'v1/': 429});
      await expectLater(
          phone.readRecord(app),
          says('Could not read the release record as a phone: the server answered 429: '
              'too many requests. Try again in a few minutes.'));
    });
    test('an answer of another shape is unreadable, and is not asked for again', () async {
      final ours = {'tenantId': 'ng', 'data': record};
      var asked = 0;
      Object? answer;
      final url = await serve((r) {
        asked++;
        r.response.write(jsonEncode(answer));
      });
      final l = await login();
      final c = ServerClient(quick, baseUrl: url, tenantId: 'ng');
      for (final wrong in <Object?>[
        [],
        {'mdms': null},
        {
          'mdms': ['x']
        },
        {
          'mdms': [ours, ours]
        },
        {
          'mdms': [
            {...ours, 'data': 'x'}
          ]
        },
      ]) {
        answer = wrong;
        asked = 0;
        await expectLater(c.findRecord(l, app), unreadable, reason: '$wrong');
        expect(asked, 1);
      }
    });
    test('a redirect is refused: a login goes nowhere else', () async {
      final target = server.publicUrl(server.putFile([1, 2]));
      final url = await serve((r) => r.response
        ..statusCode = 303
        ..headers.set('location', '$target'));
      await expectLater(
          ServerClient(quick, baseUrl: url, tenantId: 'ng').createRecord(await login(), record), refused(303));
      final p = PhoneReader(quick, baseUrl: url, tenantId: 'ng');
      await expectLater(p.readRecord(app), refused(303));
      await expectLater(p.probeFile('filestore:f', size: 2), refused(303));
      expect(server.to('storage'), isEmpty);
    });
    test('there is a pause before each new try, of a read and of a write', () async {
      const pause = Duration(milliseconds: 200);
      final l = await login();
      server.behaviour = ServerBehaviour(statusFor: {'mdms-v2': 429});
      Future<void> twoPauses(Settings settings, Future<Object?> Function(ServerClient) work) async {
        final watch = Stopwatch()..start();
        final c = ServerClient(settings, baseUrl: server.baseUrl, tenantId: 'ng');
        await expectLater(work(c), refused(429));
        expect(watch.elapsed, greaterThanOrEqualTo(pause * 2));
      }

      await twoPauses(const Settings(readRetryPause: pause, busyPause: soon), (c) => c.findRecord(l, app));
      await twoPauses(const Settings(readRetryPause: soon, busyPause: pause), (c) => c.createRecord(l, record));
    });
    test('the time limit of a request ends it, and one try is one', () async {
      const limit = Duration(milliseconds: 500), once = Settings(requestLimit: limit, phoneLimit: limit, readTries: 1);
      final atLimit = throwsA(isA<NoAnswer>().having((e) => e.limit, 'limit', limit));
      final l = await login();
      server.behaviour = ServerBehaviour(delayFor: {'mdms-v2': const Duration(seconds: 5)});
      await expectLater(PhoneReader(once, baseUrl: server.baseUrl, tenantId: 'ng').readRecord(app), atLimit);
      await expectLater(ServerClient(once, baseUrl: server.baseUrl, tenantId: 'ng').findRecord(l, app), atLimit);
      expect(server.to('v1/_search'), hasLength(1));
      expect(server.to('v2/_search'), hasLength(1));
    });
    test('the time limit also closes the connection', () async {
      final closed = Completer<void>(), silent = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(silent.close);
      silent.listen((s) => s.listen((_) {}, onError: (_) {}, onDone: () {
            s.destroy();
            closed.complete();
          }));
      const once = Settings(requestLimit: Duration(milliseconds: 300), readTries: 1);
      final p = PhoneReader(once, baseUrl: Uri.parse('http://127.0.0.1:${silent.port}'), tenantId: 'ng');
      await expectLater(p.readRecord(app), throwsA(isA<NoAnswer>()));
      await closed.future.timeout(const Duration(seconds: 5));
    });
    test('a lost answer: the write is not sent again', () async {
      final l = await login();
      server.behaviour = ServerBehaviour(lostAnswerFor: {'_create'});
      await expectLater(client.createRecord(l, {'packageName': app}), throwsA(isA<NoAnswer>()));
      expect(server.to('_create'), hasLength(1));
    });
  });

  group('upload', () {
    test('sends the file unchanged, with length, type, tenant and module', () async {
      final bytes = [
        0x50,
        0x4B,
        for (var i = 0; i < 300000; i++) i * 7 % 256
      ]; // PK: the service looks whether it is a zip file
      final seen = <int>[];
      final id = await client.upload(await login(), apk(bytes), size: bytes.length, onProgress: seen.add);
      final r = server.to('v1/files').single;
      expect(r.headers['content-length'], '${r.body.length}');
      expect(r.headers['transfer-encoding'], isNull);
      expect(r.headers['auth-token'], server.token);
      final text = latin1.decode(r.body);
      expect(text, contains('name="tenantId"\r\n\r\nng\r\n'));
      expect(text, contains('name="module"\r\n\r\nhcm-app-release\r\n'));
      expect(text, contains('filename="app-release.apk"\r\nContent-Type: application/vnd.android.package-archive\r\n'));
      expect(seen.last, bytes.length);
      await phone.verifyFile('filestore:$id', size: bytes.length, sha256: '${sha256.convert(bytes)}');
    });
    test('the file goes out in pieces of 64 KB', () async {
      final seen = <int>[];
      final bytes = Uint8List(150 << 10)..setAll(0, [0x50, 0x4B]);
      await client.upload(await login(), apk(bytes), size: bytes.length, onProgress: seen.add);
      expect(seen, [64 << 10, 128 << 10, 150 << 10]);
    });
    test('a file that is gone: a failure without its path', () async {
      final l = await login();
      final e = await client
          .upload(l, File('${dir.path}/gone.apk'), size: 1)
          .then<Object>((id) => id, onError: (Object e) => e);
      expect(e, isA<ServerFailure>());
      expect('$e', isNot(contains('gone')));
    });
    test('an answer without a usable file id is unreadable', () async {
      final l = await login();
      Object? answer;
      final url = await serve((r) async {
        await r.drain<void>();
        r.response
          ..statusCode = 201
          ..write(jsonEncode(answer));
      });
      final c = ServerClient(quick, baseUrl: url, tenantId: 'ng');
      for (final wrong in <Object?>[
        {},
        {'files': []},
        {
          'files': [
            {'fileStoreId': 'a/b'}
          ]
        },
        {
          'files': [
            {'fileStoreId': 'a'},
            {'fileStoreId': 'b'}
          ]
        }
      ]) {
        answer = wrong;
        await expectLater(c.upload(l, apk([1, 2]), size: 2), unreadable, reason: '$wrong');
      }
    });
    // A server that reads only the start of the upload, then does what the case says.
    Future<Object> uploadTo(void Function(Socket) then, {Duration limit = const Duration(minutes: 1)}) async {
      final l = await login();
      final half = await ServerSocket.bind('127.0.0.1', 0);
      half.listen((s) {
        late final StreamSubscription<void> sub;
        sub = s.listen((_) {
          sub.pause();
          then(s);
        }, onError: (_) {});
      });
      final c = ServerClient(Settings(uploadLimit: limit, uploadBaseUrl: Uri.parse('http://127.0.0.1:${half.port}')),
          baseUrl: server.baseUrl, tenantId: 'ng');
      final e = await c
          .upload(l, apk(Uint8List(40 << 20)), size: 40 << 20)
          .then<Object>((id) => id, onError: (Object e) => e);
      await half.close();
      return e;
    }

    test('the server closes the connection in the middle: no answer, and how much was sent', () async {
      final e = await uploadTo((s) => s.destroy());
      expect(e, isA<NoAnswer>());
      expect('$e', matches(r'\d+ of 40 MB were sent\. The server may not accept files of this size\.$'));
      expect('$e', isNot(contains('127.0.0.1')));
    });
    test('the server stops reading: the limit for the whole upload ends it', () async {
      const limit = Duration(seconds: 1);
      expect(await uploadTo((s) {}, limit: limit), isA<NoAnswer>().having((e) => e.limit, 'limit', limit));
    });
    test('a 413 is told with its status', () async {
      final l = await login();
      server.behaviour = ServerBehaviour(statusFor: {'v1/files': 413});
      await expectLater(client.upload(l, apk([1, 2]), size: 2), refused(413));
      server.behaviour = ServerBehaviour(maxUploadBytes: 100);
      await expectLater(client.upload(l, apk([1, 2]), size: 2),
          says('Could not upload the APK: the server answered 413: the APK is larger than the server allows.'));
    });
  });

  group('as a phone', () {
    test('no request carries a login', () async {
      server.putRecord({'packageName': 'org.other'});
      server.putRecord({'packageName': app, 'version': '1'});
      expect((await phone.readRecord(app))!['version'], '1');
      await phone.verifyFile('filestore:${server.putFile([1, 2])}', size: 2, sha256: '${sha256.convert([1, 2])}');
      for (final r in server.requests) {
        expect('${r.headers} ${r.text}'.toLowerCase(),
            isNot(anyOf(contains('auth'), contains('token'), contains('gzip'))));
      }
    });
    test('an inactive record and an empty answer are null', () async {
      expect(await phone.readRecord(app), isNull);
      server.putRecord({'packageName': app}, isActive: false);
      expect(await phone.readRecord(app), isNull);
    });
    for (final shape in LinkAnswer.values) {
      test('the link is found when the answer is ${shape.name}', () async {
        server.behaviour = ServerBehaviour(linkAnswer: shape);
        await phone.probeFile('filestore:${server.putFile([1, 2])}', size: 2);
      });
    }
    test(
        'a file that the service does not know: the text has its id',
        () => expectLater(
            phone.probeFile('filestore:lost-1', size: 2),
            throwsA(isA<FileProblem>().having((e) => (e.fault, e.text), 'fault, text',
                (FileFault.unknown, 'The file service does not know this file (lost-1).')))));
    test('a file id that a phone refuses: no request', () async {
      for (final id in ['', 'a/b', 'a b', '//abc', 'a.b', 'a?b=1', 'https://x.example.org/a?Signature=1']) {
        await expectLater(phone.probeFile('filestore:$id', size: 2), fault(FileFault.address), reason: id);
      }
      expect(server.requests, isEmpty);
    });
    test('only status 200 has content for a phone, for the record and for the link', () async {
      server.behaviour = ServerBehaviour(statusFor: {'v1/': 202});
      await expectLater(phone.readRecord(app), refused(202));
      await expectLater(phone.probeFile('filestore:${server.putFile([1, 2])}', size: 2), refused(202));
    });
    // Answers that the test server does not give.
    Future<Object?> phoneReads(Object? answer, {String? link}) async {
      final s = await HttpServer.bind('127.0.0.1', 0);
      s.listen((r) async {
        r.response.write(jsonEncode(answer));
        await r.response.close();
      });
      final p = PhoneReader(quick, baseUrl: Uri.parse('http://127.0.0.1:${s.port}/'), tenantId: 'ng');
      final Future<Object?> read = link == null ? p.readRecord(app) : p.probeFile('filestore:$link', size: 2);
      return read.then<Object?>((x) => x, onError: (Object e) => e).whenComplete(() => s.close(force: true));
    }

    test('two records of our package, or a module that is no map: not readable. An empty list: no release', () async {
      Map<String, Object?> of(Object? module) => {
            'MdmsRes': {'HCM-APP-RELEASE': module}
          };
      expect(
          await phoneReads(of({
            'LatestRelease': [record, record]
          })),
          isA<Unreadable>());
      expect(await phoneReads(of('x')), isA<Unreadable>());
      expect(await phoneReads(of({'LatestRelease': 'x'})), isA<Unreadable>());
      for (final wrong in [
        <String, Object?>{},
        {'MdmsRes': null},
        {'MdmsRes': <Object?>[]}
      ]) {
        expect(await phoneReads(wrong), isA<Unreadable>(), reason: '$wrong');
      }
      expect(
          await phoneReads(of({
            'LatestRelease': ['x', null, record]
          })),
          record);
      expect(
          await phoneReads(of({
            'LatestRelease': [
              {...record, 'packageName': 'org.other'},
              record
            ]
          })),
          record);
      for (final none in [
        null,
        <String, Object?>{},
        {'LatestRelease': null},
        {'LatestRelease': <Object?>[]}
      ]) {
        expect(await phoneReads(of(none)), isNull);
      }
    });
    test('an empty link in the list: the one under the id counts', () async {
      final file = server.publicUrl(server.putFile([1, 2]));
      expect(
          await phoneReads({
            'fileStoreIds': [
              {'id': 'f', 'url': ' '}
            ],
            'f': ' $file '
          }, link: 'f'),
          isNull); // no failure
    });
    test('two links that are not the same: the one in the list counts', () async {
      final file = server.publicUrl(server.putFile([1, 2]));
      expect(
          await phoneReads({
            'fileStoreIds': [
              {'id': 'f', 'url': '$file'}
            ],
            'f': 'ftp://files.example.org/a.apk'
          }, link: 'f'),
          isNull); // no failure
    });
    test('200 in place of 206, another size, another checksum, an address that is not https', () async {
      final url = 'filestore:${server.putFile([1, 2])}';
      await expectLater(phone.probeFile(url, size: 3), fault(FileFault.size));
      await expectLater(phone.verifyFile(url, size: 2, sha256: '0' * 64), fault(FileFault.checksum));
      server.behaviour = ServerBehaviour(supportsParts: false);
      await expectLater(phone.probeFile(url, size: 2), fault(FileFault.noParts));
      final https = PhoneReader(quick, baseUrl: Uri.parse('https://uat.example.org/'), tenantId: 'ng');
      await expectLater(https.probeFile('http://files.example.org/a.apk', size: 2), fault(FileFault.address));
      await expectLater(phone.probeFile('ftp://files.example.org/a.apk', size: 2), fault(FileFault.address));
    });
    test('the path of the APK counts before the one of the settings', () async {
      server.putRecord(record);
      server.behaviour = ServerBehaviour(mdmsPath: '/other');
      await expectLater(phone.readRecord(app), refused(401));
      final p = PhoneReader(quick, baseUrl: server.baseUrl, tenantId: 'ng', recordPath: '/other/v1/_search');
      expect(await p.readRecord(app), record);
      final s =
          PhoneReader(const Settings(phoneRecordPath: 'other/v1/_search'), baseUrl: server.baseUrl, tenantId: 'ng');
      expect(await s.readRecord(app), record);
    });
    test('notes with a broken byte are still read', () async {
      final url = await serve((r) => r.response.add([
            ...utf8.encode('{"MdmsRes":{"HCM-APP-RELEASE":{"LatestRelease":[{"packageName":"$app","releaseNotes":"a'),
            0xFF,
            ...utf8.encode('"}]}}}')
          ]));
      expect((await PhoneReader(quick, baseUrl: url, tenantId: 'ng').readRecord(app))!['releaseNotes'], 'a\uFFFD');
    });
    test('an address that is no file id is used as it is, without a request for a link', () async {
      final bytes = [1, 2];
      final sum = '${sha256.convert(bytes)}';
      await phone.verifyFile('${server.publicUrl(server.putFile(bytes))}', size: null, sha256: sum.toUpperCase());
      expect(server.to('files/url'), isEmpty);
      expect(server.to('storage'), hasLength(2));
    });
    test('each try asks for a new link', () async {
      final url = 'filestore:${server.putFile([1, 2])}';
      server.behaviour = ServerBehaviour(statusFor: {'storage': 503});
      await expectLater(phone.verifyFile(url, size: 2, sha256: ''), refused(503));
      expect(server.to('files/url'), hasLength(3));
      expect({for (final r in server.to('storage')) '${r.uri}'}, hasLength(3));
    });
    test('a broken connection to the storage: the read is tried again', () async {
      server.behaviour = ServerBehaviour(lostAnswerFor: {'storage'});
      await expectLater(phone.probeFile('filestore:${server.putFile([1, 2])}', size: 2),
          says('Could not read the first byte of the APK: no connection, or it ended early.'));
      expect(server.to('storage'), hasLength(3));
      final socket = await ServerSocket.bind('127.0.0.1', 0), gone = 'http://127.0.0.1:${socket.port}/a.apk';
      await socket.close();
      await expectLater(phone.probeFile(gone, size: 2),
          says('Could not read the first byte of the APK: no connection, or it ended early.'));
    });
    test('a fault of the file is final, also a status 403 of the storage', () async {
      final id = server.putFile([1, 2]);
      await expectLater(phone.verifyFile('filestore:$id', size: 2, sha256: '0' * 64),
          throwsA(isA<FileProblem>().having((e) => e.fileId, 'id', id)));
      expect(server.to('files/url'), hasLength(1));
      server.behaviour = ServerBehaviour(statusFor: {'storage': 403});
      await expectLater(phone.probeFile('filestore:$id', size: 2),
          says('Could not read the first byte of the APK: the server answered 403.'));
      expect(server.to('files/url'), hasLength(2));
    });
    test('an address that a phone refuses is in no text and in no field', () async {
      final e = await phone
          .probeFile('filestore:https://x.example.org/a?Signature=1', size: 2)
          .then<Object>((_) => '', onError: (Object e) => e);
      expect((e as FileProblem).fileId, isEmpty);
      expect('$e', 'Phones do not accept the address of the APK: it is not https, and no file id.');
    });
    test('the whole file has its own time limit', () async {
      const limit = Duration(milliseconds: 50);
      server.onRequest = (r) {
        if (r.toStorage && r.headers['range'] == null) {
          server.behaviour = ServerBehaviour(delayFor: {'storage': const Duration(seconds: 5)});
        }
      };
      final p =
          PhoneReader(const Settings(downloadLimit: limit, readTries: 1), baseUrl: server.baseUrl, tenantId: 'ng');
      await expectLater(p.verifyFile('filestore:${server.putFile([1, 2])}', size: 2, sha256: ''),
          throwsA(isA<NoAnswer>().having((e) => e.limit, 'limit', limit)));
    });
    test('the first byte needs a Content-Range with the size, and the whole file is counted', () async {
      String? range;
      var partStatus = 206, fileStatus = 200;
      final url = await serve((r) {
        if (r.headers.value('range') == null) {
          return (r.response..statusCode = fileStatus).add([1, 2, 3]);
        }
        r.response.statusCode = partStatus;
        if (range != null) r.response.headers.set('content-range', range);
      });
      for (final wrong in [null, 'bytes 0-0/*', 'bytes 0-1/2', 'bytes 1-1/2']) {
        range = wrong;
        await expectLater(phone.probeFile('$url', size: 2), fault(FileFault.noParts), reason: '$wrong');
      }
      range = 'bytes 0-0/2';
      await phone.probeFile('$url', size: 2);
      final sum = '${sha256.convert([1, 2, 3])}';
      await expectLater(phone.verifyFile('$url', size: 2, sha256: sum), fault(FileFault.size));
      partStatus = 200; // the header alone is not enough
      await expectLater(phone.probeFile('$url', size: 2), fault(FileFault.noParts));
      partStatus = 206;
      range = 'bytes 0-0/3';
      fileStatus = 404; // with the right bytes
      await expectLater(phone.verifyFile('$url', size: 3, sha256: sum), refused(404));
    });
    test('a file is counted and hashed as it was sent, never unpacked', () async {
      final packed = gzip.encode([1, 2, 3]);
      var firstByteToo = false;
      final url = await serve((r) {
        final first = r.headers.value('range') != null;
        if (firstByteToo || !first) r.response.headers.set('content-encoding', 'gzip');
        if (first) {
          r.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes 0-0/${packed.length}');
        }
        r.response.add(packed);
      });
      await phone.verifyFile('$url', size: packed.length, sha256: '${sha256.convert(packed)}');
      firstByteToo = true; // phones refuse that
      await expectLater(phone.probeFile('$url', size: packed.length), fault(FileFault.packed));
    });
    test('a web page is no APK, also with the right size, as for a phone', () async {
      final url = await serve((r) => r.response
        ..statusCode = 206
        ..headers.set('content-type', 'Text/HTML; charset=utf-8')
        ..headers.set('content-range', 'bytes 0-0/2'));
      await expectLater(phone.probeFile('$url', size: 2), fault(FileFault.webPage));
    });
    test('the record and the link get only the time that a phone gives them', () async {
      const short = Settings(phoneLimit: Duration(milliseconds: 500), readRetryPause: Duration.zero);
      final impatient = PhoneReader(short, baseUrl: server.baseUrl, tenantId: 'ng');
      final url = 'filestore:${server.putFile([1, 2])}';
      server.behaviour = ServerBehaviour(delayFor: {'mdms-v2': const Duration(milliseconds: 1500)});
      await expectLater(impatient.readRecord(app), throwsA(isA<ServerFailure>()));
      server.behaviour = ServerBehaviour(delayFor: {'files/url': const Duration(milliseconds: 1500)});
      await expectLater(impatient.probeFile(url, size: 2), throwsA(isA<ServerFailure>()));
      server.behaviour = ServerBehaviour(delayFor: {'storage': const Duration(milliseconds: 1500)});
      await impatient.probeFile(url, size: 2); // a phone waits 30 seconds here
    });
    test('the storage may redirect. A redirect to nowhere: no failure has the address', () async {
      var to = '${server.publicUrl(server.putFile([1, 2]))}';
      final url = await serve((r) => r.response
        ..statusCode = 302
        ..headers.set('location', to));
      await phone.verifyFile('$url', size: 2, sha256: '${sha256.convert([1, 2])}');
      for (to in ['ftp://x.example.org/a?Signature=1', 'http://[?Signature=1', 'https:?Signature=1']) {
        await expectLater(phone.probeFile('$url', size: 2),
            says('Phones do not accept the address of the APK: it is not https, and no file id.'),
            reason: to);
      }
    });
    test('a redirect from https to http is not followed, because Android does not', () async {
      final target = server.publicUrl(server.putFile([1, 2]));
      var to = '$target?Signature=1';
      final storage = await serve((r) {
        if (r.uri.path == '/a.apk') {
          r.response
            ..statusCode = 302
            ..headers.set('location', to);
        } else {
          r.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes 0-0/2');
        }
      });
      await HttpOverrides.runWithHttpOverrides(() async {
        final p = PhoneReader(quick, baseUrl: Uri.parse('https://uat.example.org/'), tenantId: 'ng');
        await expectLater(p.probeFile('https://files.example.org/a.apk', size: 2), fault(FileFault.address));
        expect(server.requests, isEmpty);
        to = 'https://other.example.org/b.apk';
        await p.probeFile('https://files.example.org/a.apk', size: 2);
      }, _HttpsWithoutTls(storage.port));
    });
    test('each request after a redirect has the range, and asks for the file as it is', () async {
      final seen = <(String, String?, String?)>[];
      final url = await serve((r) {
        final range = r.headers.value('range');
        seen.add((r.uri.path, range, r.headers.value('accept-encoding')));
        if (r.uri.path == '/') {
          r.response
            ..statusCode = 307
            ..headers.set('location', 'b.apk');
        } else {
          r.response.headers.set('location', 'c.apk'); // means nothing with a status that is no redirect
          if (range != null) {
            r.response
              ..statusCode = 206
              ..headers.set('content-range', 'bytes 0-0/2');
          }
          r.response.add(range == null ? [1, 2] : [1]);
        }
      });
      await phone.verifyFile('$url', size: 2, sha256: '${sha256.convert([1, 2])}');
      expect(seen, [
        for (final range in ['bytes=0-0', null])
          for (final path in ['/', '/b.apk']) (path, range, 'identity')
      ]);
    });
    test('five redirects are followed, a sixth one is refused, and so is one to nowhere', () async {
      var redirects = 5, asked = 0;
      final url = await serve((r) {
        final n = int.tryParse(r.uri.path.substring(1)) ?? 0;
        asked++;
        r.response.statusCode = n < redirects ? 302 : 206;
        r.response.headers
            .set(n < redirects ? 'location' : 'content-range', n < redirects ? '/${n + 1}' : 'bytes 0-0/2');
      });
      await phone.probeFile('$url', size: 2);
      expect(asked, 6);
      redirects = 6;
      asked = 0;
      await expectLater(phone.probeFile('$url', size: 2), refused(302));
      expect(asked, 6);
      final nowhere = await serve((r) => r.response.statusCode = 302);
      await expectLater(phone.probeFile('$nowhere', size: 2), refused(302));
    });
    test('an address that nobody can open: a fault of the address, without its text', () async {
      for (final address in ['https:///a.apk', 'http://127.0.0.1:99999/a?Signature=1', 'http://ho st/a?Signature=1']) {
        for (final link in [false, true]) {
          final read = link
              ? phoneReads({'f': address}, link: 'f')
              : phone.probeFile(address, size: 2).then<Object?>((_) => null, onError: (Object e) => e);
          expect(
              await read,
              isA<FileProblem>()
                  .having((e) => (e.fault, e.fileId), 'fault, id', (FileFault.address, link ? 'f' : '')).having(
                      (e) => '$e', 'text', isNot(contains('Signature'))),
              reason: address);
        }
      }
    });
    test('only a code of the server is shown, never its words', () async {
      Object? error;
      final url = await serve((r) => r.response
        ..statusCode = 400
        ..write(jsonEncode({'Errors': error})));
      final p = PhoneReader(quick, baseUrl: url, tenantId: 'ng');
      for (final (e, code) in [
        (
          [
            {'code': 'A_1', 'message': 'x'}
          ],
          ' (A_1)'
        ),
        (
          [
            {'code': 'https://x/a?Signature=1'}
          ],
          ''
        ),
        (
          [
            {'code': 'SECRET words'}
          ],
          ''
        ),
        (
          [
            {'code': 'A' * 62}
          ],
          ''
        ),
        ([], ''),
        ('x', ''),
        (['x'], '')
      ]) {
        error = e;
        await expectLater(
            p.readRecord(app), says('Could not read the release record as a phone: the server answered 400$code.'));
      }
    });
    test('no failure text has the link, also when the connection breaks', () async {
      final url = 'filestore:${server.putFile([1, 2])}';
      for (final b in [
        ServerBehaviour(statusFor: {'storage': 403}),
        ServerBehaviour(lostAnswerFor: {'storage'}),
        ServerBehaviour(statusFor: {'files/url': 500})
      ]) {
        server.behaviour = b;
        final e = await phone.probeFile(url, size: 2).then<Object>((_) => 'no failure', onError: (Object e) => e);
        expect(e, isA<ServerFailure>());
        expect('$e', isNot(anyOf(contains('://'), contains('Signature'), contains('secret'))));
      }
    });
  });

  test('settings: only these three come from the environment, wrong values stop', () {
    final s = Settings.fromEnvironment({
      'MDMS_API_PATH': '/other/v1/_search',
      'UPLOAD_BASE_URL': 'https://inside.example.org/',
      'UPLOAD_MINUTES': '60'
    });
    expect((s.phoneRecordPath, s.uploadBaseUrl!.host, s.uploadLimit.inMinutes),
        ('/other/v1/_search', 'inside.example.org', 60));
    expect(Settings.fromEnvironment({}).phoneRecordPath, 'mdms-v2/v1/_search');
    for (final wrong in [
      {'UPLOAD_BASE_URL': 'http://inside.example.org'},
      {'UPLOAD_BASE_URL': 'https://inside.example.org:84433'},
      {'UPLOAD_MINUTES': 'x'},
      {'UPLOAD_MINUTES': '0'},
      {'UPLOAD_MINUTES': '241'}
    ]) {
      expect(() => Settings.fromEnvironment(wrong), throwsA(isA<UsageError>()));
    }
    const d = Settings();
    expect((d.uploadBaseUrl, d.uploadLimit, d.downloadLimit, d.requestLimit),
        (null, const Duration(minutes: 30), const Duration(minutes: 30), const Duration(seconds: 30)));
    expect(d.phoneLimit, const Duration(seconds: 15)); // DigitInstallerConfig.checkTimeout
    expect((d.readTries, d.readRetryPause, Settings.busyTries, d.busyPause),
        (3, const Duration(seconds: 2), 3, const Duration(seconds: 2)));
    expect((d.equalReads, d.readPause, d.lastReadPause, d.visibleLimit),
        (5, const Duration(seconds: 3), const Duration(seconds: 30), const Duration(minutes: 5)));
    expect('${join(Uri.parse('https://a.example//'), '/b/c')}', 'https://a.example/b/c');
    expect([
      for (final u in [
        'https://a.example',
        'http://a.example',
        'https://u:p@a.example',
        'a.example',
        'http://localhost:1',
        'https://',
        'https://a.example/?a=1',
        'https://a.example/#a',
        'https://a.example:65535',
        'https://a.example:65536',
        'https://a.example:0',
        'https://a b.example'
      ])
        isServerAddress(u)
    ], [
      true,
      false,
      false,
      false,
      true,
      false,
      false,
      false,
      true,
      false,
      false,
      false
    ]);
  });
}

/// Sends every `https` request without TLS to [port] of this computer, so that no test needs a certificate or a key.
class _HttpsWithoutTls extends HttpOverrides {
  _HttpsWithoutTls(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)
    ..connectionFactory = (uri, _, __) => Socket.startConnect('127.0.0.1', uri.scheme == 'https' ? port : uri.port);
}
