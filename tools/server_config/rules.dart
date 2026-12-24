// @dart=3.0
/// The config rules of the app (`test/config_lint`) on the server's copy.
library rules;

import 'dart:convert';

import '../../apps/health_campaign_field_worker_app/test/config_lint/flow_config_lint.dart';
import 'compare.dart' show Stop;
import 'git_read.dart';

export '../../apps/health_campaign_field_worker_app/test/config_lint/flow_config_lint.dart'
    show AppNames, LintFinding, LintRules;

const _appCode = 'apps/health_campaign_field_worker_app/lib/';
const _flowBuilder = 'packages/digit_flow_builder/lib';

/// The same files as in flow_configs_quality_test.dart: library code, not generated.
bool _holdsNames(String path) =>
    path.endsWith('.dart') &&
    !path.endsWith('.g.dart') &&
    !path.endsWith('.freezed.dart') &&
    (path.startsWith(_appCode) || path.startsWith('packages/') && path.contains('/lib/'));

/// What the rules need to know about the app, read from one commit.
class AppCode {
  const AppCode({required this.known, required this.contextKeys, required this.mappings});

  /// Functions, actions, formats, screen types and modules.
  final AppNames known;
  final Set<String> contextKeys;
  final Map<String, Object?> mappings;

  /// Names of the app that a finding can hold: its mappings, the keys that they read, and names that are right in one
  /// place of a config and wrong in another.
  List<String> get names => [
        ...mappings.keys,
        ...strictContextReadsOf(mappings),
        ...known.flowFunctions,
        ...known.formFunctions,
        ...known.actions,
        ...known.permissionActions,
        ...known.fieldFormats,
        ...known.widgetFormats,
      ];

  static Future<AppCode> read(Git app, String commit) async {
    // -z: without it git puts quotes around a path with special letters.
    final tree = await app.text(['ls-tree', '-r', '-z', '--name-only', commit, '--', _appCode, 'packages/']);
    final paths = tree.split('\u0000').where(_holdsNames).toList();
    final files = await app.files([for (final path in paths) '$commit:$path']);
    final sources = {
      for (var i = 0; i < paths.length; i++)
        // The commit names this file. If git does not have it, the clone is damaged.
        paths[i]: utf8.decode(files[i] ?? (throw GitError('cat-file', 0, 'a file of the commit is not there'))),
    };
    String source(String path) => sources['$_flowBuilder/$path'] ?? '';

    final code = AppCode(
      known: AppNames.fromSources(sources.values),
      contextKeys: engineContextFromSource(source('action_handler/executors/transformer_executor.dart')).keys,
      mappings: mappingsFromSource(source('data/transformer_config.dart')),
    );
    // An empty list would make each line of the config a finding, or none.
    final empty = [
      ...code.known.missing,
      if (code.contextKeys.isEmpty) 'context keys',
      if (code.mappings.isEmpty) 'mappings',
    ];
    if (empty.isNotEmpty) throw Stop('The app commit has no ${empty.first} that this check can read');
    return code;
  }
}

/// The data of `final jsonConfig = { ... };` in the text of `transformer_config.dart`.
/// Empty if that line is not there.
Map<String, Object?> mappingsFromSource(String source) {
  final start = RegExp(r'^final jsonConfig = (?=\{)', multiLine: true).firstMatch(source);
  if (start == null) return const {};
  final data = _PlainData(source, start.end);
  final mappings = data.value() as Map<String, Object?>;
  data.end();
  return mappings;
}

/// Reads plain data from Dart code: maps, lists, texts, numbers, true, false and null, with comments
/// and last commas. It stops at everything else, so new code in that file is never read wrongly.
class _PlainData {
  _PlainData(this.source, this.at);
  final String source;
  int at;

  static final _gap = RegExp(r'(?:\s|//[^\n]*|/\*[^]*?\*/)*');
  static final _word = RegExp(r'-?(?:0|[1-9]\d*)(?:\.\d+)?|true|false|null');

  /// Not with three quotes, not with a `$`, and not with an escape that holds a number.
  static final _text = RegExp(r'''(["'])(?!\1\1)((?:(?!\1)[^\\$\n]|\\[^uvx\n])*)\1''');
  static const _escapes = {'n': '\n', 't': '\t', 'r': '\r', 'b': '\b', 'f': '\f'};

  Never _stop() => throw Stop(
      'The mappings of the app commit are not plain data, line ${'\n'.allMatches(source.substring(0, at)).length + 1}');

  /// Goes over spaces and comments. If [text] comes next, goes over that too.
  bool _next(String text) {
    at = _gap.matchAsPrefix(source, at)!.end;
    if (!source.startsWith(text, at)) return false;
    at += text.length;
    return true;
  }

  Object? value() {
    if (_next('{')) {
      final map = <String, Object?>{};
      while (!_next('}')) {
        final key = value();
        if (key is! String || !_next(':')) _stop();
        map[key] = value();
        if (!_next(',') && !source.startsWith('}', at)) _stop();
      }
      return map;
    }
    if (_next('[')) {
      final list = <Object?>[];
      while (!_next(']')) {
        list.add(value());
        if (!_next(',') && !source.startsWith(']', at)) _stop();
      }
      return list;
    }
    final word = _word.matchAsPrefix(source, at);
    if (word != null) {
      at = word.end;
      return jsonDecode(word[0]!);
    }
    var text = _text.matchAsPrefix(source, at) ?? _stop();
    final joined = StringBuffer();
    while (true) {
      joined.write(text[2]!.replaceAllMapped(RegExp(r'\\(.)'), (m) => _escapes[m[1]] ?? m[1]!));
      at = text.end;
      _next('');
      // Dart joins texts that stand side by side.
      final more = _text.matchAsPrefix(source, at);
      if (more == null) return joined.toString();
      text = more;
    }
  }

  /// Nothing may come after the map that could change it.
  void end() {
    if (!_next(';') || !_next('') || at < source.length) _stop();
  }
}

/// Findings on the server's copy that our config does not have, or has less often. Both maps: name
/// of our file, such as `PERMISSION_HANDLER.json`, and its decoded config.
List<LintFinding> newFindings(AppCode app, {required Map<String, Object?> ours, required Map<String, Object?> server}) {
  List<LintFinding> run(Map<String, Object?> configs) => lintFlowConfigs(
        files: configs.keys,
        configs: configs,
        transformerConfigs: app.mappings,
        engineContextKeys: app.contextKeys,
        names: app.known,
      );
  const notHere = {
    // Dozens of lines about blocks that no phone runs.
    LintRules.formPageAction,
    // About files. The report has its own lines for a module that is not there, or that phones do not read.
    LintRules.moduleMissing, LintRules.moduleName,
  };
  final known = {for (final finding in run(ours)) finding.idWithoutCount: finding.count ?? 1};
  return [
    for (final finding in run(server))
      if (!notHere.contains(finding.rule) && (finding.count ?? 1) > (known[finding.idWithoutCount] ?? 0)) finding,
  ];
}
