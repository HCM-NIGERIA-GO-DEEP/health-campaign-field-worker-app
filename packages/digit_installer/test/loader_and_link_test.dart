import 'dart:async';
import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart' as downloads;
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _server = 'https://uat.example.org/';
final _link = Uri.parse('https://storage.example.org/a.apk?sig=SECRET');
// What http 1.2.2 throws when a connection breaks: its text ends with the address.
final _dropped = http.ClientException('Connection closed', _link);
// The same after a redirect: the address has no server name, but it holds the signature.
final _looped = http.ClientException('Redirect loop detected', Uri.parse('/a.apk?sig=SECRET'));
const _short = Duration(milliseconds: 50);

Map<String, dynamic> _record(int code, {String server = _server, String notes = ''}) => {
      'version': '2.0.$code', 'versionCode': code, 'downloadUrl': 'filestore:file-$code', 'sha256': 'sha-$code',
      'releaseNotes': notes, 'baseUrl': server, 'tenantId': 'ba',
    };
UpdateManifest _release(int code, {String notes = ''}) => UpdateManifest.fromJson(_record(code, notes: notes));
UpdateFailure _reason(UpdateState state) => (state as UpdateFailed).reason;
Matcher _network([int? status]) => isA<NetworkFailure>().having((f) => f.statusCode, 'status', status);

void _expectNoAddress(UpdateFailure reason) => expect(
    [reason, if (reason is NetworkFailure) reason.cause, if (reason is UnknownFailure) reason.error].join(' '),
    allOf(isNot(contains('://')), isNot(contains('SECRET'))));

class _FakeDownloader implements downloads.Downloader {
  Stream<downloads.DownloadState> Function() answer = () => const Stream.empty();
  final started = <downloads.DownloadRequest>[];
  final cancelled = <String>[];
  @override
  Stream<downloads.DownloadState> start(downloads.DownloadRequest request) {
    started.add(request);
    return answer();
  }
  @override
  Future<void> cancel(String taskId) async => cancelled.add(taskId);
  @override
  Future<void> pause(String taskId) async {}
  @override
  Future<bool> hasResumableDownload(String taskId) async => false;
  @override
  Future<bool> isComplete(downloads.DownloadRequest request) async => false;
}

/// The APK of release 6, right in every way, but the check waits for [checked].
class _SlowCheck extends DigitInstallerPlatform {
  _SlowCheck({this.key = 'key'});
  final String key;
  final checked = Completer<void>();
  @override
  bool get supportsSignatureVerification => true;
  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) async {
    await checked.future;
    return PackageIdentity(packageName: 'org.example.hcm', versionCode: apkFilePath == null ? 5 : 6, signingCertSha256: key,
        env: const {'BASE_URL': _server, 'TENANT_ID': 'ba'});
  }
  @override
  Future<String?> getApkSigningCertSha256(String apkFilePath) async => key;
}

/// What a release build accepts, because it has no asserts.
class _Unchecked extends DigitInstallerConfig {
  _Unchecked({this.url, this.loader}) : super(manifestLoader: _never);
  final Uri? url;
  final ManifestLoader? loader;
  @override
  Uri? get manifestUrl => url;
  @override
  ManifestLoader? get manifestLoader => loader;
  static Future<Map<String, dynamic>?> _never(http.Client _) async => throw StateError('not used');
}

/// Answers the identity check with [error], or with another app's APK.
class _BadCheck extends _SlowCheck {
  Object? error;
  @override
  Future<PackageIdentity?> getPackageIdentity({String? apkFilePath}) async {
    await checked.future;
    if (error case final error?) throw error;
    return PackageIdentity(packageName: apkFilePath ?? 'installed', versionCode: 6, signingCertSha256: 'key');
  }
}

void main() {
  final client = MockClient((_) async => http.Response('', 500));
  late _FakeDownloader downloader;
  late List<UpdateState> states;
  setUp(() => downloader = _FakeDownloader());

  DigitInstaller build({ManifestLoader? load, DownloadUrlResolver? link, Duration limit = const Duration(seconds: 15)}) {
    final installer = DigitInstaller(
      DigitInstallerConfig(
        manifestLoader: load ?? (_) async => null, downloadUrlResolver: link, checkTimeout: limit,
        expectedBaseUrl: _server, expectedTenantId: 'ba'),
      downloader: downloader, httpClient: client);
    installer.updates.listen((states = []).add);
    return installer;
  }

  test('exactly one of manifestUrl and manifestLoader; 15 s is the default limit, and the service of Android downloads', () {
    expect(() => DigitInstallerConfig(manifestUrl: null), throwsA(isA<AssertionError>()));
    expect(() => DigitInstallerConfig(manifestUrl: _link, manifestLoader: (_) async => null), throwsA(isA<AssertionError>()));
    final config = DigitInstallerConfig(manifestUrl: _link);
    expect(config.checkTimeout, const Duration(seconds: 15));
    // The app names no mode of its own. With another one a download stops when the phone locks its screen.
    expect(config.backgroundDownloadMode, downloads.BackgroundDownloadMode.systemManaged);
  });

  group('fetchLatest with a loader (build 5 is installed)', () {
    Future<UpdateState> check(ManifestLoader load, {Duration limit = const Duration(seconds: 15)}) =>
        build(load: load, limit: limit).fetchLatest(currentVersionCode: 5, currentVersion: '2.0.5');

    test('the loader gets the client, and its record is offered', () async {
      http.Client? seen;
      final result = await check((c) async { seen = c; return _record(6); });
      expect(seen, same(client));
      expect((result as UpdateAvailable).manifest.downloadUrl, Uri.parse('filestore:file-6'));
    });
    test('no record: the same as a 404', () async => expect(_reason(await check((_) async => null)), _network(404)));
    test('a failure that the loader throws comes out unchanged', () async {
      for (final failure in const [NetworkFailure('closed', null, 403), ManifestParseFailure('odd')]) {
        expect(_reason(await check((_) async => throw failure)), same(failure));
      }
    });
    test('any other exception is a failure without an address', () async {
      for (final (thrown, kind) in [
        (_dropped, _network()), (_looped, _network()), (const HandshakeException('clock'), _network()),
        (StateError('see $_link'), isA<UnknownFailure>()),
      ]) {
        final reason = _reason(await check((_) async => throw thrown));
        expect(reason, kind);
        _expectNoAddress(reason);
      }
    });
    test('a loader with no answer ends at the limit', () async =>
        expect(_reason(await check((_) => Completer<Map<String, dynamic>?>().future, limit: _short)), _network()));
    test('an unreadable record says so, without the address in it', () async {
      final reason = _reason(await check((_) async => {..._record(6), 'downloadUrl': 'https://storage.example.org:port/a'}));
      expect(reason, isA<ManifestParseFailure>());
      _expectNoAddress(reason);
    });
    test('another server is refused whatever its version; our own record at 0 is "up to date"', () async {
      for (final code in [0, 5, 6]) {
        expect(_reason(await check((_) async => _record(code, server: 'https://prod.example.org'))), isA<IdentityMismatch>());
      }
      expect(await check((_) async => _record(0)), isA<UpdateUpToDate>());
    });
  });

  group('download with a link', () {
    late Completer<Uri> link;
    late List<Uri> asked;
    setUp(() { link = Completer(); asked = []; });
    Future<Uri> resolve(http.Client c, Uri address) { expect(c, same(client)); asked.add(address); return link.future; }

    test('says "initializing" first, then asks, then downloads that link under the name of the release', () async {
      final run = (build(link: resolve)..adopt(_release(6))).download();
      expect(states.single, isA<UpdateInitializing>());
      expect([asked, downloader.started], [[Uri.parse('filestore:file-6')], isEmpty]);
      link.complete(_link);
      await run;
      expect([downloader.started.single.url, downloader.started.single.taskId], [_link, 'digit_installer.6.sha-6']);
    });
    test('every start asks for a new link', () async {
      var n = 0;
      final installer = build(link: (_, __) async => Uri.parse('https://storage.example.org/${++n}'))..adopt(_release(6));
      await installer.download();
      await installer.download();
      expect(downloader.started.map((r) => r.url.path), ['/1', '/2']);
    });
    test('without a link function: the address of the release, and "initializing" too', () async {
      await (build()..adopt(_release(6))).download();
      expect(downloader.started.single.url, Uri.parse('filestore:file-6'));
      expect(states.single, isA<UpdateInitializing>());
    });
    test('a link that fails is a failed download, never an exception', () async {
      const closed = NetworkFailure('closed', null, 403);
      for (final (thrown, kind) in [
        (closed, same(closed)), (_dropped, _network()), (_looped, _network()), (const HandshakeException('clock'), _network()),
        (StateError('see $_link'), isA<UnknownFailure>()),
      ]) {
        await (build(link: (_, __) async => throw thrown)..adopt(_release(6))).download();
        expect(_reason(states.last), kind);
        _expectNoAddress(_reason(states.last));
      }
      expect(downloader.started, isEmpty);
    });
    test('slow network: a link that comes after the limit starts nothing', () async {
      await (build(link: resolve, limit: _short)..adopt(_release(6))).download();
      expect(_reason(states.last), _network());
      final count = states.length;
      link.complete(_link);
      await pumpEventQueue();
      expect([downloader.started, states.length], [isEmpty, count]);
    });
    test('cancel while the link is awaited: cancelled, passed on, and the next download works', () async {
      final installer = build(link: resolve)..adopt(_release(6));
      final run = installer.download();
      await installer.cancelDownload();
      link.complete(_link);
      await run;
      expect(_reason(states.last), isA<UserCancelled>());
      expect([downloader.started, downloader.cancelled], [isEmpty, ['digit_installer.6.sha-6']]);
      await installer.download();
      expect(downloader.started, hasLength(1));
    });
    test('another release meanwhile: cancelled. The same release with new notes: goes on', () async {
      for (final (next, starts) in [(_release(7), 0), (_release(6, notes: 'new'), 1)]) {
        link = Completer();
        final installer = build(link: resolve)..adopt(_release(6));
        final run = installer.download();
        installer.adopt(next);
        link.complete(_link);
        await run;
        expect(downloader.started, hasLength(starts));
        expect(states.last, starts == 0 ? isA<UpdateFailed>() : isA<UpdateInitializing>());
      }
    });
    test('a second download takes over: one start, with its own link, and no failure', () async {
      for (final firstFails in [false, true]) {
        final first = link = Completer();
        final installer = build(link: resolve)..adopt(_release(6));
        final runs = [installer.download()];
        link = Completer()..complete(_link);
        runs.add(installer.download());
        await runs.last;
        firstFails ? first.completeError(_dropped) : first.complete(Uri.parse('https://storage.example.org/old'));
        await Future.wait(runs);
        expect(states, everyElement(isA<UpdateInitializing>()));
      }
      expect(downloader.started.map((r) => r.url), [_link, _link], reason: 'one start in each round');
    });
    test('dispose while the link is awaited: no exception, no start', () async {
      for (final fails in [false, true]) {
        link = Completer();
        final installer = build(link: resolve)..adopt(_release(6));
        final run = installer.download();
        installer.dispose();
        fails ? link.completeError(_dropped) : link.complete(_link);
        await run;
        expect([downloader.started, states.length], [isEmpty, 1]);
      }
    });
  });

  group('another release is adopted while the old file comes', () {
    final original = DigitInstallerPlatform.instance;
    tearDown(() => DigitInstallerPlatform.instance = original);
    for (final (moment, laterDownload) in [('during the download', false), ('during the download', true), ('during the file check', false)]) {
      test('$moment${laterDownload ? ', and its own download runs' : ''}: the old file is not kept', () async {
        final platform = _SlowCheck();
        DigitInstallerPlatform.instance = platform;
        final feed = StreamController<downloads.DownloadState>();
        downloader.answer = () => feed.stream;
        final installer = build()..adopt(_release(6));
        final old = installer.download();
        if (moment == 'during the file check') {
          feed.add(const downloads.DownloadCompleted('old.apk'));
          await pumpEventQueue();
          expect(states.last, isA<UpdateVerifying>());
        }
        installer.adopt(_release(7));
        downloader.answer = () => const Stream.empty();
        if (laterDownload) await installer.download();
        states.clear();
        if (moment == 'during the download') feed.add(const downloads.DownloadCompleted('old.apk'));
        platform.checked.complete();
        await feed.close();
        await old;
        expect(installer.lastFilePath, isNull);
        expect(states.map((s) => (s as UpdateFailed).reason), laterDownload ? isEmpty : [isA<UserCancelled>()]);
      });
    }
  });

  test('a downloader that breaks or fails ends in a state without an address', () async {
    for (final (answer, kind) in <(Stream<downloads.DownloadState>, Matcher)>[
      (Stream.error(_dropped), _network()),
      (Stream.error(StateError('see $_link')), isA<UnknownFailure>()),
      (Stream.value(downloads.DownloadFailed(downloads.DownloadNetworkFailure('$_dropped', _dropped))), _network()),
      (Stream.value(downloads.DownloadFailed(downloads.DownloadUnknownFailure(StateError('see $_link')))), isA<UnknownFailure>()),
    ]) {
      downloader.answer = () => answer;
      await (build()..adopt(_release(6))).download();
      expect(_reason(states.last), kind);
      _expectNoAddress(_reason(states.last));
    }
  });

  test('a build without asserts: a loader wins, and with neither the check fails', () async {
    Future<UpdateState> check(DigitInstallerConfig config) =>
        DigitInstaller(config, downloader: downloader, httpClient: client).fetchLatest(currentVersionCode: 5, currentVersion: '2.0.5');
    expect(await check(_Unchecked(url: _link, loader: (_) async => _record(6))), isA<UpdateAvailable>());
    expect(_reason(await check(_Unchecked())), isA<UnknownFailure>());
  });

  test('the headers are not asked for a loader or a link, and still go to the downloader', () async {
    var asked = 0;
    Future<Map<String, String>> headers() async {
      asked++;
      return const {};
    }

    final installer = DigitInstaller(
      DigitInstallerConfig(
          manifestLoader: (_) async => _record(6), downloadUrlResolver: (_, __) async => _link, headersBuilder: headers),
      downloader: downloader, httpClient: client);
    await installer.checkForUpdate(currentVersionCode: 5, currentVersion: '2.0.5');
    await installer.download();
    expect(asked, 0);
    expect(downloader.started.single.headersBuilder, same(headers));
    expect(downloader.started.single.expectedSha256, 'sha-6', reason: 'the checksum comes from the release');
  });

  test('an address without "https://" is not shown either', () async {
    final bare = Uri.parse('/a.apk?sig=SECRET');
    final records = <Future<Map<String, dynamic>?> Function()>[
      () async => throw HttpException('Connection closed', uri: bare),
      () async => throw FormatException('Invalid port', '$bare'),
      () async => throw StateError('see HTTPS://storage.example.org/a.apk?sig=SECRET'),
      () async => {..._record(6), 'downloadUrl': '//storage.example.org:port/a.apk?sig=SECRET'},
    ];
    for (final record in records) {
      final reason = _reason(await build(load: (_) => record()).fetchLatest(currentVersionCode: 5, currentVersion: '2.0.5'));
      expect(reason, anyOf(isA<UnknownFailure>(), isA<ManifestParseFailure>()));
      _expectNoAddress(reason);
    }
  });

  test('a cancel wins over a link that fails, so nothing restarts by itself', () async {
    final link = Completer<Uri>();
    final installer = build(link: (_, __) => link.future)..adopt(_release(6));
    final run = installer.download();
    await installer.cancelDownload();
    link.completeError(_dropped);
    await run;
    expect(_reason(states.last), isA<UserCancelled>());
  });

  test('a downloader that throws at once ends in a state too', () async {
    downloader.answer = () => throw StateError('no engine');
    await (build()..adopt(_release(6))).download();
    expect(_reason(states.last), isA<UnknownFailure>());
  });

  test('dispose during the download: later reports and errors go nowhere', () async {
    final feed = StreamController<downloads.DownloadState>();
    downloader.answer = () => feed.stream;
    final installer = build()..adopt(_release(6));
    final run = installer.download();
    await pumpEventQueue();
    installer.dispose();
    feed..add(const downloads.DownloadStarting())..addError(_dropped);
    unawaited(feed.close());
    await run;
    expect(states.single, isA<UpdateInitializing>());
  });

  group('the verified file', () {
    final original = DigitInstallerPlatform.instance;
    late Directory folder;
    late File apk;
    setUp(() {
      folder = Directory.systemTemp.createTempSync('loader_and_link_test');
      apk = File('${folder.path}/old.apk')..writeAsBytesSync([1]);
    });
    tearDown(() {
      DigitInstallerPlatform.instance = original;
      folder.deleteSync(recursive: true);
    });

    test('is forgotten when a new download begins, also when no link comes', () async {
      DigitInstallerPlatform.instance = _SlowCheck()..checked.complete();
      downloader.answer = () => Stream.value(downloads.DownloadCompleted(apk.path));
      var fails = false;
      final installer = build(link: (_, __) async => fails ? throw _dropped : _link)..adopt(_release(6));
      await installer.download();
      expect(installer.lastFilePath, apk.path);
      fails = true;
      await installer.download();
      expect(installer.lastFilePath, isNull);
    });

    test('of a replaced release is never kept, also when that release comes back', () async {
      DigitInstallerPlatform.instance = _SlowCheck()..checked.complete();
      final feed = StreamController<downloads.DownloadState>();
      downloader.answer = () => feed.stream;
      final installer = build()..adopt(_release(6));
      final run = installer.download();
      installer..adopt(_release(7))..adopt(_release(6));
      feed.add(downloads.DownloadCompleted(apk.path));
      await feed.close();
      await run;
      expect(installer.lastFilePath, isNull);
      expect(_reason(states.last), isA<UserCancelled>());
    });

    test('no report of a replaced release is passed on: its last word is "cancelled"', () async {
      const progress = downloads.DownloadProgress(
          bytesReceived: 1, totalBytes: 2, bytesPerSecond: 0, chunksTotal: 1, chunksCompleted: 0);
      for (final breaks in [false, true]) {
        final feed = StreamController<downloads.DownloadState>();
        downloader.answer = () => feed.stream;
        final installer = build()..adopt(_release(6));
        final run = installer.download();
        installer.adopt(_release(7));
        states.clear();
        feed
          ..add(const downloads.DownloadStarting())
          ..add(const downloads.DownloadInProgress(progress))
          ..add(const downloads.DownloadPaused(progress))
          ..add(const downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset')));
        await pumpEventQueue();
        expect(feed.hasListener, isTrue, reason: 'it reads on: the file may stay for later');
        expect(states, isEmpty, reason: 'the last word comes at the end');
        if (breaks) feed.addError(_dropped);
        unawaited(feed.close());
        await run;
        expect(states.map(_reason), [isA<UserCancelled>()], reason: breaks ? 'the stream broke' : 'the stream ended');
      }
    });

    // "Stop waiting", then "Try again": Android keeps one download, and both
    // calls hear of it.
    test('two running downloads of one release: the newer one reports, once', () async {
      const lost = downloads.DownloadFailed(downloads.DownloadNetworkFailure('reset'));
      final done = downloads.DownloadCompleted(apk.path);
      for (final (report, breaks) in [(done, false), (lost, false), (lost, true)]) {
        DigitInstallerPlatform.instance = _SlowCheck()..checked.complete();
        final feeds = <StreamController<downloads.DownloadState>>[];
        downloader.answer = () => (feeds..add(StreamController())).last.stream;
        final installer = build()..adopt(_release(6));
        final runs = [installer.download(), installer.download()];
        await pumpEventQueue();
        states.clear();
        for (final feed in feeds) {
          breaks ? feed.addError(_dropped) : feed.add(report);
          unawaited(feed.close());
        }
        await Future.wait(runs);
        expect(feeds, hasLength(2));
        expect(states, report == done ? [isA<UpdateVerifying>(), isA<UpdateVerified>()] : [isA<UpdateFailed>()]);
      }
    });

    test('a second download that waits for its link does not silence the first; from its start on it does', () async {
      final platform = _SlowCheck();
      DigitInstallerPlatform.instance = platform;
      final feeds = [StreamController<downloads.DownloadState>(), StreamController<downloads.DownloadState>()];
      downloader.answer = () => feeds[downloader.started.length - 1].stream;
      final links = [Completer<Uri>()..complete(_link), Completer<Uri>()];
      var asked = 0;
      final installer = build(link: (_, __) => links[asked++].future)..adopt(_release(6));
      final runs = [installer.download()];
      await pumpEventQueue();
      runs.add(installer.download());
      states.clear();
      feeds.first.add(downloads.DownloadCompleted(apk.path));
      await pumpEventQueue();
      expect(states, [isA<UpdateVerifying>()]);
      links.last.complete(_link); // The second one starts during the check of the first.
      await pumpEventQueue();
      platform.checked.complete();
      await pumpEventQueue();
      expect(states, [isA<UpdateVerifying>()], reason: 'the first one has nothing more to say');
      expect(installer.lastFilePath, isNull);
      feeds.last.add(downloads.DownloadCompleted(apk.path));
      for (final feed in feeds) {
        unawaited(feed.close());
      }
      await Future.wait(runs);
      expect(states, [isA<UpdateVerifying>(), isA<UpdateVerifying>(), isA<UpdateVerified>()]);
      expect(installer.lastFilePath, apk.path);
    });

    test('the signing key in the record may be written with capitals, colons and spaces', () async {
      DigitInstallerPlatform.instance = _SlowCheck(key: '0a1b2c')..checked.complete();
      downloader.answer = () => Stream.value(downloads.DownloadCompleted(apk.path));
      for (final (written, ok) in [('0a1b2c', true), (' 0A:1B:2C', true), ('0A 1B 2C', true), ('0a1b2d', false), ('', false)]) {
        apk.writeAsBytesSync([1]);
        final installer = build()..adopt(UpdateManifest.fromJson({..._record(6), 'signingCertSha256': written}));
        await installer.download();
        expect(states.last, ok ? isA<UpdateVerified>() : isA<UpdateFailed>(), reason: '"$written"');
        if (!ok) expect(_reason(states.last), isA<SignatureMismatch>());
        expect(apk.existsSync(), ok);
      }
    });

    test('a file check that fails for a replaced release says nothing; a refused file is still deleted', () async {
      for (final error in [StateError('no answer'), null]) {
        final platform = _BadCheck()..error = error;
        DigitInstallerPlatform.instance = platform;
        downloader.answer = () => Stream.value(downloads.DownloadCompleted(apk.path));
        final installer = build()..adopt(_release(6));
        final run = installer.download();
        await pumpEventQueue();
        expect(states.last, isA<UpdateVerifying>());
        installer.adopt(_release(7));
        states.clear();
        platform.checked.complete();
        await run;
        expect(states.map(_reason), [isA<UserCancelled>()]);
        expect(apk.existsSync(), error != null);
      }
    });
  });
}
