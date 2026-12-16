import 'dart:io';

import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/update_decisions.dart';

UpdateManifest _release(int versionCode,
        {String sha = 'sha', String? baseUrl = 'https://uat.example.org', String? tenantId = 'ba'}) =>
    UpdateManifest(
      version: '2.2.$versionCode',
      versionCode: versionCode,
      downloadUrl: Uri.parse('https://example.com/$versionCode.apk'),
      sha256: '$sha-$versionCode',
      baseUrl: baseUrl,
      tenantId: tenantId,
    );

void main() {
  group('recheckDecision', () {
    final shown = _release(116);
    RecheckDecision decide(UpdateState result, {UpdateManifest? on}) =>
        recheckDecision(result, shown: on);

    test('same release', () {
      expect(decide(UpdateAvailable(_release(116)), on: shown), RecheckDecision.same);
    });

    test('a higher version, or anything when the card shows nothing, is newer', () {
      expect(decide(UpdateAvailable(_release(117)), on: shown), RecheckDecision.newer);
      expect(decide(UpdateAvailable(_release(116))), RecheckDecision.newer);
    });

    test('same version code, other file: replaced', () {
      expect(decide(UpdateAvailable(_release(116, sha: 'other')), on: shown), RecheckDecision.replaced);
    });

    test('a lower version code: older (GitHub lag or a rollback)', () {
      expect(decide(UpdateAvailable(_release(115)), on: shown), RecheckDecision.older);
    });

    test('up to date, not found, refused', () {
      expect(decide(const UpdateUpToDate('2.2.113'), on: shown), RecheckDecision.upToDate);
      expect(decide(const UpdateFailed(NetworkFailure('gone', null, 404)), on: shown), RecheckDecision.notFound);
      expect(
        decide(const UpdateFailed(IdentityMismatch(field: IdentityField.baseUrl, expected: 'a', actual: 'b')),
            on: shown),
        RecheckDecision.refused,
      );
    });

    test('failures that say nothing about the release are unreachable', () {
      for (final reason in <UpdateFailure>[
        const NetworkFailure('offline'),
        const NetworkFailure('server error', null, 500),
        const ManifestParseFailure('captive portal page'),
        UnknownFailure(Exception('HandshakeException')),
      ]) {
        expect(decide(UpdateFailed(reason), on: shown), RecheckDecision.unreachable, reason: '$reason');
      }
      expect(decide(const UpdateChecking(), on: shown), RecheckDecision.unreachable);
    });
  });

  group('saved update (offline start)', () {
    const repo = 'owner/repo';
    UpdateManifest? usable(String? raw, {int build = 113, String? refusedKey, String expectedRepo = repo}) =>
        usableSavedUpdate(
          raw,
          repo: expectedRepo,
          currentVersionCode: build,
          expectedBaseUrl: 'https://uat.example.org/',
          expectedTenantId: 'BA',
          refusedKey: refusedKey,
        );

    test('a newer release from this repo, server and tenant is shown', () {
      final raw = encodeSavedUpdate(repo: repo, manifest: _release(116));
      expect(manifestKey(usable(raw)!), manifestKey(_release(116)));
    });

    test('dropped once that build (or a newer one) is installed', () {
      final raw = encodeSavedUpdate(repo: repo, manifest: _release(116));
      expect(usable(raw, build: 116), isNull);
      expect(usable(raw, build: 117), isNull);
    });

    test('dropped for another repo, server or tenant (.env changed between builds)', () {
      expect(usable(encodeSavedUpdate(repo: repo, manifest: _release(116)), expectedRepo: 'owner/other'), isNull);
      expect(usable(encodeSavedUpdate(repo: repo, manifest: _release(116, baseUrl: 'https://prod.example.org'))),
          isNull);
      expect(usable(encodeSavedUpdate(repo: repo, manifest: _release(116, tenantId: 'kb'))), isNull);
    });

    test('dropped when refused', () {
      final raw = encodeSavedUpdate(repo: repo, manifest: _release(116));
      expect(usable(raw, refusedKey: manifestKey(_release(116))), isNull);
    });

    test('nothing saved, unreadable or an old shape gives null, not a crash', () {
      for (final raw in [null, '', 'not json', '[]', '{"repo":"owner/repo"}', '{"repo":"owner/repo","manifest":{}}']) {
        expect(usable(raw), isNull, reason: '$raw');
      }
    });
  });

  group('refusal', () {
    test('round trip', () {
      const reason = IdentityMismatch(field: IdentityField.packageName, expected: 'a', actual: 'b');
      final decoded = decodeRefusal(encodeRefusal('116:sha', reason))!;
      expect(decoded.$1, '116:sha');
      expect(decoded.$2.field, IdentityField.packageName);
      expect(decoded.$2.expected, 'a');
      expect(decoded.$2.actual, 'b');
    });

    test('unreadable gives null', () {
      for (final raw in [null, 'x', '{"key":"k","field":"nope","expected":"","actual":""}']) {
        expect(decodeRefusal(raw), isNull, reason: '$raw');
      }
    });
  });

  group('staleUpdateFiles', () {
    final now = DateTime(2026, 12, 10, 12);
    final old = now.subtract(const Duration(hours: 1));
    DownloadEntry file(String name, [DateTime? modified]) => (name: name, isFile: true, modified: modified ?? old);

    test('deletes other update files and keeps the saved release', () {
      expect(
        staleUpdateFiles([
          file('digit_installer.115.aaa'),
          file('digit_installer.116.bbb'),
        ], keepTaskId: 'digit_installer.116.bbb', now: now),
        ['digit_installer.115.aaa'],
      );
    });

    test('nothing to keep: deletes every old update file', () {
      expect(staleUpdateFiles([file('digit_installer.116.bbb')], now: now), ['digit_installer.116.bbb']);
    });

    test('keeps folders, other files, and files written in the last 2 minutes or "in the future"', () {
      expect(
        staleUpdateFiles([
          (name: 'state', isFile: false, modified: old),
          (name: 'digit_installer.x', isFile: false, modified: old),
          file('other.txt'),
          file('digit_installer.117.ccc', now.subtract(const Duration(seconds: 30))),
          file('digit_installer.118.ddd', now.add(const Duration(days: 1))),
        ], now: now),
        isEmpty,
      );
    });

    test('deleteStaleUpdateFiles works on a real folder and leaves state/ alone', () async {
      final dir = await Directory.systemTemp.createTemp('stale_update_files');
      addTearDown(() => dir.delete(recursive: true));
      final keep = File('${dir.path}/digit_installer.116.bbb')..writeAsStringSync('k');
      final stale = File('${dir.path}/digit_installer.115.aaa')..writeAsStringSync('s');
      final state = Directory('${dir.path}/state')..createSync();
      File('${state.path}/digit_installer.115.aaa.json').writeAsStringSync('{}');

      await deleteStaleUpdateFiles(dir,
          keepTaskId: 'digit_installer.116.bbb', now: DateTime.now().add(const Duration(minutes: 5)));

      expect(keep.existsSync(), isTrue);
      expect(stale.existsSync(), isFalse);
      expect(state.existsSync(), isTrue);
    });

    test('a missing folder is fine', () async {
      await deleteStaleUpdateFiles(Directory('${Directory.systemTemp.path}/no_such_dir_x'), now: DateTime.now());
    });
  });

  group('messages', () {
    test('a tap offline says internet is needed', () {
      expect(actionMessage(UpdateOutcome.noInternet), startsWith('Internet needed'));
    });

    test('a newer release names its version', () {
      expect(actionMessage(UpdateOutcome.newer, version: '2.2.117'), contains('2.2.117'));
    });

    test('nothing to say when the action ran or the card asks', () {
      for (final o in [UpdateOutcome.done, UpdateOutcome.skipped, UpdateOutcome.recordsWaiting]) {
        expect(actionMessage(o), isNull, reason: '$o');
      }
    });

    test('side menu offline with a card names the version found earlier', () {
      expect(
        menuMessage(UpdateOutcome.noInternet, cardShown: true, version: '2.2.116', currentVersion: '2.2.113'),
        allOf(startsWith('Internet needed'), contains('2.2.116')),
      );
      expect(
        menuMessage(UpdateOutcome.noInternet, cardShown: false, currentVersion: '2.2.113'),
        isNot(contains('null')),
      );
    });

    test('side menu up to date names the installed version', () {
      expect(menuMessage(UpdateOutcome.upToDate, cardShown: false, currentVersion: '2.2.113'), contains('2.2.113'));
    });
  });

  group('one tap: a dropped download continues by itself only when that can help', () {
    test('no answer, a passing server problem, or an early end: yes', () {
      expect(resumesByItself(const NetworkFailure('reset')), isTrue);
      expect(resumesByItself(const NetworkFailure('bad gateway', null, 502)), isTrue);
      expect(resumesByItself(const NetworkFailure('server error', null, 500)), isTrue);
      expect(resumesByItself(const NetworkFailure('timeout', null, 408)), isTrue);
      expect(resumesByItself(const NetworkFailure('slow down', null, 429)), isTrue);
      expect(resumesByItself(const DownloadIncomplete(bytesReceived: 5, totalBytes: 10)), isTrue);
    });

    test('the download names its HTTP status only in its text: read from there', () {
      // Both download engines word it like this (BackgroundDownloadService.kt, chunk_worker.dart).
      expect(downloadStatusIn('Unexpected status 404 for ranged request'), 404);
      expect(downloadStatusIn('java.io.IOException: Unexpected status 503 for ranged request'), 503);
      expect(downloadStatusIn('Connection reset'), isNull);
      expect(resumesByItself(const NetworkFailure('Unexpected status 404 for ranged request')), isFalse);
      expect(resumesByItself(const NetworkFailure('Unexpected status 403 for ranged request')), isFalse);
      expect(resumesByItself(const NetworkFailure('Unexpected status 503 for ranged request')), isTrue);
      expect(resumesByItself(const NetworkFailure('Unexpected status 429 for ranged request')), isTrue);
    });

    test('a missing file, a bad file, a refusal or a full disk: no', () {
      expect(resumesByItself(const NetworkFailure('gone', null, 404)), isFalse);
      expect(resumesByItself(const NetworkFailure('forbidden', null, 403)), isFalse);
      expect(resumesByItself(const NetworkFailure('client error', null, 499)), isFalse);
      expect(resumesByItself(const ChecksumMismatch(expectedSha256: 'a', actualSha256: 'b')), isFalse);
      expect(
          resumesByItself(const IdentityMismatch(field: IdentityField.packageName, expected: 'a', actual: 'b')),
          isFalse);
      expect(resumesByItself(const InsufficientStorage()), isFalse);
      expect(resumesByItself(const UserCancelled()), isFalse);
    });
  });

  group('one tap: install without asking again', () {
    test('nothing waits: installs', () {
      expect(installWithoutAsking(pendingNow: 0, consented: 0), isTrue);
      expect(installWithoutAsking(pendingNow: 0, consented: null), isTrue);
    });

    test('no more than agreed to at the tap: installs', () {
      expect(installWithoutAsking(pendingNow: 2, consented: 2), isTrue);
      expect(installWithoutAsking(pendingNow: 1, consented: 2), isTrue);
    });

    test('more than agreed to, any after a 0 at the tap, or an unknown count: asks', () {
      expect(installWithoutAsking(pendingNow: 3, consented: 2), isFalse);
      expect(installWithoutAsking(pendingNow: 1, consented: 0), isFalse);
      expect(installWithoutAsking(pendingNow: 1, consented: null), isFalse);
      expect(installWithoutAsking(pendingNow: null, consented: 5), isFalse);
    });
  });
}
