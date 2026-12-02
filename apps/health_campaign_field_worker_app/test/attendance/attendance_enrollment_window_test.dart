// ignore_for_file: depend_on_referenced_packages
import 'package:attendance_management/blocs/attendance_individual_bloc.dart';
import 'package:attendance_management/attendance_management.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ported from Liberia 3360e0d6f (enrollment-window part only): a supervisor
/// could mark an attendee for a date before they were enrolled on the
/// register (or after they left it). The server rejects such logs and one
/// rejected log fails the whole sync batch. The attendee list for a date now
/// holds only attendees whose enrollment window contains that date.
void main() {
  int at(int y, int m, int d, [int h = 0]) =>
      DateTime(y, m, d, h).millisecondsSinceEpoch;

  AttendeeModel attendee(String id, {int? enrolled, int? left}) =>
      AttendeeModel(
        individualId: id,
        registerId: 'reg-1',
        tenantId: 'si',
        enrollmentDate: enrolled,
        denrollmentDate: left,
      );

  Future<List<String>> listedOn(int day, List<AttendeeModel> attendees) async {
    final bloc = AttendanceIndividualBloc(
      const AttendanceIndividualState.initial(),
      attendanceLogDataRepository: null,
      attendanceLogLocalRepository: null,
    );
    addTearDown(bloc.close);
    final loaded = bloc.stream
        .firstWhere((s) => s.maybeMap(loaded: (_) => true, orElse: () => false));
    bloc.add(AttendanceIndividualLogSearchEvent(
      registerId: 'reg-1',
      tenantId: 'si',
      entryTime: day,
      exitTime: day,
      currentDate: day,
      attendees: attendees,
      offset: 0,
      limit: 10,
    ));
    final state = await loaded;
    return state.maybeMap(
      loaded: (s) => (s.attendanceCollectionModel ?? [])
          .map((a) => a.individualId!)
          .toList(),
      orElse: () => const <String>[],
    );
  }

  final attendees = [
    attendee('no-dates'),
    // Enrolled at noon on 10 Dec: the 10th itself counts.
    attendee('enrolled-10th', enrolled: at(2026, 12, 10, 12)),
    attendee('enrolled-11th', enrolled: at(2026, 12, 11)),
    attendee('left-9th', enrolled: at(2026, 12, 1), left: at(2026, 12, 9, 18)),
    attendee('left-10th', enrolled: at(2026, 12, 1), left: at(2026, 12, 10, 8)),
  ];

  test('a date before enrollment or after de-enrollment drops the attendee',
      () async {
    expect(await listedOn(at(2026, 12, 10, 9), attendees),
        ['no-dates', 'enrolled-10th', 'left-10th']);
  });

  test('an earlier date drops those not enrolled yet', () async {
    expect(await listedOn(at(2026, 12, 9, 9), attendees),
        ['no-dates', 'left-9th', 'left-10th']);
  });

  test('attendees without dates are always listed', () async {
    expect(await listedOn(at(2027, 1, 1), [attendee('no-dates')]),
        ['no-dates']);
  });
}
