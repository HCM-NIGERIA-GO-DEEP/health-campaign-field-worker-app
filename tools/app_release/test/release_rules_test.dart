import 'dart:convert';

import 'package:app_release/src/release_rules.dart';
import 'package:test/test.dart';

// The phone's own parser, so that nobody has to keep a second list of its rules right.
// ignore: avoid_relative_lib_imports
import '../../../packages/digit_installer/lib/src/models/update_manifest.dart';
import 'support/examples.dart';
import 'support/fake_digit_server.dart' show FakeDigitServer;

const facts =
    'PACKAGE=org.egov.app\nVERSION=2.2.115\nVERSION_CODE=115\nCERT_SHA256=$cert\nBASE_URL=https://uat.example.org/\nTENANT_ID=ng\nMDMS_API_PATH=other/v1/_search\n'
    'SHA256=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\nSIZE=1000\n';
Matcher stops(String part) => throwsA(isA<Stop>().having((s) => s.text, 'text', contains(part)));
Map<String, dynamic> publish(ApkFacts apk, ReleaseRecord? old,
    {RequiredAnswer required = RequiredAnswer.no,
    bool lock = false,
    String? notes,
    bool repair = false,
    int? interval}) {
  final live = compareWithLive(apk, old, firstRelease: true, repair: repair);
  return recordForPublish(
      apk: apk,
      live: live,
      downloadUrl: 'filestore:new',
      requiredBelow: requiredBelowFor(required, versionCode: apk.versionCode, carry: live.carry),
      lockHome: lock,
      releaseNotes: notes,
      checkInterval: interval);
}

void main() {
  group('APK facts', () {
    test('are read, also with CRLF and with an unknown line', () {
      final f = ApkFacts.parse('${facts.replaceAll('\n', '\r\n')}NEW=x\r\n');
      expect((f.packageName, f.version, f.versionCode, f.baseUrl, f.tenantId, f.mdmsPath, f.size),
          (app, '2.2.115', 115, 'https://uat.example.org/', 'ng', 'other/v1/_search', 1000));
    });
    test('a value is everything after the first "="; unknown lines do not count, also twice', () {
      final more = facts.replaceFirst('example.org/', 'example.org/a=b=');
      final f = ApkFacts.parse('${more}NEW=1\nNEW=2\n=\nno value\n');
      expect(f.baseUrl, 'https://uat.example.org/a=b=');
      expect((f.certSha256, f.sha256), (cert, 'c' * 64));
    });
    for (final key in [
      'PACKAGE',
      'VERSION',
      'VERSION_CODE',
      'CERT_SHA256',
      'BASE_URL',
      'TENANT_ID',
      'SHA256',
      'SIZE'
    ]) {
      test('$key missing, empty or twice stops', () {
        final line = RegExp('^$key=.*\n', multiLine: true);
        expect(() => ApkFacts.parse(facts.replaceFirst(line, '')), stops('no usable $key'));
        expect(() => ApkFacts.parse(facts.replaceFirst(line, '$key=\n')), stops('no usable $key'));
        expect(() => ApkFacts.parse('$facts${line.firstMatch(facts)![0]}'), stops('$key twice'));
      });
    }
    test('a checksum has exactly 64 characters, 0 to 9 and a to f', () {
      for (final key in ['SHA256', 'CERT_SHA256']) {
        for (final wrong in ['1' * 63, '1' * 65, '${'1' * 63}g']) {
          expect(() => ApkFacts.parse(facts.replaceFirst(RegExp('\n$key=.*\n'), '\n$key=$wrong\n')),
              stops('no usable $key'),
              reason: wrong);
        }
      }
    });
    test('a version code and a size are whole numbers above 0', () {
      for (final key in ['VERSION_CODE', 'SIZE']) {
        for (final wrong in ['0', '-1', '1.0', '0115', '1e3']) {
          expect(() => ApkFacts.parse(facts.replaceFirst(RegExp('\n$key=.*\n'), '\n$key=$wrong\n')),
              stops('no usable $key'),
              reason: wrong);
        }
      }
    });
    test('MDMS_API_PATH: empty means the default of the app; missing, twice or no path stops', () {
      const line = 'MDMS_API_PATH=other/v1/_search\n';
      expect(ApkFacts.parse(facts.replaceFirst(line, 'MDMS_API_PATH=\n')).mdmsPath, 'mdms-v2/v1/_search');
      expect(() => ApkFacts.parse(facts.replaceFirst(line, '')), stops('no usable MDMS_API_PATH'));
      expect(() => ApkFacts.parse(facts.replaceFirst(line, 'MDMS_API_PATH=https://x.example.org/a\n')),
          stops('no usable MDMS_API_PATH'));
      expect(() => ApkFacts.parse('$facts$line'), stops('MDMS_API_PATH twice'));
    });
    test('a server without https stops',
        () => expect(() => ApkFacts.parse(facts.replaceFirst('https:', 'http:')), stops('not an https address')));
  });

  group('compare with the live record', () {
    // name, change of the live record, APK, repair, what happens: null = goes on
    final cases = <(String, Map<String, Object?>, ApkFacts, bool, String?)>[
      ('a higher version', {}, apkWith(), false, null),
      ('the same version, another file', {}, apkWith(code: 114), false, 'versionCode 114 is not above 114'),
      (
        'a lower version than the highest, live is lower',
        {'highestVersionCode': 120},
        apkWith(),
        false,
        'versionCode 115 is not above 120'
      ),
      (
        'after a retire, not above the highest',
        {'versionCode': 0, 'version': 'retired'},
        apkWith(code: 113),
        false,
        'not above 114'
      ),
      ('REPAIR does not lift the version rule', {}, apkWith(code: 113), true, 'not above 114'),
      (
        'server and tenant in other letters, with a slash',
        {'baseUrl': ' HTTPS://Uat.example.org// ', 'tenantId': 'NG'},
        apkWith(),
        false,
        null
      ),
      ('another server', {'baseUrl': 'https://prod.example.org'}, apkWith(), false, 'signing key: baseUrl'),
      ('another tenant', {'tenantId': 'sl'}, apkWith(), false, 'signing key: tenantId'),
      ('another package', {'packageName': 'org.other.app'}, apkWith(), false, 'signing key: packageName'),
      ('the package in other letters', {'packageName': 'org.egov.App'}, apkWith(), false, 'signing key: packageName'),
      ('another key', {'publishedCertSha256': '2' * 64}, apkWith(), false, 'signed with another key'),
      (
        'another key, REPAIR does not help',
        {'publishedCertSha256': '2' * 64},
        apkWith(),
        true,
        'signed with another key'
      ),
      (
        'another key, broken elsewhere, REPAIR does not help',
        {'publishedCertSha256': '2' * 64, 'sha256': gone},
        apkWith(),
        true,
        'signed with another key'
      ),
      (
        'another key, and no package name, REPAIR does not help',
        {'publishedCertSha256': '2' * 64, 'packageName': gone},
        apkWith(),
        true,
        'signed with another key'
      ),
      ('the same key in capital letters', {'publishedCertSha256': 'A' * 64}, apkWith(key: 'a' * 64), false, null),
      (
        'another key of another server, REPAIR',
        {'publishedCertSha256': '2' * 64, 'baseUrl': 'https://prod.example.org'},
        apkWith(),
        true,
        null
      ),
      ('a key that is not readable', {'publishedCertSha256': 'x'}, apkWith(), false, 'broken: publishedCertSha256'),
      ('a key that is not readable, REPAIR', {'publishedCertSha256': 'x'}, apkWith(), true, null),
      ('a checksum that is too short', {'sha256': 'a' * 63}, apkWith(), false, 'broken: sha256'),
      (
        'another server with a higher number, REPAIR',
        {'baseUrl': 'https://prod.example.org', 'highestVersionCode': 900},
        apkWith(),
        true,
        null
      ),
      ('no checksum', {'sha256': gone}, apkWith(), false, 'broken: sha256'),
      ('version code as text', {'versionCode': '114'}, apkWith(), false, 'broken: versionCode'),
      (
        'version code 114.0, which a phone cannot read',
        {'versionCode': 114.0},
        apkWith(),
        false,
        'broken: versionCode'
      ),
      ('no highest number', {'highestVersionCode': gone}, apkWith(), false, 'broken: highestVersionCode'),
      (
        'the highest number is below the version',
        {'highestVersionCode': 113},
        apkWith(),
        false,
        'broken: highestVersionCode'
      ),
      (
        'the highest number is below the version, REPAIR with the live version',
        {'highestVersionCode': 113},
        apkWith(code: 114),
        true,
        'not above 114'
      ),
      (
        'no version code, REPAIR with the highest one',
        {'versionCode': gone},
        apkWith(code: 114),
        true,
        'not above 114'
      ),
      ('no certificate', {'publishedCertSha256': gone}, apkWith(), false, 'broken: publishedCertSha256'),
      ('broken, REPAIR', {'sha256': gone, 'versionCode': '114'}, apkWith(), true, null),
      ('checksum lost, REPAIR with the same version', {'sha256': gone}, apkWith(code: 114), true, null),
      ('checksum lost, REPAIR with a lower version', {'sha256': gone}, apkWith(code: 113), true, 'not above 114'),
    ];
    for (final (name, change, apk, repair, stop) in cases) {
      test(
          name,
          () => stop == null
              ? expect(compareWithLive(apk, live(change), repair: repair).sameApk, isFalse)
              : expect(() => compareWithLive(apk, live(change), repair: repair), stops(stop)));
    }
    test('each field that phones or this tool need: not there, blank, or of a wrong type', () {
      const phones = ['packageName', 'version', 'downloadUrl', 'baseUrl', 'tenantId', 'sha256', 'versionCode'];
      for (final key in [...phones, 'publishedCertSha256', 'highestVersionCode']) {
        for (final wrong in [gone, null, ' ', -1, 114.0, true]) {
          final record = live({key: wrong});
          expect(record.unreadableForPublish, [key], reason: '$key: $wrong');
          expect(record.unreadableForPhones, [if (phones.contains(key)) key], reason: '$key: $wrong');
        }
      }
      expect(live().unreadableForPublish, isEmpty);
    });
    test('an address that phones cannot parse makes the whole record unreadable for them', () {
      for (final wrong in [' filestore:file-1', '"filestore:abc"', '<filestore:abc>', 'https://h.example:port/a.apk']) {
        expect(live({'downloadUrl': wrong}).unreadableForPhones, ['downloadUrl'], reason: wrong);
      }
      expect(live({'downloadUrl': 'https://files.example.org/a.apk'}).unreadableForPhones, isEmpty);
    });
    test('unparsableForPhones names a field exactly when the parser of the phone refuses the record', () {
      var refused = 0, read = 0;
      final values = [gone, null, '', ' ', 'abc', 'a' * 63, 'A' * 64, 'a b', 'filestore:x', ' filestore:x', '"x"']
          .followedBy(['https://h.example:port/a', 'https://h.example/a.apk', 0, 1, -1, 114.0, true, <Object>[], {}]);
      for (final key in ['version', 'versionCode', 'downloadUrl', 'sha256', 'size', 'requiredBelowVersionCode']) {
        for (final value in values) {
          final record = live({key: value});
          var phoneReads = true;
          try {
            UpdateManifest.fromJson(record.data);
          } on Object {
            phoneReads = false;
          }
          phoneReads ? read++ : refused++;
          expect(record.unparsableForPhones, phoneReads ? isEmpty : [key], reason: '$key: $value');
        }
      }
      expect((refused > 40, read > 40), (true, true), reason: '$refused refused, $read read');
    });
    test('signingCertSha256 that is the certificate of the APK stops no phone', () {
      expect(live({'signingCertSha256': cert}).unreadableForPhones, isEmpty);
      expect(live({'signingCertSha256': cert, 'publishedCertSha256': gone}).unreadableForPhones, ['signingCertSha256']);
      // As `keytool` prints it. Phones compare without colons, spaces and capitals.
      final key = 'ab' * 32;
      for (final same in [List.filled(32, 'AB').join(':'), ' ${List.filled(32, 'ab').join(' ')}\n', key.toUpperCase()]) {
        expect(live({'signingCertSha256': same, 'publishedCertSha256': key}).unreadableForPhones, isEmpty, reason: same);
      }
      expect(live({'signingCertSha256': key, 'publishedCertSha256': key.toUpperCase()}).unreadableForPhones, isEmpty);
    });
    test('signingCertSha256: phones obey it and this tool never writes it, so it is named and taken away', () {
      for (final value in ['f' * 64, 5]) {
        final record = live({'signingCertSha256': value});
        expect(record.unreadableForPhones, ['signingCertSha256'], reason: '$value');
        for (final next in [
          publish(apkWith(), record, repair: true),
          recordForUnlock(record),
          recordForRetire(record)
        ]) {
          expect(next.containsKey('signingCertSha256'), isFalse, reason: '$value');
        }
      }
    });
    test('the terminal gets no control characters from the record', () {
      const bad = 'a\u001b[2J\u0007\r\u009b1A\nb';
      expect(releaseName(live({'version': bad})), 'a [2J   1A b (114)');
      final text = summary(
          mode: 'publish',
          serverName: 's',
          tenantId: 'ng',
          live: live({'version': bad, 'requiredBelowVersionCode': bad}),
          next: live({'version': bad, 'releaseNotes': bad, 'publishedCertSha256': bad, 'checkIntervalMinutes': bad}),
          repaired: [bad],
          file: 'f');
      expect(text.replaceAll('\n', ''), isNot(matches(RegExp(r'[\x00-\x1f\x7f-\x9f]'))));
      expect(text, contains('Notes        a [2J   1A\n             b'));
      expect(text, contains('(requirement below a [2J   1A b removed)'));
      expect(
          () => requiredBelowFor(RequiredAnswer.no, versionCode: 115, carry: live({'requiredBelowVersionCode': bad})),
          stops("below 'a [2J   1A b'"));
    });
    test('REPAIR names each field, and only the record of our own app is carried', () {
      final own = compareWithLive(apkWith(), live({'sha256': gone, 'highestVersionCode': 'x'}), repair: true);
      expect(own.repaired, ['sha256', 'highestVersionCode']);
      expect((own.carry == null, own.live == null), (false, false));
      final old = {'baseUrl': 'https://prod.example.org', 'publishedCertSha256': '2' * 64, 'version': 1};
      final other = compareWithLive(apkWith(), live(old), repair: true);
      expect(other.repaired, ['version', 'baseUrl', 'publishedCertSha256']);
      expect((other.carry == null, other.live == null), (true, false));
      expect(compareWithLive(apkWith(), live(), repair: true).repaired, isEmpty);
    });
    test('whose record is it: server and tenant as on the phone, the package exactly', () {
      bool ours({String server = ' HTTPS://uat.example.org//', String tenant = ' NG/ ', String package = app}) =>
          live().belongsTo(baseUrl: server, tenantId: tenant, packageName: package);
      expect([ours(), ours(server: 'https://prod.example.org'), ours(tenant: 'sl'), ours(package: 'org.egov.App')],
          [true, false, false, false]);
    });
    test('the same APK is known, also after a retire; not when a later one was published', () {
      final same = apkWith(code: 114, sha: oldSha);
      expect(compareWithLive(same, live()).sameApk, isTrue);
      expect(compareWithLive(same, live({'sha256': oldSha.toUpperCase()})).sameApk, isTrue);
      expect(compareWithLive(same, ReleaseRecord(recordForRetire(live()))).sameApk, isTrue);
      expect(() => compareWithLive(same, live({'highestVersionCode': 115})), stops('not above 115'));
    });
    test('no record needs FIRST_RELEASE, and FIRST_RELEASE does not help a broken one', () {
      expect(() => compareWithLive(apkWith(), null), stops('FIRST_RELEASE=yes'));
      expect(compareWithLive(apkWith(), null, firstRelease: true).live, isNull);
      expect(() => compareWithLive(apkWith(), live({'sha256': gone}), firstRelease: true), stops('REPAIR=yes'));
    });
  });

  test('each stop ends with what to do', () {
    final another = live({'publishedCertSha256': '2' * 64}), odd = live({'requiredBelowVersionCode': 999});
    for (final (stop, end) in <(void Function(), String)>[
      (
        () => ApkFacts.parse(facts.replaceFirst('PACKAGE', 'X')),
        'Run tools/release/read_apk.sh with this APK and look at its lines.'
      ),
      (() => ApkFacts.parse('${facts}SIZE=1\n'), 'Run tools/release/read_apk.sh with this APK and look at its lines.'),
      (
        () => ApkFacts.parse(facts.replaceFirst('https:', 'http:')),
        'Correct it in the .env of the app and build again.'
      ),
      (() => compareWithLive(apkWith(), null), 'If this is its first release, run again with FIRST_RELEASE=yes.'),
      (
        () => compareWithLive(apkWith(), another),
        'If somebody changed publishedCertSha256 by mistake, correct it in MDMS and run again.'
      ),
      (
        () => compareWithLive(apkWith(), live({'sha256': gone})),
        'If somebody changed it by mistake, run again with REPAIR=yes.'
      ),
      (() => compareWithLive(apkWith(code: 113), live()), 'Raise the version and build again.'),
      (
        () => requiredBelowFor(RequiredAnswer.no, versionCode: 115, carry: odd),
        'Run again with REQUIRED=yes or REQUIRED=clear.'
      ),
      (() => publish(apkWith(), live(), lock: true), 'Run again with REQUIRED=yes, or without LOCK_HOME.'),
    ]) {
      expect(stop, throwsA(isA<Stop>().having((s) => '$s', 'text', endsWith('. $end'))));
    }
  });

  group('required', () {
    test('answers', () {
      for (final (text, answer) in [
        ('y', RequiredAnswer.yes),
        ('Y', RequiredAnswer.yes),
        ('yes', RequiredAnswer.yes),
        ('', RequiredAnswer.no),
        ('n', RequiredAnswer.no),
        ('N', RequiredAnswer.no),
        ('no', RequiredAnswer.no),
        ('clear', RequiredAnswer.clear)
      ]) {
        expect(requiredAnswer(text), answer, reason: text);
      }
      for (final wrong in ['YES', 'Clear', '1', 'y ', 'maybe']) {
        expect(() => requiredAnswer(wrong), stops('REQUIRED must be yes, no or clear'));
      }
    });
    int? below(RequiredAnswer a, [Object? old = gone]) =>
        requiredBelowFor(a, versionCode: 115, carry: live({'requiredBelowVersionCode': old}));
    test('yes: this version. no: keeps the old number. clear: removes it', () {
      expect([below(RequiredAnswer.yes), below(RequiredAnswer.yes, 110), below(RequiredAnswer.yes, 110.5)],
          [115, 115, 115]);
      expect(
          [below(RequiredAnswer.no), below(RequiredAnswer.no, 110), below(RequiredAnswer.no, 115)], [null, 110, 115]);
      expect([
        below(RequiredAnswer.clear),
        below(RequiredAnswer.clear, 110),
        below(RequiredAnswer.clear, 999),
        below(RequiredAnswer.clear, 110.5)
      ], everyElement(isNull));
    });
    for (final odd in [0, -110, 999, 110.5, 110.0, 1e2, 9223372036854775808.0, '110', true, null]) {
      test('no, over a live number written as $odd (${odd.runtimeType}), stops',
          () => expect(() => below(RequiredAnswer.no, odd), stops("builds below '$odd'")));
    }
  });

  test('lock: answers, and only with a requirement', () {
    expect([
      for (final a in ['y', 'Y', 'yes', '', 'n', 'N', 'no']) lockAnswer(a)
    ], [
      true,
      true,
      true,
      false,
      false,
      false,
      false
    ]);
    for (final wrong in ['clear', 'maybe', 'YES']) {
      expect(() => lockAnswer(wrong), stops('LOCK_HOME must be yes or no'));
    }
    expect(() => publish(apkWith(), live(), lock: true), stops('only when it is required'));
    expect(
        () => publish(apkWith(), live({'requiredBelowVersionCode': 110}), required: RequiredAnswer.clear, lock: true),
        stops('only when it is required'));
    expect(publish(apkWith(), live({'requiredBelowVersionCode': 110}), lock: true)['lockHome'], isTrue);
    expect(live({'lockHome': 'true'}).lockHome, isFalse); // as on the phone
  });

  group('the next record', () {
    test('check interval: the new one, else the live one', () {
      final old = live({'checkIntervalMinutes': 30});
      expect((
        publish(apkWith(), old)['checkIntervalMinutes'],
        publish(apkWith(), old, interval: 60)['checkIntervalMinutes'],
        publish(apkWith(), live(), interval: 10)['checkIntervalMinutes']
      ), (
        30,
        60,
        10
      ));
      expect(publish(apkWith(), live()).containsKey('checkIntervalMinutes'), isFalse);
      expect([
        for (final t in ['10', '120']) checkInterval(t)
      ], [
        10,
        120
      ]);
      for (final wrong in ['9', '09', '121', '30.0', '-30', '+30', '0x20', 'x', '']) {
        expect(() => checkInterval(wrong), stops('CHECK_INTERVAL must be a whole number from 10 to 120'),
            reason: wrong);
      }
    });
    test('publish: from the APK. An old lock and old notes are not carried, fields of a later tool are', () {
      final old = live({
        'lockHome': true,
        'requiredBelowVersionCode': 110,
        'checkIntervalMinutes': 30,
        'fieldOfLater': {'a': 1}
      });
      expect(publish(apkWith(), old, notes: 'new notes'), {
        'packageName': app,
        'version': '2.2.115',
        'versionCode': 115,
        'highestVersionCode': 115,
        'downloadUrl': 'filestore:new',
        'sha256': newSha,
        'size': 1000,
        'baseUrl': 'https://uat.example.org/',
        'tenantId': 'ng',
        'publishedCertSha256': cert,
        'releaseNotes': 'new notes',
        'requiredBelowVersionCode': 110,
        'checkIntervalMinutes': 30,
        'fieldOfLater': {'a': 1},
      });
      expect(publish(apkWith(), old), isNot(contains('releaseNotes')));
    });
    test('the same APK with another flag keeps the notes', () {
      final next = publish(apkWith(code: 114, sha: oldSha), live(), required: RequiredAnswer.yes, lock: true);
      expect((next['releaseNotes'], next['requiredBelowVersionCode'], next['lockHome']), ('old notes', 114, true));
    });
    test('publish: new notes replace the old ones, blank notes take them away', () {
      final same = apkWith(code: 114, sha: oldSha);
      expect([
        for (final notes in ['new', ' ']) publish(same, live(), notes: notes)['releaseNotes']
      ], [
        'new',
        null
      ]);
    });
    test('publish: nothing is null, no "mandatory", and the highest number never goes down', () {
      final old = live({'fieldOfLater': null, 'mandatory': true, 'highestVersionCode': 120});
      final next = recordForPublish(
          apk: apkWith(),
          live: Comparison(live: old, carry: old, sameApk: false),
          downloadUrl: 'filestore:new',
          requiredBelow: null,
          lockHome: false,
          releaseNotes: null);
      expect(next.values, everyElement(isNotNull));
      expect((next.containsKey('fieldOfLater'), next.containsKey('mandatory'), next['highestVersionCode']),
          (false, false, 120));
    });
    test(
        'REPAIR over the record of another server takes nothing from it; over our own broken record it keeps what can be read',
        () {
      final other = {'highestVersionCode': 900, 'checkIntervalMinutes': 60, 'requiredBelowVersionCode': 110};
      final fresh = publish(apkWith(), live({'baseUrl': 'https://prod.example.org', ...other}), repair: true);
      expect((fresh['highestVersionCode'], fresh['checkIntervalMinutes'], fresh['requiredBelowVersionCode']),
          (115, null, null));
      final own = publish(
          apkWith(), live({'sha256': gone, 'checkIntervalMinutes': '60', 'requiredBelowVersionCode': 110}),
          repair: true);
      expect((own['highestVersionCode'], own['checkIntervalMinutes'], own['requiredBelowVersionCode']),
          (115, null, 110)); // '60' is a text: MDMS would refuse it
    });
    test(
        'unlock changes only the lock',
        () => expect(
            differences(live({'lockHome': true, 'requiredBelowVersionCode': 114, 'fieldOfLater': 1}).data,
                recordForUnlock(live({'lockHome': true, 'requiredBelowVersionCode': 114, 'fieldOfLater': 1}))),
            ['lockHome']));
    test('retire changes version, versionCode and the lock, and never loses the highest number', () {
      final locked = live({'lockHome': true, 'requiredBelowVersionCode': 114, 'fieldOfLater': 1});
      final next = recordForRetire(locked);
      expect(differences(locked.data, next), ['lockHome', 'version', 'versionCode']);
      expect((next['version'], next['versionCode'], next['requiredBelowVersionCode']), ('retired', 0, 114));
      expect(recordForRetire(live({'highestVersionCode': gone}))['highestVersionCode'], 114);
      expect(recordForRetire(live({'highestVersionCode': 113}))['highestVersionCode'], 114);
      expect(recordForRetire(ReleaseRecord(next)), next);
    });
    test('undo of a retire: the same APK gives the record from before, without the lock', () {
      final locked = live({
        'lockHome': true,
        'requiredBelowVersionCode': 114,
        'size': 1000,
        'baseUrl': 'https://uat.example.org/',
        'downloadUrl': 'filestore:new'
      });
      expect(differences(publish(apkWith(code: 114, sha: oldSha), ReleaseRecord(recordForRetire(locked))), locked.data),
          ['lockHome']);
    });
  });

  test('the fixtures of the app: readable, and the retired one is the other one after a retire', () {
    Map<String, dynamic> fixture(String name) =>
        jsonDecode(FakeDigitServer.repoFile('apps/health_campaign_field_worker_app/test/installer/fixtures/$name')
            .readAsStringSync()) as Map<String, dynamic>;
    final release = ReleaseRecord(fixture('release_record.json'));
    expect(release.unreadableForPublish, isEmpty);
    expect(differences(recordForRetire(release), fixture('retired_record.json')), isEmpty);
  });
  test('is it exactly what was written: order does not count, the kind of a number does', () {
    for (final (written, read, names) in [
      ('{"a": 1, "b": {"x": [1, "y"]}}', '{"b": {"x": [1, "y"]}, "a": 1}', <String>[]),
      ('{"a": 1}', '{"a": 1, "b": null}', <String>[]), // null is "not set" for a phone
      for (final other in ['2', '115.0', '"115"', 'null', 'true'])
        ('{"versionCode": 115}', '{"versionCode": $other}', ['versionCode']),
      ('{"a": [1, 2]}', '{"a": [2, 1]}', ['a']),
      ('{"a": [1]}', '{"a": [1, 2]}', ['a']),
      ('{"a": {"x": 115}}', '{"a": {"x": 115.0}}', ['a']),
      ('{"a": {"x": [115]}}', '{"a": {"x": [115.0]}}', ['a']),
      ('{"a": {}}', '{"a": {"new": 0}}', ['a']),
      ('{"a": 1}', '{"a": 1, "new": 0}', ['new']),
      ('{"b": 1, "a": 1, "old": 0}', '{"a": 2, "b": 2}', ['a', 'b', 'old']),
    ]) {
      Map<String, dynamic> json(String text) => jsonDecode(text) as Map<String, dynamic>;
      expect(differences(json(written), json(read)), names, reason: read);
    }
  });

  group('the summary', () {
    String line(String name, ReleaseRecord? old, Map<String, dynamic> next, {bool active = true}) => summary(
            mode: 'publish',
            serverName: 'uat.example.org',
            tenantId: 'ng',
            next: ReleaseRecord(next),
            live: old,
            liveIsActive: active,
            file: 'v')
        .split('\n')
        .singleWhere((l) => l.startsWith(name))
        .substring(13);
    test('required and lock, in the words of the old script', () {
      final locked = live({'lockHome': true, 'requiredBelowVersionCode': 110});
      expect(
          line('Required', live(), publish(apkWith(), live(), required: RequiredAnswer.yes)), 'for builds below 115');
      expect(line('Required', live(), publish(apkWith(), live())), 'no');
      expect(line('Required', locked, publish(apkWith(), locked, required: RequiredAnswer.clear)),
          'no (requirement below 110 removed)');
      expect(line('Lock Home', locked, publish(apkWith(), locked, lock: true)),
          'yes (builds below 110 cannot start work from Home until they update)');
      expect(line('Lock Home', locked, publish(apkWith(), locked)), "no (the live release's lock is removed)");
      expect(line('Lock Home', live(), publish(apkWith(), live())), 'no');
    });
    test('check interval, only for publish', () {
      String of(Map<String, dynamic> next, {String? file = 'a'}) =>
          summary(mode: 'm', serverName: 's', tenantId: 'ng', next: ReleaseRecord(next), file: file);
      expect(of(publish(apkWith(), live(), interval: 60)), contains('Checks       every 60 minutes'));
      expect(of(publish(apkWith(), live())), contains('Checks       every 10 minutes, the default'));
      expect(of(recordForRetire(live()), file: null), isNot(contains('Checks')));
    });
    test('publish: every line', () {
      final old = live({'sha256': gone});
      final next = ReleaseRecord(publish(apkWith(), old, repair: true, notes: 'one\ntwo'));
      expect(
          summary(
              mode: 'publish',
              serverName: 'uat.example.org',
              tenantId: 'ng',
              next: next,
              live: old,
              repaired: ['sha256', 'version'],
              file: 'a.apk'),
          '''
Mode         publish
Server       uat.example.org
Tenant       ng
Package      org.egov.app
Live now     2.2.114 (114)
After this   2.2.115 (115)
Required     no
Lock Home    no
APK          a.apk
Signing key  $cert
Checks       every 10 minutes, the default
Notes        one
             two
Repairs      sha256, version''');
    });
    test('retire: no line about an APK or a repair', () {
      final old = live({'lockHome': true, 'requiredBelowVersionCode': 110});
      expect(
          summary(
              mode: 'retire',
              serverName: 'uat.example.org',
              tenantId: 'ng',
              next: ReleaseRecord(recordForRetire(old)),
              live: old),
          '''
Mode         retire
Server       uat.example.org
Tenant       ng
Package      org.egov.app
Live now     2.2.114 (114)
After this   retired (highest published: 114)
Required     for builds below 110
Lock Home    no (the live release's lock is removed)''');
    });
    test('a much bigger APK is seen: the size against the live one', () {
      String of(int size, Object? liveSize, {bool retired = false}) {
        final old = live({'size': liveSize});
        return sizeChange(size, retired ? ReleaseRecord(recordForRetire(old)) : old);
      }

      expect(of(120, 100), ', 20% bigger than the live one');
      expect(of(200, 100), ', 100% bigger than the live one');
      expect(of(80, 100), ', 20% smaller than the live one');
      expect(of(14, 14000), ', 99% smaller than the live one');
      expect(of(100, 100), '');
      expect((of(1009, 1000), of(991, 1000)), ('', ''), reason: 'less than 1 %');
      for (final odd in [0, -5, null, 'many', 100.0]) {
        expect(of(100, odd), '', reason: '$odd');
      }
      expect(of(120, 100, retired: true), '', reason: 'nothing is live');
      expect(sizeChange(120, null), '', reason: 'the first release');
    });
    test('what is live now', () {
      expect(line('Live now', null, publish(apkWith(), null)), 'none');
      expect(releaseName(const ReleaseRecord({'versionCode': '114'})), '? (?)');
      expect(releaseName(const ReleaseRecord({'versionCode': 0})), 'retired (highest published: not known)');
      expect(
          line('Live now', live(), publish(apkWith(), live()), active: false), '2.2.114 (114), switched off by hand');
      expect(line('Live now', ReleaseRecord(recordForRetire(live())), publish(apkWith(), live())),
          'retired (highest published: 114)');
    });
  });
}
