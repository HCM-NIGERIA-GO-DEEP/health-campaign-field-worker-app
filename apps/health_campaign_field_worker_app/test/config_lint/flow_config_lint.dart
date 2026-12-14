/// Static checks for the flow config JSON files (assets/configs/json/*.json)
/// against the transformer mappings (`jsonConfig` in digit_flow_builder's
/// transformer_config.dart) and the `fn:` functions the app registers.
///
/// The flow engine drops a value silently when one link of the save chain is
/// missing: NAVIGATION data -> FETCH_TRANSFORMER_CONFIG `data` -> mapping
/// `__context:<key>`. These checks turn those silent drops, unknown functions
/// and config blocks the engine never reads into test failures.
///
/// Pure Dart (no Flutter or package imports), so the checks compile even when
/// unrelated app code does not. The configs, the mappings and the
/// known-findings file belong to one campaign branch: run the checks with the
/// config clone on the branch that matches the app branch.
library flow_config_lint;

/// One problem found in a config. [id] is stable across runs and is what the
/// known-findings file lists.
class LintFinding {
  const LintFinding({
    required this.rule,
    required this.file,
    required this.where,
    required this.detail,
  });

  final String rule;
  final String file;
  final String where;
  final String detail;

  String get id => '$rule | $file | $where | $detail';

  @override
  String toString() => id;

  @override
  bool operator ==(Object other) => other is LintFinding && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Rule names, each with a one-line fix hint for config authors.
abstract final class LintRules {
  /// A file in the bundled config folder that is not a module config
  /// (e.g. "REGISTRATION copy.json"): pubspec packs the whole folder into the
  /// APK.
  static const configFileName = 'config-file-name';

  /// A module config that is not valid JSON.
  static const configJsonInvalid = 'config-json-invalid';

  /// Any action under `pages` of a FORM flow (page `onAction`, page `footer`,
  /// field-level actions). transformJson copies only a fixed key list to the
  /// forms engine, the forms engine runs no actions, and FORM submit runs only
  /// the flow-level `onAction`, so these actions never run.
  static const formPageAction = 'form-page-action';

  /// FETCH_TRANSFORMER_CONFIG / REVERSE_TRANSFORM names a transformer config
  /// that does not exist: the executor logs and saves nothing.
  static const unknownTransformerConfig = 'unknown-transformer-config';

  /// FETCH_TRANSFORMER_CONFIG `data` that is not a list of `{key, value}`
  /// entries with a String key; the executor's casts throw on it.
  static const malformedActionData = 'malformed-action-data';

  /// A FETCH_TRANSFORMER_CONFIG `data` key that the named mapping never reads.
  static const dataKeyNotRead = 'data-key-not-read';

  /// A mapping reads `__context:<key>` that neither the engine nor this action
  /// supplies: the field is saved as null by this action.
  static const contextKeyNotSupplied = 'context-key-not-supplied';

  /// A `fn:<name>(` call to a function nothing registers: it resolves to ''
  /// with no error.
  static const unknownFunction = 'unknown-fn';

  static const hints = {
    configFileName:
        'delete the file or move it out of assets/configs/json; everything '
            'in that folder ships inside the APK',
    configJsonInvalid: 'fix the JSON syntax',
    formPageAction:
        'delete it; only the FORM flow-level onAction runs on submit (move '
            'anything still needed there)',
    unknownTransformerConfig:
        'use a configName that exists in transformer_config.dart, or add the '
            'mapping there (needs an APK)',
    malformedActionData:
        'make data a list of {"key": "...", "value": "..."} entries',
    dataKeyNotRead:
        'the mapping never reads this key: delete the entry, or add '
            '"__context:<key>" to the mapping (needs an APK)',
    contextKeyNotSupplied:
        'the mapping reads __context:<key> but this action does not pass it: '
            'add {"key": "<key>", "value": ...} to the action data',
    unknownFunction:
        'no fn with this name is registered on this branch: fix the name or '
            'register the function (needs an APK)',
  };

  static List<String> get all => hints.keys.toList();

  /// Rules that must be fixed, never listed as known: a wrong file ships in the
  /// APK, invalid JSON breaks the module.
  static const neverKnown = {configFileName, configJsonInvalid};
}

const _transformActions = {'FETCH_TRANSFORMER_CONFIG', 'REVERSE_TRANSFORM'};
final _moduleFileName = RegExp(r'^[A-Z][A-Z0-9_]*\.json$');
final _contextRef = RegExp(r'__context:([A-Za-z0-9_]+)');
final _plainPathHead = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)');
final _fnCall = RegExp(r'fn:([A-Za-z_][A-Za-z0-9_]*)\(');

/// True when [fileName] is a module config file name, e.g. `REGISTRATION.json`.
bool isModuleConfigFileName(String fileName) =>
    _moduleFileName.hasMatch(fileName);

/// Runs every rule.
///
/// [files] lists every file name in the config folder. [configs] maps the
/// module file names to their decoded JSON; a module file missing from
/// [configs] is reported as invalid JSON. [transformerConfigs] is
/// `jsonConfig`. [engineContextKeys] are the keys the transformer executor puts
/// into the mapping context itself. [registeredFunctions] are the `fn:` names
/// the app registers; pass null to skip the unknown-fn rule.
List<LintFinding> lintFlowConfigs({
  required Iterable<String> files,
  required Map<String, Object?> configs,
  required Map<String, Object?> transformerConfigs,
  required Set<String> engineContextKeys,
  Set<String>? registeredFunctions,
}) {
  final findings = <LintFinding>{};

  for (final file in files.toList()..sort()) {
    if (!isModuleConfigFileName(file)) {
      findings.add(LintFinding(
        rule: LintRules.configFileName,
        file: file,
        where: '-',
        detail: 'not a module config file name',
      ));
      continue;
    }
    if (!configs.containsKey(file)) {
      findings.add(LintFinding(
        rule: LintRules.configJsonInvalid,
        file: file,
        where: '-',
        detail: 'could not be decoded',
      ));
      continue;
    }
    final config = configs[file];
    if (registeredFunctions != null) {
      _visit(config, (_, value) {
        if (value is! String) return;
        for (final m in _fnCall.allMatches(value)) {
          final name = m.group(1)!;
          if (!registeredFunctions.contains(name)) {
            findings.add(LintFinding(
              rule: LintRules.unknownFunction,
              file: file,
              where: '-',
              detail: name,
            ));
          }
        }
      });
    }
    final flows = config is Map ? config['flows'] : null;
    if (flows is! List) continue;

    for (final flow in flows.whereType<Map>()) {
      final flowName = '${flow['name'] ?? flow['screenType'] ?? '?'}';
      final isForm = flow['screenType'] == 'FORM';
      final live = <Map>[];
      for (final entry in flow.entries) {
        if (isForm && entry.key == 'pages') {
          _reportFormPageActions(entry.value, file, flowName, findings);
        } else {
          _collectActions(entry.value, live);
        }
      }
      for (final action in live) {
        _checkTransformAction(
          action,
          file: file,
          flowName: flowName,
          transformerConfigs: transformerConfigs,
          engineContextKeys: engineContextKeys,
          findings: findings,
        );
      }
    }
  }

  return findings.toList()..sort((a, b) => a.id.compareTo(b.id));
}

void _reportFormPageActions(
    Object? pages, String file, String flowName, Set<LintFinding> findings) {
  if (pages is! List) return;
  for (final page in pages.whereType<Map>()) {
    for (final entry in page.entries) {
      final actions = <Map>[];
      _collectActions(entry.value, actions);
      if (actions.isEmpty) continue;
      findings.add(LintFinding(
        rule: LintRules.formPageAction,
        file: file,
        where: '$flowName/${page['page'] ?? '?'}',
        detail: '${entry.key} holds actions that never run',
      ));
    }
  }
}

void _checkTransformAction(
  Map action, {
  required String file,
  required String flowName,
  required Map<String, Object?> transformerConfigs,
  required Set<String> engineContextKeys,
  required Set<LintFinding> findings,
}) {
  final type = action['actionType'];
  if (!_transformActions.contains(type)) return;
  final props = action['properties'];
  final configName = props is Map ? props['configName'] : null;
  final mapping = configName is String ? transformerConfigs[configName] : null;
  if (mapping == null) {
    findings.add(LintFinding(
      rule: LintRules.unknownTransformerConfig,
      file: file,
      where: '$flowName:$type',
      detail: configName is String
          ? '$configName (not in transformer_config.dart)'
          : '(no configName)',
    ));
    return;
  }
  if (type != 'FETCH_TRANSFORMER_CONFIG') return;
  configName as String;
  final where = '$flowName:$configName';

  final data = props is Map ? props['data'] : null;
  final supplied = <String>{};
  if (data != null && data is! List) {
    findings.add(LintFinding(
      rule: LintRules.malformedActionData,
      file: file,
      where: where,
      detail: 'data is not a list',
    ));
  }
  final reads = contextReadsOf(mapping);
  for (final entry in data is List ? data : const []) {
    final key = entry is Map ? entry['key'] : null;
    if (key is! String) {
      findings.add(LintFinding(
        rule: LintRules.malformedActionData,
        file: file,
        where: where,
        detail: 'entry without a String key',
      ));
      continue;
    }
    supplied.add(key);
    if (!reads.contains(key)) {
      findings.add(LintFinding(
        rule: LintRules.dataKeyNotRead,
        file: file,
        where: where,
        detail: key,
      ));
    }
  }

  for (final key in strictContextReadsOf(mapping)) {
    if (engineContextKeys.contains(key) || supplied.contains(key)) continue;
    findings.add(LintFinding(
      rule: LintRules.contextKeyNotSupplied,
      file: file,
      where: where,
      detail: key,
    ));
  }
}

/// Every context key a mapping may read: `__context:<key>` anywhere in a
/// string (also nested in `__pad:`, `__switch:` ...), plus the head of a plain
/// `listSource` path. A plain listSource is read from form data
/// (transformer_service getValueFromMapping), so counting its head is an
/// over-approximation on purpose: [LintRules.dataKeyNotRead] then never flags
/// a key that might be read.
Set<String> contextReadsOf(Object? mapping) {
  final reads = strictContextReadsOf(mapping);
  _visit(mapping, (key, value) {
    if (key == 'listSource' && value is String && !value.startsWith('__')) {
      final head = _plainPathHead.firstMatch(value)?.group(1);
      if (head != null) reads.add(head);
    }
  });
  return reads;
}

/// Context keys a mapping certainly reads: only explicit `__context:<key>`.
/// Under-approximates on purpose, so [LintRules.contextKeyNotSupplied] does
/// not flag a key that might come from somewhere else.
Set<String> strictContextReadsOf(Object? mapping) {
  final reads = <String>{};
  _visit(mapping, (_, value) {
    if (value is String) {
      for (final m in _contextRef.allMatches(value)) {
        reads.add(m.group(1)!);
      }
    }
  });
  return reads;
}

void _visit(Object? node, void Function(Object? key, Object? value) f,
    [Object? key]) {
  f(key, node);
  if (node is Map) {
    for (final e in node.entries) {
      _visit(e.value, f, e.key);
    }
  } else if (node is List) {
    for (final v in node) {
      _visit(v, f, key);
    }
  }
}

/// Collects every action map under [node], including actions nested inside
/// other actions (conditional branches, onError lists).
void _collectActions(Object? node, List<Map> out) {
  if (node is Map) {
    if (node['actionType'] is String) out.add(node);
    for (final v in node.values) {
      _collectActions(v, out);
    }
  } else if (node is List) {
    for (final v in node) {
      _collectActions(v, out);
    }
  }
}

/// What the transformer executor's `contextMap = { ... };` literal holds.
class EngineContext {
  const EngineContext(this.keys, this.spreads);

  /// String keys, e.g. `projectId`.
  final Set<String> keys;

  /// Names spread into the map (`...extraContext`). Any spread other than
  /// `extraContext` adds keys this lint cannot see.
  final Set<String> spreads;
}

/// Reads the executor's `contextMap` literal from its source. Returns empty
/// sets when the literal is not found, so the caller can fail loudly instead
/// of trusting a stale list. Comment lines are ignored.
EngineContext engineContextFromSource(String executorSource) {
  const opener = 'final contextMap = {';
  final start = executorSource.indexOf(opener);
  if (start < 0) return const EngineContext({}, {});
  final end = executorSource.indexOf('};', start);
  if (end < 0) return const EngineContext({}, {});
  final body = executorSource
      .substring(start + opener.length, end)
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('//'))
      .join('\n');
  return EngineContext(
    RegExp(r'''^\s*["']([A-Za-z_][A-Za-z0-9_]*)["']\s*:''', multiLine: true)
        .allMatches(body)
        .map((m) => m.group(1)!)
        .toSet(),
    RegExp(r'\.\.\.\??\s*([A-Za-z_][A-Za-z0-9_]*)')
        .allMatches(body)
        .map((m) => m.group(1)!)
        .toSet(),
  );
}

/// `fn:` names registered in Dart sources: `FunctionRegistry.register('name'`
/// calls (comment lines ignored) and the top-level keys of the forms engine's
/// `final functionRegistry = { 'name': ... }` map.
Set<String> registeredFunctionsFromSources(Iterable<String> sources) {
  final names = <String>{};
  final call =
      RegExp(r'''FunctionRegistry\.register\(\s*['"]([A-Za-z0-9_]+)['"]''');
  final mapKey = RegExp(r'''^  ['"]([A-Za-z0-9_]+)['"]\s*:''', multiLine: true);
  for (final source in sources) {
    final code = source
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    names.addAll(call.allMatches(code).map((m) => m.group(1)!));
    final start = code.indexOf('final functionRegistry = {');
    if (start >= 0) {
      final end = code.indexOf('\n};', start);
      final body = code.substring(start, end < 0 ? code.length : end);
      names.addAll(mapKey.allMatches(body).map((m) => m.group(1)!));
    }
  }
  return names;
}

/// One line of the known-findings file:
/// `rule | file | where | detail | reason`.
class KnownFinding {
  const KnownFinding(this.id, this.reason);
  final String id;
  final String reason;
}

/// Minimum reason length, so a reason has to say something.
const minReasonLength = 20;

/// Parses the known-findings file. Blank lines and `#` comments are skipped.
/// Everything after the fourth `|` is the reason, so a reason may contain `|`.
/// Throws [FormatException] for a short or missing reason, an unknown rule, or
/// a rule in [LintRules.neverKnown].
List<KnownFinding> parseKnownFindings(String text) {
  final out = <KnownFinding>[];
  final lines = text.split(RegExp(r'\r?\n'));
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final parts = line.split('|');
    if (parts.length < 5) {
      throw FormatException(
          'line ${i + 1}: expected "rule | file | where | detail | reason"',
          line);
    }
    final head = parts.take(4).map((p) => p.trim()).toList();
    final reason = parts.skip(4).join('|').trim();
    if (head.any((p) => p.isEmpty)) {
      throw FormatException('line ${i + 1}: empty field', line);
    }
    if (reason.length < minReasonLength) {
      throw FormatException(
          'line ${i + 1}: reason must say why (at least $minReasonLength '
          'characters)',
          line);
    }
    if (!LintRules.all.contains(head[0])) {
      throw FormatException('line ${i + 1}: unknown rule "${head[0]}"', line);
    }
    if (LintRules.neverKnown.contains(head[0])) {
      throw FormatException(
          'line ${i + 1}: "${head[0]}" findings must be fixed, not listed',
          line);
    }
    out.add(KnownFinding(head.join(' | '), reason));
  }
  return out;
}

/// Result of comparing findings with the known list.
class RatchetResult {
  const RatchetResult(this.unexpected, this.stale);

  /// Findings not in the known list, sorted.
  final List<LintFinding> unexpected;

  /// Known ids that no longer occur, sorted.
  final List<String> stale;

  bool get ok => unexpected.isEmpty && stale.isEmpty;

  /// A message a config author can act on: each new finding under its rule's
  /// fix hint, then each stale known line.
  String describe({String knownFile = 'known_findings.txt', String? context}) {
    final b = StringBuffer();
    if (context != null) b.writeln(context);
    if (unexpected.isNotEmpty) {
      b.writeln('${unexpected.length} new finding(s). Fix the config, or, only '
          'if it must stay for now, add the line with a reason to $knownFile.');
      final byRule = <String, List<LintFinding>>{};
      for (final f in unexpected) {
        byRule.putIfAbsent(f.rule, () => []).add(f);
      }
      for (final rule in byRule.keys.toList()..sort()) {
        b.writeln('\n[$rule] ${LintRules.hints[rule] ?? ''}');
        for (final f in byRule[rule]!) {
          b.writeln('  ${f.id}');
        }
      }
    }
    if (stale.isNotEmpty) {
      b.writeln('\n${stale.length} known finding(s) no longer occur. Delete '
          'these lines from $knownFile:');
      for (final s in stale) {
        b.writeln('  $s');
      }
    }
    return b.toString();
  }
}

/// Compares [findings] with [known] ids.
RatchetResult compareWithKnown(
    List<LintFinding> findings, Iterable<String> known) {
  final knownSet = known.toSet();
  final foundIds = findings.map((f) => f.id).toSet();
  return RatchetResult(
    findings.where((f) => !knownSet.contains(f.id)).toList()
      ..sort((a, b) => a.id.compareTo(b.id)),
    knownSet.difference(foundIds).toList()..sort(),
  );
}
