import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:mocktail/mocktail.dart';
import 'package:sync_service/sync_service_lib.dart';

class _MockIsar extends Mock implements Isar {}

class _MockSyncService extends Mock implements SyncService {}

// The count itself queries Isar opLogs, which needs the native Isar library;
// these tests cover the paths that do not reach the database.
void main() {
  test('pendingSyncCount is null, not 0, when no entity mapper is set', () async {
    // No SyncServiceSingleton().setData(...) in this test: the mapper is null.
    final isar = _MockIsar();
    final bloc = SyncBloc(isar: isar, syncService: _MockSyncService());

    expect(await bloc.pendingSyncCount('user-1'), isNull,
        reason: 'an unknown count must not read as "nothing to sync"');
    verifyZeroInteractions(isar);
    await bloc.close();
  });

  test('a refresh with an unknown count keeps the previous count', () async {
    final bloc = SyncBloc(isar: _MockIsar(), syncService: _MockSyncService());
    bloc.add(const SyncRefreshEvent('user-1', 4));
    await expectLater(bloc.stream, emitsThrough(const SyncState.pendingSync(count: 4)));

    bloc.add(const SyncRefreshEvent('user-1'));
    await expectLater(
      bloc.stream,
      emitsInOrder([const SyncState.loading(), const SyncState.pendingSync(count: 4)]),
    );
    await bloc.close();
  });
}
