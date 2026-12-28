import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import 'failures.dart';
import 'phone_reader.dart';
import 'release_rules.dart';
import 'server_client.dart';
import 'settings.dart';

abstract class Console {
  /// Standard output: only the one line with the result.
  void out(String line);

  /// Standard error: everything else.
  void info(String line);

  /// Asks on standard error. Null: the input has ended.
  String? ask(String question);
}

/// Runs [work] and gives its exit code. An error outside of every `await` ends with 1, and only its type is shown: its
/// text can hold an address. How far [work] came is not known here, so the last line says to look.
Future<int> guarded(Future<int> Function() work, void Function(String line) info) {
  final done = Completer<int>();
  runZonedGuarded(() async {
    final code = await work();
    if (!done.isCompleted) done.complete(code);
  }, (e, _) {
    info(_fault(e));
    if (done.isCompleted) return;
    info('It is not known what this run changed on the server. A change can have been sent, and it may still arrive. '
        'Run "check" in a few minutes, before anything else.');
    done.complete(1);
  });
  return done.future;
}

String _fault(Object e) => 'A fault in this tool (${e.runtimeType}).';

/// Runs one mode and gives the exit code: 0 done, 1 stopped, 2 used in a wrong way. Never throws. [args] are only the
/// mode and `--full`; all values come from [environment]. A login in the arguments could be seen by other programs.
Future<int> run(
  List<String> args, {
  required Map<String, String> environment,
  required Console console,
  Settings? settings,
  DateTime Function() now = DateTime.now,
}) async {
  final job = _Job(environment, console, now);
  try {
    job.settings = settings ?? Settings.fromEnvironment(environment);
    return await switch (args) {
      ['publish'] => job.publish(),
      ['unlock'] => job.change('unlock'),
      ['retire'] => job.change('retire'),
      ['check'] => job.check(full: false),
      ['check', '--full'] => job.check(full: true),
      _ => throw const UsageError('Use one of the modes publish, unlock, retire or check.'),
    };
  } on UsageError catch (e) {
    return job.stopped(e.text, code: 2);
  } on Stop catch (e) {
    return job.stopped(e.text);
  } on ServerFailure catch (e) {
    return job.stopped(e.text);
  } catch (e) {
    return job.stopped(_fault(e));
  }
}

/// How far a run came. [text] is what a person must know after a stop.
enum _Reached {
  nothing('Nothing was changed on the server.'),
  uploaded('The APK was uploaded, but the release record was not changed. Phones see what they saw before.'),
  sent('The change was sent. It may still arrive. Run "check" in a few minutes, before anything else.'),
  sameAlready('No change was sent: the record is like this already. It may still arrive. '
      'Run "check" in a few minutes, before anything else.');

  const _Reached(this.text);
  final String text;
}

class _Job {
  _Job(this.environment, this.console, this.now);
  final Map<String, String> environment;
  final Console console;
  final DateTime Function() now;
  late final Settings settings;
  _Reached reached = _Reached.nothing;

  int stopped(String text, {int code = 1}) {
    console
      ..info('STOP: $text')
      ..info(reached.text);
    return code;
  }

  // ---- values and answers

  /// Null: not set, or blank.
  String? value(String key) {
    final text = (environment[key] ?? '').trim();
    return text.isEmpty ? null : text;
  }

  String need(String key) => value(key) ?? (throw UsageError('$key is not set.'));

  bool flag(String key) => switch (value(key)) {
        null => false,
        'yes' => true,
        _ => throw UsageError('$key must be yes, or not set.'),
      };

  /// From the environment, else typed. An empty typed answer is an answer; the end of the input is none.
  String answer(String key, String question, {String hint = ''}) =>
      value(key) ?? console.ask(question)?.trim() ?? (throw Stop('$hint$key is not set, and nobody typed an answer.'));

  /// A wrong value in a setting is wrong use, not a stop.
  T setting<T>(T Function() read) {
    try {
      return read();
    } on Stop catch (e) {
      throw UsageError(e.text);
    }
  }

  String? notesFile() {
    final path = value('RELEASE_NOTES_FILE');
    if (path == null) return null;
    try {
      // This also takes a byte order mark away.
      final text = utf8.decode(File(path).readAsBytesSync()).replaceAll('\r\n', '\n').trim();
      return text.isEmpty ? throw const UsageError('RELEASE_NOTES_FILE is empty.') : text;
    } on FileSystemException {
      throw const UsageError('RELEASE_NOTES_FILE cannot be read.');
    } on FormatException {
      throw const UsageError('RELEASE_NOTES_FILE is not UTF-8 text.');
    }
  }

  /// Phones use the path in the APK. Another one here would test something that no phone does.
  void checkPath(ApkFacts apk) {
    String bare(String path) => path.replaceAll(RegExp(r'^/+|/+$'), '');
    final path = value('MDMS_API_PATH');
    if (path == null || bare(path) == bare(apk.mdmsPath)) return;
    throw UsageError('MDMS_API_PATH is not the path in the APK (${apk.mdmsPath}). '
        'For publish the APK decides, because phones use its path. Take MDMS_API_PATH out.');
  }

  /// The modes without an APK get these three as arguments of the script.
  ({Uri server, String tenant, String package}) target() {
    final server = need('APP_RELEASE_SERVER');
    if (!isServerAddress(server)) {
      throw const UsageError('The server must start with https:// and have no user, "?" or "#".');
    }
    return (server: Uri.parse(server), tenant: need('APP_RELEASE_TENANT'), package: need('APP_RELEASE_PACKAGE'));
  }

  /// A wrong password counts against the account, so nothing here tries a second time.
  Future<Login> login(ServerClient client) {
    final password = environment['PUBLISHER_PASSWORD'] ?? '';
    if (password.isEmpty) throw const UsageError('PUBLISHER_PASSWORD is not set.');
    return client.login(need('PUBLISHER_USER'), password);
  }

  // ---- confirmation

  static String nameOf(Uri server) => server.hasPort ? '${server.host}:${server.port}' : server.host;

  /// Before the login: the password must not go to a server that the person did not mean.
  void checkConfirm(Uri server, String tenant) {
    final name = '${nameOf(server)}/$tenant', set = value('CONFIRM');
    if (set != null && set != name) throw UsageError('CONFIRM is not $name.');
  }

  void confirm(
    String mode,
    Uri server,
    String tenant, {
    required Map<String, dynamic> next,
    required ReleaseRecord? live,
    required StoredRecord? before,
    List<String> repaired = const [],
    String? file,
    String? recordPath,
  }) {
    final upload = settings.uploadBaseUrl;
    console.info(summary(
      mode: mode,
      serverName: nameOf(server),
      tenantId: tenant,
      next: ReleaseRecord(next),
      live: live,
      liveIsActive: before?.isActive ?? true,
      repaired: repaired,
      file: file,
      recordPath: recordPath,
      uploadServer: upload == null ? null : nameOf(upload),
    ));
    final name = '${nameOf(server)}/$tenant';
    if (answer('CONFIRM', 'Type $name to go on: ') != name) throw const Stop('Not confirmed.');
  }

  // ---- the modes

  Future<int> publish() async {
    // Everything that can be wrong before the first request.
    final apk = ApkFacts.parse(need('APP_RELEASE_FACTS'));
    final file = File(need('APP_RELEASE_APK'));
    if (!file.existsSync() || file.lengthSync() != apk.size) {
      throw const Stop('The APK is not there, or it changed since it was read. Run again.');
    }
    setting(() => requiredAnswer(value('REQUIRED') ?? ''));
    final lockSetting = setting(() => lockAnswer(value('LOCK_HOME') ?? ''));
    final minutes = value('CHECK_INTERVAL');
    final interval = minutes == null ? null : setting(() => checkInterval(minutes));
    final firstRelease = flag('FIRST_RELEASE'), repair = flag('REPAIR');
    final address = value('DOWNLOAD_URL');
    if (address != null && !isServerAddress(address)) {
      throw const UsageError('DOWNLOAD_URL must start with https:// and be an address that does not end: '
          'no user, no "?" and no "#". A signed link ends.');
    }
    final fileNotes = notesFile();
    checkPath(apk);
    final server = Uri.parse(apk.baseUrl);
    checkConfirm(server, apk.tenantId);

    final client = ServerClient(settings, baseUrl: server, tenantId: apk.tenantId);
    final phone = PhoneReader(settings, baseUrl: server, tenantId: apk.tenantId, recordPath: apk.mdmsPath);
    final firstLogin = await login(client);
    final before = await client.findRecord(firstLogin, apk.packageName);
    final live = compareWithLive(apk, before == null ? null : ReleaseRecord(before.data),
        firstRelease: firstRelease, repair: repair);

    final required = requiredAnswer(answer('REQUIRED', 'Is this release required for every older build? [y/N/clear] '));
    final below = requiredBelowFor(required, versionCode: apk.versionCode, carry: live.carry);
    final lock = below == null ? lockSetting : askLock(liveLocks: live.live?.lockHome == true);
    final notes =
        fileNotes ?? (live.sameApk ? null : answer('RELEASE_NOTES_FILE', 'Release notes in one line (empty: none): '));
    Map<String, dynamic> next(String url) => recordForPublish(
        apk: apk,
        live: live,
        downloadUrl: url,
        requiredBelow: below,
        lockHome: lock,
        releaseNotes: notes,
        checkInterval: interval);
    confirm('publish', server, apk.tenantId,
        next: next(''), // the summary does not show the address
        live: live.live,
        before: before,
        repaired: live.repaired,
        file: 'v${apk.version} (${apk.size} bytes${sizeChange(apk.size, live.live)}, sha256 ${apk.sha256})',
        recordPath: plain(apk.mdmsPath));

    // An address that DOWNLOAD_URL would refuse is not kept: a signed link works now and ends later.
    final liveUrl = live.sameApk ? live.live?.text('downloadUrl') : null;
    final old = liveUrl != null && (liveUrl.startsWith('filestore:') || isServerAddress(liveUrl)) ? liveUrl : null;
    final String url;
    if (old != null && (address == null || address == old) && await stillWorks(phone, old, apk)) {
      url = old;
    } else {
      url = address ?? await upload(client, firstLogin, file, apk);
      console.info('Downloading it back as a phone does ...');
      await phone.verifyFile(url, size: apk.size, sha256: apk.sha256);
    }
    return write('published', client, phone, apk.packageName, before, next(url));
  }

  bool askLock({required bool liveLocks}) {
    const live = 'The live release locks Home. ';
    return lockAnswer(answer('LOCK_HOME', '${liveLocks ? live : ''}Lock Home on older builds until they update? [y/N] ',
        hint: liveLocks ? '${live}Set LOCK_HOME=yes or LOCK_HOME=no. ' : ''));
  }

  Future<bool> stillWorks(PhoneReader phone, String url, ApkFacts apk) async {
    try {
      await phone.verifyFile(url, size: apk.size, sha256: apk.sha256);
      console.info('This APK is on the server already.');
      return true;
    } on ServerFailure catch (e) {
      // Without a link from the file service, a new upload helps nobody. The storage or another host can be gone.
      if (e is NoAnswer && e.what == PhoneReader.getLink) rethrow;
      console.info('The APK of the live record cannot be used. ${e.text}');
      return false;
    }
  }

  /// A build can replace the file while the person answers. The download afterwards finds that too, but only after the
  /// whole upload, and then the text would name the server.
  Future<void> stopIfChanged(File file, ApkFacts apk) async {
    String? sum;
    try {
      sum = '${await crypto.sha256.bind(file.openRead()).first}';
    } on FileSystemException {
      // It is not there, or a build writes it now.
    }
    if (sum == apk.sha256) return;
    throw const Stop('The APK is not there, or it changed after the check. '
        'Check it again with tools/release/check_apk.sh.');
  }

  Future<String> upload(ServerClient client, Login login, File file, ApkFacts apk) async {
    await stopIfChanged(file, apk);
    final size = apk.size;
    console.info('Uploading ${size >> 20} MB ...');
    var tenths = 0;
    final id = await client.upload(login, file, size: size, onProgress: (bytes) {
      final now = bytes * 10 ~/ size;
      if (now > tenths) console.info('  ${(tenths = now) * 10} %');
    });
    reached = _Reached.uploaded;
    return 'filestore:$id';
  }

  /// `unlock` and `retire`.
  Future<int> change(String mode) async {
    final (:server, :tenant, :package) = target();
    checkConfirm(server, tenant);
    final client = ServerClient(settings, baseUrl: server, tenantId: tenant);
    final before = await client.findRecord(await login(client), package);
    if (before == null) throw const Stop('There is no release record for this server, tenant and package.');
    final live = ReleaseRecord(before.data);
    if (!live.belongsTo(baseUrl: '$server', tenantId: tenant, packageName: package)) {
      throw const Stop('The live record names another server, tenant or package, so phones ignore it. '
          'Use publish with REPAIR=yes.');
    }
    final next = mode == 'unlock' ? recordForUnlock(live) : recordForRetire(live);
    // Only what stops phones from reading it: a release that they cannot install may hold Home locked.
    final broken = ReleaseRecord(next).unparsableForPhones;
    if (broken.isNotEmpty) {
      throw Stop('Phones cannot read the live record: ${broken.join(', ')}. Use publish with REPAIR=yes.');
    }
    confirm(mode, server, tenant, next: next, live: live, before: before);
    final phone = PhoneReader(settings, baseUrl: server, tenantId: tenant);
    return write(mode == 'unlock' ? 'unlocked' : 'retired', client, phone, package, before, next);
  }

  Future<int> check({required bool full}) async {
    final (:server, :tenant, :package) = target();
    int bad(String why) {
      console.out('NOT OK $package: $why');
      return 1;
    }

    try {
      final phone = PhoneReader(settings, baseUrl: server, tenantId: tenant);
      final data = await phone.readRecord(package);
      if (data == null) return bad('phones find no release record.');
      final record = ReleaseRecord(data);
      final broken = record.unreadableForPhones;
      if (broken.isNotEmpty) return bad('phones cannot read the record: ${broken.join(', ')}.');
      if (!record.belongsTo(baseUrl: '$server', tenantId: tenant, packageName: package)) {
        return bad('the record is for another server or tenant.');
      }
      final url = record.text('downloadUrl')!, sha256 = record.text('sha256')!, size = record.number('size');
      if (!record.isRetired) {
        await phone.probeFile(url, size: size);
        if (full) await phone.verifyFile(url, size: size, sha256: sha256);
      }
      final notReadable = record.requiredBelow == null && data['requiredBelowVersionCode'] != null;
      console.out('OK $package ${releaseName(record)}, '
          '${notReadable ? 'requirement not readable' : requirement(record)}, ${homeLock(record)}, '
          'file ${sha256.substring(0, 12)}');
      return 0;
    } on ServerFailure catch (e) {
      return bad(e.text);
    } catch (e) {
      return bad(_fault(e)); // the alert needs its one line also now
    }
  }

  static String requirement(ReleaseRecord record) =>
      record.requiredBelow == null ? 'not required' : 'required below ${record.requiredBelow}';

  /// Phones lock Home only on builds that must update.
  static String homeLock(ReleaseRecord record) =>
      record.lockHome && record.requiredBelow != null ? 'Home locked' : 'Home not locked';

  // ---- the change

  /// The only place that changes the record, and it sends one change. [before] is the record that the person saw.
  Future<int> write(String done, ServerClient client, PhoneReader phone, String package, StoredRecord? before,
      Map<String, dynamic> next) async {
    // The first login can have ended during a slow upload.
    final secondLogin = await login(client);
    final again = await client.findRecord(secondLogin, package);
    if (!sameJson(before?.envelope, again?.envelope)) {
      throw const Stop('Somebody changed the release record during this run. Talk to that person, then run again.');
    }
    // Phones can be behind, so they may see one of these for a while. Of an inactive record they see nothing.
    final old = [before?.data, if (before?.isActive == false) null];
    try {
      old.add(await phone.readRecord(package));
    } on ServerFailure catch (e) {
      // A new release that phones cannot read helps nobody. But a lock must go away also while the server is slow.
      if (done == 'published') rethrow;
      console.info('${e.text} The change is sent all the same.');
    }

    if (before != null && before.isActive && differences(before.data, next).isEmpty) {
      reached = _Reached.sameAlready;
      await untilPhonesSee(phone, package, next, old);
      console.info('Nothing to change: the live record is like this already, and phones see it.');
      return 0;
    }

    console.info('Changing the release record now. Reading it as phones do takes about a minute, at most 5 ...');
    final earlier = reached;
    reached = _Reached.sent;
    try {
      await (before == null ? client.createRecord(secondLogin, next) : client.updateRecord(secondLogin, before, next));
    } on ServerFailure catch (e) {
      if (e is Refused && e.status < 500 && e.status != 408) {
        reached = earlier;
        rethrow;
      }
      // Nobody knows whether it was stored. Phones show it.
      console.info('${e.text} Reading what phones see now.');
    }
    await untilPhonesSee(phone, package, next, old);
    final record = ReleaseRecord(next);
    console.out([
      '${now().toUtc().toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC',
      done,
      '$package ${releaseName(record)}',
      '${client.baseUrl.host}/${client.tenantId}',
      requirement(record),
      homeLock(record),
      'by ${value('PUBLISHER_USER')}',
    ].join(' | '));
    return 0;
  }

  /// Until [Settings.equalReads] reads in a row, and one more after a longer pause, show exactly [ours].
  Future<void> untilPhonesSee(PhoneReader phone, String package, Map<String, dynamic> ours, List<Object?> old) async {
    final watch = Stopwatch()..start();
    for (var equal = 0; watch.elapsed < settings.visibleLimit;) {
      try {
        final seen = await phone.readRecord(package);
        if (seen != null && differences(seen, ours).isEmpty) {
          if (++equal > settings.equalReads) return;
        } else if (old.any((record) => sameJson(seen, record))) {
          equal = 0;
        } else {
          final what = seen == null
              ? 'none'
              : '${releaseName(ReleaseRecord(seen))}, different in ${differences(seen, ours).map(plain).join(', ')}';
          throw Stop('Phones now see a record that is not the old one and not this one: $what. '
              'Somebody else is changing it. This tool sends no second change. Talk to that person first.');
        }
      } on ServerFailure {
        equal = 0; // not seen yet
      }
      await Future<void>.delayed(equal == settings.equalReads ? settings.lastReadPause : settings.readPause);
    }
    throw const Stop('Phones do not see the change yet.');
  }
}
