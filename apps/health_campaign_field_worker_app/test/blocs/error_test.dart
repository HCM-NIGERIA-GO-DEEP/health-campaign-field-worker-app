import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/blocs/error/error.dart';

/// No other test loads error.freezed.dart, and the code analysis leaves out
/// generated files. So a bad merge in it would show only when somebody builds
/// the APK.
void main() {
  test('an error stays until it is cleared', () async {
    final bloc = ErrorBloc();
    addTearDown(bloc.close);
    expect(bloc.state, const ErrorState.noError());

    bloc.add(const ErrorEvent.setError(errorMessage: 'no network'));
    expect(await bloc.stream.first, const ErrorState.hasError('no network'));

    bloc.add(const ErrorEvent.clearError());
    expect(await bloc.stream.first, const ErrorState.noError());
  });
}
