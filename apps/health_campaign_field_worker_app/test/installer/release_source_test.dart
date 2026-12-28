import 'dart:convert';
import 'dart:io';

import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/release_source.dart';
import 'package:health_campaign_field_worker_app/installer/update_decisions.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _app = 'org.example.hcm';
const _signed = 'https://storage.example.org/ba/hcm-app-release/1.apk?X-Amz-Credential=A%2F20261224%2Fs3&X-Amz-Signature=SECRET';
final _file = Uri.parse('filestore:0a1b-2C');

Map<String, dynamic> _record({String package = _app, Object? minutes, String notes = ''}) => {
      'packageName': package, 'versionCode': 116, 'releaseNotes': notes, if (minutes != null) 'checkIntervalMinutes': minutes,
    };
Map<String, dynamic> _answer(Object? list) => {'MdmsRes': {'HCM-APP-RELEASE': {'LatestRelease': list}}};
Matcher _network([int? status]) => isA<NetworkFailure>().having((f) => f.statusCode, 'status', status);
final _unreadable = isA<ManifestParseFailure>();

void main() {
  late List<http.Request> requests;
  late List<Object?> minutes;
  setUp(() => (requests, minutes) = ([], []));

  http.Client server(Object? body, {int status = 200, String? type}) => MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(body is List<int> ? body : utf8.encode(body is String ? body : jsonEncode(body)), status,
            headers: {if (type != null) 'content-type': type});
      });
  ReleaseSource source({String base = 'https://uat.example.org/', String path = 'mdms-v2/v1/_search'}) =>
      ReleaseSource(baseUrl: base, mdmsPath: path, tenantId: 'ba', packageName: _app, onCheckInterval: minutes.add);
  Future<Map<String, dynamic>?> load(Object? body, {int status = 200, String? type}) =>
      source().loadRecord(server(body, status: status, type: type));
  Future<Uri> resolve(Object? body, {int status = 200, Uri? address, String base = 'https://uat.example.org/'}) =>
      source(base: base).resolveDownloadUrl(server(body, status: status), address ?? _file);
  Future<Object?> thrownBy(Future<Object?> Function() call) async {
    try {
      return 'nothing thrown: ${await call()}';
    } catch (e) {
      expect('$e ${e is NetworkFailure ? e.cause : ''}', allOf(isNot(contains('example')), isNot(contains('SECRET'))));
      return e;
    }
  }

  group('loadRecord', () {
    test('sends exactly this request: no login, nothing about the user', () async {
      await load(_answer([_record()]));
      final request = requests.single;
      expect('${request.method} ${request.url}', 'POST https://uat.example.org/mdms-v2/v1/_search');
      expect(request.headers.map((k, v) => MapEntry(k.toLowerCase(), v)),
          {'content-type': 'application/json; charset=utf-8', 'accept': 'application/json'});
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final info = body['RequestInfo'] as Map<String, dynamic>;
      expect(DateTime.now().millisecondsSinceEpoch - (info.remove('ts') as int), inInclusiveRange(0, 60000));
      expect(body, {
        'RequestInfo': {'apiId': 'hcm', 'ver': '.01', 'action': '_search', 'did': '1', 'key': '1', 'tenantId': 'ba'},
        'MdmsCriteria': {
          'tenantId': 'ba',
          'moduleDetails': [{'moduleName': 'HCM-APP-RELEASE', 'masterDetails': [{'name': 'LatestRelease'}]}],
        },
      });
    });
    test('base address and path are joined with one slash', () async {
      for (final (base, path) in [
        ('https://uat.example.org', 'mdms-v2/v1/_search'), ('https://uat.example.org//', '/mdms-v2/v1/_search'),
        (' https://uat.example.org/ ', ' mdms-v2/v1/_search'), ('https://uat.example.org', 'mdms-v2/v1/_search '),
      ]) {
        await source(base: base, path: path).loadRecord(server(_answer([])));
        expect('${requests.last.url}', 'https://uat.example.org/mdms-v2/v1/_search');
      }
    });
    test('takes the record of this app, and reports its raw interval', () async {
      final ours = _record(minutes: 'sixty');
      expect(await load(_answer(['odd', null, _record(package: '$_app.itn', minutes: 30), ours])), ours);
      expect(await load(_answer([_record()])), _record());
      expect(minutes, ['sixty', null]);
    });
    test('works without a callback for the interval', () async {
      const plain = ReleaseSource(baseUrl: 'https://uat.example.org/', mdmsPath: 'mdms-v2/v1/_search', tenantId: 'ba', packageName: _app);
      expect(await plain.loadRecord(server(_answer([_record(minutes: 30)]))), _record(minutes: 30));
    });
    test('nothing is published: null, and no interval', () async {
      for (final body in [
        {'MdmsRes': <String, dynamic>{}}, {'MdmsRes': {'HCM-APP-RELEASE': null}}, {'MdmsRes': {'HCM-APP-RELEASE': <String, dynamic>{}}},
        _answer(null), _answer([]), _answer([_record(package: 'org.example.other')]), _answer([_record(package: 'Org.Example.HCM')]),
      ]) {
        expect(await load(body), isNull, reason: '$body');
      }
      expect(minutes, isEmpty);
    });
    test('unreadable, also a page or an error with status 200: never "nothing is published"', () async {
      for (final body in [
        '<html>Sign in to this wifi</html>', '', '[]', '{"MdmsRes": {"HCM-APP', {'Errors': [{'code': 'x'}]}, {'MdmsRes': null},
        {'MdmsRes': <Object>[]}, {'MdmsRes': {'HCM-APP-RELEASE': 'x'}}, _answer(_record()), _answer([_record(), _record()]),
      ]) {
        final failure = await thrownBy(() => load(body));
        expect(failure, _unreadable, reason: '$body');
        expect(recheckDecision(UpdateFailed(failure! as UpdateFailure)), RecheckDecision.unreachable);
      }
      expect(minutes, isEmpty);
    });
    test('any other status is a network failure with that status; only 404 says "not found"', () async {
      for (final status in [204, 302, 400, 401, 403, 404, 429, 500, 503]) {
        final failure = await thrownBy(() => load(_answer([_record()]), status: status));
        expect(failure, _network(status));
        expect(recheckDecision(UpdateFailed(failure! as UpdateFailure)),
            status == 404 ? RecheckDecision.notFound : RecheckDecision.unreachable);
      }
    });
    test('letters outside English, whatever the header says; one broken byte does not stop the update', () async {
      final body = _answer([_record(notes: 'Ẹ káàbọ̀ é')]);
      for (final type in [null, 'application/json', 'application/json; charset=ISO-8859-1', 'json;;']) {
        expect((await load(body, type: type))!['releaseNotes'], 'Ẹ káàbọ̀ é', reason: '$type');
      }
      final broken = utf8.encode(jsonEncode(_answer([_record(notes: 'a#b')]))).map((b) => b == 0x23 ? 0xE9 : b).toList();
      expect((await load(broken))!['releaseNotes'], 'a\uFFFDb');
    });
    test('the example records of the contract are readable', () async {
      for (final (name, code) in [('release_record', isPositive), ('retired_record', isZero)]) {
        final data = jsonDecode(File('test/installer/fixtures/$name.json').readAsStringSync()) as Map<String, dynamic>;
        final loaded = await load(_answer([{...data, 'packageName': _app}]));
        expect(UpdateManifest.fromJson(loaded!).versionCode, code);
      }
    });
    // Review focus 1: phones of today read the records of a later tool.
    test('fields of a later tool change nothing: the release is read as before', () async {
      final data = jsonDecode(File('test/installer/fixtures/release_record.json').readAsStringSync()) as Map<String, dynamic>;
      final today = {...data, 'packageName': _app};
      final loaded = await load(_answer([{...today, 'fromALaterTool': {'a': [1, null]}, 'anotherOne': 'x'}]));
      expect(UpdateManifest.fromJson(loaded!).toJson(), UpdateManifest.fromJson(today).toJson());
    });
  });

  test('no answer: a network failure without a status and without an address, for both requests', () async {
    for (final Object thrown in [
      http.ClientException('Connection closed', Uri.parse(_signed)), const SocketException('Failed host lookup: uat.example.org'),
      const HandshakeException('CERTIFICATE_VERIFY_FAILED: certificate is not yet valid'), StateError('Closed: uat.example.org'),
    ]) {
      final client = MockClient((_) async => throw thrown);
      expect(await thrownBy(() => source().loadRecord(client)), _network());
      expect(await thrownBy(() => source().resolveDownloadUrl(client, _file)), _network());
    }
  });

  test('an address that cannot be built is a network failure too, for both requests', () async {
    final broken = source(base: 'https://[example');
    expect(await thrownBy(() => broken.loadRecord(server(_answer([])))), _network());
    expect(await thrownBy(() => broken.resolveDownloadUrl(server(''), _file)), _network());
    expect(requests, isEmpty);
  });
  test('the texts say which request failed, and with what', () async {
    final client = MockClient((_) async => throw const SocketException('Failed host lookup: uat.example.org'));
    for (final (call, text) in [
      (() => source().loadRecord(client), 'No answer for the release record (SocketException)'),
      (() => source().resolveDownloadUrl(client, _file), 'No answer for the download link (SocketException)'),
      (() => load('', status: 503), 'Unexpected status 503 for the release record'),
      (() => resolve('', status: 503), 'Unexpected status 503 for the download link'),
    ]) {
      expect((await thrownBy(call) as NetworkFailure?)?.message, text);
    }
  });

  group('resolveDownloadUrl', () {
    test('asks for the link without a login, and reads both answer shapes', () async {
      for (final body in [
        {'fileStoreIds': [{'id': '0a1b-2C', 'url': _signed}], '0a1b-2C': 'https://other.example.org'}, {'0a1b-2C': _signed},
        {'fileStoreIds': <Object>[], '0a1b-2C': _signed}, {'fileStoreIds': [{'url': ''}], '0a1b-2C': _signed},
        {'fileStoreIds': [{'url': ' '}], '0a1b-2C': _signed}, {'fileStoreIds': [{'url': 7}], '0a1b-2C': _signed},
        {'fileStoreIds': [{'url': _signed}, {'url': 'https://other.example.org'}]},
      ]) {
        expect('${await resolve(body)}', _signed, reason: '$body');
      }
      expect('${requests.first.method} ${requests.first.url}',
          'GET https://uat.example.org/filestore/v1/files/url?tenantId=ba&fileStoreIds=0a1b-2C');
      expect(requests.first.headers.map((k, v) => MapEntry(k.toLowerCase(), v)), {'accept': 'application/json'});
    });
    test('an https address in the record is used as it is; a bad address is refused. No request in both cases', () async {
      expect('${await resolve('', address: Uri.parse(_signed))}', _signed);
      for (final address in ['filestore:', 'filestore:a/b', 'filestore:a b', 'filestore://abc', 'filestore:a?b=1', 'http://h.example/a',
        'ftp://h.example/a', 'a.apk', 'https:///a', 'filestore:a/filestore:b']) {
        expect(await thrownBy(() => resolve('', address: Uri.parse(address))), _unreadable, reason: address);
      }
      expect(requests, isEmpty);
    });
    test('http is allowed only when the server itself is http', () async {
      final body = {'0a1b-2C': 'http://127.0.0.1:9/a'};
      expect(await thrownBy(() => resolve(body)), _unreadable);
      expect('${await resolve(body, base: 'http://127.0.0.1:8/')}', 'http://127.0.0.1:9/a');
      expect('${await resolve(body, base: ' http://127.0.0.1:8/ ')}', 'http://127.0.0.1:9/a');
      expect('${await resolve('', base: 'HTTP://127.0.0.1:8', address: Uri.parse('http://127.0.0.1:9/a'))}', 'http://127.0.0.1:9/a');
    });
    test('spaces around a link are cut, a space inside is encoded', () async =>
        expect('${await resolve({'0a1b-2C': ' https://h.example/a b.apk\n'})}', 'https://h.example/a%20b.apk'));
    test('a comma belongs to the link: it is not split', () async =>
        expect('${await resolve({'0a1b-2C': 'https://h.example/a,b.apk?x=1,2'})}', 'https://h.example/a,b.apk?x=1,2'));
    test('no usable link: a failure that a restart does not repeat', () async {
      for (final body in [
        <String, dynamic>{}, <Object>[], {'0a1b-2C': null}, {'0a1b-2C': 7}, {'0a1b-2C': 'h.example/a.apk'}, {'0a1b-2C': 'https://h.example:x/a'},
        {'fileStoreIds': 'x'}, {'fileStoreIds': ['x']}, {'fileStoreIds': [{'id': '0a1b-2C'}]}, {'other': _signed},
      ]) {
        final failure = await thrownBy(() => resolve(body));
        expect(failure, _unreadable, reason: '$body');
        expect(resumesByItself(failure! as UpdateFailure), isFalse);
      }
    });
    test('a sign-in page or a passing server error: a failure that starts again by itself', () async {
      for (final (body, status, again) in [('<html>', 200, true), ('', 503, true), ('', 401, false), ('', 404, false)]) {
        final failure = await thrownBy(() => resolve(body, status: status));
        expect(failure, _network(status == 200 ? null : status));
        expect(resumesByItself(failure! as UpdateFailure), again, reason: '$status');
      }
    });
  });
}
