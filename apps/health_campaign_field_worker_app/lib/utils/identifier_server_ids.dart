import 'package:digit_data_model/data_model.dart';

/// Prefix of the oplog additional ids that hold an individual's identifier
/// server ids. The identifier type follows the colon
/// (`individualIdentifierId:UNIQUE_BENEFICIARY_ID`), so an upload can give each
/// identifier the server id of its own type.
const individualIdentifierIdPrefix = 'individualIdentifierId:';

/// The additional ids to store when an individual is read back from the server:
/// one per identifier that has a server id and a type.
List<AdditionalId> identifierServerIds(Iterable<IdentifierModel>? identifiers) {
  final result = <AdditionalId>[];
  for (final identifier in identifiers ?? const <IdentifierModel>[]) {
    final id = identifier.id;
    final type = identifier.identifierType?.trim() ?? '';
    if (id == null || id.isEmpty || type.isEmpty) continue;
    result.add(AdditionalId(idType: '$individualIdentifierIdPrefix$type', id: id));
  }
  return result;
}

/// Gives each identifier that has no server id the stored server id of the same
/// identifier type, before an individual is uploaded.
///
/// An identifier of a type the server does not hold yet (a new e-token on a
/// revisit) keeps no id, so the server adds it as a new identifier. A server id
/// is never given to two identifiers: the server writes both onto one row and
/// keeps only the last (SL QA 2026-12-03, e-token lost after a revisit saved
/// before the first sync).
List<IdentifierModel>? withIdentifierServerIds(
  List<IdentifierModel>? identifiers,
  Iterable<AdditionalId> additionalIds,
) {
  if (identifiers == null) return null;

  final idByType = <String, String>{};
  for (final additionalId in additionalIds) {
    if (!additionalId.idType.startsWith(individualIdentifierIdPrefix)) continue;
    final type =
        additionalId.idType.substring(individualIdentifierIdPrefix.length);
    if (type.isEmpty || additionalId.id.isEmpty) continue;
    idByType.putIfAbsent(type, () => additionalId.id);
  }

  final usedIds = <String>{
    for (final identifier in identifiers)
      if (identifier.id != null) identifier.id!,
  };

  return identifiers.map((identifier) {
    if (identifier.id != null) return identifier;
    final type = identifier.identifierType?.trim() ?? '';
    final serverId = idByType[type];
    if (serverId == null || usedIds.contains(serverId)) return identifier;
    usedIds.add(serverId);
    return identifier.copyWith(id: serverId);
  }).toList();
}
