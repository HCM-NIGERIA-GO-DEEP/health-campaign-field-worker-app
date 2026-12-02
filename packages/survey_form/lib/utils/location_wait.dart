import 'dart:async';

import 'package:digit_ui_components/services/location_bloc.dart';

/// How long Submit waits for a first position before saving without one.
const Duration surveyLocationTimeout = Duration(seconds: 5);

/// Returns the position to save with a checklist.
///
/// A position the bloc already holds is returned at once. Otherwise a load is
/// requested and the first state that carries both latitude and longitude is
/// awaited, for at most [timeout]. When no position arrives in time (GPS off,
/// permission refused, no fix indoors) the current state is returned, so the
/// checklist is still saved, with a null position. Never throws.
Future<LocationState> waitForSurveyLocation(
  LocationBloc bloc, {
  Duration timeout = surveyLocationTimeout,
}) async {
  bool hasPosition(LocationState s) =>
      s.latitude != null && s.longitude != null;

  try {
    if (hasPosition(bloc.state)) return bloc.state;
    if (bloc.isClosed) return bloc.state;

    final first = bloc.stream.firstWhere(hasPosition);
    bloc.add(const LoadLocationEvent());

    return await first.timeout(timeout, onTimeout: () => bloc.state);
  } catch (_) {
    return bloc.state;
  }
}
