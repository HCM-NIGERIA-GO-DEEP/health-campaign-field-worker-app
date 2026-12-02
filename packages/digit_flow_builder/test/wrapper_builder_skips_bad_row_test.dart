import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart' as data_model_init;
import 'package:digit_flow_builder/blocs/wrapper/wrapper_builder.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ported from Liberia 6830e17c8: one search row whose relations fail to
/// build used to escape to WrapperBuilder.build's outer catch, which returned
/// the list as built so far - every row AFTER the bad one was silently
/// dropped. Only the bad row is skipped now.
///
/// On SL the device trigger Liberia described (`members.0` on a household
/// with no member link) resolves to null instead of throwing, so the bad row
/// here is synthetic: it groups as a HouseholdModel and then throws the next
/// time its type is read, which happens while its relations are built.
class _BrokenHousehold extends HouseholdModel {
  _BrokenHousehold() : super(clientReferenceId: 'broken', tenantId: 'si');

  int _typeReads = 0;

  @override
  Type get runtimeType {
    if (_typeReads++ == 0) return HouseholdModel;
    throw StateError('broken row');
  }
}

void main() {
  setUpAll(data_model_init.initializeMappers);

  HouseholdModel household(String id) =>
      HouseholdModel(clientReferenceId: id, tenantId: 'si');

  HouseholdMemberModel member(String household, String individual) =>
      HouseholdMemberModel(
        clientReferenceId: 'm-$individual',
        householdClientReferenceId: household,
        individualClientReferenceId: individual,
        isHeadOfHousehold: true,
        tenantId: 'si',
      );

  IndividualModel individual(String id) =>
      IndividualModel(clientReferenceId: id, tenantId: 'si');

  const config = {
    'rootEntity': 'HouseholdModel',
    'relations': [
      {
        'name': 'members',
        'entity': 'HouseholdMemberModel',
        'match': {
          'field': 'householdClientReferenceId',
          'equalsFrom': 'clientReferenceId',
        },
      },
      {
        'name': 'headIndividual',
        'entity': 'IndividualModel',
        'match': {
          'field': 'clientReferenceId',
          'equalsFrom': 'members.0.individualClientReferenceId',
        },
      },
    ],
  };

  List<String?> roots(List<dynamic> wrappers) => wrappers
      .map((w) => ((w as Map)['HouseholdModel'] as HouseholdModel)
          .clientReferenceId)
      .toList();

  test('a row that fails is skipped; the rows after it are kept', () {
    final wrappers = WrapperBuilder([
      household('hh-1'),
      _BrokenHousehold(),
      household('hh-3'),
      member('hh-1', 'ind-1'),
      member('hh-3', 'ind-3'),
      individual('ind-1'),
      individual('ind-3'),
    ], config)
        .build();

    expect(roots(wrappers), ['hh-1', 'hh-3']);
    final head = (wrappers.last as Map)['headIndividual'] as List;
    expect(head, hasLength(1), reason: 'the kept rows are fully built');
  });

  test('a list with no bad row is unchanged', () {
    final wrappers = WrapperBuilder([
      household('hh-1'),
      household('hh-3'),
      member('hh-1', 'ind-1'),
      member('hh-3', 'ind-3'),
      individual('ind-1'),
      individual('ind-3'),
    ], config)
        .build();

    expect(roots(wrappers), ['hh-1', 'hh-3']);
  });
}
