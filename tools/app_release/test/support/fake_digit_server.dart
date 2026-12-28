import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const releaseSchemaCode = 'HCM-APP-RELEASE.LatestRelease';
const apkContentType = 'application/vnd.android.package-archive';

/// The shapes in which the link request can answer. The public code always sends [both]; the others are for a server
/// that runs something else.
enum LinkAnswer { both, listOnly, idOnly }

/// How the server behaves. The default values are assumed answers; nothing here was compared with
/// a real server yet. A key of [statusFor], [webPageFor], [delayFor] and [lostAnswerFor] that names the end of a path
/// of this server means only that path: `v1/files` is the upload and not the link request, `_update` the change of a
/// record. Any other key is a part of a path: `storage`, `mdms-v2`, `v1/`.
class ServerBehaviour {
  ServerBehaviour({
    this.apkContentTypes = const {apkContentType, 'application/zip', 'application/java-archive'},
    this.maxUploadBytes = 150 * 1024 * 1024,
    this.openReads = true,
    this.mayWrite = true,
    this.noRightStatus = 401,
    this.loginInHeader = true,
    this.storesChanges = true,
    this.storeDelay = Duration.zero,
    this.oldAnswers = 0,
    this.linkLifetime = const Duration(hours: 1),
    this.linkAnswer = LinkAnswer.both,
    this.storageReachable = true,
    this.supportsParts = true,
    this.refuseHead = true,
    this.stableEtag = true,
    this.missingFileStatus = 404,
    this.cutAfter,
    this.mdmsPath = '/mdms-v2',
    this.schemaExists = true,
    this.requestsPerSecond,
    this.loginLifetime = const Duration(days: 7),
    this.wrongPassword = false,
    this.wrongPasswordsUntilLocked = 5,
    this.statusFor = const {},
    this.webPageFor = const {},
    this.delayFor = const {},
    this.lostAnswerFor = const {},
    this.changeFile,
  });

  /// Content types allowed for `.apk`. Empty: `.apk` is refused.
  Set<String> apkContentTypes;

  /// A larger upload is refused with 413, by the proxy in front: before anybody looks at the login.
  int maxUploadBytes;

  /// The phone's two reads (record and link) work without a login. The search of the publisher always needs one.
  /// A login that is sent is checked here. A gateway with these paths in its list of open paths would not look at it.
  bool openReads;

  /// Uploads and changes of records need a login, and the publisher's account may do both.
  bool mayWrite;

  /// The answer to an account without the right: 401 or 403, that depends on the server.
  int noRightStatus;

  /// False: the gateway reads a login only from `RequestInfo` in a JSON body, so an upload with its login in the
  /// header `auth-token` gets 401.
  bool loginInHeader;

  /// False: a change gets its 202 and is never stored.
  bool storesChanges;

  /// Time from the 202 until the change is stored.
  Duration storeDelay;

  /// After a change is stored, every second read of a phone still gets the old records, this many times.
  int oldAnswers;

  /// The link request and storage.
  Duration linkLifetime;
  LinkAnswer linkAnswer;
  bool storageReachable, supportsParts, refuseHead, stableEtag;

  /// For a file that storage lost. 403 when the server may not list the bucket.
  int missingFileStatus;

  /// The next answer of storage with more than one byte breaks off after this many bytes. Then it is null again. An
  /// answer that is not longer ends the test with a text, because nothing would break off.
  int? cutAfter;

  /// Where the server has its records.
  String mdmsPath;
  bool schemaExists;

  /// More requests in one second get 429 with an empty body. Null: no limit.
  int? requestsPerSecond;

  /// The login: how long it holds, and after how many wrong passwords the account is locked for some time.
  Duration loginLifetime;
  bool wrongPassword;
  int wrongPasswordsUntilLocked;

  /// This status for such a request, for example 502 for an upload. Nothing is stored. 413 and 5xx come as a web page,
  /// 429 with an empty body, as from a proxy; an answer of storage is XML.
  Map<String, int> statusFor;

  /// 200 with a web page, as a wifi with a sign-in page does. Gateway only.
  Set<String> webPageFor;

  /// The answer comes after this time.
  Map<String, Duration> delayFor;

  /// The request does its work, then the connection ends without an answer.
  Set<String> lostAnswerFor;

  /// What the file service stores in place of the uploaded bytes.
  List<int> Function(List<int> bytes)? changeFile;
}

class RecordedRequest {
  RecordedRequest(this.method, this.uri, this.headers, this.body, {required this.toStorage});
  final String method;
  final Uri uri;

  /// Names in lower case.
  final Map<String, String> headers;
  final List<int> body;
  final bool toStorage;
  String get text => utf8.decode(body, allowMalformed: true);
}

class _Row {
  _Row(this.id, this.tenantId, this.schemaCode, this.uniqueIdentifier, this.data, this.isActive, this.auditDetails);
  final String id, tenantId, schemaCode, uniqueIdentifier;
  Map<String, dynamic> data;
  bool isActive;
  Map<String, dynamic> auditDetails;

  Map<String, dynamic> toJson() => {
        'id': id,
        'tenantId': tenantId,
        'schemaCode': schemaCode,
        'uniqueIdentifier': uniqueIdentifier,
        'data': data,
        'isActive': isActive,
        'auditDetails': auditDetails,
      };
}

class _StoredFile {
  _StoredFile(this.tenantId, this.path, this.bytes);
  final String tenantId;
  final String path;
  List<int>? bytes;
}

class _Refused implements Exception {
  _Refused(this.status, this.code, this.message, {this.id}) : description = null;

  /// A refusal of the gateway. It sends the text twice, and the name of the reason not at all (`ExceptionUtils`).
  _Refused.gateway(this.message, {this.status = 401})
      : code = 'CustomException',
        description = message,
        id = null;

  final int status;
  final String code, message;
  final String? description, id;
}

/// MDMS, the file service, the gateway and the storage of one DIGIT server, for tests. It answers as the public code of
/// DIGIT does (egovernments/Digit-Core 3b3d196c). The storage has its own port, as on the real servers.
///
/// What a client sends wrong gets the refusal of a real server. What this server does not know, and each mistake inside
/// it, ends the request with 500 and the test with a text.
class FakeDigitServer {
  FakeDigitServer._(this._gateway, this._storage, this.behaviour, this._schema);

  /// The tenant of the records and files that a test puts here itself.
  static const tenant = 'ng';

  static Future<FakeDigitServer> start({ServerBehaviour? behaviour}) async {
    final schema = jsonDecode(await repoFile('tools/release/latest-release.schema.json').readAsString()) as Map;
    final server = FakeDigitServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      behaviour ?? ServerBehaviour(),
      schema['definition'] as Map,
    );
    server._gateway.listen((r) => server._handle(r, server._answerGateway, toStorage: false));
    server._storage.listen((r) => server._handle(r, server._answerStorage, toStorage: true));
    return server;
  }

  /// A file of this repo, from whatever folder the tests run in.
  static File repoFile(String path) {
    for (var dir = Directory.current;; dir = dir.parent) {
      final file = File('${dir.path}/$path');
      if (file.existsSync()) return file;
      if (dir.path == dir.parent.path) throw StateError('$path is not in a folder above ${Directory.current.path}');
    }
  }

  final HttpServer _gateway, _storage;
  final Map _schema;
  ServerBehaviour behaviour;

  /// Called when storage breaks an answer off (see [ServerBehaviour.cutAfter]).
  void Function()? onCut;

  final requests = <RecordedRequest>[];

  /// Called for each request, before it is answered. For example: another person changes the record now.
  void Function(RecordedRequest request)? onRequest;

  /// The requests whose path contains [part].
  List<RecordedRequest> to(String part) => [for (final r in requests) if (r.uri.path.contains(part)) r];

  /// The last login. Another server gives other ones. It contains the word SECRET, and a signed link the word Signature,
  /// so a test can search every output.
  String token = '';

  /// Changes that got 202 and then could not be stored.
  int lostWrites = 0;

  final _rows = <_Row>[];
  final _files = <String, _StoredFile>{};

  /// The signature, the address that it belongs to, and its end.
  final _links = <String, ({String address, DateTime end})>{};
  final _logins = <String, ({String user, DateTime end})>{};
  final _wrongPasswords = <String, List<DateTime>>{};
  final _locked = <String, DateTime>{};

  /// Changes that got their 202 and are not stored yet. The first one is the next one.
  final _changes = <({DateTime due, void Function() store})>[];
  Timer? _nextChange;
  static int _servers = 0;
  final _random = Random(++_servers);
  List<_Row>? _before;
  int _oldAnswersLeft = 0;
  bool _oldAnswerNext = true;
  int _linkCount = 0;
  Duration _ahead = Duration.zero;
  DateTime _secondEnds = DateTime(0);
  int _inSecond = 0;
  bool _closed = false;

  Uri get baseUrl => Uri.parse('http://127.0.0.1:${_gateway.port}/');
  Uri get storageUrl => Uri.parse('http://127.0.0.1:${_storage.port}/');
  DateTime get _now => DateTime.now().add(_ahead);

  /// Moves the clock of the server without waiting: links and logins get older, and each change whose time has come is
  /// stored now.
  void advance(Duration time) {
    _ahead += time;
    _storeDue();
  }

  /// Ends every login.
  void endLogins() => _logins.clear();

  void putRecord(Map<String, dynamic> data, {bool isActive = true, String tenantId = tenant}) {
    _keepOld();
    final uid = '${data['packageName']}';
    final stored = _jsonb(data) as Map<String, dynamic>;
    final old = _row(uid, tenantId);
    if (old == null) {
      _rows.add(_Row(_id(), tenantId, releaseSchemaCode, uid, stored, isActive, _audit(null)));
    } else {
      old
        ..data = stored
        ..isActive = isActive
        ..auditDetails = _audit(old.auditDetails);
    }
  }

  /// The record of [packageName] as it is stored now, also an inactive one. Without [tenantId]: of any tenant.
  Map<String, dynamic>? record(String packageName, {String? tenantId}) => _row(packageName, tenantId)?.data;
  bool isActive(String packageName, {String? tenantId}) => _row(packageName, tenantId)?.isActive ?? false;
  void removeRecord(String packageName, {String? tenantId}) =>
      _rows.removeWhere((r) => r.uniqueIdentifier == packageName && (tenantId ?? r.tenantId) == r.tenantId);

  _Row? _row(String packageName, String? tenantId) => _rows
      .where((r) => r.uniqueIdentifier == packageName && (tenantId ?? r.tenantId) == r.tenantId)
      .firstOrNull;

  String putFile(List<int> bytes, {String tenantId = tenant}) {
    final id = 'file-${_files.length + 1}';
    _files[id] = _StoredFile(tenantId, '/storage/$id', bytes);
    return id;
  }

  /// An address of the file that needs no signature, as another file host gives it (DOWNLOAD_URL).
  Uri publicUrl(String fileStoreId) => storageUrl.resolve('storage/public/$fileStoreId');

  List<int>? fileBytes(String fileStoreId) => _files[fileStoreId]?.bytes;

  /// The storage lost the file; the file service still knows the id and signs links for it.
  void loseFile(String fileStoreId) => _files[fileStoreId]!.bytes = null;

  /// Ends the server. A request that still waits gets no answer, and a change that is still open is not stored.
  Future<void> close() async {
    _closed = true;
    _nextChange?.cancel();
    await _gateway.close(force: true);
    await _storage.close(force: true);
  }

  // ---- both

  Future<void> _handle(HttpRequest request, Future<void> Function(HttpRequest, RecordedRequest) answer,
      {required bool toStorage}) async {
    try {
      final body = await request.fold(BytesBuilder(copy: false), (all, part) => all..add(part));
      final headers = <String, String>{};
      request.headers.forEach((name, values) => headers[name.toLowerCase()] = values.join(', '));
      final recorded = RecordedRequest(request.method, request.uri, headers, body.takeBytes(), toStorage: toStorage);
      requests.add(recorded);
      onRequest?.call(recorded);
      final delay = _of(behaviour.delayFor, request.uri.path);
      if (delay != null) await Future<void>.delayed(delay);
      if (_closed) return;
      final status = _of(behaviour.statusFor, request.uri.path);
      if (status != null) throw _Refused(status, 'SOME_CODE', 'secret text https://x.example.org/y');
      await answer(request, recorded);
    } on _Refused catch (r) {
      await _refuse(request, r, toStorage: toStorage);
    } on IOException {
      // The client went away.
    } catch (e, stack) {
      // Nobody waits for this call, so the error goes to the test that started the server.
      final where = '${request.method} ${request.uri.path}';
      final text = 'A mistake in the test server, or in what the test gave it, at $where: $e';
      Zone.current.handleUncaughtError(StateError(text), stack);
      try {
        await _answer(request, 500, 'text/plain', text);
      } on Object {
        // The answer had begun already.
      }
    }
  }

  /// The ends of the paths of this server, without the schema code behind a write.
  List<String> get _paths => [
        '/user/oauth/token',
        for (final end in ['v1/_search', 'v2/_search', 'v2/_create', 'v2/_update']) '${behaviour.mdmsPath}/$end',
        '/filestore/v1/files',
        '/filestore/v1/files/url',
      ];

  /// Whether a key of [ServerBehaviour] means [path].
  bool _means(String key, String path) =>
      path.replaceFirst('/$releaseSchemaCode', '').endsWith(key) ||
      (path.contains(key) && !_paths.any((p) => p.endsWith(key)));

  T? _of<T>(Map<String, T> map, String path) => map.entries.where((e) => _means(e.key, path)).firstOrNull?.value;

  Future<bool> _lost(HttpRequest request) async {
    if (!behaviour.lostAnswerFor.any((key) => _means(key, request.uri.path))) return false;
    (await request.response.detachSocket(writeHeaders: false)).destroy();
    return true;
  }

  Future<void> _answer(HttpRequest request, int status, String type, String text) async {
    if (await _lost(request)) return;
    request.response
      ..statusCode = status
      ..headers.set(HttpHeaders.contentTypeHeader, type);
    if (request.method != 'HEAD') request.response.add(utf8.encode(text));
    return request.response.close();
  }

  /// Without a charset, as Spring Boot 3 does: `http` then reads the text as Latin-1.
  Future<void> _json(HttpRequest request, int status, Object body) =>
      _answer(request, status, 'application/json', jsonEncode(body));

  /// Who refuses decides the form: storage XML, a proxy a web page or nothing, the gateway and the services JSON.
  Future<void> _refuse(HttpRequest request, _Refused r, {required bool toStorage}) {
    if (r.status == 304 || (r.status == 429 && !toStorage)) return _answer(request, r.status, 'text/plain', '');
    if (toStorage) {
      final text = '<Error><Code>${r.code}</Code><Message>${r.message}</Message></Error>';
      return _answer(request, r.status, 'application/xml', text);
    }
    if (r.status == 413 || r.status >= 500) {
      return _answer(request, r.status, 'text/html', '<html><body><h1>${r.status}</h1>${r.message}</body></html>');
    }
    return _json(request, r.status, {
      'ResponseInfo': null,
      'Errors': [
        {
          if (r.id != null) 'id': r.id,
          'code': r.code,
          'message': r.message,
          'description': r.description,
          'params': null,
        }
      ],
    });
  }

  /// [parse], or 400 when nobody can read what the client sent.
  static T _read<T>(T Function() parse) {
    try {
      return parse();
    } on Object {
      throw _Refused(400, 'JsonParseException', 'Bad request');
    }
  }

  /// A field that the client sent, or 400 when it is missing or something else.
  static T _field<T>(Object? value, String name) {
    if (value is T) return value;
    if (value == null) throw _Refused(400, 'NotNull.$name', 'must not be null');
    throw _Refused(400, 'JsonMappingException', 'Failed to deserialize certain JSON fields');
  }

  /// A part of a search. A word that this server would ignore could make a test green for a wrong reason.
  static Map<String, dynamic> _criteria(Object? value, String name, Set<String> known) {
    final criteria = _field<Map<String, dynamic>>(value, name);
    final unknown = criteria.keys.where((key) => !known.contains(key));
    if (unknown.isNotEmpty) throw UnsupportedError('The test server does not know ${unknown.join(', ')} in $name');
    return criteria;
  }

  // ---- gateway

  Future<void> _answerGateway(HttpRequest request, RecordedRequest recorded) async {
    final path = request.uri.path;
    final limit = behaviour.requestsPerSecond;
    if (limit != null) {
      if (!_now.isBefore(_secondEnds)) {
        _secondEnds = _now.add(const Duration(seconds: 1));
        _inSecond = 0;
      }
      if (++_inSecond > limit) throw _Refused(429, '', '');
    }
    if (behaviour.webPageFor.any((key) => _means(key, path))) {
      return _answer(request, 200, 'text/html', '<html><body>Welcome. Please accept the terms.</body></html>');
    }

    final mdms = behaviour.mdmsPath;
    if (request.method == 'POST') {
      if (path == '/user/oauth/token') return _login(request, recorded);
      if (path == '$mdms/v1/_search') return _phoneSearch(request, recorded);
      if (path == '$mdms/v2/_search') return _search(request, recorded);
      // The schema code in the path is needed and not read: that of the body decides (`MDMSControllerV2`, `SchemaUtil`).
      if (RegExp('^${RegExp.escape(mdms)}/v2/_create/[^/]+\$').hasMatch(path)) return _create(request, recorded);
      if (RegExp('^${RegExp.escape(mdms)}/v2/_update/[^/]+\$').hasMatch(path)) return _update(request, recorded);
      if (path == '/filestore/v1/files') return _upload(request, recorded);
    }
    if (request.method == 'GET' && path == '/filestore/v1/files/url') return _link(request, recorded);
    // The gateway asks for a login first (`AuthPreCheckFilterHelper`, lines 65 to 74). Then the service has no such
    // path: Spring Boot 3.4 throws NoResourceFoundException, and the tracer library makes 400 of every exception, with
    // the name of an unknown one in `id` (`ExceptionAdvise`, lines 64, 183 and 197; `Error`). Not imitated: a service
    // that the gateway has no route for is 404, without a look at the login, and an account without the right to the
    // path gets [ServerBehaviour.noRightStatus].
    if (request.method == 'POST') {
      _body(recorded, loginNeeded: true);
    } else {
      _checkLogin(_loginOfHeader(recorded), needed: true);
    }
    final inService = path.split('/').skip(2).join('/');
    throw _Refused(400, 'An unhandled exception occurred on the server', 'No static resource $inService.',
        id: 'NoResourceFoundException');
  }

  /// The client that a login names (`UserServiceConstants.USER_CLIENT_ID`).
  static final _client = 'Basic ${base64.encode(utf8.encode('egov-user-client:'))}';
  static const _userTypes = {'CITIZEN', 'EMPLOYEE', 'SYSTEM', 'BUSINESS'};

  /// `CustomAuthenticationProvider` and `UserService.handleFailedLogin` of `egov-user`.
  Future<void> _login(HttpRequest request, RecordedRequest recorded) {
    Future<void> refuse(String text, {int status = 400, String error = 'invalid_request'}) =>
        _json(request, status, {'error': error, 'error_description': text});

    if (recorded.headers['authorization'] != _client) {
      return refuse('Full authentication is required to access this resource', status: 401, error: 'unauthorized');
    }
    final form = _read(() => Uri.splitQueryString(recorded.text));
    String field(String name) => form[name] ?? '';
    final grant = field('grant_type'), userType = field('userType').toUpperCase();
    if (grant.isEmpty) return refuse('Missing grant type');
    if (grant != 'password') return refuse('Unsupported grant type: $grant', error: 'unsupported_grant_type');
    if (field('tenantId').isEmpty) return refuse('TenantId is mandatory');
    if (!_userTypes.contains(userType)) return refuse('User Type is mandatory and has to be a valid type');
    if (field('username').isEmpty || !form.containsKey('password')) return refuse('Invalid login credentials');

    final user = '$userType ${field('tenantId')} ${field('username')}';
    final locked = _locked[user];
    if (locked != null) {
      if (!_now.isAfter(locked.add(const Duration(minutes: 60)))) return refuse('Account locked');
      _locked.remove(user);
      _wrongPasswords.remove(user);
    }
    if (behaviour.wrongPassword || field('password').isEmpty) {
      final wrong = _wrongPasswords[user] ??= [];
      wrong.removeWhere((time) => time.isBefore(_now.subtract(const Duration(minutes: 30))));
      if (wrong.length + 1 >= behaviour.wrongPasswordsUntilLocked) {
        _locked[user] = _now;
        _logins.removeWhere((_, login) => login.user == user);
        return refuse('Account locked');
      }
      wrong.add(_now);
      return refuse('Invalid login credentials');
    }
    _wrongPasswords.remove(user);
    token = 'TOKEN-SECRET-${_id()}';
    _logins[token] = (user: user, end: _now.add(behaviour.loginLifetime));
    return _json(request, 200, {
      'access_token': token,
      'token_type': 'bearer',
      'expires_in': behaviour.loginLifetime.inSeconds,
      'scope': 'read',
      'UserRequest': {'uuid': 'publisher-uuid', 'userName': form['username'], 'tenantId': form['tenantId']},
    });
  }

  String? _loginOfHeader(RecordedRequest recorded) => behaviour.loginInHeader ? recorded.headers['auth-token'] : null;

  /// A login that is sent must be valid. None at all is fine when [needed] is false.
  void _checkLogin(String? token, {required bool needed, bool write = false}) {
    const refused = 'You are not authorized to access this resource';
    if (token == null || token.isEmpty) {
      if (!needed) return;
      throw _Refused.gateway(refused);
    }
    final login = _logins[token];
    // The text is what the gateway got from the user service.
    if (login == null || _now.isAfter(login.end)) throw _Refused.gateway('401 : "InvalidAccessTokenException"');
    if (write && !behaviour.mayWrite) {
      final status = behaviour.noRightStatus;
      throw _Refused.gateway(status == 403 ? 'Not authorized to access this resource' : refused, status: status);
    }
  }

  Map<String, dynamic> _body(RecordedRequest recorded, {required bool loginNeeded, bool write = false}) {
    final body = _read(() => jsonDecode(recorded.text) as Map<String, dynamic>);
    final info = body['RequestInfo'];
    // The newer gateway reads RequestInfo first and refuses a request without it, with the text of a Java error.
    if (info is! Map) {
      throw _Refused.gateway('Cannot invoke "RequestInfo.getAuthToken()" because "requestInfo" is null');
    }
    _checkLogin(info['authToken']?.toString(), needed: loginNeeded, write: write);
    return body;
  }

  /// [tenantId] and the tenants above it: `a.b`, then `a`.
  static List<String> _tenants(String tenantId) => [
        for (var t = tenantId; t.isNotEmpty; t = t.contains('.') ? t.substring(0, t.lastIndexOf('.')) : '') t,
      ];

  Future<void> _phoneSearch(HttpRequest request, RecordedRequest recorded) {
    final body = _body(recorded, loginNeeded: !behaviour.openReads);
    final criteria = _criteria(body['MdmsCriteria'], 'mdmsCriteria', {'tenantId', 'moduleDetails'});
    final tenants = _tenants(_field(criteria['tenantId'], 'mdmsCriteria.tenantId'));
    final modules = _field<List>(criteria['moduleDetails'], 'mdmsCriteria.moduleDetails');
    var rows = _rows;
    if (_oldAnswersLeft > 0) {
      if (_oldAnswerNext) {
        rows = _before!;
        _oldAnswersLeft--;
      }
      _oldAnswerNext = !_oldAnswerNext;
    }
    final answer = <String, Map<String, List<Object?>>>{};
    for (final each in modules) {
      final module = _criteria(each, 'moduleDetails', {'moduleName', 'masterDetails'});
      final moduleName = _field<String>(module['moduleName'], 'moduleName');
      for (final master in _field<List>(module['masterDetails'], 'masterDetails')) {
        final name = _field<String>(_criteria(master, 'masterDetails', {'name'})['name'], 'name');
        for (final tenantId in tenants) {
          final found = [
            for (final r in rows.reversed)
              if (r.isActive && r.schemaCode == '$moduleName.$name' && r.tenantId == tenantId) r.data,
          ];
          if (found.isEmpty) continue;
          (answer[moduleName] ??= {})[name] = found;
          break;
        }
      }
    }
    return _json(request, 200, {'ResponseInfo': null, 'MdmsRes': answer});
  }

  Future<void> _search(HttpRequest request, RecordedRequest recorded) {
    final criteria = _criteria(_body(recorded, loginNeeded: true)['MdmsCriteria'], 'mdmsCriteria',
        {'tenantId', 'schemaCode', 'uniqueIdentifiers', 'isActive', 'limit'});
    final uids = _field<List?>(criteria['uniqueIdentifiers'], 'uniqueIdentifiers');
    if (uids != null && uids.isEmpty) {
      throw _Refused(400, 'Size.mdmsCriteria.uniqueIdentifiers', 'size must be between 1 and 64');
    }
    final limit = _field<int?>(criteria['limit'], 'limit') ?? 10;
    var found = <_Row>[];
    for (final tenantId in _tenants(_field(criteria['tenantId'], 'mdmsCriteria.tenantId'))) {
      found = [
        // The newest first: the rows are in the order in which they were created.
        for (final r in _rows.reversed)
          if (r.tenantId == tenantId &&
              (criteria['schemaCode'] == null || r.schemaCode == criteria['schemaCode']) &&
              (uids == null || uids.contains(r.uniqueIdentifier)) &&
              (criteria['isActive'] == null || r.isActive == criteria['isActive']))
            r,
      ];
      if (found.isNotEmpty) break;
    }
    return _json(request, 200, {'ResponseInfo': null, 'mdms': found.take(limit).toList()});
  }

  /// What a change is about, or 400 when the server has no schema with the code in it.
  Map<String, dynamic> _mdms(RecordedRequest recorded) {
    const name = 'mdmsRequest.mdms';
    final body = _body(recorded, loginNeeded: true, write: true);
    final mdms = _field<Map<String, dynamic>>(body['Mdms'], name);
    _field<String>(mdms['tenantId'], '$name.tenantId');
    _field<Map<String, dynamic>>(mdms['data'], '$name.data');
    _field<bool?>(mdms['isActive'], '$name.isActive');
    if (_field<String>(mdms['schemaCode'], '$name.schemaCode') != releaseSchemaCode || !behaviour.schemaExists) {
      throw _Refused(400, 'SCHEMA_DEFINITION_NOT_FOUND_ERR',
          'Schema definition against which data is being created is not found');
    }
    return mdms;
  }

  Future<void> _create(HttpRequest request, RecordedRequest recorded) {
    final mdms = _mdms(recorded);
    final data = _checked(mdms);
    final uid = data['packageName'] as String;
    bool same(_Row r) => r.tenantId == mdms['tenantId'] && r.schemaCode == releaseSchemaCode && r.uniqueIdentifier == uid;
    // Upstream looks only at active records here. So an inactive one gets 202 and is lost below.
    if (_rows.any((r) => same(r) && r.isActive)) throw _Refused(400, 'DUPLICATE_RECORD', 'Duplicate record');
    final row = _Row(_id(), mdms['tenantId'] as String, releaseSchemaCode, uid, data, mdms['isActive'] as bool? ?? true,
        _audit(null));
    _store(() {
      if (_rows.any(same)) {
        lostWrites++;
      } else {
        _rows.add(row);
      }
    });
    return _json(request, 202, {'ResponseInfo': null, 'mdms': [row]});
  }

  Future<void> _update(HttpRequest request, RecordedRequest recorded) {
    final mdms = _mdms(recorded);
    final id = mdms['id'];
    if (id == null) {
      throw _Refused(400, 'MASTER_DATA_ID_ABSENT_ERR', 'Providing master data id is mandatory for update operation.');
    }
    final row = _rows.where((r) => r.id == id && r.tenantId == mdms['tenantId']).firstOrNull;
    if (row == null) throw _Refused(400, 'MASTER_DATA_NOT_FOUND', 'Master data not found for update operation.');
    if (row.uniqueIdentifier != (mdms['data'] as Map)['packageName']) {
      throw _Refused(400, 'UNIQUE_KEY_UPDATE_ERR', 'Updating fields defined as unique is not allowed.');
    }
    final data = _checked(mdms);
    final audit = mdms['auditDetails'];
    if (audit is! Map) {
      throw _Refused(400, 'AUDIT_DETAILS_ABSENT_ERR', 'Audit details cannot be absent for update request');
    }
    final active = mdms['isActive'] as bool? ?? true;
    final newAudit = _audit(audit);
    _store(() {
      row
        ..data = data
        ..isActive = active
        ..auditDetails = newAudit;
    });
    return _json(request, 202, {
      'ResponseInfo': null,
      'mdms': [
        {...row.toJson(), 'data': data, 'isActive': active, 'auditDetails': newAudit}
      ],
    });
  }

  Map<String, dynamic> _audit(Map? old) {
    final now = _now.millisecondsSinceEpoch;
    return {
      'createdBy': old?['createdBy'] ?? 'publisher-uuid',
      'lastModifiedBy': 'publisher-uuid',
      'createdTime': old?['createdTime'] ?? now,
      'lastModifiedTime': now,
    };
  }

  /// The data of [mdms], checked against the schema file: required fields, types, `minLength` and `minimum`.
  Map<String, dynamic> _checked(Map<String, dynamic> mdms) {
    final data = mdms['data'] as Map<String, dynamic>;
    String? wrong;
    for (final name in _schema['required'] as List) {
      if (!data.containsKey(name)) wrong ??= 'required key [$name] not found';
    }
    (_schema['properties'] as Map).forEach((name, rule) {
      if (!data.containsKey(name)) return;
      final value = data[name];
      final minimum = (rule as Map)['minimum'] as int?, minLength = rule['minLength'] as int?;
      final fits = switch (rule['type']) {
        'string' => value is String && value.length >= (minLength ?? 0),
        'integer' => value is int && (minimum == null || value >= minimum),
        'boolean' => value is bool,
        final type => throw StateError('The fake server does not know the type $type of $name'),
      };
      if (!fits) wrong ??= '$name does not fit the schema';
    });
    if (wrong != null) throw _Refused(400, 'INVALID_REQUEST', wrong!);
    return _jsonb(data) as Map<String, dynamic>;
  }

  /// As the database gives it back: keys sorted by length, then by letters.
  static Object? _jsonb(Object? value) => switch (value) {
        Map() => {
            for (final key in value.keys.cast<String>().toList()
              ..sort((a, b) => a.length != b.length ? a.length - b.length : a.compareTo(b)))
              key: _jsonb(value[key]),
          },
        List() => [for (final v in value) _jsonb(v)],
        _ => value,
      };

  /// The answer 202 goes out first, the change is stored later, by the clock of the server. The delay of now counts, so a
  /// later change can be stored before an earlier one.
  void _store(void Function() change) {
    if (!behaviour.storesChanges) return;
    final due = _now.add(behaviour.storeDelay);
    final later = _changes.indexWhere((c) => c.due.isAfter(due));
    _changes.insert(later < 0 ? _changes.length : later, (due: due, store: change));
    _waitForNext();
  }

  void _waitForNext() {
    _nextChange?.cancel();
    if (_changes.isNotEmpty) _nextChange = Timer(_changes.first.due.difference(_now), _storeDue);
  }

  void _storeDue() {
    while (_changes.isNotEmpty && !_changes.first.due.isAfter(_now)) {
      _keepOld();
      _changes.removeAt(0).store();
    }
    _waitForNext();
  }

  void _keepOld() {
    _before = [for (final r in _rows) _Row(r.id, r.tenantId, r.schemaCode, r.uniqueIdentifier, r.data, r.isActive, r.auditDetails)];
    _oldAnswersLeft = behaviour.oldAnswers;
    _oldAnswerNext = true;
  }

  Future<void> _upload(HttpRequest request, RecordedRequest recorded) {
    if (recorded.body.length > behaviour.maxUploadBytes) throw _Refused(413, '', 'Request Entity Too Large');
    _checkLogin(_loginOfHeader(recorded), needed: true, write: true);
    final parts = _parts(recorded);
    final file = parts['file'], tenantId = parts['tenantId']?.text, module = parts['module']?.text;
    if (file == null || tenantId == null || module == null) {
      throw _Refused(400, '', 'Required request parameter is not present');
    }
    final types = behaviour.apkContentTypes, name = file.name ?? '';
    final ending = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (types.isEmpty || ending != 'apk') {
      throw _Refused(400, 'EG_FILESTORE_INVALID_INPUT', 'Inalvid input provided for file : $ending');
    }
    // The service looks at the first bytes: an APK is a zip file.
    final isZip = file.bytes.length > 3 && file.bytes[0] == 0x50 && file.bytes[1] == 0x4B;
    if (!types.contains(isZip ? 'application/zip' : 'application/octet-stream')) {
      throw _Refused(400, 'EG_FILESTORE_INVALID_INPUT', 'the extension does not match the file format');
    }
    if (!types.contains(file.type)) throw _Refused(400, 'EG_FILESTORE_INVALID_INPUT', 'Invalid Content Type');
    final id = putFile(behaviour.changeFile?.call(file.bytes) ?? file.bytes, tenantId: tenantId);
    return _json(request, 201, {
      'files': [
        {'fileStoreId': id, 'tenantId': tenantId}
      ],
    });
  }

  static Map<String, _Part> _parts(RecordedRequest recorded) {
    final type = _read(() => ContentType.parse(recorded.headers['content-type'] ?? ''));
    final boundary = type.parameters['boundary'];
    if (type.mimeType != 'multipart/form-data' || boundary == null) return {};
    // Latin-1 keeps every byte as one letter.
    final text = latin1.decode(recorded.body);
    final parts = <String, _Part>{};
    for (final piece in text.split('--$boundary')) {
      final split = piece.indexOf('\r\n\r\n');
      if (split < 0) continue;
      final head = piece.substring(0, split);
      String? find(String pattern) => RegExp(pattern, caseSensitive: false).firstMatch(head)?.group(1);
      final name = find(r'[; ]name="([^"]*)"');
      if (name == null || piece.length < split + 6) continue;
      parts[name] = _Part(find('filename="([^"]*)"'), find(r'content-type: *([^\r\n;]+)'),
          latin1.encode(piece.substring(split + 4, piece.length - 2)));
    }
    return parts;
  }

  Future<void> _link(HttpRequest request, RecordedRequest recorded) {
    _checkLogin(_loginOfHeader(recorded), needed: !behaviour.openReads);
    final query = _read(() => request.uri.queryParameters);
    final tenantId = query['tenantId'], ids = query['fileStoreIds'];
    if (tenantId == null || ids == null) throw _Refused(400, '', 'Required request parameter is not present');
    final links = {
      for (final id in ids.split(','))
        if (_files[id]?.tenantId == tenantId) id: _signedLink(_files[id]!),
    };
    return _json(request, 200, {
      if (behaviour.linkAnswer != LinkAnswer.listOnly) ...links,
      if (behaviour.linkAnswer != LinkAnswer.idOnly)
        'fileStoreIds': [
          for (final MapEntry(:key, :value) in links.entries) {'id': key, 'url': value}
        ],
    });
  }

  String _signedLink(_StoredFile file) {
    final signature = sha256.convert(utf8.encode('${file.path} ${_linkCount++}')).toString();
    // Port 9 ("discard"): nothing answers there.
    final base = behaviour.storageReachable ? storageUrl : Uri.parse('http://127.0.0.1:9/');
    final link = base.replace(path: file.path, queryParameters: {
      'X-Amz-Expires': '${behaviour.linkLifetime.inSeconds}',
      'X-Amz-Signature': signature,
    });
    _links[signature] = (address: '${link.path}?${link.query}', end: _now.add(behaviour.linkLifetime));
    return '$link';
  }

  // ---- storage

  Future<void> _answerStorage(HttpRequest request, RecordedRequest recorded) async {
    final uri = request.uri;
    final public = uri.path.startsWith('/storage/public/');
    final signature = _read(() => uri.queryParameters['X-Amz-Signature']);
    final link = _links[signature];
    final signed = public || link?.address == '${uri.path}?${uri.query}';
    final mayAsk = request.method == 'GET' || (request.method == 'HEAD' && !behaviour.refuseHead);
    if (!signed || !mayAsk) throw _Refused(403, 'SignatureDoesNotMatch', '');
    if (!public && _now.isAfter(link!.end)) throw _Refused(403, 'AccessDenied', 'Request has expired');
    final path = uri.path.replaceFirst('/public/', '/');
    final bytes = _files.values.where((f) => f.path == path).firstOrNull?.bytes;
    if (bytes == null) throw _Refused(behaviour.missingFileStatus, 'NoSuchKey', '');

    final etag = _etag(bytes, behaviour.stableEtag ? '' : '$signature');
    bool names(String header) =>
        (recorded.headers[header] ?? '').split(',').map((t) => t.trim()).any((t) => t == etag || t == '*');
    if (recorded.headers.containsKey('if-match') && !names('if-match')) throw _Refused(412, 'PreconditionFailed', '');
    if (names('if-none-match')) throw _Refused(304, '', '');
    final changed = recorded.headers.containsKey('if-range') && !names('if-range');

    var from = 0, to = bytes.length - 1;
    final part = behaviour.supportsParts && !changed ? _range(recorded.headers['range'], bytes.length) : null;
    if (part != null && part.$1 >= bytes.length) throw _Refused(416, 'InvalidRange', '');
    final length = part == null ? bytes.length : part.$2 - part.$1 + 1;
    final cut = request.method == 'HEAD' || length < 2 ? null : behaviour.cutAfter;
    if (cut != null) behaviour.cutAfter = null;
    if (cut != null && cut >= length) throw StateError('cutAfter is $cut, and this answer has $length bytes');
    if (await _lost(request)) return;
    final response = request.response;
    if (part != null) {
      (from, to) = part;
      response
        ..statusCode = 206
        ..headers.set('Content-Range', 'bytes $from-$to/${bytes.length}');
    }
    response.headers
      ..contentType = ContentType.parse(apkContentType)
      ..set('ETag', etag);
    if (behaviour.supportsParts) response.headers.set('Accept-Ranges', 'bytes');
    response.contentLength = length;
    if (request.method == 'HEAD') return response.close();

    if (cut != null) {
      final socket = await response.detachSocket();
      socket.add(bytes.sublist(from, from + cut));
      await socket.flush();
      onCut?.call();
      // Not only destroy(): then the last bytes can be lost.
      await socket.close();
      socket.destroy();
      return;
    }
    response.add(bytes.sublist(from, to + 1));
    await response.close();
  }

  /// First and last byte that a `Range` header asks for. Null: the whole file, also when the header makes no sense.
  static (int, int)? _range(String? header, int size) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header ?? '');
    final first = int.tryParse(match?.group(1) ?? ''), last = int.tryParse(match?.group(2) ?? '');
    if (first == null) return last == null ? null : (max(0, size - last), size - 1);
    if (last != null && last < first) return null;
    return (first, min(last ?? size, size - 1));
  }

  /// A file that was stored in parts of 5 MB has the MD5 of all their MD5s and their number, never the MD5 of the file.
  static String _etag(List<int> bytes, String salt) {
    const size = 5 << 20;
    final parts = max(1, (bytes.length / size).ceil());
    final sums = [
      for (var i = 0; i < parts; i++) ...md5.convert(bytes.sublist(i * size, min((i + 1) * size, bytes.length))).bytes,
    ];
    return '"${md5.convert([...sums, ...utf8.encode(salt)])}-$parts"';
  }

  String _id() {
    final hex = List.generate(32, (_) => _random.nextInt(16).toRadixString(16)).join();
    return [hex.substring(0, 8), hex.substring(8, 12), hex.substring(12, 16), hex.substring(16, 20), hex.substring(20)].join('-');
  }
}

class _Part {
  _Part(this.name, this.type, this.bytes);
  final String? name, type;
  final List<int> bytes;
  String get text => utf8.decode(bytes, allowMalformed: true);
}
