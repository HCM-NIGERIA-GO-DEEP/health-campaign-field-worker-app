// SL QA 2026-12-03: a household closed (or answered consent "No") and revisited
// before its first sync lost its e-token on the server. The revisit rebuilds the
// head's identifiers without server ids; at upload every id-less identifier got
// the FIRST server id read back for the individual, so the e-token and the picked
// ID went up under one id and the server kept only the last of them (UAT:
// head held one PASSPORT row, the distributor's download showed "--").
import 'package:digit_data_model/data_model.dart';
import 'package:digit_data_model/data_model.init.dart' as dm;
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/data/sync_service_mapper.dart';
import 'package:health_campaign_field_worker_app/utils/identifier_server_ids.dart';

const individualRef = 'ind-cr-1';

IdentifierModel identifier(String type, String value, {String? id}) =>
    IdentifierModel(
      id: id,
      individualClientReferenceId: individualRef,
      clientReferenceId: 'idf-$type-$value',
      identifierType: type,
      identifierId: value,
    );

/// The individual as the server returns it on read-back after the create.
IndividualModel serverIndividual(List<IdentifierModel> identifiers) =>
    IndividualModel(
      id: 'srv-ind-1',
      clientReferenceId: individualRef,
      tenantId: 'si',
      identifiers: identifiers,
      address: [
        AddressModel(
          id: 'srv-addr-1',
          relatedClientReferenceId: individualRef,
          tenantId: 'si',
        ),
      ],
    );

/// The revisit / edit as saved on the phone: identifiers rebuilt, no ids.
IndividualModel editedIndividual(List<IdentifierModel> identifiers) =>
    IndividualModel(
      id: 'srv-ind-1',
      clientReferenceId: individualRef,
      tenantId: 'si',
      identifiers: identifiers,
      address: [
        AddressModel(relatedClientReferenceId: individualRef, tenantId: 'si'),
      ],
    );

/// Read-back of [server] (what the create's sync-down stores on the pending
/// edit), then the upload of [edited].
IndividualModel upload(IndividualModel server, IndividualModel edited) {
  final entry = OpLogEntry<IndividualModel>(
    edited,
    DataOperation.update,
    createdAt: DateTime(2026, 12, 3),
    createdBy: 'registrar',
    type: DataModelType.individual,
    serverGeneratedId: server.id,
    additionalIds: [
      ...identifierServerIds(server.identifiers),
      const AdditionalId(idType: 'individualAddressId', id: 'srv-addr-1'),
    ],
  );
  return SyncServiceMapper().updatedEntity(edited, entry, server.id)
      as IndividualModel;
}

Map<String, String?> idsByType(IndividualModel individual) => {
      for (final i in individual.identifiers!) i.identifierType!: i.id,
    };

void main() {
  setUpAll(dm.initializeMappers);

  group('upload of an edited individual', () {
    test('closed household revisited before sync: new e-token and passport '
        'go up with no id, never under the DEFAULT row id', () {
      final sent = upload(
        serverIndividual([identifier('DEFAULT', 'D-1', id: 'X')]),
        editedIndividual([
          identifier('UNIQUE_BENEFICIARY_ID', 'Yeligban_0020834'),
          identifier('PASSPORT', 'SLR900001'),
        ]),
      );
      expect(idsByType(sent), {'UNIQUE_BENEFICIARY_ID': null, 'PASSPORT': null});
    });

    test('registered with e-token + national ID, edited before sync: each '
        'keeps the server id of its own type', () {
      final sent = upload(
        serverIndividual([
          identifier('UNIQUE_BENEFICIARY_ID', 'Yeligban_1', id: 'X'),
          identifier('NATIONAL_ID', 'NID1', id: 'Y'),
        ]),
        editedIndividual([
          identifier('UNIQUE_BENEFICIARY_ID', 'Yeligban_1'),
          identifier('NATIONAL_ID', 'NID1'),
        ]),
      );
      expect(idsByType(sent), {'UNIQUE_BENEFICIARY_ID': 'X', 'NATIONAL_ID': 'Y'});
    });

    test('a type the server already holds is matched, a new type is not', () {
      final sent = upload(
        serverIndividual([
          identifier('DEFAULT', 'D-1', id: 'X'),
          identifier('NATIONAL_ID', 'NID1', id: 'Y'),
        ]),
        editedIndividual([
          identifier('UNIQUE_BENEFICIARY_ID', 'Yeligban_2'),
          identifier('NATIONAL_ID', 'NID2'),
        ]),
      );
      expect(idsByType(sent), {'UNIQUE_BENEFICIARY_ID': null, 'NATIONAL_ID': 'Y'});
    });

    test('no two identifiers are ever sent under one id', () {
      final sent = upload(
        serverIndividual([identifier('NATIONAL_ID', 'NID1', id: 'Y')]),
        editedIndividual([
          identifier('NATIONAL_ID', 'NID1'),
          identifier('NATIONAL_ID', 'NID9'),
          identifier('PASSPORT', 'SLR1', id: 'Z'),
        ]),
      );
      final ids = sent.identifiers!.map((i) => i.id).whereType<String>();
      expect(ids.toList(), ['Y', 'Z']);
      expect(sent.identifiers![1].id, isNull);
    });

    test('an identifier that already has an id keeps it, and that id is not '
        'given to another identifier', () {
      final sent = upload(
        serverIndividual([identifier('NATIONAL_ID', 'NID1', id: 'Y')]),
        editedIndividual([
          identifier('PASSPORT', 'SLR1', id: 'Y'),
          identifier('NATIONAL_ID', 'NID1'),
        ]),
      );
      expect(idsByType(sent), {'PASSPORT': 'Y', 'NATIONAL_ID': null});
    });

    test('an identifier\'s own id wins over the stored id of its type', () {
      final sent = upload(
        serverIndividual([identifier('NATIONAL_ID', 'NID1', id: 'Y')]),
        editedIndividual([identifier('NATIONAL_ID', 'NID1', id: 'Z')]),
      );
      expect(idsByType(sent), {'NATIONAL_ID': 'Z'});
    });

    test('ids stored by an older app (no type) are not used for identifiers',
        () {
      final edited = editedIndividual([
        identifier('UNIQUE_BENEFICIARY_ID', 'Yeligban_3'),
        identifier('PASSPORT', 'SLR3'),
      ]);
      final entry = OpLogEntry<IndividualModel>(
        edited,
        DataOperation.update,
        createdAt: DateTime(2026, 12, 3),
        createdBy: 'registrar',
        type: DataModelType.individual,
        serverGeneratedId: 'srv-ind-1',
        additionalIds: const [
          AdditionalId(idType: 'individualIdentifierId', id: 'X'),
        ],
      );
      final sent = SyncServiceMapper()
          .updatedEntity(edited, entry, 'srv-ind-1') as IndividualModel;
      expect(idsByType(sent), {'UNIQUE_BENEFICIARY_ID': null, 'PASSPORT': null});
    });

    test('the address id is still filled as before', () {
      final sent = upload(
        serverIndividual([identifier('DEFAULT', 'D-1', id: 'X')]),
        editedIndividual([identifier('PASSPORT', 'SLR1')]),
      );
      expect(sent.address!.single.id, 'srv-addr-1');
    });
  });

  group('identifierServerIds', () {
    test('stores one typed entry per identifier with an id and a type', () {
      expect(
        identifierServerIds([
          identifier('UNIQUE_BENEFICIARY_ID', 'Yeligban_1', id: 'X'),
          identifier('NATIONAL_ID', 'NID1', id: 'Y'),
          identifier('PASSPORT', 'SLR1'),
          IdentifierModel(
            id: 'W',
            individualClientReferenceId: individualRef,
            clientReferenceId: 'no-type',
          ),
        ]).map((a) => '${a.idType}=${a.id}'),
        [
          'individualIdentifierId:UNIQUE_BENEFICIARY_ID=X',
          'individualIdentifierId:NATIONAL_ID=Y',
        ],
      );
    });

    test('null identifiers give no entries', () {
      expect(identifierServerIds(null), isEmpty);
      expect(withIdentifierServerIds(null, const []), isNull);
    });
  });
}
