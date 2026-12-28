/// Static checks for the flow config JSON files (assets/configs/json/*.json)
/// against the transformer mappings (`jsonConfig` in digit_flow_builder's
/// transformer_config.dart) and the names the app knows: functions, actions,
/// formats, screen types and modules.
///
/// The flow engine drops a value silently when one link of the save chain is
/// missing: NAVIGATION data -> FETCH_TRANSFORMER_CONFIG `data` -> mapping
/// `__context:<key>`. These checks turn those silent drops, unknown functions
/// and config blocks the engine never reads into test failures. An unknown
/// action, screen or format is just as silent: a button that does nothing.
///
/// Pure Dart (no Flutter or package imports), so the checks compile even when
/// unrelated app code does not. The configs, the mappings and the
/// known-findings file belong to one campaign branch: run the checks with the
/// config clone on the branch that matches the app branch.
library flow_config_lint;

import 'dart:convert';

/// One problem found in a config. [id] is stable across runs and is what the
/// known-findings file lists.
class LintFinding {
  const LintFinding({
    required this.rule,
    required this.file,
    required this.where,
    required this.detail,
    this.count,
  });

  final String rule;
  final String file;
  final String where;
  final String detail;

  /// How often [detail] stands in [where]. It is a part of the [id], because
  /// a known line must not hide one more of the same. Null: the rule does not
  /// count.
  final int? count;

  String get id => count == null ? idWithoutCount : '$idWithoutCount x$count';

  String get idWithoutCount => '$rule | $file | $where | $detail';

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

  /// A `fn:<name>(` call to a function that the engine at this place does not
  /// know: it resolves to '' with no error. The flow builder and the forms
  /// engine do not share their functions.
  static const unknownFunction = 'unknown-fn';

  /// A `fn:` that is not written as the engine needs it, such as
  /// `{{fn:name(x)`: it stays a text, or resolves to nothing.
  static const malformedFunction = 'malformed-fn';

  /// A `fn:` in a text of a form page that no engine runs: the user reads, or
  /// saves, the text as it is.
  static const functionInFormText = 'fn-in-form-text';

  /// An `actionType` that nothing runs: the button does nothing.
  static const unknownAction = 'unknown-action';

  /// A target that is no screen of this file (in a form: no page of it), or a
  /// `screenType` that the app does not draw.
  static const unknownScreen = 'unknown-screen';

  /// A field `format` that the forms engine does not know (it draws a plain
  /// text field), or a widget `format` that nothing registers (the user reads
  /// "Unknown widget format").
  static const unknownFormat = 'unknown-format';

  /// A condition of a form names a `page.field` that the form does not have. The
  /// engine puts the values of the form into the condition before it reads it. A
  /// name that it does not find makes the whole condition false, or gives a wrong
  /// number inside a function, with no error.
  static const conditionFieldMissing = 'condition-field-missing';

  /// A validation of a form field that the app leaves out with no error: it does
  /// not know the `type`, or it needs a number and gets something else.
  static const validationNotRead = 'validation-not-read';

  /// A name in `entity` of CREATE_EVENT or UPDATE_EVENT that is no type of a
  /// record: the app does not save the record that is meant, with no error.
  static const unknownEntity = 'unknown-entity';

  /// The app opens this module, but its file is not there or has no screen.
  static const moduleMissing = 'module-missing';

  /// The `name` in the file is not the one that the app reads. The app stores
  /// a config from the server under this name, so phones would never use it.
  static const moduleName = 'module-name';

  /// A key that stands twice in one JSON object: the first one is lost with no
  /// error.
  static const duplicateKey = 'duplicate-key';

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
        'the engine at this place has no fn with this name (the flow builder '
            'has FunctionRegistry, conditions and autoFillCondition of a form '
            'field have functionRegistry of the forms engine): fix the name or '
            'register the function there (needs an APK)',
    malformedFunction:
        'write {{fn:name(a, b)}}: small letters, no space after "fn:", nothing '
            'behind the bracket, and no call inside of a call. A condition of '
            'a form field has no "fn:", only name(a)',
    functionInFormText:
        'a form page runs "fn:" only in "value" of an autoFillCondition: fill '
            'the field there, or give the value to the form in the "data" of '
            'the NAVIGATION that opens it',
    unknownAction:
        'fix the actionType, or register an executor for it (needs an APK)',
    unknownScreen:
        'use the "name" of a screen in this file, or HOME; conditionalNavigateTo '
            'takes a "page" of the same form; screenType is FORM or TEMPLATE',
    unknownFormat:
        'use a format of the forms engine for a field, and one of a registered '
            'widget everywhere else',
    conditionFieldMissing:
        'write page.field with a "page" and a "fieldName" of this form; with '
            'another name the condition does not work, and there is no error',
    validationNotRead:
        'use a type that the forms engine reads. min, max, minLength and '
            'maxLength need a number (min and max also take navigation.<key>), '
            'startDate and endDate a date in milliseconds, required true or '
            'false, without quotes',
    unknownEntity:
        'write the name of the class, such as HouseholdModel; more than one '
            'with a comma between them',
    moduleMissing: 'put the file back, with its screens in "flows"',
    moduleName: 'write the name that the app reads into "name"',
    duplicateKey: 'delete one of the two; the app reads only the last one',
  };

  static List<String> get all => hints.keys.toList();

  /// Rules that must be fixed, never listed as known: a wrong file ships in the
  /// APK, invalid JSON breaks the module, of two equal keys one is lost.
  static const neverKnown = {configFileName, configJsonInvalid, duplicateKey};
}

const _transformActions = {'FETCH_TRANSFORMER_CONFIG', 'REVERSE_TRANSFORM'};
final _moduleFileName = RegExp(r'^[A-Z][A-Z0-9_]*\.json$');
final _contextRef = RegExp(r'__context:([A-Za-z0-9_]+)');
final _plainPathHead = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)');

/// True when [fileName] is a module config file name, e.g. `REGISTRATION.json`.
bool isModuleConfigFileName(String fileName) =>
    _moduleFileName.hasMatch(fileName);

/// Runs every rule.
///
/// [files] lists every file name in the config folder. [configs] maps the
/// module file names to their decoded JSON; a module file missing from
/// [configs] is reported as invalid JSON. [transformerConfigs] is
/// `jsonConfig`. [engineContextKeys] are the keys the transformer executor puts
/// into the mapping context itself. [names] is what the app knows; pass null to
/// skip the rules that need it. [texts] maps file names to their raw text, for
/// the duplicate-key rule: decoded JSON does not show it.
List<LintFinding> lintFlowConfigs({
  required Iterable<String> files,
  required Map<String, Object?> configs,
  required Map<String, Object?> transformerConfigs,
  required Set<String> engineContextKeys,
  AppNames? names,
  Map<String, String> texts = const {},
}) {
  final findings = <LintFinding>{};
  if (names != null) _checkModules(files.toSet(), configs, names, findings);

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
    if (names != null) {
      findings.addAll((_NameCheck(file, names)..checkConfig(config)).findings);
    }
    for (final (line, key) in duplicateKeys(texts[file] ?? '')) {
      findings.add(LintFinding(
        rule: LintRules.duplicateKey,
        file: file,
        where: 'line $line',
        detail: key,
      ));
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

/// The module of the permission page. Its file has another name, it runs its
/// own few actions, and it always shows its first screen.
const _permissionModule = 'PERMISSIONHANDLER';
const _permissionFile = 'PERMISSION_HANDLER.json';

void _checkModules(Set<String> files, Map<String, Object?> configs,
    AppNames names, Set<LintFinding> findings) {
  for (final module in names.modules) {
    final file = module == _permissionModule ? _permissionFile : '$module.json';
    void add(String rule, String detail) => findings
        .add(LintFinding(rule: rule, file: file, where: '-', detail: detail));

    // The permission page reads the server's copy or its copy in the Dart code.
    final isPermissionPage = module == _permissionModule;
    if (!files.contains(file) && !isPermissionPage) {
      add(LintRules.moduleMissing, 'no file');
    }
    if (!configs.containsKey(file)) continue;
    final config = configs[file];
    final isOff =
        isPermissionPage && config is Map && config['disabled'] == true;
    final flows = config is Map ? config['flows'] : null;
    if (!isOff && (flows is! List || flows.isEmpty)) {
      add(LintRules.moduleMissing, 'no screens');
    }
    final name = config is Map ? config['name'] : null;
    if (name != module && !names.modulesNotFromServer.contains(module)) {
      add(LintRules.moduleName, '${name ?? _empty}, the app reads $module');
    }
  }
}

const _empty = '(empty)';

/// Which code reads a text of a config.
enum _Reader {
  /// The flow builder: `{{fn:name(a)}}`, with the functions of FunctionRegistry.
  flowBuilder,

  /// `value` of an autoFillCondition: one call, with the functions of the forms
  /// engine.
  autoFill,

  /// `visibilityCondition` and `submitCondition` of a form: `name(a)` without
  /// `fn:`, with the functions of the forms engine and the built-in ones.
  condition,

  /// The other conditions of a form: only the built-in functions.
  plainCondition,

  /// All other texts of a form: nothing runs a function there.
  formText,
}

/// Compares the names in one config file with those that the app knows.
class _NameCheck {
  _NameCheck(this.file, this.names);
  final String file;
  final AppNames names;

  String _where = '-';
  var _screens = <Object?>{};

  /// The pages of the form, the formats that its place in the config can have,
  /// and if each widget there needs one.
  var _pages = <Object?>{};

  /// `page.field` of each field of the form. Null: the screen is no form.
  Set<String>? _fields;
  var _formats = <String>{};
  var _isTemplate = false;
  final _counts = <LintFinding, int>{};

  List<LintFinding> get findings => [
        for (final MapEntry(key: f, value: count) in _counts.entries)
          LintFinding(
              rule: f.rule,
              file: f.file,
              where: f.where,
              detail: f.detail,
              count: count)
      ];

  void _add(String rule, String detail) => _counts.update(
      LintFinding(rule: rule, file: file, where: _where, detail: detail),
      (count) => count + 1,
      ifAbsent: () => 1);

  void checkConfig(Object? config) {
    _formats = names.widgetFormats;
    final flows = config is Map ? config['flows'] : null;
    if (config is! Map || flows is! List) return _check(config);

    _screens = {
      'HOME',
      for (final flow in flows.whereType<Map>()) flow['name']
    };
    _check({...config}..remove('flows'));
    final first = config['initialPage'];
    if (file != _permissionFile &&
        flows.isNotEmpty &&
        (first == 'HOME' || !_screens.contains(first ?? _empty))) {
      _add(LintRules.unknownScreen, 'initialPage ${first ?? _empty}');
    }
    for (final flow in flows) {
      if (flow is! Map) {
        _check(flow);
        continue;
      }
      _where = '${flow['name'] ?? flow['screenType'] ?? '?'}';
      final type = flow['screenType'];
      if (!names.screenTypes.contains(type)) {
        _add(LintRules.unknownScreen, 'screenType ${type ?? _empty}');
      }
      _isTemplate = type == 'TEMPLATE';
      final pages = type == 'FORM' ? flow['pages'] : null;
      final kept = [
        if (pages is List)
          for (final page in pages.whereType<Map>())
            if (page['type'] != 'template') page
      ];
      _pages = {for (final page in kept) page['page']};
      _fields = type != 'FORM'
          ? null
          : {
              for (final page in kept)
                if (page['properties'] case final List properties)
                  for (final field in properties.whereType<Map>())
                    '${page['page']}.${field['fieldName']}'
            };
      for (final e in flow.entries) {
        final inForm = type == 'FORM' && e.key == 'pages';
        _formats = inForm
            ? names.fieldFormats
            : file == _permissionFile && e.key == 'body'
                ? names.permissionFormats
                : names.widgetFormats;
        _check(e.value, key: '${e.key}', inForm: inForm);
      }
      _where = '-';
      _isTemplate = false;
      _formats = names.widgetFormats;
    }
  }

  /// [key] holds [node], and [parent] is the key of the object around it.
  void _check(Object? node,
      {String parent = '', String key = '', bool inForm = false}) {
    if (inForm && _isDead(parent, key, node)) return;
    if (node is String) {
      final reader = inForm ? _readerInForm(parent, key) : _Reader.flowBuilder;
      // A dropdown takes a call without braces, too.
      final bare = reader == _Reader.flowBuilder &&
          (key == 'source' || key == 'enums') &&
          node.startsWith('fn:');
      _checkText(bare ? '{{$node}}' : node, reader);
      if (reader == _Reader.condition || reader == _Reader.plainCondition) {
        // Only there the forms engine puts the number of the tab into a name.
        final filled = parent == 'autoFillCondition';
        _checkFields(filled ? node.replaceAll(_tabNumber, '_item_0') : node);
      } else if (key == 'expression') {
        // Of an action of the form. The flow builder fills in the braces first.
        _checkFields(node.replaceAll(_braces, ' '));
      }
    } else if (node is List) {
      for (final item in node) {
        _check(item, parent: parent, key: key, inForm: inForm);
      }
    } else if (node is Map) {
      if (!inForm) _checkAction(node);
      if (inForm && parent == 'pages' && key == 'conditionalNavigateTo') {
        _checkPage(node['navigateTo']);
      }
      if (inForm && key == 'validations') _checkValidation(node);
      // There it is the format of a date.
      if (parent != 'transformations') {
        final isWidget = _isTemplate && _widgetKeys.contains(key);
        _checkFormat(node['format'] ?? (isWidget ? '' : null));
      }
      for (final e in node.entries) {
        _check(e.value, parent: key, key: '${e.key}', inForm: inForm);
      }
    }
  }

  /// The keys that hold widgets.
  static const _widgetKeys = {
    'header', 'body', 'footer', 'footerActions', 'children', 'child' //
  };

  /// What nothing reads in a form page. For the actions see form-page-action.
  bool _isDead(String parent, String key, Object? node) =>
      parent == 'pages' && !names.pageKeys.contains(key) ||
      key == 'onAction' ||
      node is Map && node['actionType'] is String ||
      parent == 'navigateTo' && key == 'data';

  static _Reader _readerInForm(String parent, String key) =>
      switch ((parent, key)) {
        // visibilityCondition and submitCondition
        ('expression', 'condition') => _Reader.condition,
        ('autoFillCondition', 'value') => _Reader.autoFill,
        ('autoFillCondition', 'expression') ||
        ('conditionalNavigateTo', 'condition') ||
        // showAlertPopUp and showSecondaryAlertPopUp
        ('conditions', 'expression') =>
          _Reader.plainCondition,
        _ => _Reader.formText,
      };

  void _checkText(String text, _Reader reader) {
    if (reader == _Reader.formText) {
      for (final name in _names(_fnMark, text)) {
        _add(LintRules.functionInFormText, name.isEmpty ? '(no name)' : name);
      }
      return;
    }
    final inCondition =
        reader == _Reader.condition || reader == _Reader.plainCondition;
    final calls = inCondition
        ? _bareCall.allMatches(_withoutQuotes(text))
        : _fnCall.allMatches(text);
    for (final name in calls.map((m) => m[1]!)) {
      final known = switch (reader) {
        _Reader.flowBuilder => names.flowFunctions.contains(name),
        _Reader.autoFill => names.formFunctions.contains(name),
        _Reader.condition => names.formFunctions.contains(name) ||
            names.conditionFunctions.contains(name.toLowerCase()),
        _ => names.conditionFunctions.contains(name.toLowerCase()),
      };
      if (!known) _add(LintRules.unknownFunction, name);
    }
    final broken = switch (reader) {
      _Reader.flowBuilder => _brokenInFlowBuilder(text),
      _Reader.autoFill => _brokenInAutoFill(text),
      _ => _names(_fnMark, _withoutQuotes(text)),
    };
    for (final name in broken) {
      _add(LintRules.malformedFunction, name.isEmpty ? '(no name)' : name);
    }
  }

  /// Looks for each `page.field` of a [condition] in the form. As
  /// `buildVisibilityEvaluationContext` and `FormulaParser` do it: they give
  /// `navigation.<key>`, `<field>_item_<number>` for a page with tabs, and do
  /// not look at the case.
  void _checkFields(String condition) {
    final fields = _fields;
    if (fields == null) return;
    void check(String text, {bool anyCase = true}) {
      String same(String name) => anyCase ? name.toLowerCase() : name;
      final known = fields.map(same).toSet();
      for (final name in _dottedName.allMatches(text).map((m) => m[0]!)) {
        if (same(name).startsWith('navigation.')) continue;
        final ofOneTab = name.replaceFirst(_tabOfField, '');
        if (!known.contains(same(name)) && !known.contains(same(ofOneTab))) {
          _add(LintRules.conditionFieldMissing, name);
        }
      }
    }

    // `_preprocessExpression` runs the functions of the forms engine, and it
    // needs the name letter by letter.
    check(_withoutQuotes(condition).replaceAllMapped(_callWithName, (m) {
      if (!names.formFunctions.contains(m[1])) return m[0]!;
      check(m[2]!, anyCase: false);
      return ' ';
    }));
  }

  void _checkAction(Map action) {
    final type = action['actionType'];
    if (type is! String) return;
    final isPermissionPage = file == _permissionFile;
    final known = isPermissionPage ? names.permissionActions : names.actions;
    for (final name in _choices(type)) {
      if (!known.contains(name)) {
        _add(LintRules.unknownAction, name.isEmpty ? _empty : name);
      }
      if (!isPermissionPage) _checkTarget(name, action['properties']);
      _checkEntity(name, action['properties']);
    }
  }

  /// As `CreateEventExecutor` and `UpdateEventExecutor` read `entity`: without
  /// it they save each record, else only those with one of these names.
  void _checkEntity(String actionType, Object? properties) {
    if (actionType != 'CREATE_EVENT' && actionType != 'UPDATE_EVENT') return;
    final entity = properties is Map ? properties['entity'] : null;
    if (entity == null || entity == '') return;
    final types =
        '$entity'.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty);
    for (final type in types.isEmpty ? [_empty] : types) {
      if (!names.entityTypes.contains(type)) {
        _add(LintRules.unknownEntity, type);
      }
    }
  }

  void _checkTarget(String actionType, Object? properties) {
    if (actionType != 'NAVIGATION' && actionType != 'BACK_NAVIGATION') return;
    Object? property(String key) => properties is Map ? properties[key] : null;
    void check(String what, Object? target) {
      // The app takes the name as it is, so only an expression has choices.
      final isExpression = '$target'.contains('{{');
      for (final name in [
        if (isExpression) ..._choices('$target') else target
      ]) {
        if (!_screens.contains(name)) {
          _add(LintRules.unknownScreen, '$what ${name == '' ? _empty : name}');
        }
      }
    }

    final name = property('name') ?? '', until = property('popUntilPageName');
    // Without a name it goes back one screen.
    final goesBack = actionType == 'BACK_NAVIGATION' && name == '';
    final goesHome = actionType == 'NAVIGATION' && property('type') == 'HOME';
    if (!goesBack && !goesHome) check('$actionType to', name);
    if (until != null && until != '') check('popUntilPageName', until);
  }

  void _checkPage(Object? target) {
    if (target is! Map || target['type'] != 'form') return;
    final name = target['name'];
    if (!_pages.contains(name)) {
      _add(LintRules.unknownScreen, 'conditionalNavigateTo ${name ?? _empty}');
    }
  }

  void _checkValidation(Map validation) {
    final type = validation['type'] ?? '', value = validation['value'];
    if (!names.validationTypes.contains(type)) {
      _add(LintRules.validationNotRead, 'type ${type == '' ? _empty : type}');
    }
    // The screen before gives this number.
    final given = value is String && value.startsWith('navigation.');
    final isRead = switch (type) {
      // As `buildValidators` reads them.
      'min' || 'max' || 'minValue' || 'maxValue' => given || _isNumber(value),
      'minLength' || 'maxLength' => _isNumber(value),
      // As `_safeTimestamp` reads them.
      'startDate' || 'endDate' => value is int,
      'required' => value is bool,
      _ => true,
    };
    if (!isRead) {
      _add(LintRules.validationNotRead,
          '$type ${value == null || value == '' ? _empty : value}');
    }
  }

  static bool _isNumber(Object? value) =>
      value is int || value is String && int.tryParse(value) != null;

  void _checkFormat(Object? format) {
    if (format is! String || format.contains('{{')) return;
    if (!_formats.contains(format)) {
      _add(LintRules.unknownFormat, format.isEmpty ? _empty : format);
    }
  }
}

/// `A` and `B` of `condition ? A : B`, or the whole text. Without those that
/// are an expression: only a phone knows their value.
Iterable<String> _choices(String text) {
  final hasChoice = text.contains('?') && text.contains(':');
  return (hasChoice ? text.split('?')[1].split(':') : [text])
      .map((name) => name.trim())
      .where((name) => !name.contains('{{') && !name.contains('}}'));
}

final _fnCall = RegExp(r'fn:\s*([A-Za-z_][A-Za-z0-9_]*)\(');
final _bareCall = RegExp(r'(\w+)\(');
final _callWithName = RegExp(r'(\w+)\((.*?)\)');
final _dottedName = RegExp(r'\b[A-Za-z_]\w*(?:\.[\w$]+)+');

/// As `_resolveDynamicVariables` in digit_forms_engine reads it.
final _tabNumber = RegExp(r'_\$(?:tabIndex|entityIndex|index)');
final _tabOfField = RegExp(r'_item_\d+$');

/// `fn:` and the name behind it, in any way that somebody can mean it.
final _fnMark = RegExp(r'\bfn\s*:\s*(\w*)\(?', caseSensitive: false);

/// The same, or a call without `fn:`.
final _anyCall = RegExp(r'\bfn\s*:\s*(\w*)\(?|(\w+)\(', caseSensitive: false);

/// As `resolveTemplate` and `resolveValueRaw` in digit_flow_builder read it.
final _braces = RegExp(r'\{\{(.+?)\}\}');
final _flowBuilderCall = RegExp(r'^fn:(\w+)\((.*?)\)(.*)$');

/// As `_stripCurlyBraces` and `_resolveFunctionValue` in digit_forms_engine
/// read it.
final _bracesAround = RegExp(r'^\{\{(.+)\}\}$');
final _autoFillCall = RegExp(r'^fn:\s*\w+\((.*)\)\s*$');

String _withoutQuotes(String text) =>
    text.replaceAll(RegExp(r''''[^']*'|"[^"]*"'''), "''");

Iterable<String> _names(RegExp pattern, String text) => pattern
    .allMatches(text)
    .map((m) => m[1] ?? (m.groupCount > 1 ? m[2] : null) ?? '');

/// The names of the calls that the flow builder does not run.
List<String> _brokenInFlowBuilder(String text) {
  final broken = <String>[];
  final outside = text.replaceAllMapped(_braces, (m) {
    final inside = m[1]!.trim();
    final call = _flowBuilderCall.firstMatch(inside);
    if (call == null) {
      broken.addAll(_names(_anyCall, _withoutQuotes(inside)));
    } else {
      // It reads up to the first closing bracket and leaves out the rest.
      if (call[3]!.trim().isNotEmpty) broken.add(call[1]!);
      broken.addAll(_names(_anyCall, _withoutQuotes(call[2]!)));
    }
    return ' ';
  });
  return broken..addAll(_names(_fnMark, outside));
}

/// The names of the calls that the forms engine does not run when it fills a
/// field.
Iterable<String> _brokenInAutoFill(String text) {
  final inside = _bracesAround.firstMatch(text.trim())?[1] ?? text;
  final arguments = _autoFillCall.firstMatch(inside)?[1];
  return _names(_anyCall, _withoutQuotes(arguments ?? inside));
}

final _jsonToken = RegExp(r'("[^"\\]*(?:\\.[^"\\]*)*")(\s*:)?|[{}\[\]]');

/// The keys that stand twice in one object of the JSON [text], each with the
/// line of the later one. `jsonDecode` keeps only the last one, without an
/// error. [text] must be valid JSON.
List<(int line, String key)> duplicateKeys(String text) {
  final found = <(int, String)>[];
  // The keys of each open object, and null for a list.
  final open = <Set<String>?>[];
  for (final token in _jsonToken.allMatches(text)) {
    switch (token[0]!) {
      case '{':
        open.add({});
      case '[':
        open.add(null);
      case '}' || ']':
        open.removeLast();
      default:
        if (token[2] == null) continue; // A text, not a key.
        final key = jsonDecode(token[1]!) as String;
        if (!open.last!.add(key)) {
          final before = text.substring(0, token.start);
          found.add(('\n'.allMatches(before).length + 1, key));
        }
    }
  }
  return found;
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

/// The names that the app knows, read from its Dart sources. A list written by
/// hand would go stale.
class AppNames {
  const AppNames({
    required this.flowFunctions,
    required this.formFunctions,
    required this.conditionFunctions,
    required this.actions,
    required this.permissionActions,
    required this.screenTypes,
    required this.fieldFormats,
    required this.widgetFormats,
    required this.permissionFormats,
    required this.pageKeys,
    required this.validationTypes,
    required this.entityTypes,
    required this.modules,
    required this.modulesNotFromServer,
  });

  /// `fn:` names of the flow builder: `FunctionRegistry.register('name'`.
  final Set<String> flowFunctions;

  /// Those of the forms engine: the keys of `final functionRegistry = {`.
  final Set<String> formFunctions;

  /// Those that each condition can use (digit_formula_parser), in small
  /// letters: the parser does not look at the case.
  final Set<String> conditionFunctions;

  final Set<String> actions;

  /// The permission page has a switch of its own.
  final Set<String> permissionActions;

  final Set<String> screenTypes;

  /// `format` of a form field, and of all other widgets.
  final Set<String> fieldFormats, widgetFormats;

  /// The permission page draws its widgets itself.
  final Set<String> permissionFormats;

  /// The keys of a form page that reach the forms engine. The app drops the
  /// others (`transformJson`).
  final Set<String> pageKeys;

  /// `type` of a validation of a form field.
  final Set<String> validationTypes;

  /// The types of the records that the app saves.
  final Set<String> entityTypes;

  /// The modules that the app opens, and those of them that it never reads from
  /// the server.
  final Set<String> modules, modulesNotFromServer;

  /// What could not be read. Then the code has changed, and the patterns in
  /// [AppNames.fromSources] must follow it: without the names, a rule would
  /// report each line of the config.
  List<String> get missing => [
        if (flowFunctions.isEmpty) 'functions',
        if (formFunctions.isEmpty) 'functions of the forms engine',
        if (conditionFunctions.isEmpty) 'functions for conditions',
        if (actions.isEmpty) 'actions',
        if (permissionActions.isEmpty) 'actions of the permission page',
        if (screenTypes.isEmpty) 'screen types',
        if (fieldFormats.isEmpty) 'field formats',
        if (widgetFormats.isEmpty) 'widget formats',
        if (permissionFormats.isEmpty) 'widget formats of the permission page',
        if (pageKeys.isEmpty) 'keys of a form page',
        if (validationTypes.isEmpty) 'validation types',
        if (entityTypes.isEmpty) 'types of records',
        if (modules.isEmpty) 'modules',
      ];

  /// Reads library code of the app and of its packages. Comment lines are
  /// ignored.
  factory AppNames.fromSources(Iterable<String> sources) {
    final flowFunctions = <String>{}, formFunctions = <String>{};
    final conditionFunctions = <String>{};
    final actions = <String>{}, permissionActions = <String>{};
    final screenTypes = <String>{}, fieldFormats = <String>{};
    final permissionFormats = <String>{}, pageKeys = <String>{};
    final validationTypes = <String>{}, entityTypes = <String>{};
    final modules = <String>{}, modulesNotFromServer = <String>{};
    final formatOfClass = <String, String>{}, registeredClasses = <String>{};

    for (final source in sources) {
      final code = source
          .split('\n')
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      Iterable<String> all(RegExp pattern, [String? part]) =>
          pattern.allMatches(part ?? code).map((m) => m[1]!);

      flowFunctions.addAll(all(_registerFunction));
      for (final map in all(_formFunctionMap)) {
        formFunctions.addAll(all(_topLevelKey, map));
      }
      for (final map in all(_conditionFunctionMap)) {
        conditionFunctions
            .addAll(all(_topLevelKey, map).map((name) => name.toLowerCase()));
      }
      actions.addAll(all(_registerAction));
      for (final cases in all(_permissionSwitch)) {
        permissionActions.addAll(all(_case, cases));
      }
      for (final cases in all(_permissionWidgetSwitch)) {
        permissionFormats.addAll(all(_case, cases));
      }
      pageKeys.addAll(all(_pageKey));
      for (final cases in all(_validationSwitch)) {
        validationTypes.addAll(all(_case, cases));
      }
      validationTypes.addAll(all(_validationType));
      for (final type in all(_ageType)) {
        // The other one is for the head of a household.
        validationTypes.addAll([type, '${type}Head']);
      }
      entityTypes.addAll(all(_entityClass));
      screenTypes.addAll(all(_screenType));
      for (final values in all(_fieldFormatEnum)) {
        fieldFormats.addAll(all(_word, values));
      }
      registeredClasses.addAll(all(_registerWidget));
      var inClass = '';
      for (final m in _classOrFormat.allMatches(code)) {
        inClass = m[1] ?? inClass;
        if (m[2] != null) formatOfClass[inClass] = m[2]!;
      }
      modules.addAll(all(_openedModule));
      modulesNotFromServer.addAll(all(_moduleNotFromServer));
    }
    return AppNames(
      flowFunctions: flowFunctions,
      formFunctions: formFunctions,
      conditionFunctions: conditionFunctions,
      actions: actions,
      permissionActions: permissionActions,
      screenTypes: screenTypes,
      fieldFormats: fieldFormats,
      widgetFormats:
          registeredClasses.map((c) => formatOfClass[c]).nonNulls.toSet(),
      permissionFormats: permissionFormats,
      pageKeys: pageKeys,
      validationTypes: validationTypes,
      entityTypes: entityTypes,
      modules: modules,
      modulesNotFromServer: modulesNotFromServer,
    );
  }

  static final _registerFunction =
      RegExp(r'''FunctionRegistry\.register\(\s*['"](\w+)['"]''');
  static final _formFunctionMap =
      RegExp(r'^final functionRegistry = \{([^]*?)\n\};', multiLine: true);
  static final _conditionFunctionMap = RegExp(
      r'^final Map<String, \w+ Function\([^=]*\)> \w+ = \{([^]*?)\n\};',
      multiLine: true);
  static final _topLevelKey =
      RegExp(r'''^  ['"](\w+)['"]\s*:''', multiLine: true);
  static final _registerAction = RegExp(
      r'''(?:^\s*|\bregistry\.)register\(\s*['"](\w+)['"]''',
      multiLine: true);
  static final _permissionSwitch =
      RegExp(r'switch \(actionType\) \{([^]*?)\n    \}');
  static final _permissionWidgetSwitch =
      RegExp(r'Widget _buildWidget\([^]*?switch \(format\) \{([^]*?)\n    \}');
  static final _case = RegExp(r'''\bcase ['"](\w+)['"]:''');
  static final _pageKey = RegExp(r'''\bpageMap\[['"](\w+)['"]\]''');
  static final _validationSwitch =
      RegExp(r'switch \(rule\.type\) \{([^]*?)\n\}');
  static final _validationType = RegExp(
      r'''\b(?:(?:v|e|item|rule|validation)\.type [!=]= |_safeTimestamp\()['"](\w+)['"]''');
  static final _ageType = RegExp(r'''\b_parseAgeConstraint\(['"](\w+)['"]''');
  static final _entityClass = RegExp(r'\bclass (\w+) extends EntityModel\b');
  static final _screenType = RegExp(r'''\bscreenType == ['"](\w+)['"]''');
  static final _fieldFormatEnum =
      RegExp(r'^enum PropertySchemaFormat \{([^;}]*)', multiLine: true);
  static final _word = RegExp(r'(\w+)');
  static final _registerWidget =
      RegExp(r'\bFlowWidgetFactory\.register\(\s*(?:const )?(\w+)\(');
  static final _classOrFormat = RegExp(
      r'''^class (\w+)|\bString get format =>\s*['"](\w+)['"]''',
      multiLine: true);
  static final _openedModule =
      RegExp(r'''(?:\bschemaKey:\s*|\ballSchemas\[)['"](\w+)['"]''');
  static final _moduleNotFromServer =
      RegExp(r'''\bschemaKey != ['"](\w+)['"]''');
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
