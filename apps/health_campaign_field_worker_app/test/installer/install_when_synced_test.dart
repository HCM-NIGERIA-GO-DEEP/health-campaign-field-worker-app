import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/installer/app_update_controller.dart';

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
}
