import 'package:digit_installer/digit_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/app_update_controller.dart';
import 'package:health_campaign_field_worker_app/installer/installer_config.dart';

void main() {
  group('installWhenSynced', () {
    Future<(int?, int)> run(Future<int?> Function() pendingRecords) async {
      var installs = 0;
      final result = await installWhenSynced(
        pendingRecords: pendingRecords,
        install: () async => installs++,
      );
      return (result, installs);
    }

    test('installs when no records wait to sync', () async {
      expect(await run(() async => 0), (0, 1));
    });

    test('does not install while records wait, and says how many', () async {
      expect(await run(() async => 3), (3, 0));
    });

    test('does not install when the count is unknown', () async {
      expect(await run(() async => null), (null, 0));
    });

    test('does not install when counting fails', () async {
      expect(await run(() async => throw StateError('no user')), (null, 0));
    });
  });

  group('recheckOutcome (a refused update is on the card)', () {
    UpdateManifest manifest(int versionCode, String sha) => UpdateManifest(
          version: '2.2.$versionCode',
          versionCode: versionCode,
          downloadUrl: Uri.parse('https://example.com/app.apk'),
          sha256: sha,
        );
    final refusedKey = manifestKey(manifest(115, 'aaa'));
    RecheckOutcome outcome(UpdateState state) =>
        recheckOutcome(state, refusedManifestKey: refusedKey);

    test('keeps the refusal while checking and for the same release', () {
      expect(outcome(const UpdateChecking()), RecheckOutcome.keepRefusal);
      expect(outcome(UpdateAvailable(manifest(115, 'aaa'))), RecheckOutcome.keepRefusal);
    });

    test('shows a corrected release (new version or new file)', () {
      expect(outcome(UpdateAvailable(manifest(116, 'bbb'))), RecheckOutcome.show);
      expect(outcome(UpdateAvailable(manifest(115, 'bbb'))), RecheckOutcome.show);
    });

    test('shows up to date and another refusal', () {
      expect(outcome(const UpdateUpToDate('2.2.113')), RecheckOutcome.show);
      expect(
        outcome(const UpdateFailed(
            IdentityMismatch(field: IdentityField.baseUrl, expected: 'a', actual: 'b'))),
        RecheckOutcome.show,
      );
    });

    test('hides the card when the release was withdrawn (404)', () {
      expect(outcome(const UpdateFailed(NetworkFailure('gone', null, 404))), RecheckOutcome.hide);
    });

    test('keeps the refusal on failures that say nothing about the release', () {
      for (final reason in <UpdateFailure>[
        const NetworkFailure('offline'),
        const NetworkFailure('server error', null, 500),
        const ManifestParseFailure('bad json'),
        UnknownFailure(Exception('HandshakeException')),
      ]) {
        expect(outcome(UpdateFailed(reason)), RecheckOutcome.keepRefusal, reason: '$reason');
      }
    });
  });

  group('releaseRepoFrom (UPDATE_RELEASE_REPO)', () {
    test('accepts owner/repo, trimmed', () {
      expect(releaseRepoFrom(' egov-org/hcm-app.releases_1 '), 'egov-org/hcm-app.releases_1');
    });

    test('is empty, so updates are off, for a missing or malformed value', () {
      for (final value in [
        '',
        'just-a-name',
        'owner/repo/extra',
        'https://github.com/owner/repo',
        'owner/',
        '/repo',
        'own er/repo',
        'owner/..',
        'owner/.',
      ]) {
        expect(releaseRepoFrom(value), '', reason: value);
      }
    });
  });
}
