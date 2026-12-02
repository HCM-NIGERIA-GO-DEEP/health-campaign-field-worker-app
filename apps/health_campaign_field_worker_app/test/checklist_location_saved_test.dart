// A checklist (Service) was saved with lat/lng null: Submit asked the location
// bloc to load and read the state on the next line, before any position had
// arrived. These tests run the real LocationBloc over a fake Location client.
import 'dart:async';

import 'package:digit_ui_components/services/location_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:location/location.dart';
import 'package:mocktail/mocktail.dart';
import 'package:survey_form/utils/location_wait.dart';

class _MockLocation extends Mock implements Location {}

LocationData _position(double lat, double lng) => LocationData.fromMap({
      'latitude': lat,
      'longitude': lng,
      'accuracy': 5.0,
    });

_MockLocation _client({
  required Future<LocationData> Function() getLocation,
  PermissionStatus permission = PermissionStatus.granted,
  bool serviceEnabled = true,
}) {
  final loc = _MockLocation();
  when(() => loc.hasPermission()).thenAnswer((_) async => permission);
  when(() => loc.requestPermission()).thenAnswer((_) async => permission);
  when(() => loc.serviceEnabled()).thenAnswer((_) async => serviceEnabled);
  when(() => loc.requestService()).thenAnswer((_) async => serviceEnabled);
  when(() => loc.onLocationChanged)
      .thenAnswer((_) => const Stream<LocationData>.empty());
  when(() => loc.getLocation()).thenAnswer((_) => getLocation());
  return loc;
}

void main() {
  test('the old read, right after asking for a load, has no position',
      () async {
    final bloc = LocationBloc(
      location: _client(getLocation: () async => _position(6.3, -10.8)),
    );
    addTearDown(bloc.close);

    bloc.add(const LoadLocationEvent());

    expect(bloc.state.latitude, isNull);
    expect(bloc.state.longitude, isNull);

    // The position does arrive, only later.
    final later = await bloc.stream.firstWhere((s) => s.latitude != null);
    expect(later.latitude, 6.3);
  });

  test('waits for the position that arrives after the load', () async {
    final fix = Completer<LocationData>();
    final bloc = LocationBloc(
      location: _client(getLocation: () => fix.future),
    );
    addTearDown(bloc.close);

    final result = waitForSurveyLocation(bloc);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fix.complete(_position(6.3, -10.8));

    final state = await result;
    expect(state.latitude, 6.3);
    expect(state.longitude, -10.8);
  });

  test('returns a position the bloc already holds, without a new load',
      () async {
    final loc = _client(getLocation: () async => _position(6.3, -10.8));
    final bloc = LocationBloc(location: loc);
    addTearDown(bloc.close);
    bloc.add(LocationSetLatLngEvent(locationData: _position(7.1, -9.2)));
    await bloc.stream.firstWhere((s) => s.latitude != null);

    final state = await waitForSurveyLocation(bloc);

    expect(state.latitude, 7.1);
    expect(state.longitude, -9.2);
    verifyNever(() => loc.getLocation());
  });

  test('gives up after the timeout and returns a null position, no throw',
      () async {
    final never = Completer<LocationData>();
    final bloc = LocationBloc(
      location: _client(getLocation: () => never.future),
    );
    addTearDown(bloc.close);

    final watch = Stopwatch()..start();
    final state = await waitForSurveyLocation(
      bloc,
      timeout: const Duration(milliseconds: 200),
    );

    expect(state.latitude, isNull);
    expect(state.longitude, isNull);
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(190));
    expect(watch.elapsedMilliseconds, lessThan(2000));
  });

  test('a closed bloc returns its state at once', () async {
    final bloc = LocationBloc(
      location: _client(getLocation: () async => _position(6.3, -10.8)),
    );
    await bloc.close();

    final state = await waitForSurveyLocation(
      bloc,
      timeout: const Duration(seconds: 30),
    );

    expect(state.latitude, isNull);
  });
}
