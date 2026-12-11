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
