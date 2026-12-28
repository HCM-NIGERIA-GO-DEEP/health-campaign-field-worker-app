import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import 'support/fake_digit_server.dart';

const package = 'com.example.hcm';
const phoneSearch = 'mdms-v2/v1/_search';
const search = 'mdms-v2/v2/_search';
const create = 'mdms-v2/v2/_create/$releaseSchemaCode';
const update = 'mdms-v2/v2/_update/$releaseSchemaCode';

Map<String, dynamic> fixture(String name) => jsonDecode(FakeDigitServer.repoFile(
        'apps/health_campaign_field_worker_app/test/installer/fixtures/$name.json')
    .readAsStringSync()) as Map<String, dynamic>;

/// `PK` and the numbers 0 to 255 again and again: the service sees a zip file.
final apk = [0x50, 0x4B, 3, 4, for (var i = 0; i < 5000; i++) i % 256];

void main() {
  late FakeDigitServer server;
  late HttpClient client;

  setUp(() async {
    server = await FakeDigitServer.start(behaviour: ServerBehaviour(storeDelay: const Duration(milliseconds: 50)));
    client = HttpClient();
  });
  tearDown(() async {
    client.close(force: true);
    await server.close();
  });

  Future<({int status, HttpHeaders headers, List<int> bytes})> send(String method, Uri uri,
      {Map<String, String> headers = const {}, List<int>? body}) async {
    final request = await client.openUrl(method, uri);
    headers.forEach(request.headers.set);
    if (body != null) request.add(body);
    final response = await request.close();
    return (
      status: response.statusCode,
      headers: response.headers,
      bytes: await response.fold(<int>[], (List<int> all, part) => all..addAll(part)),
    );
  }

  /// Status, content type and text of an answer that may be no JSON.
  Future<(int, String?, String)> raw(String path, Map<String, dynamic> body, {String? token}) async {
    final answer = await send('POST', server.baseUrl.resolve(path),
        headers: {'content-type': 'application/json'},
        body: utf8.encode(jsonEncode({
          'RequestInfo': {if (token != null) 'authToken': token},
          ...body
        })));
    return (answer.status, answer.headers.contentType?.mimeType, utf8.decode(answer.bytes));
  }

  Future<(int, Map<String, dynamic>)> post(String path, Map<String, dynamic> body, {String? token}) async {
    final (status, _, text) = await raw(path, body, token: token);
    return (status, jsonDecode(text) as Map<String, dynamic>);
  }

  const basic = 'Basic ZWdvdi11c2VyLWNsaWVudDo=';
  const goodLogin = {
    'username': 'publisher',
    'password': 'any',
    'userType': 'EMPLOYEE',
    'tenantId': FakeDigitServer.tenant,
    'grant_type': 'password',
  };

  Future<(int, Map<String, dynamic>)> login(
      {Map<String, String> form = goodLogin, String? authorization = basic}) async {
    final answer = await send('POST', server.baseUrl.resolve('user/oauth/token'),
        headers: {
          'content-type': 'application/x-www-form-urlencoded',
          if (authorization != null) 'authorization': authorization,
        },
        body: utf8.encode(Uri(queryParameters: form).query));
    return (answer.status, jsonDecode(utf8.decode(answer.bytes)) as Map<String, dynamic>);
  }

  Future<String> token() async {
    final token = (await login()).$2['access_token'] as String;
    expect((token, token.contains('SECRET')), (server.token, true));
    return token;
  }

  Map<String, dynamic> phoneCriteria({String tenantId = FakeDigitServer.tenant}) => {
        'MdmsCriteria': {
          'tenantId': tenantId,
          'moduleDetails': [
            {
              'moduleName': 'HCM-APP-RELEASE',
              'masterDetails': [
                {'name': 'LatestRelease'}
              ],
            }
          ],
        },
      };

  /// What a phone sees: the list of records, or null when `MdmsRes` is empty.
  Future<List?> phoneReads() async {
    final (status, body) = await post(phoneSearch, phoneCriteria());
    expect(status, 200);
    return ((body['MdmsRes'] as Map)['HCM-APP-RELEASE'] as Map?)?['LatestRelease'] as List?;
  }

  Future<List> publisherFinds({Map<String, dynamic> criteria = const {'uniqueIdentifiers': [package]}}) async =>
      (await post(
              search,
              {
                'MdmsCriteria': {'tenantId': FakeDigitServer.tenant, 'schemaCode': releaseSchemaCode, ...criteria},
              },
              token: await token()))
          .$2['mdms'] as List;

  Map<String, dynamic> mdms(Map<String, dynamic> data, {Map<String, dynamic> row = const {}}) => {
        'Mdms': {
          'tenantId': FakeDigitServer.tenant,
          'schemaCode': releaseSchemaCode,
          'isActive': true,
          ...row,
          'data': data,
        },
      };

  String errorCode(Map<String, dynamic> body) => ((body['Errors'] as List).first as Map)['code'] as String;

  /// The clock of the server goes on until each change is stored. No test waits for it.
  void stored() => server.advance(const Duration(milliseconds: 50));

  /// From here on a mistake inside the server does not end the test: it comes into the list.
  Future<List<String>> catchMistakes() async {
    final mistakes = <String>[];
    await server.close();
    server = await runZonedGuarded(FakeDigitServer.start, (e, _) => mistakes.add('$e'))!;
    return mistakes;
  }

  /// The link of a file of the test tenant.
  Future<Uri> linkOf(String id) async {
    final answer =
        await send('GET', server.baseUrl.resolve('filestore/v1/files/url?tenantId=${FakeDigitServer.tenant}&fileStoreIds=$id'));
    return Uri.parse((jsonDecode(utf8.decode(answer.bytes)) as Map)[id] as String);
  }

  /// Waits until the server has got as many requests.
  Future<void> arrived(int count) async {
    while (server.requests.length < count) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  group('records', () {
    test('the schema file has what upstream asks of a schema, and nothing that cannot be right for ever', () {
      final file = jsonDecode(FakeDigitServer.repoFile('tools/release/latest-release.schema.json').readAsStringSync()) as Map;
      expect(file.keys, ['code', 'description', 'isActive', 'definition']);
      expect((file['code'], file['isActive']), (releaseSchemaCode, true));
      expect((file['description'] as String).length, inInclusiveRange(2, 512));
      final definition = file['definition'] as Map;
      // Words of JSON schema draft 4 only, and no "$schema": the next version of the library in MDMS reads it and knows
      // only the drafts 4 and 6.
      expect(definition.keys, ['title', 'type', 'x-unique', 'required', 'additionalProperties', 'properties']);
      expect(definition['x-unique'], ['packageName']);
      expect(definition['required'],
          ['packageName', 'version', 'versionCode', 'downloadUrl', 'sha256', 'baseUrl', 'tenantId']);
      expect(definition['additionalProperties'], true);
      expect(definition['properties'].keys, containsAll(fixture('release_record').keys));
      for (final rule in (definition['properties'] as Map).values) {
        expect((rule as Map).keys, everyElement(isIn(['type', 'minLength', 'minimum'])));
      }
    });

    test('both example records fit the schema, and a retired record has the same fields without lockHome', () async {
      final login = await token();
      for (final name in ['release_record', 'retired_record']) {
        expect((await post(create, mdms(fixture(name)), token: login)).$1, 202, reason: name);
        stored();
        expect(await phoneReads(), [fixture(name)]);
        server.removeRecord(package);
      }
      final live = fixture('release_record'), retired = fixture('retired_record');
      expect(retired, {...live, 'version': 'retired', 'versionCode': 0}..remove('lockHome'));
    });

    test('a change is answered with 202 before it is stored', () async {
      final login = await token();
      server.behaviour.storeDelay = const Duration(hours: 1);
      final (status, _) = await post(create, mdms(fixture('release_record')), token: login);
      expect(status, 202);
      expect(await phoneReads(), isNull);
      server.advance(const Duration(minutes: 59));
      expect(await phoneReads(), isNull);
      server.advance(const Duration(minutes: 1));
      expect(await phoneReads(), hasLength(1));
    });

    test('a change is stored by itself when its time has come', () async {
      await post(create, mdms(fixture('release_record')), token: await token());
      while (server.record(package) == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });

    test('a change that is never stored also gets 202', () async {
      server.behaviour.storesChanges = false;
      expect((await post(create, mdms(fixture('release_record')), token: await token())).$1, 202);
      stored();
      expect(await phoneReads(), isNull);
    });

    test('an inactive record: the phone does not see it, the publisher finds it', () async {
      server.putRecord(fixture('release_record'), isActive: false);
      expect(await phoneReads(), isNull);
      expect((await publisherFinds()).single, containsPair('isActive', false));
    });

    test('create on an active record is refused; on an inactive one it gets 202 and is lost', () async {
      final login = await token();
      final next = {...fixture('release_record'), 'versionCode': 117};
      server.putRecord(fixture('release_record'));
      final (status, body) = await post(create, mdms(next), token: login);
      expect((status, errorCode(body)), (400, 'DUPLICATE_RECORD'));

      server.putRecord(fixture('release_record'), isActive: false);
      expect((await post(create, mdms(next), token: login)).$1, 202);
      stored();
      expect(server.lostWrites, 1);
      expect(server.record(package)!['versionCode'], 116);
    });

    test('update makes an inactive record active, and needs id, auditDetails and the same package', () async {
      final login = await token();
      server.putRecord(fixture('release_record'), isActive: false);
      final row = (await publisherFinds()).single as Map<String, dynamic>;
      final next = {...fixture('release_record'), 'versionCode': 117};
      for (final (wrong, code) in [
        (mdms(next, row: {...row, 'id': null}), 'MASTER_DATA_ID_ABSENT_ERR'),
        (mdms(next, row: {...row, 'id': 'other'}), 'MASTER_DATA_NOT_FOUND'),
        (mdms(next, row: {...row, 'tenantId': 'other'}), 'MASTER_DATA_NOT_FOUND'),
        (mdms(next, row: {...row, 'auditDetails': null}), 'AUDIT_DETAILS_ABSENT_ERR'),
        (mdms({...next, 'packageName': 'other'}, row: row), 'UNIQUE_KEY_UPDATE_ERR'),
        (mdms({...next}..remove('sha256'), row: row), 'INVALID_REQUEST'),
        (mdms({...next, 'versionCode': '117'}, row: row), 'INVALID_REQUEST'),
        (mdms({...next, 'versionCode': -1}, row: row), 'INVALID_REQUEST'),
        (mdms({...next, 'sha256': ''}, row: row), 'INVALID_REQUEST'),
        (mdms({...next, 'lockHome': 'true'}, row: row), 'INVALID_REQUEST'),
      ]) {
        final (status, body) = await post(update, wrong, token: login);
        expect((status, errorCode(body)), (400, code));
      }
      expect((await post(update, mdms(next, row: {...row, 'isActive': true}), token: login)).$1, 202);
      stored();
      expect((await phoneReads())!.single, containsPair('versionCode', 117));
    });

    test('update can switch a record off', () async {
      server.putRecord(fixture('release_record'));
      final row = (await publisherFinds()).single as Map<String, dynamic>;
      final body = mdms(fixture('release_record'), row: {...row, 'isActive': false});
      expect((await post(update, body, token: await token())).$1, 202);
      stored();
      expect((server.isActive(package), await phoneReads()), (false, null));
    });

    test('the change that is stored last wins, not the one that is sent last', () async {
      final login = await token();
      server.putRecord(fixture('release_record'));
      final row = (await publisherFinds()).single as Map<String, dynamic>;
      server.behaviour.storeDelay = const Duration(hours: 2);
      await post(update, mdms({...fixture('release_record'), 'versionCode': 117}, row: row), token: login);
      server.behaviour.storeDelay = const Duration(hours: 1);
      await post(update, mdms({...fixture('release_record'), 'versionCode': 118}, row: row), token: login);
      server.advance(const Duration(minutes: 90));
      expect(server.record(package)!['versionCode'], 118);
      server.advance(const Duration(minutes: 30));
      expect(server.record(package)!['versionCode'], 117);
    });

    test('old answers can come back between new ones', () async {
      server.putRecord(fixture('release_record'));
      server.behaviour.oldAnswers = 2;
      server.putRecord({...fixture('release_record'), 'versionCode': 117});
      final seen = [for (var i = 0; i < 5; i++) (await phoneReads())!.single['versionCode']];
      expect(seen, [116, 117, 116, 117, 117]);
    });

    test('old answers come back after a change through the gateway too', () async {
      final login = await token();
      server.behaviour.oldAnswers = 1;
      Future<List<Object?>> seen() async =>
          [for (var i = 0; i < 3; i++) ((await phoneReads())?.single as Map?)?['versionCode']];

      await post(create, mdms(fixture('release_record')), token: login);
      stored();
      expect(await seen(), [null, 116, 116]);
      final row = (await publisherFinds()).single as Map<String, dynamic>;
      await post(update, mdms({...fixture('release_record'), 'versionCode': 117}, row: row), token: login);
      stored();
      expect(await seen(), [116, 117, 117]);
    });

    test('a record that is put again keeps its id and the time when it was created', () async {
      Future<Map> row() async => (await publisherFinds()).single as Map;
      server.putRecord(fixture('release_record'));
      final first = await row();
      server.advance(const Duration(hours: 1));
      server.putRecord(fixture('release_record'));
      final second = await row();
      expect(second['id'], first['id']);
      expect(second['auditDetails']['createdTime'], first['auditDetails']['createdTime']);
      expect(second['auditDetails']['lastModifiedTime'], greaterThan(first['auditDetails']['lastModifiedTime'] as int));
    });

    test('keys come back in another order, and letters outside English without a charset in the header', () async {
      server.putRecord(fixture('release_record'));
      final answer = await send('POST', server.baseUrl.resolve(phoneSearch),
          body: utf8.encode(jsonEncode({'RequestInfo': {}, ...phoneCriteria()})));
      expect(answer.headers.contentType!.charset, isNull);
      expect(utf8.decode(answer.bytes), contains('Ẹ kú iṣẹ́'));
      expect(server.record(package)!.keys.first, 'size');
    });

    test('a tenant without a record gets the record of the tenant above it; its own one wins', () async {
      Future<List> versions() async {
        final (_, phone) = await post(phoneSearch, phoneCriteria(tenantId: 'ng.town'));
        final list = ((phone['MdmsRes'] as Map)['HCM-APP-RELEASE'] as Map)['LatestRelease'] as List;
        final publisher = await publisherFinds(criteria: {'tenantId': 'ng.town'});
        return [for (final r in list) r['versionCode'], for (final r in publisher) (r['data'] as Map)['versionCode']];
      }

      server.putRecord(fixture('release_record'));
      expect(await versions(), [116, 116]);
      server.putRecord({...fixture('release_record'), 'versionCode': 117}, tenantId: 'ng.town');
      expect(await versions(), [117, 117]);
    });

    test('two tenants with the same package: the test can name the tenant', () async {
      server.putRecord({...fixture('release_record'), 'versionCode': 117}, tenantId: 'other');
      server.putRecord(fixture('release_record'), isActive: false);
      expect(server.record(package)!['versionCode'], 117);
      expect(server.record(package, tenantId: 'ng')!['versionCode'], 116);
      expect((server.isActive(package, tenantId: 'ng'), server.isActive(package, tenantId: 'other')), (false, true));
      server.removeRecord(package, tenantId: 'other');
      expect((server.record(package, tenantId: 'other'), server.record(package)!['versionCode']), (null, 116));
    });

    test('the newest record comes first, and a limit keeps the newest', () async {
      for (final name in ['first', 'second', 'third']) {
        server.putRecord({...fixture('release_record'), 'packageName': name});
      }
      server.putRecord({...fixture('release_record'), 'packageName': 'first', 'versionCode': 117});
      expect([for (final r in (await phoneReads())!) r['packageName']], ['third', 'second', 'first']);
      final found = await publisherFinds(criteria: {'limit': 2});
      expect([for (final r in found) (r as Map)['uniqueIdentifier']], ['third', 'second']);
    });

    test('the publisher finds what the words of the search ask for, and ten records without a limit', () async {
      for (var i = 1; i <= 12; i++) {
        server.putRecord({...fixture('release_record'), 'packageName': 'app$i'}, isActive: i != 12);
      }
      Future<List> found(Map<String, dynamic> criteria) async =>
          [for (final r in await publisherFinds(criteria: criteria)) (r as Map)['uniqueIdentifier']];

      expect(await found({}), [for (var i = 12; i > 2; i--) 'app$i']);
      expect(await found({'uniqueIdentifiers': ['app3', 'app5', 'other']}), ['app5', 'app3']);
      expect(await found({'isActive': false}), ['app12']);
      expect(await found({'isActive': true, 'limit': 2}), ['app11', 'app10']);
      expect(await found({'schemaCode': 'OTHER.Master'}), isEmpty);
    });

    test('without the schema nothing can be written: the schema code of the body decides, not the path', () async {
      final login = await token();
      server.putRecord(fixture('release_record'));
      final row = (await publisherFinds()).single as Map<String, dynamic>;
      Future<(int, String)> refused(String path, Map<String, dynamic> change) async {
        final (status, body) = await post(path, mdms(fixture('release_record'), row: {...row, ...change}), token: login);
        return (status, errorCode(body));
      }

      for (final path in [create, update]) {
        expect(await refused(path, {'schemaCode': 'OTHER.Master'}), (400, 'SCHEMA_DEFINITION_NOT_FOUND_ERR'));
        expect(await refused(path, {'schemaCode': null}), (400, 'NotNull.mdmsRequest.mdms.schemaCode'));
      }
      server.behaviour.schemaExists = false;
      for (final path in [create, update]) {
        expect(await refused(path, {}), (400, 'SCHEMA_DEFINITION_NOT_FOUND_ERR'));
      }
      server.behaviour.schemaExists = true;
      expect((await post('mdms-v2/v2/_update/OTHER.Master', mdms(fixture('release_record'), row: row), token: login)).$1, 202);
    });

    test('words of a search that the server does not know end the test', () async {
      final mistakes = await catchMistakes();
      Map<String, dynamic> phone(Map<String, dynamic> master) => {
            'MdmsCriteria': {
              'tenantId': 'ng',
              'moduleDetails': [
                {
                  'moduleName': 'HCM-APP-RELEASE',
                  'masterDetails': [
                    {'name': 'LatestRelease', ...master}
                  ],
                }
              ],
            },
          };
      final login = await token();
      for (final (path, body, name) in [
        (phoneSearch, phone({'filter': '[?(@.lockHome)]'}), 'filter'),
        (search, {'MdmsCriteria': {'tenantId': 'ng', 'ids': ['x']}}, 'ids'),
        (search, {'MdmsCriteria': {'tenantId': 'ng', 'offset': 1}}, 'offset'),
      ]) {
        final (status, _, text) = await raw(path, body, token: login);
        expect([status, text], [500, contains('The test server does not know $name')]);
        expect(mistakes.removeLast(), contains('The test server does not know $name'));
      }
      expect(mistakes, isEmpty);
    });

    test('another server gives other logins and other record ids', () async {
      Future<(String, Object?)> names() async {
        server.putRecord(fixture('release_record'));
        return (await token(), ((await publisherFinds()).single as Map)['id']);
      }

      final (login, id) = await names();
      await server.close();
      server = await FakeDigitServer.start();
      final (otherLogin, otherId) = await names();
      expect(otherLogin, isNot(login));
      expect(otherId, isNot(id));
    });
  });

  group('login', () {
    /// A 401 of the gateway has its text twice, and never the name of the reason.
    Matcher gatewayError(String text) => equals({
          'ResponseInfo': null,
          'Errors': [
            {'code': 'CustomException', 'message': text, 'description': text, 'params': null}
          ],
        });

    test('writes need one; no right to write is also 401, or 403 from the other gateway; a login ends', () async {
      final body = mdms(fixture('release_record'));
      final (none, text) = await post(create, body);
      expect(none, 401);
      expect(text, gatewayError('You are not authorized to access this resource'));
      final login = await token();
      server.behaviour.mayWrite = false;
      expect((await post(create, body, token: login)).$1, 401);
      server.behaviour.noRightStatus = 403;
      final (status, forbidden) = await post(create, body, token: login);
      expect(status, 403);
      expect(forbidden, gatewayError('Not authorized to access this resource'));
      server.behaviour.mayWrite = true;
      server.advance(const Duration(days: 8));
      expect((await post(create, body, token: login)).$1, 401);
      expect((await post(create, body, token: await token())).$1, 202);
    });

    test('the reads of a phone need none, but a login that is sent must be valid', () async {
      expect((await post(phoneSearch, phoneCriteria())).$1, 200);
      final (status, body) = await post(phoneSearch, phoneCriteria(), token: 'old');
      expect(status, 401);
      expect(body, gatewayError('401 : "InvalidAccessTokenException"'));
      server.behaviour.openReads = false;
      expect((await post(phoneSearch, phoneCriteria())).$1, 401);
    });

    test('the search of the publisher always needs one', () async {
      final body = {'MdmsCriteria': {'tenantId': 'ng'}};
      expect((await post(search, body)).$1, 401);
      expect((await post(search, body, token: await token())).$1, 200);
    });

    test('a login needs the client, the kind of user and every field', () async {
      for (final authorization in [null, 'Basic b3RoZXI6', basic.replaceFirst('Basic', 'Bearer')]) {
        final (status, body) = await login(authorization: authorization);
        expect((status, body['error'], server.token), (401, 'unauthorized', ''));
      }
      for (final (field, text) in [
        ('grant_type', 'Missing grant type'),
        ('tenantId', 'TenantId is mandatory'),
        ('userType', 'User Type is mandatory and has to be a valid type'),
        ('username', 'Invalid login credentials'),
        ('password', 'Invalid login credentials'),
      ]) {
        for (final form in [{...goodLogin}..remove(field), {...goodLogin, field: ''}]) {
          final (status, body) = await login(form: form);
          expect((status, body['error_description'], server.token), (400, text, ''), reason: field);
        }
      }
      expect((await login(form: {...goodLogin, 'userType': 'PUBLISHER'})).$1, 400);
      expect((await login(form: {...goodLogin, 'grant_type': 'other'})).$1, 400);
      expect((await login()).$1, 200);
    });

    Future<List<String>> wrong(int times) async {
      server.behaviour.wrongPassword = true;
      final texts = [for (var i = 0; i < times; i++) (await login()).$2['error_description'] as String];
      server.behaviour.wrongPassword = false;
      return texts;
    }

    const invalid = 'Invalid login credentials', locked = 'Account locked';

    test('the fifth wrong password locks the account for an hour, and ends the logins of this user only', () async {
      final body = mdms(fixture('release_record'));
      final ours = await token();
      final other = (await login(form: {...goodLogin, 'username': 'other'})).$2['access_token'] as String;
      expect(await wrong(5), [invalid, invalid, invalid, invalid, locked]);
      expect((await post(create, body, token: ours)).$1, 401);
      expect((await post(create, body, token: other)).$1, 202);
      server.advance(const Duration(minutes: 59));
      final (status, answer) = await login();
      expect((status, answer['error_description']), (400, locked));
      server.advance(const Duration(minutes: 2));
      expect(await wrong(4), everyElement(invalid));
      expect((await login()).$1, 200);
    });

    test('an empty password counts as a wrong one, a missing one does not', () async {
      Future<Object?> text(Map<String, String> form) async => (await login(form: form)).$2['error_description'];
      final empty = {...goodLogin, 'password': ''}, missing = {...goodLogin}..remove('password');
      for (final form in [empty, missing, empty, empty, empty]) {
        expect(await text(form), invalid);
      }
      expect(await text(empty), locked);
      expect(await text(goodLogin), locked);
    });

    test('a test can end every login', () async {
      final old = await token();
      server.endLogins();
      expect((await post(phoneSearch, phoneCriteria(), token: old)).$1, 401);
      expect((await post(phoneSearch, phoneCriteria(), token: await token())).$1, 200);
    });

    test('a good login and half an hour set the count of wrong passwords back', () async {
      expect(await wrong(4), everyElement(invalid));
      expect((await login()).$1, 200);
      expect(await wrong(4), everyElement(invalid));
      server.advance(const Duration(minutes: 31));
      expect(await wrong(4), everyElement(invalid));
      server.advance(const Duration(minutes: 29));
      expect(await wrong(1), [locked]);
    });
  });

  group('files', () {
    Future<(int, Map<String, dynamic>)> upload(
        {String? token, String type = apkContentType, String name = 'app.apk', List<int>? bytes}) async {
      final body = [
        for (final (field, value) in [('tenantId', FakeDigitServer.tenant), ('module', 'hcm-app-release')])
          ...utf8.encode('--b\r\nContent-Disposition: form-data; name="$field"\r\n\r\n$value\r\n'),
        ...utf8.encode('--b\r\nContent-Disposition: form-data; name="file"; filename="$name"\r\nContent-Type: $type\r\n\r\n'),
        ...bytes ?? apk,
        ...utf8.encode('\r\n--b--\r\n'),
      ];
      final answer = await send('POST', server.baseUrl.resolve('filestore/v1/files'),
          headers: {'content-type': 'multipart/form-data; boundary=b', if (token != null) 'auth-token': token}, body: body);
      final text = utf8.decode(answer.bytes);
      return (answer.status, text.startsWith('{') ? jsonDecode(text) as Map<String, dynamic> : {'text': text});
    }

    Future<Map<String, dynamic>> linkAnswer(String id) async => jsonDecode(utf8.decode((await send(
            'GET', server.baseUrl.resolve('filestore/v1/files/url?tenantId=${FakeDigitServer.tenant}&fileStoreIds=$id')))
        .bytes)) as Map<String, dynamic>;
    Future<Uri> link(String id) async => Uri.parse((await linkAnswer(id))[id] as String);

    test('an upload gets 201 and an id, and the same bytes come back from another port', () async {
      final (status, body) = await upload(token: await token());
      expect(status, 201);
      final uri = await link(((body['files'] as List).single as Map)['fileStoreId'] as String);
      expect(uri.port, isNot(server.baseUrl.port));
      expect((await send('GET', uri)).bytes, apk);
    });

    test('an upload is refused: no login, wrong type, no zip, not allowed, too large', () async {
      final login = await token();
      Future<List<Object?>> refused(
          {String? token, String type = apkContentType, String name = 'app.apk', List<int>? bytes}) async {
        final (status, body) = await upload(token: token, type: type, name: name, bytes: bytes);
        return [status, ((body['Errors'] as List).single as Map)['message']];
      }

      expect(await refused(), [401, 'You are not authorized to access this resource']);
      expect(await refused(token: login, type: 'application/octet-stream'), [400, 'Invalid Content Type']);
      expect(await refused(token: login, bytes: [1, 2, 3, 4]), [400, contains('the extension does not match the file format')]);
      expect(await refused(token: login, name: 'app.zip'), [400, contains('input provided for file : zip')]);
      expect(await refused(token: login, name: 'apk'), [400, endsWith('input provided for file : ')]);
      server.behaviour.mayWrite = false;
      expect(await refused(token: login), [401, 'You are not authorized to access this resource']);
      server.behaviour.noRightStatus = 403;
      expect(await refused(token: login), [403, 'Not authorized to access this resource']);
      server.behaviour.mayWrite = true;
      server.behaviour.apkContentTypes = {};
      expect(await refused(token: login), [400, contains('input provided for file : apk')]);
      // The proxy in front refuses it, before anybody looks at the login.
      server.behaviour.maxUploadBytes = 1000;
      final (status, body) = await upload();
      expect((status, body.keys.single), (413, 'text'));
      expect(body['text'], startsWith('<html>'));
    });

    test('a gateway that reads a login only from RequestInfo refuses the upload', () async {
      final login = await token();
      server.behaviour.loginInHeader = false;
      expect((await upload(token: login)).$1, 401);
      expect((await post(create, mdms(fixture('release_record')), token: login)).$1, 202);
    });

    test('the file service can store other bytes than the uploaded ones', () async {
      server.behaviour.changeFile = (bytes) => bytes.sublist(0, 10);
      final (_, body) = await upload(token: await token());
      expect(server.fileBytes(((body['files'] as List).single as Map)['fileStoreId'] as String), apk.sublist(0, 10));
    });

    test('both shapes of the link answer, and an unknown id is an empty list with 200', () async {
      final id = server.putFile(apk);
      final both = await linkAnswer(id);
      expect(((both['fileStoreIds'] as List).single as Map)['id'], id);
      expect(both[id], startsWith('http://127.0.0.1:'));
      server.behaviour.linkAnswer = LinkAnswer.listOnly;
      expect((await linkAnswer(id)).keys, ['fileStoreIds']);
      server.behaviour.linkAnswer = LinkAnswer.idOnly;
      expect((await linkAnswer(id)).keys, [id]);
      server.behaviour.linkAnswer = LinkAnswer.both;
      expect(await linkAnswer('unknown'), {'fileStoreIds': []});
      expect(await linkAnswer(server.putFile(apk, tenantId: 'other')), {'fileStoreIds': []});
    });

    test('the link request needs no login, but one that is sent must be valid', () async {
      final uri = server.baseUrl.resolve('filestore/v1/files/url?tenantId=ng&fileStoreIds=${server.putFile(apk)}');
      Future<int> status([String? login]) async =>
          (await send('GET', uri, headers: {if (login != null) 'auth-token': login})).status;
      final login = await token();
      expect([await status(), await status(login), await status('old')], [200, 200, 401]);
      server.behaviour.openReads = false;
      expect([await status(), await status(login)], [401, 200]);
    });

    test('parts: 206 with Content-Range, and the ETag is the same with a new link', () async {
      final id = server.putFile(apk);
      final one = await send('GET', await link(id), headers: {'range': 'bytes=0-0'});
      expect((one.status, one.headers.value('content-range')), (206, 'bytes 0-0/${apk.length}'));
      expect(one.bytes, [0x50]);
      final rest = await send('GET', await link(id), headers: {'range': 'bytes=5000-'});
      expect(rest.headers.value('content-range'), 'bytes 5000-${apk.length - 1}/${apk.length}');
      expect(rest.bytes, apk.sublist(5000));
      expect(rest.headers.value('etag'), one.headers.value('etag'));
      final last = await send('GET', await link(id), headers: {'range': 'bytes=-10'});
      expect((last.status, last.headers.value('content-range')), (206, 'bytes 4994-5003/5004'));
      expect(last.bytes, apk.sublist(4994));
      expect((await send('GET', await link(id), headers: {'range': 'bytes=-9999'})).bytes, apk);
      for (final range in ['bytes=9999-', 'bytes=-0']) {
        expect((await send('GET', await link(id), headers: {'range': range})).status, 416, reason: range);
      }
      final backwards = await send('GET', await link(id), headers: {'range': 'bytes=5-3'});
      expect((backwards.status, backwards.bytes.length), (200, apk.length));
      server.behaviour.stableEtag = false;
      expect((await send('GET', await link(id))).headers.value('etag'), isNot(one.headers.value('etag')));
      server.behaviour.supportsParts = false;
      final whole = await send('GET', await link(id), headers: {'range': 'bytes=0-0'});
      expect((whole.status, whole.bytes.length, whole.headers.value('accept-ranges')), (200, apk.length, null));
    });

    test('the ETag is not the MD5 of the file: it ends with the number of parts', () async {
      final id = server.putFile(apk), large = server.putFile(List.filled((5 << 20) + 1, 7));
      final etag = (await send('GET', await link(id))).headers.value('etag')!;
      expect(etag, matches(r'^"[0-9a-f]{32}-1"$'));
      expect(etag, isNot(contains('${md5.convert(apk)}')));
      expect((await send('GET', await link(large))).headers.value('etag'), endsWith('-2"'));
      server.behaviour.stableEtag = false;
      expect((await send('GET', await link(id))).headers.value('etag'), matches(r'^"[0-9a-f]{32}-1"$'));
    });

    test('If-Match, If-None-Match and If-Range compare the ETag, as S3 does', () async {
      final uri = await link(server.putFile(apk));
      final etag = (await send('GET', uri)).headers.value('etag')!;
      Future<(int, int)> get(Map<String, String> headers) async {
        final answer = await send('GET', uri, headers: {'range': 'bytes=0-9', ...headers});
        return (answer.status, answer.status > 299 ? 0 : answer.bytes.length);
      }

      expect(await get({'if-match': etag}), (206, 10));
      expect(await get({'if-match': '"other"'}), (412, 0));
      expect(await get({'if-none-match': '"other"'}), (206, 10));
      expect(await get({'if-none-match': etag}), (304, 0));
      expect(await get({'if-range': etag}), (206, 10));
      expect(await get({'if-range': '"other"'}), (200, apk.length));
    });

    test('a signature belongs to one file, its own query and GET', () async {
      final uri = await link(server.putFile(apk)), other = await link(server.putFile([...apk, 1]));
      for (final (method, wrong) in [
        ('GET', uri.replace(path: other.path)),
        ('GET', uri.replace(queryParameters: {...uri.queryParameters, 'X-Amz-Expires': '999999'})),
        ('GET', uri.replace(queryParameters: {...uri.queryParameters, 'more': '1'})),
        ('POST', uri),
        ('DELETE', uri),
      ]) {
        final answer = await send(method, wrong);
        expect((answer.status, answer.headers.contentType?.mimeType), (403, 'application/xml'), reason: '$method $wrong');
        expect(utf8.decode(answer.bytes), startsWith('<Error><Code>SignatureDoesNotMatch</Code>'));
      }
      expect((await send('GET', uri)).status, 200);
    });

    test('403 for HEAD, for an old link and for a changed one; 404 for a lost file', () async {
      final id = server.putFile(apk);
      final uri = await link(id);
      expect((await send('HEAD', uri)).status, 403);
      expect((await send('GET', uri)).status, 200);
      expect((await send('GET', uri.replace(queryParameters: {'X-Amz-Signature': 'x'}))).status, 403);
      expect((await send('GET', server.publicUrl(id))).bytes, apk);
      server.advance(const Duration(minutes: 61));
      final old = await send('GET', uri);
      expect((old.status, utf8.decode(old.bytes)),
          (403, '<Error><Code>AccessDenied</Code><Message>Request has expired</Message></Error>'));
      expect((await send('GET', await link(id))).status, 200);
      server.loseFile(id);
      expect((await send('GET', await link(id))).status, 404);
      server.behaviour.missingFileStatus = 403;
      expect((await send('GET', await link(id))).status, 403);
      server.behaviour.refuseHead = false;
      expect((await send('HEAD', await link(server.putFile(apk)))).status, 200);
    });

    test('an answer that breaks off gives its first bytes, once', () async {
      final uri = await link(server.putFile(apk));
      var cuts = 0;
      server.behaviour.cutAfter = 1000;
      server.onCut = () => cuts++;
      final response = await (await client.getUrl(uri)).close();
      final got = <int>[];
      await expectLater(response.forEach(got.addAll), throwsA(isA<HttpException>()));
      expect(got, apk.sublist(0, 1000));
      expect(cuts, 1);
      expect((await send('GET', uri)).bytes, apk);
    });

    test('an answer that is not longer than cutAfter ends the test with a clear text', () async {
      final mistakes = await catchMistakes();
      final uri = await link(server.putFile(apk));
      server.behaviour.cutAfter = 10;
      final answer = await send('GET', uri, headers: {'range': 'bytes=0-9'});
      expect([answer.status, utf8.decode(answer.bytes)], [500, contains('cutAfter is 10, and this answer has 10 bytes')]);
      expect(mistakes.single, contains('cutAfter is 10, and this answer has 10 bytes'));
      expect((await send('GET', uri)).bytes, apk);
    });

    test('an answer of storage can be lost', () async {
      final uri = await link(server.putFile(apk));
      server.behaviour.lostAnswerFor = {'storage'};
      await expectLater(send('GET', uri), throwsA(isA<HttpException>()));
      server.behaviour.lostAnswerFor = {};
      expect((await send('GET', uri)).bytes, apk);
    });

    test('storage that cannot be reached: the link comes, the download does not', () async {
      server.behaviour.storageReachable = false;
      final uri = await link(server.putFile(apk));
      await expectLater(send('GET', uri), throwsA(isA<SocketException>()));
    });
  });

  group('the gateway', () {
    test('a status, a web page and a late answer, each only for what the test asked', () async {
      server.behaviour.statusFor = {'v1/_search': 401};
      expect((await post(phoneSearch, phoneCriteria())).$1, 401);
      server.behaviour.statusFor = {};
      server.behaviour.webPageFor = {'v1/_search'};
      final page = await send('POST', server.baseUrl.resolve(phoneSearch), body: utf8.encode('{"RequestInfo":{}}'));
      expect(page.status, 200);
      expect(utf8.decode(page.bytes), startsWith('<html>'));
      expect((await post(search, {'MdmsCriteria': {'tenantId': 'ng'}}, token: await token())).$2, contains('mdms'));
      server.behaviour.webPageFor = {};
      server.behaviour.delayFor = {'v1/_search': const Duration(milliseconds: 200)};
      final watch = Stopwatch()..start();
      await phoneReads();
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(190));
    });

    test('a key that names the end of a path means only this path; another key means a part of a path', () async {
      const upload = '/filestore/v1/files', link = '/filestore/v1/files/url', oauth = '/user/oauth/token';
      const all = ['/$phoneSearch', '/$search', '/$create', '/$update', upload, link, oauth, '/storage/file-1'];
      for (final (key, hit) in [
        ('v1/files', [upload]),
        ('files/url', [link]),
        ('_create', ['/$create']),
        ('_update', ['/$update']),
        ('/$update', ['/$update']),
        ('v1/_search', ['/$phoneSearch']),
        ('_search', ['/$phoneSearch', '/$search']),
        ('oauth', [oauth]),
        ('storage', ['/storage/file-1']),
        ('mdms-v2', all.sublist(0, 4)),
        ('v1/', ['/$phoneSearch', upload, link]),
      ]) {
        server.behaviour.statusFor = {key: 418};
        final seen = [
          for (final path in all)
            if ((await send('POST', (path.startsWith('/storage') ? server.storageUrl : server.baseUrl).resolve(path)))
                    .status ==
                418)
              path,
        ];
        expect(seen, hit, reason: key);
      }
    });

    test('a proxy answers with a web page or with nothing, storage with XML, a service with JSON', () async {
      Future<List<Object?>> forced(int status) async {
        server.behaviour.statusFor = {'v1/_search': status};
        final (got, type, text) = await raw(phoneSearch, phoneCriteria());
        return [got, type, text];
      }

      for (final status in [413, 500, 502, 503]) {
        expect(await forced(status), [status, 'text/html', startsWith('<html>')]);
      }
      expect(await forced(429), [429, anything, '']);
      expect(await forced(400), [400, 'application/json', startsWith('{')]);
      server.behaviour.statusFor = {'storage': 500};
      final storage = await send('GET', server.storageUrl.resolve('storage/x'));
      expect((storage.status, storage.headers.contentType!.mimeType), (500, 'application/xml'));
      expect(utf8.decode(storage.bytes), startsWith('<Error>'));
    });

    test('a limit counts the requests of one second', () async {
      server.behaviour.requestsPerSecond = 2;
      late List<(int, String)> round;
      final watch = Stopwatch();
      do {
        // The next second. On a busy computer a round can take longer than one: then it says nothing.
        server.advance(const Duration(seconds: 1));
        watch
          ..reset()
          ..start();
        round = [
          for (var i = 0; i < 3; i++)
            if (await raw(phoneSearch, phoneCriteria()) case (final status, _, final text))
              (status, status == 200 ? '' : text),
        ];
      } while (watch.elapsedMilliseconds > 900);
      expect(round, [(200, ''), (200, ''), (429, '')]);
      server.advance(const Duration(seconds: 1));
      expect((await raw(phoneSearch, phoneCriteria())).$1, 200);
    });

    test('an unknown path is 401 without a login and 400 with one; a request without RequestInfo is 401', () async {
      expect((await post('mdms-v2/v3/_search', {})).$1, 401);
      final (status, body) = await post('mdms-v2/v3/_search', {}, token: await token());
      expect(status, 400);
      expect((body['Errors'] as List).single, {
        'id': 'NoResourceFoundException',
        'code': 'An unhandled exception occurred on the server',
        'message': 'No static resource v3/_search.',
        'description': null,
        'params': null,
      });
      expect((await send('GET', server.baseUrl.resolve('filestore/v2'))).status, 401);
      final header = {'auth-token': server.token};
      expect((await send('GET', server.baseUrl.resolve('filestore/v2'), headers: header)).status, 400);
      server.behaviour.mdmsPath = '/other';
      expect((await post(phoneSearch, phoneCriteria())).$1, 401);
      expect((await post('other/v1/_search', phoneCriteria())).$1, 200);
      final answer =
          await send('POST', server.baseUrl.resolve('other/v1/_search'), body: utf8.encode(jsonEncode(phoneCriteria())));
      expect(answer.status, 401);
    });

    test('a request that nobody can read gets 400', () async {
      final login = await token();
      Map<String, dynamic> criteria(Object? value) => {'MdmsCriteria': value};
      for (final (path, body) in [
        (phoneSearch, criteria(null)),
        (phoneSearch, criteria([])),
        (phoneSearch, criteria({'tenantId': 1, 'moduleDetails': []})),
        (phoneSearch, criteria({'tenantId': 'ng'})),
        (phoneSearch, criteria({'tenantId': 'ng', 'moduleDetails': ['x']})),
        (search, criteria({'tenantId': 'ng', 'limit': 'x'})),
        (search, criteria({'tenantId': 'ng', 'uniqueIdentifiers': <String>[]})),
        (create, <String, dynamic>{}),
        (create, {'Mdms': {'tenantId': 'ng', 'schemaCode': releaseSchemaCode}}),
        (create, {'Mdms': {'schemaCode': releaseSchemaCode, 'data': <String, dynamic>{}}}),
        (update, {'Mdms': {'tenantId': 'ng', 'schemaCode': releaseSchemaCode, 'id': 'x', 'data': []}}),
      ]) {
        expect((await post(path, body, token: login)).$1, 400, reason: '$path $body');
      }
      const part = 'content-disposition: form-data; name="file"; filename="a.apk"';
      for (final (method, path, type, body) in [
        ('POST', phoneSearch, 'application/json', '{'),
        ('POST', phoneSearch, 'application/json', '[]'),
        ('POST', 'user/oauth/token', 'application/x-www-form-urlencoded', 'username=%zz'),
        ('POST', 'filestore/v1/files', 'text/plain', 'x'),
        ('POST', 'filestore/v1/files', 'multipart/form-data; boundary=b', '--b\r\n$part\r\n\r\n--b--'),
        ('GET', 'filestore/v1/files/url?tenantId=%E0', 'text/plain', ''),
        ('GET', 'filestore/v1/files/url?tenantId=ng', 'text/plain', ''),
      ]) {
        final headers = {'content-type': type, 'authorization': basic, if (method == 'POST') 'auth-token': login};
        final answer = await send(method, server.baseUrl.resolve(path), headers: headers, body: utf8.encode(body));
        expect(answer.status, 400, reason: '$path $body');
      }
      expect((await send('GET', server.storageUrl.resolve('storage/file-1?X-Amz-Signature=%E0'))).status, 400);
    });

    test('a mistake inside the server ends the request with 500 and the test with a clear text', () async {
      final mistakes = await catchMistakes();
      server.onRequest = (_) => throw StateError('our mistake');
      final (status, _, text) = await raw(phoneSearch, phoneCriteria());
      expect([status, text], [500, contains('our mistake')]);
      expect(mistakes.single, allOf(contains('test server'), contains('POST /$phoneSearch'), contains('our mistake')));
    });

    test('a request that still waits when the server closes ends in silence, and nothing more is stored', () async {
      final mistakes = await catchMistakes();
      final login = await token(), uri = await linkOf(server.putFile(apk));
      Future<void> waiting(Future<Object?> request) => expectLater(request, throwsA(isA<IOException>()));
      server.behaviour
        ..delayFor = {'storage': const Duration(milliseconds: 100), '_create': const Duration(milliseconds: 100)}
        ..lostAnswerFor = {'_create', 'storage'};
      final open = [waiting(send('GET', uri)), waiting(post(create, mdms(fixture('release_record')), token: login))];
      await arrived(4);
      await server.close();
      await Future.wait(open);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mistakes, isEmpty);
      expect(server.record(package), isNull);

      server = await runZonedGuarded(FakeDigitServer.start, (e, _) => mistakes.add('$e'))!;
      final cut = await linkOf(server.putFile(apk));
      server.behaviour
        ..delayFor = {'storage': const Duration(milliseconds: 100)}
        ..cutAfter = 1000;
      final last = waiting(send('GET', cut));
      await arrived(2);
      await server.close();
      await last;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mistakes, isEmpty);
    });

    test('a change that is still open when the server closes is not stored', () async {
      final login = await token();
      expect((await post(create, mdms(fixture('release_record')), token: login)).$1, 202);
      await server.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.record(package), isNull);
    });

    test('an answer can be lost after the work was done', () async {
      final login = await token();
      server.behaviour.lostAnswerFor = {'_create'};
      await expectLater(post(create, mdms(fixture('release_record')), token: login), throwsA(isA<HttpException>()));
      stored();
      expect(server.record(package), isNotNull);
    });

    test('onRequest runs before the answer: somebody else changes the record now', () async {
      server.onRequest = (_) => server.putRecord(fixture('release_record'));
      expect(await phoneReads(), hasLength(1));
      expect(server.to('v1/_search'), hasLength(1));
    });

    test('every request is recorded, with its side', () async {
      await phoneReads();
      await send('GET', server.storageUrl.resolve('x'), headers: {'Range': 'bytes=0-0'});
      expect([for (final r in server.requests) (r.method, r.uri.path, r.toStorage)],
          [('POST', '/$phoneSearch', false), ('GET', '/x', true)]);
      expect(server.requests.first.text, contains('"tenantId":"${FakeDigitServer.tenant}"'));
      expect(server.requests.last.headers['range'], 'bytes=0-0');
    });
  });
}
