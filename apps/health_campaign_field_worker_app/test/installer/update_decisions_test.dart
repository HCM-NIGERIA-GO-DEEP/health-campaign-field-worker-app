// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:digit_downloader/digit_downloader.dart' show DownloadProgress;
import 'package:digit_installer/digit_installer.dart';
import 'package:flutter/foundation.dart';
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

UpdateManifest _with(UpdateManifest m, Map<String, Object?> changes) =>
    UpdateManifest.fromJson({...m.toJson(), ...changes});

/// A folder that is there and cannot be deleted.
class _LockedFolder extends Fake implements Directory {
  @override
  Future<bool> exists() async => true;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw const FileSystemException('in use');
}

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

  group('cardChangeFor: the whole table', () {
    // Shown means: on the card, or locks Home.
    const table = {
      // decision: (nothing shown, shown, shown with other content)
      RecheckDecision.newer: (CardChange.show, CardChange.show, CardChange.show),
      RecheckDecision.replaced: (CardChange.show, CardChange.show, CardChange.show),
      RecheckDecision.older: (CardChange.show, CardChange.show, CardChange.show),
      RecheckDecision.same: (CardChange.confirm, CardChange.confirm, CardChange.takeOver),
      RecheckDecision.upToDate: (CardChange.close, CardChange.close, CardChange.close),
      RecheckDecision.notFound: (CardChange.close, CardChange.keep, CardChange.keep),
      RecheckDecision.refused: (CardChange.refuse, CardChange.keep, CardChange.keep),
      RecheckDecision.unreachable: (CardChange.keep, CardChange.keep, CardChange.keep),
    };

    test('has a row for every decision', () => expect(table.keys, unorderedEquals(RecheckDecision.values)));

    for (final MapEntry(key: decision, value: row) in table.entries) {
      test('$decision', () {
        expect(cardChangeFor(decision, releaseShown: false, contentChanged: false), row.$1);
        expect(cardChangeFor(decision, releaseShown: true, contentChanged: false), row.$2);
        expect(cardChangeFor(decision, releaseShown: true, contentChanged: true), row.$3);
      });
    }
  });

  test('sameContent: every field that the phone uses counts', () {
    final shown = _with(_release(116), {'requiredBelowVersionCode': 116, 'releaseNotes': 'a', 'size': 5});
    expect(sameContent(shown, _with(shown, {})), isTrue);
    for (final change in <Map<String, Object?>>[
      {'lockHome': true},
      {'requiredBelowVersionCode': 115},
      {'requiredBelowVersionCode': null},
      {'downloadUrl': 'filestore:other'},
      {'releaseNotes': 'b'},
      {'size': 6},
      {'version': '2.2.116-b'},
    ]) {
      expect(sameContent(shown, _with(shown, change)), isFalse, reason: '$change');
    }
  });

  test('checkIntervalFrom: a whole number from 10 to 120, anything else is 10', () {
    for (final (raw, minutes) in <(Object?, int)>[
      (10, 10),
      (11, 11),
      (60, 60),
      (119, 119),
      (120, 120),
      (121, 120),
      (100000, 120),
      (9, 10),
      (0, 10),
      (-5, 10),
      (null, 10),
      ('60', 10),
      (60.0, 10),
      (true, 10),
      ([60], 10),
    ]) {
      expect(checkIntervalFrom(raw), Duration(minutes: minutes), reason: '$raw');
    }
  });

  group('saved update (offline start)', () {
    UpdateManifest? usable(String? raw, {int build = 113, String? refusedKey}) =>
        usableSavedUpdate(
          raw,
          currentVersionCode: build,
          expectedBaseUrl: 'https://uat.example.org/',
          expectedTenantId: 'BA',
          refusedKey: refusedKey,
        );

    test('a newer release from this server and tenant is shown', () {
      final raw = encodeSavedUpdate(manifest: _release(116));
      expect(manifestKey(usable(raw)!), manifestKey(_release(116)));
    });

    test('a copy from the GitHub updater (it names a repo) is dropped, also when the rest is right', () {
      final now = jsonDecode(encodeSavedUpdate(manifest: _release(116))) as Map<String, dynamic>;
      expect(now.keys, ['manifest']);
      expect(usable(jsonEncode(now)), isNotNull);
      for (final repo in ['owner/repo', '', null]) {
        expect(usable(jsonEncode({'repo': repo, ...now})), isNull, reason: 'repo: $repo');
      }
    });

    test('dropped once that build (or a newer one) is installed', () {
      final raw = encodeSavedUpdate(manifest: _release(116));
      expect(usable(raw, build: 116), isNull);
      expect(usable(raw, build: 117), isNull);
    });

    test('dropped for another server or tenant (.env changed between builds)', () {
      expect(usable(encodeSavedUpdate(manifest: _release(116, baseUrl: 'https://prod.example.org'))),
          isNull);
      expect(usable(encodeSavedUpdate(manifest: _release(116, tenantId: 'kb'))), isNull);
    });

    test('dropped when refused', () {
      final raw = encodeSavedUpdate(manifest: _release(116));
      expect(usable(raw, refusedKey: manifestKey(_release(116))), isNull);
    });

    test('refused for the signing key in the record: dropped only while the record names that key', () {
      UpdateManifest named(String key) =>
          UpdateManifest.fromJson({..._release(116).toJson(), 'signingCertSha256': key});
      final refused = wrongKeyRefusal(named('aa'));
      expect(usable(encodeSavedUpdate(manifest: named('aa')), refusedKey: refused), isNull);
      for (final corrected in [named('bb'), _release(116)]) {
        expect(usable(encodeSavedUpdate(manifest: corrected), refusedKey: refused), isNotNull);
      }
    });

    test('refused for the file itself: dropped with any signing key in the record', () {
      final raw = encodeSavedUpdate(
          manifest: UpdateManifest.fromJson({..._release(116).toJson(), 'signingCertSha256': 'aa'}));
      expect(usable(raw, refusedKey: manifestKey(_release(116))), isNull);
    });

    test('nothing saved, unreadable or an old shape gives null, not a crash', () {
      for (final raw in [null, '', 'not json', '[]', '{}', '{"manifest":{}}']) {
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

  group('old download folder', () {
    late List<String?> logged;
    setUp(() {
      logged = [];
      final before = debugPrint;
      debugPrint = (message, {wrapWidth}) => logged.add(message);
      addTearDown(() => debugPrint = before);
    });

    test('deleteOldDownloadFolder deletes that one folder and nothing beside it', () async {
      final support = await Directory.systemTemp.createTemp('old_download_folder');
      addTearDown(() => support.delete(recursive: true));
      File at(String path) => File('${support.path}/$path')..createSync(recursive: true);
      final old = at('app_flutter/digit_downloader/digit_installer.116.a');
      final oldState = at('app_flutter/digit_downloader/state/x.json');
      final neighbour = at('app_flutter/db.sqlite');
      final current = at('digit_downloader/digit_installer.117.b');
      await deleteOldDownloadFolder(support);
      expect([old.existsSync(), oldState.existsSync(), old.parent.existsSync()], [false, false, false]);
      expect([neighbour.existsSync(), current.existsSync()], [true, true]);
      await deleteOldDownloadFolder(support); // The folder is gone: fine.
      expect(logged, isEmpty);
    });

    test('a folder that cannot be deleted is logged and stops nothing', () async {
      final support = Directory('support');
      await IOOverrides.runZoned(
        () => deleteOldDownloadFolder(support),
        createDirectory: (_) => _LockedFolder(),
      );
      expect(logged, [contains('in use')]);
    });
  });

  group('messages', () {
    test('a tap offline says internet is needed', () {
      expect(actionMessage(UpdateOutcome.noInternet), startsWith('Internet needed'));
    });

    test('a newer release names its version', () {
      expect(actionMessage(UpdateOutcome.newer, version: '2.2.117'), contains('2.2.117'));
    });

    test('a release that turned required says so, names its version and what to tap', () {
      expect(
        actionMessage(UpdateOutcome.becameRequired, version: '2.2.116'),
        'Version 2.2.116 is now required. Tap the update card again to continue.',
      );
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

    test('each answer of the server has its own text after a tap', () {
      String? text(UpdateOutcome o) => actionMessage(o, version: '2.2.116');
      expect(text(UpdateOutcome.notFound), "Couldn't confirm this update. Try again in a few minutes.");
      expect(text(UpdateOutcome.upToDate), 'This update is no longer offered.');
      expect(text(UpdateOutcome.older), 'Version 2.2.116 is offered now. Tap Update now to continue.');
      expect(text(UpdateOutcome.refused),
          'The update offered now is not for this app. Tell the team that publishes updates.');
    });

    test('side menu: no record and a foreign record, with and without a card', () {
      String text(UpdateOutcome o, bool card) =>
          menuMessage(o, cardShown: card, version: '2.2.116', currentVersion: '2.2.113');
      expect(text(UpdateOutcome.notFound, true), "Couldn't confirm this update. Try again in a few minutes.");
      expect(text(UpdateOutcome.notFound, false), 'No update is offered now.');
      for (final card in [true, false]) {
        expect(text(UpdateOutcome.refused, card),
            'The update offered now is not for this app. Tell the team that publishes updates.');
      }
      expect(text(UpdateOutcome.unreachable, true),
          "Couldn't reach the update server. Version 2.2.116, found earlier, is shown on Home. Try again later.");
      expect(text(UpdateOutcome.unreachable, false), "Couldn't reach the update server. Try again later.");
      // These three did reach it.
      for (final o in [UpdateOutcome.skipped, UpdateOutcome.recordsWaiting, UpdateOutcome.permissionNeeded]) {
        expect(text(o, true), 'Version 2.2.116 is available. Open Home to update.', reason: '$o');
      }
      expect(text(UpdateOutcome.older, true), 'Version 2.2.116 is available. Open Home to update.');
    });
  });

  group('one tap: a dropped download continues by itself only when that can help', () {
    test('no answer, a passing server problem, or an early end: yes', () {
      expect(resumesByItself(const NetworkFailure('reset')), isTrue);
      expect(resumesByItself(const NetworkFailure('bad gateway', null, 502)), isTrue);
      expect(resumesByItself(const NetworkFailure('server error', null, 500)), isTrue);
      expect(resumesByItself(const NetworkFailure('timeout', null, 408)), isTrue);
      expect(resumesByItself(const NetworkFailure('slow down', null, 429)), isTrue);
      // An expired link answers 403: a restart asks for a new one.
      expect(resumesByItself(const NetworkFailure('forbidden', null, 403)), isTrue);
      expect(resumesByItself(const DownloadIncomplete(bytesReceived: 5, totalBytes: 10)), isTrue);
    });

    test('the download names its HTTP status only in its text: read from there', () {
      // Both download engines word it like this (BackgroundDownloadService.kt, chunk_worker.dart).
      expect(downloadStatusIn('Unexpected status 404 for ranged request'), 404);
      expect(downloadStatusIn('java.io.IOException: Unexpected status 503 for ranged request'), 503);
      expect(downloadStatusIn('Connection reset'), isNull);
      expect(resumesByItself(const NetworkFailure('Unexpected status 404 for ranged request')), isFalse);
      expect(resumesByItself(const NetworkFailure('Unexpected status 403 for ranged request')), isTrue);
      expect(resumesByItself(const NetworkFailure('Unexpected status 401 for ranged request')), isFalse);
      expect(resumesByItself(const NetworkFailure('Unexpected status 503 for ranged request')), isTrue);
      expect(resumesByItself(const NetworkFailure('Unexpected status 429 for ranged request')), isTrue);
    });

    test('a missing file, a bad file, a refusal or a full disk: no', () {
      expect(resumesByItself(const NetworkFailure('gone', null, 404)), isFalse);
      expect(resumesByItself(const NetworkFailure('login', null, 401)), isFalse);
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

  group('isRequired', () {
    UpdateManifest required(int? below) => UpdateManifest(
          version: '2.2.130',
          versionCode: 130,
          downloadUrl: Uri.parse('https://example.com/130.apk'),
          sha256: 'sha-130',
          requiredBelowVersionCode: below,
        );

    test('no key: not required', () {
      expect(isRequired(required(null), 113), isFalse);
    });

    test('this build is below the number: required', () {
      expect(isRequired(required(125), 124), isTrue);
    });

    test('this build is at or above the number: not required', () {
      expect(isRequired(required(125), 125), isFalse);
      expect(isRequired(required(125), 126), isFalse);
    });

    test('an unreadable build number: not required', () {
      expect(isRequired(required(125), null), isFalse);
    });

    test('the old "mandatory" flag alone does not make a release required', () {
      final flagOnly = UpdateManifest(
        version: '2.2.130',
        versionCode: 130,
        downloadUrl: Uri.parse('https://example.com/130.apk'),
        sha256: 'sha-130',
        mandatory: true,
      );
      expect(isRequired(flagOnly, 113), isFalse);
    });

    test('the number decides, not the flag written next to it', () {
      // What the publish script writes for a carried requirement: the flag
      // is true on every release that has a number.
      final carried = UpdateManifest(
        version: '2.2.130',
        versionCode: 130,
        downloadUrl: Uri.parse('https://example.com/130.apk'),
        sha256: 'sha-130',
        mandatory: true,
        requiredBelowVersionCode: 120,
      );
      expect(isRequired(carried, 119), isTrue);
      expect(isRequired(carried, 120), isFalse, reason: 'at the number, below the release');
      expect(isRequired(carried, 125), isFalse);
    });

    test('a saved update written without the key reads as not required', () {
      final saved = usableSavedUpdate(
        encodeSavedUpdate(manifest: _release(116)),
        currentVersionCode: 113,
      );
      expect(isRequired(saved!, 113), isFalse);
    });

    test('a saved required update is still required after a restart', () {
      final saved = usableSavedUpdate(
        encodeSavedUpdate(manifest: required(125)),
        currentVersionCode: 113,
      );
      expect(isRequired(saved!, 113), isTrue);
    });
  });

  group('requiredPhaseOf', () {
    final release = _release(116);
    const progress = DownloadProgress(
      bytesReceived: 10,
      totalBytes: 100,
      bytesPerSecond: 1,
      chunksTotal: 1,
      chunksCompleted: 0,
    );
    const failed = UpdateFailed(NetworkFailure('reset'));
    final verified = UpdateVerified('/tmp/a.apk', release);

    RequiredPhase? phase(
      UpdateState state, {
      bool busy = false,
      bool resumePending = false,
      bool runRequested = false,
      bool installCalled = false,
      bool confirmed = false,
    }) =>
        requiredPhaseOf(
          state,
          busy: busy,
          resumePending: resumePending,
          runRequested: runRequested,
          installCalled: installCalled,
          confirmed: confirmed,
        );

    test('row 1: the download is being set up', () {
      expect(phase(const UpdateInitializing()), RequiredPhase.preparing);
    });

    test('row 2: bytes are coming', () {
      expect(phase(const UpdateDownloading(progress)), RequiredPhase.downloading);
    });

    test('row 3: the file is being checked', () {
      expect(phase(const UpdateVerifying('/tmp/a.apk')), RequiredPhase.verifying);
    });

    test('row 4: Android waits for the worker, even after an earlier confirm flag', () {
      expect(phase(const UpdateInstalling(0.5, waitingForUser: true)), RequiredPhase.confirm);
      expect(phase(const UpdateInstalling(0.5, waitingForUser: true), confirmed: true),
          RequiredPhase.confirm);
    });

    test('row 5: installing once the worker confirmed', () {
      expect(phase(const UpdateInstalling(0.9), confirmed: true), RequiredPhase.installing);
    });

    test('row 6: the file is copied to Android before any confirmation', () {
      expect(phase(const UpdateInstalling(0.2)), RequiredPhase.copying);
    });

    test('row 7: an installed report keeps the block', () {
      expect(phase(const UpdateInstalled('2.2.116')), RequiredPhase.installing);
    });

    test('row 8: install() was called and reported nothing yet, whatever the state was', () {
      expect(phase(verified, installCalled: true), RequiredPhase.copying);
      expect(phase(failed, installCalled: true), RequiredPhase.copying);
      // Above rows 9 to 12: no Cancel may show during the copy.
      expect(phase(verified, installCalled: true, busy: true, runRequested: true),
          RequiredPhase.copying);
      expect(phase(failed, installCalled: true, resumePending: true), RequiredPhase.copying);
      expect(phase(failed, installCalled: true, busy: true), RequiredPhase.copying);
      expect(phase(UpdateAvailable(release), installCalled: true, runRequested: true),
          RequiredPhase.copying);
    });

    test('rows 1 to 7 stand above row 8: install() stays open through the whole install', () {
      // The controller keeps installCalled set until install() returns, so
      // row 8 first would hide "Open install screen" behind "Preparing".
      expect(phase(const UpdateInitializing(), installCalled: true), RequiredPhase.preparing);
      expect(phase(const UpdateDownloading(progress), installCalled: true),
          RequiredPhase.downloading);
      expect(phase(const UpdateVerifying('/tmp/a.apk'), installCalled: true),
          RequiredPhase.verifying);
      expect(phase(const UpdateInstalling(0.5, waitingForUser: true), installCalled: true),
          RequiredPhase.confirm);
      expect(phase(const UpdateInstalling(0.9), installCalled: true, confirmed: true),
          RequiredPhase.installing);
      expect(phase(const UpdateInstalled('2.2.116'), installCalled: true),
          RequiredPhase.installing);
    });

    test('row 9: a verified file that the run or a tap still acts on', () {
      expect(phase(verified, runRequested: true), RequiredPhase.verifying);
      expect(phase(verified, busy: true), RequiredPhase.verifying);
    });

    test('row 10: a stopped download that restarts by itself', () {
      expect(phase(failed, resumePending: true), RequiredPhase.waiting);
      // Above row 11: while a tap runs, the layer still says it waits.
      expect(phase(failed, resumePending: true, busy: true), RequiredPhase.waiting);
    });

    test('row 11: the tap asks the server', () {
      expect(phase(UpdateAvailable(release), busy: true), RequiredPhase.checking);
      expect(phase(const UpdatePaused(progress), busy: true), RequiredPhase.checking);
      expect(phase(failed, busy: true), RequiredPhase.checking);
      // Above row 12.
      expect(phase(UpdateAvailable(release), busy: true, runRequested: true),
          RequiredPhase.checking);
    });

    test('row 12: the download was asked for and has not reported yet', () {
      expect(phase(UpdateAvailable(release), runRequested: true), RequiredPhase.preparing);
      expect(phase(const UpdatePaused(progress), runRequested: true), RequiredPhase.preparing);
      expect(phase(failed, runRequested: true), RequiredPhase.preparing);
    });

    test('row 13: nothing moves', () {
      expect(phase(UpdateAvailable(release)), isNull);
      expect(phase(const UpdatePaused(progress)), isNull);
      expect(phase(failed), isNull);
      expect(phase(verified), isNull);
      // A flag alone never blocks: the card is gone in these states.
      for (final state in <UpdateState>[
        const UpdateIdle(),
        const UpdateChecking(),
        const UpdateUpToDate('2.2.113'),
      ]) {
        expect(phase(state, busy: true, runRequested: true, resumePending: true), isNull,
            reason: '$state');
      }
      // A restart that waits belongs to a failed download only.
      expect(phase(verified, resumePending: true), isNull);
    });
  });

  group('mayContinueNow', () {
    test('a normal update waits for Home to be on screen', () {
      expect(mayContinueNow(blocked: false, resumed: true, homeOnScreen: true), isTrue);
      expect(mayContinueNow(blocked: false, resumed: true, homeOnScreen: false), isFalse);
    });

    test('a required one is under the layer: only the app must be in front', () {
      expect(mayContinueNow(blocked: true, resumed: true, homeOnScreen: false), isTrue);
      expect(mayContinueNow(blocked: true, resumed: false, homeOnScreen: true), isFalse);
    });

    test('a required one with Home on screen, the usual case, goes on', () {
      expect(mayContinueNow(blocked: true, resumed: true, homeOnScreen: true), isTrue);
    });

    test('a normal one behind another app waits, whatever Home says', () {
      expect(mayContinueNow(blocked: false, resumed: false, homeOnScreen: false), isFalse);
    });
  });

  group('Home lock (D8)', () {
    UpdateManifest lockRelease({bool lock = true, int below = 116}) => UpdateManifest(
          version: '2.2.116',
          versionCode: 116,
          downloadUrl: Uri.parse('https://example.com/116.apk'),
          sha256: 'sha-116',
          requiredBelowVersionCode: below,
          lockHome: lock,
        );

    test('isHomeLocked: a required release, not refused, with the switch on', () {
      expect(isHomeLocked(lockRelease(), 113, refused: false), isTrue);
      expect(isHomeLocked(lockRelease(lock: false), 113, refused: false), isFalse, reason: 'switch off');
      expect(isHomeLocked(lockRelease(), 113, refused: true), isFalse, reason: 'refused');
      expect(isHomeLocked(lockRelease(below: 113), 113, refused: false), isFalse, reason: 'not required');
      expect(isHomeLocked(lockRelease(), null, refused: false), isFalse, reason: 'unreadable build');
    });

    test('tileLocked: every tile but the allow-list, only while locked', () {
      const free = {'SYNC'};
      expect(tileLocked(homeLocked: true, label: 'SYNC', lockFree: free), isFalse);
      expect(tileLocked(homeLocked: true, label: 'REGISTER', lockFree: free), isTrue);
      expect(tileLocked(homeLocked: false, label: 'REGISTER', lockFree: free), isFalse);
    });

    test('manualSyncAllowed: production waits for the service; locked, only a running sync stops it', () {
      expect(manualSyncAllowed(prodBuild: false, homeLocked: false, lastEnablesManualSync: null), isTrue);
      expect(manualSyncAllowed(prodBuild: false, homeLocked: true, lastEnablesManualSync: false), isTrue);
      expect(manualSyncAllowed(prodBuild: true, homeLocked: false, lastEnablesManualSync: true), isTrue);
      expect(manualSyncAllowed(prodBuild: true, homeLocked: false, lastEnablesManualSync: false), isFalse);
      expect(manualSyncAllowed(prodBuild: true, homeLocked: false, lastEnablesManualSync: null), isFalse);
      expect(manualSyncAllowed(prodBuild: true, homeLocked: true, lastEnablesManualSync: true), isTrue);
      expect(manualSyncAllowed(prodBuild: true, homeLocked: true, lastEnablesManualSync: false), isFalse,
          reason: 'a background sync runs now (P9)');
      expect(manualSyncAllowed(prodBuild: true, homeLocked: true, lastEnablesManualSync: null), isTrue,
          reason: 'no event yet (ruling 10)');
    });

    test('the lock texts (rulings P2, P6)', () {
      expect(lockedTileMessage,
          'Update required. Sync your records, then use the update card at the top of Home.');
      expect(lockedCardMessage,
          'Work on this phone is paused until it is updated. Sync your records, then use this card to update. '
          'To look for a newer release, open the menu and tap Check for updates.');
      expect(requiredBeforeTapMessage,
          'Once you start, the app stays on the update screen until the update installs. '
          'If the connection drops, you can go back to Home.');
      expect(syncRunningMessage, 'A sync is already running. Try again in a moment.');
    });
  });

  group('requiredRecordsMessage', () {
    const rest = 'This update is required. It installs only when every record is '
        'synced. Sync your records, then start the update again. If a record '
        'cannot be synced, tell your supervisor.';

    test('one record', () {
      expect(requiredRecordsMessage(1), '1 record is waiting to sync. $rest');
    });

    test('several records', () {
      expect(requiredRecordsMessage(3), '3 records are waiting to sync. $rest');
    });

    test('an unknown count', () {
      expect(requiredRecordsMessage(null),
          "Couldn't check for records waiting to sync. $rest");
    });
  });
}
