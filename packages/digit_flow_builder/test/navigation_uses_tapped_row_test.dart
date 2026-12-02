import 'package:digit_flow_builder/action_handler/action_config.dart';
import 'package:digit_flow_builder/action_handler/executors/navigation_executor.dart';
import 'package:digit_flow_builder/blocs/flow_crud_bloc.dart';
import 'package:digit_flow_builder/navigation_service/navigation_service.dart';
import 'package:digit_flow_builder/widget_registry.dart';
import 'package:flutter/material.dart' hide NavigationMode;
import 'package:flutter_test/flutter_test.dart';

/// Ported from Liberia 2eb55b9fe (NavigationExecutor part): a NAVIGATION
/// fired from a search card resolved every `{{item.*}}` value against the
/// FIRST row of the screen's results, not the row the user tapped - so
/// opening a household could carry another household's name or id. The
/// tapped row (CrudItemContext.item) is used now; a page-level button with
/// no row keeps the old first-row fallback.
class _Capture implements NavigationService {
  Map<String, dynamic>? data;

  @override
  void navigateTo({
    required String type,
    required String name,
    Map<String, dynamic>? data,
    NavigationMode navigationMode = NavigationMode.push,
    String? popUntilPageName,
  }) =>
      this.data = data;

  @override
  void navigateToHome() {}
}

void main() {
  const screen = 'searchBeneficiary';
  const composite = 'searchBeneficiary::instance-1';
  final rowA = {
    'HouseholdModel': {'clientReferenceId': 'hh-A'},
    'headName': 'Head A',
  };
  final rowB = {
    'HouseholdModel': {'clientReferenceId': 'hh-B'},
    'headName': 'Head B',
  };

  Future<Map<String, dynamic>?> open(WidgetTester tester,
      {Map<String, dynamic>? tapped}) async {
    final capture = _Capture();
    NavigationRegistry.init(capture);
    FlowCrudStateRegistry()
        .update(composite, FlowCrudState(stateWrapper: [rowA, rowB]));
    addTearDown(() => FlowCrudStateRegistry().clear(composite));

    // The search screen's route carries its screen key and instance id,
    // which is how the executor finds the screen's results.
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      onGenerateRoute: (_) => MaterialPageRoute(
        settings: const RouteSettings(
            arguments: <String, dynamic>{
              'screenKey': screen,
              '_instanceId': 'instance-1',
            }),
        builder: (_) => CrudItemContext(
          item: tapped,
          screenKey: screen,
          compositeKey: composite,
          child: Builder(builder: (c) {
            context = c;
            return const SizedBox();
          }),
        ),
      ),
    ));

    await NavigationExecutor().execute(
        ActionConfig.fromJson({
          'actionType': 'NAVIGATION',
          'properties': {
            'name': 'HOUSEHOLD',
            'type': 'FORM',
            'data': [
              {
                'key': 'HouseholdClientReferenceId',
                'value': '{{item.HouseholdModel.clientReferenceId}}'
              },
              {'key': 'headName', 'value': '{{item.headName}}'},
            ],
          },
        }),
        context,
        <String, dynamic>{});
    return capture.data;
  }

  testWidgets('values come from the tapped row, not the first row',
      (tester) async {
    final data = await open(tester, tapped: rowB);
    expect(data?['HouseholdClientReferenceId'], 'hh-B');
    expect(data?['headName'], 'Head B');
  });

  testWidgets('with no tapped row, the first row is still used',
      (tester) async {
    final data = await open(tester);
    expect(data?['HouseholdClientReferenceId'], 'hh-A');
    expect(data?['headName'], 'Head A');
  });
}
