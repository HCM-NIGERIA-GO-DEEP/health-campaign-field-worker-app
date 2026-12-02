import 'dart:io';

import 'package:digit_data_model/models/entities/project_type.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/data/local_store/server_summary_report_storage.dart';
import 'package:health_campaign_field_worker_app/data/repositories/summary_report_remote_repository.dart';
import 'package:health_campaign_field_worker_app/data/services/server_summary_report_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SL QA 2026-12-02: a distributor delivered 14 ITNs and the Summary Report
/// read 28. The page added every local delivery task on top of the live
/// server count, which after a sync already holds those same 14.
/// ITN half of Liberia's fa6a8de39.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const date = '2026-12-02';
  final cycle = ProjectCycle(id: 1, startDate: 0, endDate: 1);
  late ServerSummaryReportService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    service = ServerSummaryReportService(
      storage: ServerSummaryReportStorage.instance,
    );
    await service.initializeForContext(
      userUuid: 'user',
      projectId: 'project',
      currentCycle: cycle,
    );
  });

  Future<void> sync(int itns, {int households = 1}) =>
      service.syncSummaryReports(
        userUuid: 'user',
        projectId: 'project',
        currentCycle: cycle,
        reports: [
          ServerSummaryReport(
            date: date,
            createdBy: 'user',
            householdsRegistered: households,
            peopleInHouseholds: 2,
            individualRegistered: 2,
            beneficiariesRegistered: 0,
            childrenTreated: 0,
            itnsDistributed: itns,
            stockConsumedMap: const {},
          ),
        ],
      );

  Future<({int households, int people, int itns})> read({
    int households = 0,
    int localItns = 0,
    int syncedItns = 0,
  }) =>
      service.baselineFor(
        date: date,
        localHouseholdCount: households,
        delivery: (localItns: localItns, syncedItns: syncedItns),
      );

  test('QA case: 14 synced ITNs and a live count of 14 add up to 14, not 28',
      () async {
    await sync(14);
    final baseline = await read(localItns: 14, syncedItns: 14);
    expect(baseline.itns + 14, 14);
  });

  test('unsynced local ITNs are not subtracted from the live fallback',
      () async {
    await sync(3);
    final baseline = await read(localItns: 5, syncedItns: 0);
    expect(baseline.itns, 3);
  });

  test('a saved ITN baseline survives a later sync that holds local tasks',
      () async {
    await sync(3);
    expect((await read()).itns, 3);

    // 10, not 3 + 5: the live fallback (10 - 5) would differ from the
    // saved baseline, so this fails if the sync drops the baseline.
    await sync(10);
    final after = await read(households: 1, localItns: 5, syncedItns: 5);
    expect(after.itns, 3);
  });

  test('a later, higher server count does not raise the ITN baseline',
      () async {
    await sync(3);
    await read();
    await sync(8);
    expect((await read()).itns, 3);
  });

  test('the ITN baseline is recorded only once a server report exists, and '
      'separately from households', () async {
    await read();
    await sync(3);
    await read(households: 1);

    await sync(8);
    final baseline = await read(households: 1, localItns: 5, syncedItns: 5);
    expect(baseline.itns, 3);
  });

  test('the live fallback never goes below zero', () async {
    await sync(2);
    final baseline = await read(localItns: 5, syncedItns: 5);
    expect(baseline.itns, 0);
  });

  test('household baseline is unchanged when no delivery figures are given',
      () async {
    await sync(9, households: 4);
    final first = await service.baselineFor(date: date, localHouseholdCount: 0);
    expect((first.households, first.itns), (4, 0));

    await sync(9, households: 6);
    final later = await service.baselineFor(date: date, localHouseholdCount: 2);
    expect(later.households, 4);
  });

  test('no household baseline is recorded while the device has households',
      () async {
    await sync(0, households: 6);
    await read(households: 2);
    await sync(0, households: 9);
    expect((await read(households: 2)).households, 9);
  });

  test('Summary Report adds local ITNs to the baseline, not the live count',
      () {
    final source = File(
      '${Directory.current.path}/lib/pages/reports/summary/summary_report.dart',
    ).readAsStringSync();
    expect(source.contains('summaryReportService.itnsDistributed('), isFalse);
    expect(source.contains('serverReportITNDistributed = baseline.itns'),
        isTrue);
    expect(source.contains('syncedItns: syncedITNByDate[date] ?? 0'), isTrue);
    expect(
      RegExp(r'if \(task\.id != null\) \{\s*syncedITNByDate\[date\]')
          .hasMatch(source),
      isTrue,
      reason: 'only synced tasks are taken out of the live server count',
    );
  });
}
