import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/registration_flows.dart';

/// Guards the Household Details phone rule: a Liberia number is 10 digits and
/// starts with 0 (QA, 2026-11-30). The JSON asset kept the older 9-digit rule
/// after the Dart copy had moved to 10 digits, so the phone refused a correct
/// number. Both copies of the config are checked: the JSON asset that is
/// uploaded to MDMS, and `sampleFlows`, which home.dart passes as the
/// fallback the app renders when MDMS has not been fetched.
void main() {
  Map<String, dynamic> householdDetailsPhone(dynamic flows, String source) {
    final household = (flows as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((flow) => flow['name'] == 'HOUSEHOLD');
    final page = (household['pages'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((page) => page['page'] == 'householdDetails');
    return (page['properties'] as List).cast<Map<String, dynamic>>().firstWhere(
          (field) => field['fieldName'] == 'phone',
          orElse: () => fail('$source: householdDetails has no phone field'),
        );
  }

  List<dynamic> jsonFlows() {
    final file = File(
      '${Directory.current.path}/assets/configs/json/REGISTRATION.json',
    );
    var text = file.readAsStringSync();
    if (text.startsWith('﻿')) text = text.substring(1);
    return (jsonDecode(text) as Map<String, dynamic>)['flows'] as List;
  }

  Map<String, dynamic> rule(Map<String, dynamic> phone, String type) =>
      (phone['validations'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((v) => v['type'] == type);

  /// What the forms engine does with the rules: every one must pass.
  bool accepts(Map<String, dynamic> phone, String number) {
    final min = rule(phone, 'minLength')['value'] as int;
    final max = rule(phone, 'maxLength')['value'] as int;
    final pattern = RegExp(rule(phone, 'pattern')['value'] as String);
    return number.length >= min &&
        number.length <= max &&
        pattern.hasMatch(number);
  }

  void expectTenDigitsFromZero(Map<String, dynamic> phone, String source) {
    final lengthRange = phone['lengthRange'] as Map<String, dynamic>;
    expect(rule(phone, 'minLength')['value'], 10, reason: '$source minLength');
    expect(rule(phone, 'maxLength')['value'], 10, reason: '$source maxLength');
    expect(lengthRange['minLength'], 10, reason: '$source lengthRange');
    expect(lengthRange['maxLength'], 10, reason: '$source lengthRange');

    // The message must name the length it enforces.
    const lengthKey = 'MOBILE_LENGTH_10_DIGIT_ERROR';
    expect(lengthRange['errorMessage'], lengthKey, reason: source);
    expect(rule(phone, 'minLength')['message'], lengthKey, reason: source);
    expect(rule(phone, 'maxLength')['message'], lengthKey, reason: source);
    expect(
      rule(phone, 'pattern')['message'],
      'MOBILE_NUMBER_START_WITH_ZERO_ERROR',
      reason: source,
    );

    expect(accepts(phone, '0123456789'), isTrue, reason: '$source 0 + 9');
    expect(accepts(phone, '012345678'), isFalse, reason: '$source 9 digits');
    expect(accepts(phone, '01234567890'), isFalse, reason: '$source 11');
    expect(accepts(phone, '1234567890'), isFalse, reason: '$source no 0');
    expect(accepts(phone, '01'), isFalse, reason: '$source too short');
    expect(accepts(phone, '01234 6789'), isFalse, reason: '$source space');

    // Still optional: an empty phone must not be refused.
    expect(phone['required'], isFalse, reason: source);
    expect(
      (phone['validations'] as List)
          .cast<Map<String, dynamic>>()
          .any((v) => v['type'] == 'required'),
      isFalse,
      reason: source,
    );
  }

  test('REGISTRATION.json phone takes 10 digits starting with 0', () {
    expectTenDigitsFromZero(
      householdDetailsPhone(jsonFlows(), 'REGISTRATION.json'),
      'REGISTRATION.json',
    );
  });

  test('sampleFlows phone takes 10 digits starting with 0', () {
    expectTenDigitsFromZero(
      householdDetailsPhone((sampleFlows as Map)['flows'], 'sampleFlows'),
      'sampleFlows',
    );
  });

  test('both copies hold the same phone field', () {
    expect(
      jsonEncode(householdDetailsPhone(jsonFlows(), 'REGISTRATION.json')),
      jsonEncode(
        jsonDecode(
          jsonEncode(householdDetailsPhone(
              (sampleFlows as Map)['flows'], 'sampleFlows')),
        ),
      ),
    );
  });
}
