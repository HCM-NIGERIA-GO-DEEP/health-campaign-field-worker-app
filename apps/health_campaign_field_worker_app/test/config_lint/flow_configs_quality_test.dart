// Runs the flow config lint (flow_config_lint.dart) over the bundled configs in
// assets/configs/json (a clone of the config repo) against the transformer
// mappings and fn: registrations this APK ships.
//
// A finding fails the test unless known_findings.txt lists it with a reason; a
// listed finding that no longer occurs also fails, so the list only shrinks.
// known_findings.txt belongs to the settings commit in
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
const _fnSourceRoots = ['lib', '../../packages'];

List<String> _configFileNames() => Directory(_configDir)
    .listSync()
    .whereType<File>()
    .map((f) => f.uri.pathSegments.last)
    .toList();

/// Decodes the module config files; a file that fails to decode is left out
/// and reported by the lint as invalid JSON.
Map<String, Object?> _decodeModules(List<String> names) {
  final out = <String, Object?>{};
  for (final name in names.where(isModuleConfigFileName)) {
    var text = utf8.decode(File('$_configDir/$name').readAsBytesSync());
    // Some config files start with a byte-order mark (U+FEFF).
    if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
      text = text.substring(1);
    }
    try {
      out[name] = jsonDecode(text);
    } on FormatException {
      // Reported as config-json-invalid.
    }
  }
  return out;
}

Set<String> _registeredFunctions() {
  final sources = <String>[];
  for (final root in _fnSourceRoots) {
    for (final f in Directory(root).listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final p = f.path.replaceAll('\\', '/');
      // Only library code registers functions; skip tests and generated code.
      if (root == '../../packages' && !p.contains('/lib/')) continue;
      if (p.endsWith('.g.dart') || p.endsWith('.freezed.dart')) continue;
      sources.add(f.readAsStringSync());
    }
  }
  return registeredFunctionsFromSources(sources);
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

  test('the bundled config folder holds module configs', () {
    expect(hasConfigs, isTrue,
        reason: '$_configDir is empty: clone the config repo there first. '
            'The APK cannot be built without it either.');
  });

  test('settings folder is at the commit in tools/release/settings-pin.json',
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
            'settings-pin.json. Fix this first: with other settings, the '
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

  test('fn: registrations can be read from the sources', () {
    final fns = _registeredFunctions();
    // One FunctionRegistry.register call and one forms-engine map entry.
    expect(fns, containsAll(['getCurrentCycleIndex', 'calculateWastage']));
  });

  test('known_findings.txt parses', () {
    expect(() => parseKnownFindings(File(_knownFile).readAsStringSync()),
        returnsNormally);
  });

  test('flow configs have no new chain, dead-block or unknown-fn findings', () {
    if (!hasConfigs) return; // reported by the first test
    final names = _configFileNames();
    final findings = lintFlowConfigs(
      files: names,
      configs: _decodeModules(names),
      transformerConfigs: Map<String, Object?>.from(jsonConfig),
      engineContextKeys: engine.keys,
      registeredFunctions: _registeredFunctions(),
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
