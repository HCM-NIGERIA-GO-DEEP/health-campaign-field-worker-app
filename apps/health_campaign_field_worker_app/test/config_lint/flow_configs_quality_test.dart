// Runs the flow config lint (flow_config_lint.dart) over the bundled configs in
// assets/configs/json (a clone of the config repo) against the transformer
// mappings and the names (functions, actions, formats, modules) this APK ships.
//
// A finding fails the test unless known_findings.txt lists it with a reason; a
// listed finding that no longer occurs also fails, so the list only shrinks.
// known_findings.txt belongs to the config commit in
// tools/release/settings-pin.json: run with the config clone at that commit.
//
// Run from the app folder (apps/health_campaign_field_worker_app): the paths
// below are relative to it.
import 'dart:convert';
import 'dart:io';

import 'package:digit_flow_builder/data/transformer_config.dart';
import 'package:flutter_test/flutter_test.dart';

import 'flow_config_lint.dart';

const _configDir = 'assets/configs/json';
const _configGitHead = 'assets/configs/.git/HEAD';
const _pinFile = '../../tools/release/settings-pin.json';
const _knownFile = 'test/config_lint/known_findings.txt';
const _executorFile = '../../packages/digit_flow_builder/lib/action_handler/'
    'executors/transformer_executor.dart';
const _transformJsonFile =
    '../../packages/digit_flow_builder/lib/utils/utils.dart';
const _sourceRoots = ['lib', '../../packages'];

List<String> _configFileNames() => Directory(_configDir)
    .listSync()
    .whereType<File>()
    .map((f) => f.uri.pathSegments.last)
    .toList();

/// The raw text of each module config file.
Map<String, String> _readModules(List<String> names) {
  final out = <String, String>{};
  for (final name in names.where(isModuleConfigFileName)) {
    final text = utf8.decode(File('$_configDir/$name').readAsBytesSync());
    // Some config files start with a byte-order mark (U+FEFF).
    out[name] = text.startsWith('\uFEFF') ? text.substring(1) : text;
  }
  return out;
}

/// Decodes the module config files; a file that fails to decode is left out
/// and reported by the lint as invalid JSON.
Map<String, Object?> _decodeModules(Map<String, String> texts) {
  final out = <String, Object?>{};
  for (final MapEntry(key: name, value: text) in texts.entries) {
    try {
      out[name] = jsonDecode(text);
    } on FormatException {
      // Reported as config-json-invalid.
    }
  }
  return out;
}

AppNames _namesOfTheApp() {
  final sources = <String>[];
  for (final root in _sourceRoots) {
    for (final f in Directory(root).listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final p = f.path.replaceAll('\\', '/');
      // Only library code runs in the app; skip tests and generated code.
      if (root == '../../packages' && !p.contains('/lib/')) continue;
      if (p.endsWith('.g.dart') || p.endsWith('.freezed.dart')) continue;
      sources.add(f.readAsStringSync());
    }
  }
  return AppNames.fromSources(sources);
}

String _configBranch() {
  final head = File(_configGitHead);
  if (!head.existsSync()) return 'unknown (no $_configGitHead)';
  return head.readAsStringSync().trim().replaceFirst('ref: refs/heads/', '');
}

void main() {
  final hasConfigs = Directory(_configDir).existsSync() &&
      _configFileNames().any((n) => n.toLowerCase().endsWith('.json'));
  final engine =
      engineContextFromSource(File(_executorFile).readAsStringSync());
  final app = _namesOfTheApp();

  test('the bundled config folder holds module configs', () {
    expect(hasConfigs, isTrue,
        reason: '$_configDir is empty: clone the config repo there first. '
            'The APK cannot be built without it either.');
  });

  test('config is at the commit in tools/release/settings-pin.json',
      () {
    final pin = (jsonDecode(File(_pinFile).readAsStringSync())
        as Map<String, dynamic>)['commit'];
    // Without a clone of its own, git would answer for the app repo.
    final git = File(_configGitHead).existsSync()
        ? Process.runSync('git', ['-C', 'assets/configs', 'rev-parse', 'HEAD'])
        : null;
    final head = git?.exitCode == 0 ? '${git!.stdout}'.trim() : 'not a clone';
    expect(head, pin,
        reason: 'assets/configs is at $head, but settings-pin.json says $pin. '
            'Run tools/release/get_settings.sh, or put the new commit in '
            'settings-pin.json. Fix this first: with another config, the '
            'findings below are not about this app.');
  });

  test('the engine context keys can be read from the executor source', () {
    // If the executor is restructured, update engineContextFromSource rather
    // than hard-coding a list that would go stale.
    expect(engine.keys, containsAll(['projectId', 'tenantId', 'userUUID']));
    // A spread other than the action's own data adds keys the lint cannot
    // see, so context-key-not-supplied would report false findings.
    expect(engine.spreads, {'extraContext'},
        reason: 'contextMap spreads ${engine.spreads}; teach the lint about '
            'the new spread before trusting context-key-not-supplied');
  });

  test('the names that the app knows can be read from the sources', () {
    // If the code is restructured, update AppNames.fromSources rather than
    // hard-coding a list that would go stale.
    expect(app.missing, isEmpty);
    // One name from each place in the code.
    expect(app.flowFunctions, contains('getCurrentCycleIndex'));
    expect(app.formFunctions, contains('calculateWastage'));
    expect(app.conditionFunctions, containsAll(['contains', 'not', 'max']));
    expect(app.actions, containsAll(['NAVIGATION', 'UPDATE_STOCK_BALANCE']));
    expect(app.permissionActions, contains('REQUEST_PERMISSION'));
    expect(app.screenTypes, {'FORM', 'TEMPLATE'});
    expect(app.fieldFormats, containsAll(['date', 'text']));
    expect(app.widgetFormats, containsAll(['textTemplate', 'customRow']));
    expect(app.permissionFormats, containsAll(['card', 'infoCard']));
    expect(app.pageKeys, containsAll(['properties', 'submitCondition']));
    expect(app.pageKeys, isNot(contains('footer')));
    expect(
        app.validationTypes,
        containsAll([
          'regex',
          'relativeMin',
          'facilityHierarchy',
          'endDate',
          'maxAge',
          'maxAgeHead',
        ]));
    expect(app.entityTypes, containsAll(['HouseholdModel', 'HFReferralModel']));
    expect(app.modules, containsAll(['REGISTRATION', 'PERMISSIONHANDLER']));
    expect(app.modulesNotFromServer, {'ATTENDANCE'});
    // Two engines, two lists. If this fails, look again at who reads what.
    expect(app.flowFunctions, isNot(contains('calculateWastage')));
  });

  test('each key of a form page that the app copies can be read', () {
    // The lint skips a page key that is not in app.pageKeys as dead. A key that
    // is copied in another form than 'x': pageMap['x'] would be skipped too.
    final source = File(_transformJsonFile).readAsStringSync();
    final block =
        RegExp(r'final transformedPage = <String, dynamic>\{([^]*?)\n      \};')
            .firstMatch(source)
            ?.group(1);
    expect(block, isNotNull, reason: 'transformJson has another form now');
    final keys = RegExp(r"^\s*'(\w+)':", multiLine: true)
        .allMatches(block!)
        .map((m) => m.group(1)!);
    expect(keys, isNotEmpty);
    expect(app.pageKeys, containsAll(keys));
    expect(block, isNot(contains(RegExp(r'\.\.\.|\bfor \(|\bif \('))));
    expect(source, isNot(contains(RegExp(r'transformedPage[.\[]'))));
  });

  test('known_findings.txt parses', () {
    expect(() => parseKnownFindings(File(_knownFile).readAsStringSync()),
        returnsNormally);
  });

  test('flow configs have no new findings', () {
    if (!hasConfigs) return; // reported by the first test
    final files = _configFileNames();
    final texts = _readModules(files);
    final findings = lintFlowConfigs(
      files: files,
      configs: _decodeModules(texts),
      transformerConfigs: Map<String, Object?>.from(jsonConfig),
      engineContextKeys: engine.keys,
      names: app,
      texts: texts,
    );
    final known = parseKnownFindings(File(_knownFile).readAsStringSync())
        .map((k) => k.id);
    final result = compareWithKnown(findings, known);
    expect(result.ok, isTrue,
        reason: result.describe(
          knownFile: _knownFile,
          context: 'Config clone branch: ${_configBranch()}. '
              '(known_findings.txt is per config branch.)',
        ));
  });
}
