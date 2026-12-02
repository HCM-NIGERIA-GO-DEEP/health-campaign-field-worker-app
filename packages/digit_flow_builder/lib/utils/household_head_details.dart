/// The household record carries a copy of its head's details, and a task
/// saved together with the head carries the head's mobile number.
///
/// Reports read the head's name, phone and gender from the Household itself
/// (Liberia CR 2026-11-27; SL QA 2026-12-02: "mobile number is not passing in
/// the household and task"). They live on the head's Individual, so
/// CREATE_EVENT and UPDATE_EVENT copy them onto the Household that is saved
/// in the same batch ([withHouseholdHeadDetails]). Reading them from the
/// record being saved keeps the copy right on every create and edit path,
/// whichever form or config built the records.
///
/// The keys are the ones the delivery task already uses for the same values.
library;

import 'package:digit_data_model/data_model.dart';
import 'package:flutter/foundation.dart';

const headNameKey = 'headName';
const headMobileNumberKey = 'headMobileNumber';
const headGenderKey = 'headGender';
const headIndividualClientReferenceIdKey = 'headIndividualClientReferenceId';

/// The head's beneficiary id: the e-token, or the default id of a head who
/// has no e-token (a household that declined consent, a closed household).
///
/// It is NOT stored as `identifiers`, the key a registered household gets
/// from the hidden id field of the Household Details page: the edit prefill
/// copies every additional field back into the form by name, and a default id
/// in that field would be taken for an e-token and stop a revisit from giving
/// the head a real one.
const headBeneficiaryIdKey = 'headBeneficiaryId';

/// Every id the head has gets its own field, named this prefix plus the
/// identifier type: `headIdentifier_UNIQUE_BENEFICIARY_ID`,
/// `headIdentifier_DEFAULT`, `headIdentifier_NATIONAL_ID` ... A household
/// that declined consent on a revisit can have more than a default id, and
/// one field per id is the easy form to read (Amit, 2026-12-02).
const headIdentifierKeyPrefix = 'headIdentifier_';

const _eTokenIdentifierType = 'UNIQUE_BENEFICIARY_ID';
const _defaultIdentifierType = 'DEFAULT';

/// The key a task uses for the household it belongs to.
const taskHouseholdClientReferenceIdKey = 'householdClientReferenceId';

/// [batch] (the records one CREATE_EVENT or UPDATE_EVENT is about to save)
/// with the head's details copied onto its Household, and the head's mobile
/// number copied onto each Task of that household in the batch.
///
/// Copies only when the batch holds exactly one Household and exactly one
/// Individual, and no HouseholdMember in the batch says that individual is
/// not the head of that household. Every form that saves a Household
/// together with an Individual is a form about the head; a member's form
/// saves no Household, or saves it with the member's HouseholdMember record.
///
/// Every Task in the batch gets the mobile number, unless it names another
/// household (Amit, 2026-12-02: the number goes on all tasks when the head
/// has one). The delivery tasks are saved without a Household or an
/// Individual, so this rule never reaches them; their mapping writes the
/// number.
///
/// The Household also gets `headBeneficiaryId` (the head's e-token, or the
/// default id of a head who has none) and one `headIdentifier_<type>` field
/// for every id the head has.
///
/// [storedRecords] are the rows already in the DB for the household being
/// edited. They are used only when the batch saves the Household without any
/// Individual (the revisit that saves just a consent "No"): the stored head
/// is then read, never saved, so that household still shows its head's ids.
///
/// A detail the head does not have (no phone, no gender) is removed, never
/// saved empty. A value that changes keeps its place in the list, so an
/// unchanged record still compares equal to the stored one.
///
/// Returns [batch] itself when there is nothing to change, and never throws:
/// saving the records matters more than the copy.
List<EntityModel> withHouseholdHeadDetails(
  List<EntityModel> batch, {
  List<EntityModel> storedRecords = const [],
}) {
  try {
    final households = batch.whereType<HouseholdModel>().toList();
    if (households.length != 1) return batch;
    final household = households.single;

    var individuals = batch.whereType<IndividualModel>().toList();
    var members = batch.whereType<HouseholdMemberModel>().toList();
    if (individuals.isEmpty) {
      // Only the stored rows of this same household may stand in.
      final sameHousehold = storedRecords.whereType<HouseholdModel>().any(
          (stored) => stored.clientReferenceId == household.clientReferenceId);
      if (!sameHousehold) return batch;
      individuals = storedRecords.whereType<IndividualModel>().toList();
      members = [
        ...members,
        ...storedRecords.whereType<HouseholdMemberModel>(),
      ];
    }
    if (individuals.length != 1) return batch;
    final head = individuals.single;

    for (final member in members) {
      if (member.individualClientReferenceId != head.clientReferenceId) {
        continue;
      }
      if (!member.isHeadOfHousehold) return batch;
      final memberHousehold = member.householdClientReferenceId;
      if (memberHousehold != null &&
          memberHousehold != household.clientReferenceId) {
        return batch;
      }
    }

    final mobileNumber = head.mobileNumber?.trim();
    final householdDetails = <String, String?>{
      headNameKey: [head.name?.givenName, head.name?.familyName]
          .map((part) => part?.trim() ?? '')
          .where((part) => part.isNotEmpty)
          .join(' '),
      headMobileNumberKey: mobileNumber,
      headGenderKey: head.gender?.toValue().toString(),
      headIndividualClientReferenceIdKey: head.clientReferenceId,
    };
    // Only when this save holds an id for the head: a save that carries no
    // identifiers says nothing about them, so a stored copy is kept.
    final beneficiaryId = _beneficiaryIdOf(head);
    if (beneficiaryId != null) {
      householdDetails[headBeneficiaryIdKey] = beneficiaryId;
    }
    final identifiers = _identifiersOf(head);
    if (identifiers.isNotEmpty) {
      // A stored field of an id the head no longer has is removed.
      for (final field in household.additionalFields?.fields ??
          const <AdditionalField>[]) {
        if (field.key.startsWith(headIdentifierKeyPrefix)) {
          householdDetails[field.key] = null;
        }
      }
      householdDetails.addAll(identifiers);
    }
    final taskDetails = <String, String?>{headMobileNumberKey: mobileNumber};

    final replaced = <EntityModel, EntityModel>{};

    final householdFields = _withDetails(
      household.additionalFields?.fields,
      householdDetails,
    );
    if (householdFields != null) {
      replaced[household] = household.copyWith(
        additionalFields: HouseholdAdditionalFields(
          version: household.additionalFields?.version ?? 1,
          fields: householdFields,
        ),
      );
    }

    for (final task in batch.whereType<TaskModel>()) {
      final existing = task.additionalFields?.fields ?? const [];
      final ofAnotherHousehold = existing.any((field) =>
          field.key == taskHouseholdClientReferenceIdKey &&
          field.value != null &&
          field.value.toString().isNotEmpty &&
          field.value.toString() != household.clientReferenceId);
      if (ofAnotherHousehold) continue;

      final taskFields = _withDetails(existing, taskDetails);
      if (taskFields == null) continue;
      replaced[task] = task.copyWith(
        additionalFields: TaskAdditionalFields(
          version: task.additionalFields?.version ?? 1,
          fields: taskFields,
        ),
      );
    }

    if (replaced.isEmpty) return batch;
    return [
      for (final entity in batch) _replacement(replaced, entity) ?? entity,
    ];
  } catch (e) {
    debugPrint('Could not copy the head\'s details: $e');
    return batch;
  }
}

/// One `headIdentifier_<type>` entry for every complete identifier of
/// [head], in type order so the same ids always give the same fields; empty
/// when the head has none. Two ids of one type are joined with ", ".
Map<String, String> _identifiersOf(IndividualModel head) {
  final byType = <String, List<String>>{};
  for (final identifier in head.identifiers ?? const <IdentifierModel>[]) {
    final type = identifier.identifierType?.trim() ?? '';
    final id = identifier.identifierId?.trim() ?? '';
    if (type.isEmpty || id.isEmpty) continue;
    byType.putIfAbsent(type, () => []).add(id);
  }
  return {
    for (final type in byType.keys.toList()..sort())
      '$headIdentifierKeyPrefix$type': (byType[type]!..sort()).join(', '),
  };
}

/// The e-token of [head], else the default id, else null.
String? _beneficiaryIdOf(IndividualModel head) {
  String? idOfType(String type) {
    for (final identifier in head.identifiers ?? const <IdentifierModel>[]) {
      final id = identifier.identifierId?.trim() ?? '';
      if (identifier.identifierType == type && id.isNotEmpty) return id;
    }
    return null;
  }

  return idOfType(_eTokenIdentifierType) ?? idOfType(_defaultIdentifierType);
}

/// The record that takes the place of [entity], found by identity: two
/// records with equal values are still two records.
EntityModel? _replacement(
  Map<EntityModel, EntityModel> replaced,
  EntityModel entity,
) {
  for (final entry in replaced.entries) {
    if (identical(entry.key, entity)) return entry.value;
  }
  return null;
}

/// [fields] with every key of [details] set to its value, or null when the
/// list already says exactly that.
///
/// A key whose value is null or empty is removed. A second entry of the same
/// key is removed. A changed value keeps its place; a new key goes last.
List<AdditionalField>? _withDetails(
  List<AdditionalField>? fields,
  Map<String, String?> details,
) {
  final result = <AdditionalField>[];
  final written = <String>{};
  var changed = false;
  for (final field in fields ?? const <AdditionalField>[]) {
    if (!details.containsKey(field.key)) {
      result.add(field);
      continue;
    }
    final value = details[field.key];
    if (value == null || value.isEmpty || !written.add(field.key)) {
      changed = true;
      continue;
    }
    if (field.value != value) changed = true;
    result.add(field.value == value ? field : AdditionalField(field.key, value));
  }
  details.forEach((key, value) {
    if (value == null || value.isEmpty || written.contains(key)) return;
    result.add(AdditionalField(key, value));
    changed = true;
  });
  return changed ? result : null;
}
