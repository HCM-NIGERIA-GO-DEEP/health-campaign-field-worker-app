import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `lib/app.dart` cannot be mounted in a host test (it starts every bloc and
/// service of the app), so the three places where it wires the required
/// update are checked in its source text. The classes themselves have
/// their own tests; this only fails when `app.dart` stops using them.
void main() {
  late String source;

  /// The text from the first [start] to the first [end] after it.
  String between(String start, String end) {
    final from = source.indexOf(start);
    expect(from, isNonNegative, reason: 'app.dart has no "$start"');
    final to = source.indexOf(end, from + start.length);
    expect(to, isNonNegative, reason: 'app.dart has no "$end" after "$start"');
    return source.substring(from, to);
  }

  setUpAll(() {
    // One space for every run of white space, so a reformat changes nothing.
    source = File('lib/app.dart')
        .readAsStringSync()
        .replaceAll(RegExp(r'\s+'), ' ');
  });

  test('Back goes through the dispatcher that follows the block', () {
    expect(
      source,
      contains('final _backDispatcher = RequiredUpdateBackDispatcher( '
          'isBlocked: () => AppUpdateController.instance.blocked, );'),
    );
    final router = between('MaterialApp.router(', 'routerDelegate:');
    expect(router, contains('backButtonDispatcher: _backDispatcher,'));
  });

  test('the layer is above the navigator in production and in every other '
      'environment', () {
    final builder = between('builder: (context, child) { final env =',
        'supportedLocales:');
    const layer = 'RequiredUpdateLayer( controller: AppUpdateController.instance,';
    expect(layer.allMatches(builder), hasLength(2));

    final production =
        between('if (env == EnvType.prod) {', 'return RequiredUpdateLayer( controller: AppUpdateController.instance, child: Banner(');
    expect(production, contains('return $layer'),
        reason: 'the production branch returns the layer');
    expect(builder, isNot(contains('return child')),
        reason: 'no branch returns the app without the layer');
    expect(builder, isNot(contains('return Banner(')),
        reason: 'no branch returns the app without the layer');
  });

  test('every login state reaches the controller, with the user or with no '
      'one', () {
    final listener = between('BlocListener<AuthBloc, AuthState>( listener:',
        'if (authState is AuthAuthenticatedState) {');
    expect(
      listener,
      contains('AppUpdateController.instance.endRequiredRunUnlessUser( '
          'authState is AuthAuthenticatedState ? authState.userModel.uuid : null, );'),
    );
  });
}
