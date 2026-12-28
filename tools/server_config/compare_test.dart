// @dart=3.0
import 'dart:convert';

import 'compare.dart';
import 'test_tools.dart';

/// UTF-16 with its mark, as PowerShell 5 writes it with `>`.
List<int> utf16(String text, {required bool littleEnd}) => [
      ...littleEnd ? [0xFF, 0xFE] : [0xFE, 0xFF],
      for (final unit in text.codeUnits) ...littleEnd ? [unit & 255, unit >> 8] : [unit >> 8, unit & 255],
    ];

/// A place as one text: the steps, the kind, and the two sides, "-" for "not there". An item is
/// `[<position on the server>|<position in the other list> <name>]`.
String placeText(Place place) {
  final steps = place.address.map((step) {
    if (step.key != null) return '.${step.key}';
    return '[${step.server ?? '-'}|${step.other ?? '-'}${step.name == null ? '' : ' ${step.name}'}]';
  });
  String side(Object? value) => identical(value, notThere) ? '-' : jsonEncode(value);
  return '${steps.join()} ${place.kind.name} ${side(place.server)} ${side(place.other)}'.trim();
}

List<String> places(Object? server, Object? other) => placesOf(server, other).map(placeText).toList();

Future<void> main() async {
  // ---- Stop and notThere

  await test('Stop: the text of the error is only the message', () {
    equal('${const Stop('The file is not there')}', 'The file is not there');
  });

  // ---- sameText

  await test('sameText: the order of keys does not count, at every depth and in lists', () {
    equal(
      sameText({
        'b': {
          'd': {'f': 1, 'e': 2},
          'c': 3,
        },
        'a': [
          {'h': 5, 'g': 6},
        ],
      }),
      sameText({
        'a': [
          {'g': 6, 'h': 5},
        ],
        'b': {
          'c': 3,
          'd': {'e': 2, 'f': 1},
        },
      }),
    );
  });

  await test('sameText: other data gives another text', () {
    // Each value stands for a mistake that a simpler text would make.
    final values = <Object?>[
      1, 1.0, '1', -1, 0, null, 'null', true, 'true', false, '', [], {}, '[]', '{}', //
      ['a', 'b'], ['b', 'a'], ['a","b'], ['a,b'], ['ab'], [[]], [[], []], [{}], [null], [1, 2], [12],
      {'a': 1}, {'a': 1.0}, {'a': '1'}, {'a': null}, {'b': 1}, '{"a":1}', {'a': [1]}, {'a': {'a': 1}},
      {'a': 1, 'b': 2}, {'a":1,"b': 2}, {'a': '1,"b":2'}, 'a\nb', r'a\nb', 'a"b', r'a\"b', 'é', 'e\u0301',
      ['a,"b'], ['a', 'b"'], ['a,1"b'], [1, 'a'], ['1"a'], {'a': 'b'}, {'a"b': null}, {'ab': 1}, {'': 1}, {'1': 1},
      {'a': 1, 'b9"xxxxxxxx': 2}, {'a': 11, 'b': 'xxxxxxxx2'}, //
      notThere, '(not there)', 'notThere',
    ];
    final seen = <String, Object?>{};
    for (final value in values) {
      final text = sameText(value);
      isTrue(!seen.containsKey(text), '$value and ${seen[text]} have different texts, but both gave $text');
      seen[text] = value;
    }
  });

  await test('sameText: a number that is too big for a double is a value like others', () {
    equal(sameText(jsonDecode('[1e400]')), sameText(jsonDecode('[1e500]')));
    isTrue(sameText(jsonDecode('[1e400]')) != sameText(jsonDecode('[-1e400]')), 'plus and minus differ');
    isTrue(sameText(jsonDecode('1e400')) != sameText('Infinity'), 'the number is not the text');
  });

  await test('sameText: something that is not JSON is loud, and its content is not in the error', () async {
    final error = await throwsA<ArgumentError>(() => sameText({'a': Uri.parse('https://planted.example.org')}));
    isTrue(!'$error'.contains('planted'), 'the error has no content: $error');
  });

  // ---- readJson

  await test('readJson: UTF-8 with and without a mark', () {
    equal(readJson(utf8.encode('{"a": "é😀"}'), 'The file'), {'a': 'é😀'});
    equal(readJson([0xEF, 0xBB, 0xBF, ...utf8.encode('{"a": "é😀"}')], 'The file'), {'a': 'é😀'});
  });

  await test('readJson: UTF-16 with a mark, both byte orders', () {
    equal(readJson(utf16('{"a": "é😀"}', littleEnd: true), 'The file'), {'a': 'é😀'});
    equal(readJson(utf16('{"a": "é😀"}', littleEnd: false), 'The file'), {'a': 'é😀'});
  });

  await test('readJson: bytes that are not text', () async {
    // A lone byte, a letter of Windows-1252, and UTF-16 that ends in the middle of a letter.
    for (final bytes in [
      [0x80],
      [...utf8.encode('{"a": "'), 0xE9, ...utf8.encode('"}')],
      [...utf16('{}', littleEnd: true), 0x20],
    ]) {
      equal((await throwsA<Stop>(() => readJson(bytes, 'The file'))).message, 'The file is not UTF-8 text');
    }
  });

  await test('readJson: broken JSON gives the line, and no text of the file', () async {
    const planted = '{\r\n"name": "Planted Person",\r\n"phone": 00012345678\r\n}';
    for (final bytes in [utf8.encode(planted), utf16(planted, littleEnd: true), utf16(planted, littleEnd: false)]) {
      final stop = await throwsA<Stop>(() => readJson(bytes, 'json/X.json of our config'));
      equal(stop.message, 'json/X.json of our config is not valid JSON, line 3');
    }
  });

  await test('readJson: the line of a text, a list and a file that are not closed', () async {
    Future<String> message(String text) async =>
        (await throwsA<Stop>(() => readJson(utf8.encode(text), 'The file'))).message;
    equal(await message('{\n"a": "b\nc"}'), 'The file is not valid JSON, line 2');
    equal(await message('[\n[1,\n2'), 'The file is not valid JSON, line 3');
    equal(await message('{}\n\n\n{}'), 'The file is not valid JSON, line 4');
  });

  await test('readJson: an empty file, also with only a mark', () async {
    for (final bytes in <List<int>>[
      [],
      [0x20],
      [0xEF, 0xBB, 0xBF],
      [0xFF, 0xFE],
      [0xFE, 0xFF],
    ]) {
      equal((await throwsA<Stop>(() => readJson(bytes, 'The file'))).message, 'The file is empty');
    }
  });

  await test('readJson: a web page, for example of a login or of a wrong address', () async {
    for (final page in ['<!DOCTYPE html>\n<html>Planted Person</html>', '\n <html>', '<?xml version="1.0"?>']) {
      for (final bytes in [utf8.encode(page), utf16(page, littleEnd: true)]) {
        equal((await throwsA<Stop>(() => readJson(bytes, 'The file'))).message, 'The file is a web page, not JSON');
      }
    }
    equal((await throwsA<Stop>(() => readJson(utf8.encode('{"a": <b>}'), 'The file'))).message,
        'The file is not valid JSON, line 1');
  });

  // ---- partsOf

  await test('partsOf: one part for each screen, in the order of the file, and only what the app reads', () {
    final parts = partsOf('INVENTORY', {
      'version': 3,
      'active': true,
      'initialPage': 'second',
      'flows': [
        {'name': 'second', 'body': [1]},
        {'pageName': 'first', 'screenType': 'TEMPLATE'},
        {'name': 'both', 'pageName': 'other'},
        {'name': null, 'pageName': 'third'},
      ],
    });
    equal(parts.byName, {
      'second': {'name': 'second', 'body': [1]},
      'first': {'pageName': 'first', 'screenType': 'TEMPLATE'},
      'both': {'name': 'both', 'pageName': 'other'},
      'third': {'name': null, 'pageName': 'third'},
      initialPagePart: 'second',
    });
    equal(parts.byName.keys.toList(), ['second', 'first', 'both', 'third', initialPagePart]);
    equal(parts.doubleNames, <String>[]);
  });

  await test('partsOf: a screen without a name, and an item that is not a screen, are left out', () {
    final parts = partsOf('INVENTORY', {
      'flows': [
        {'body': []},
        {'name': null, 'pageName': null},
        null,
        'text',
        {'name': 'x'},
      ],
    });
    equal(parts.byName, {'x': {'name': 'x'}});
  });

  await test('partsOf: a name that is not a text is not lost', () {
    equal(partsOf('INVENTORY', {'flows': [{'name': 5}]}).byName, {'5': {'name': 5}});
  });

  await test('partsOf: of two screens with one name the last one counts, and the name is given once', () {
    final parts = partsOf('INVENTORY', {
      'flows': [
        {'name': 'x', 'body': 1},
        {'name': 'y'},
        {'pageName': 'x', 'body': 2},
        {'name': 'x', 'body': 3},
      ],
    });
    equal(parts.byName, {'x': {'name': 'x', 'body': 3}, 'y': {'name': 'y'}});
    equal(parts.doubleNames, ['x']);
  });

  await test('partsOf: initialPage is a part only if the key is there', () {
    equal(partsOf('INVENTORY', {'flows': [], 'initialPage': null}).byName, {initialPagePart: null});
    equal(partsOf('INVENTORY', {'flows': []}).byName, <String, Object?>{});
  });

  await test('partsOf: a screen with the name of a special part does not vanish without a word', () {
    final parts = partsOf('INVENTORY', {'initialPage': 'x', 'flows': [{'name': 'initialPage'}]});
    equal(parts.byName, {initialPagePart: 'x'});
    equal(parts.doubleNames, [initialPagePart]);
  });

  await test('partsOf: no flows, flows that are not a list, and a config that is not a map', () {
    equal(partsOf('INVENTORY', {'initialPage': 'x'}).byName, {initialPagePart: 'x'});
    equal(partsOf('INVENTORY', {'flows': {'name': 'x'}, 'initialPage': 'x'}).byName, {initialPagePart: 'x'});
    for (final config in <Object?>[null, 'text', 5, [], [{'name': 'x'}], notThere]) {
      for (final module in ['INVENTORY', 'PERMISSIONHANDLER']) {
        final parts = partsOf(module, config);
        equal(parts.byName, <String, Object?>{}, '$module, $config');
        equal(parts.doubleNames, <String>[]);
      }
    }
  });

  // A phone replaces a list of options that names `module.master`.
  Object? optionsAfter(Object? schemaCode, {String screenType = 'FORM'}) {
    final parts = partsOf('REGISTRATION', {
      'flows': [
        {
          'name': 'x',
          'screenType': screenType,
          'pages': [
            {'page': 'p', 'properties': [{'fieldName': 'f', 'schemaCode': schemaCode, 'enums': [1]}]},
          ],
        },
      ],
    });
    final page = ((parts.byName['x'] as Map)['pages'] as List).single as Map;
    equal(page['page'], 'p');
    final field = (page['properties'] as List).single as Map;
    equal(field['fieldName'], 'f');
    equal(field['schemaCode'], schemaCode);
    return field.containsKey('enums') ? field['enums'] : 'left out';
  }

  await test('partsOf: options that a phone replaces are left out', () {
    equal(optionsAfter('a.b'), 'left out');
    equal(optionsAfter('a.'), 'left out', 'the app asks for this one too');
    equal(optionsAfter(1.5), 'left out', 'the app reads the code as text');
  });

  await test('partsOf: all other options stay', () {
    for (final code in <Object?>['a', '.b', '.', '', 'a.b.c', 'a..b', null, 5]) {
      equal(optionsAfter(code), [1], '$code');
    }
    equal(optionsAfter('a.b', screenType: 'TEMPLATE'), [1]);
    equal(optionsAfter('a.b', screenType: 'form'), [1]);
  });

  await test('partsOf: a form of another shape stays as it is', () {
    final flows = [
      {'name': 'a', 'screenType': 'FORM'},
      {'name': 'b', 'screenType': 'FORM', 'pages': {'properties': [{'schemaCode': 'a.b', 'enums': [1]}]}},
      {'name': 'c', 'screenType': 'FORM', 'pages': [null, 5, {'properties': null}, {'properties': {'enums': [1]}}]},
      {'name': 'd', 'screenType': 'FORM', 'pages': [{'properties': [null, 'enums', {'enums': [1]}, ['schemaCode']]}]},
      {'name': 'e', 'screenType': 'FORM', 'schemaCode': 'a.b', 'enums': [1]},
      {'name': 'f', 'screenType': 'FORM', 'pages': [{'schemaCode': 'a.b', 'enums': [1]}]},
    ];
    equal(partsOf('REGISTRATION', {'flows': flows}).byName, {for (final f in flows) f['name']: f});
  });

  await test('partsOf: the input stays as it is', () {
    final config = {
      'flows': [
        {
          'name': 'x',
          'screenType': 'FORM',
          'pages': [
            {'properties': [{'schemaCode': 'a.b', 'enums': [1]}]},
          ],
        },
      ],
    };
    final before = sameText(config);
    partsOf('REGISTRATION', config);
    partsOf('PERMISSIONHANDLER', config);
    equal(sameText(config), before);
  });

  await test('partsOf: the permission page has its first screen and disabled, and nothing else', () {
    final parts = partsOf('PERMISSIONHANDLER', {
      'initialPage': 'x',
      'disabled': true,
      'flows': [
        {'name': 'x', 'body': [1]},
        {'name': 'y'},
        {'name': 'y'},
      ],
    });
    equal(parts.byName, {firstScreenPart: {'name': 'x', 'body': [1]}, disabledPart: true});
    equal(parts.doubleNames, <String>[]);
  });

  await test('partsOf: the first screen of the permission page needs no name, and loses replaced options too', () {
    equal(
      partsOf('PERMISSIONHANDLER', {
        'flows': [
          {'screenType': 'FORM', 'pages': [{'properties': [{'schemaCode': 'a.b', 'enums': [1]}]}]},
        ],
      }).byName,
      {firstScreenPart: {'screenType': 'FORM', 'pages': [{'properties': [{'schemaCode': 'a.b'}]}]}},
    );
  });

  await test('partsOf: the permission page is switched off only by true', () {
    for (final disabled in <Object?>[false, 'true', 1, null]) {
      equal(partsOf('PERMISSIONHANDLER', {'disabled': disabled, 'flows': []}).byName, <String, Object?>{});
    }
    equal(partsOf('PERMISSIONHANDLER', {'disabled': true}).byName, {disabledPart: true});
    equal(partsOf('PERMISSIONHANDLER', {'disabled': true, 'flows': 5}).byName, {disabledPart: true});
  });

  await test('partsOf: disabled is no part of another module', () {
    equal(partsOf('INVENTORY', {'disabled': true, 'flows': [{'name': 'x'}]}).byName, {'x': {'name': 'x'}});
  });

  // ---- readRecords

  /// Made up, in the shape of a real answer.
  Map<String, Object?> record([Map<String, Object?> change = const {}, Map<String, Object?> data = const {}]) => {
        'id': 'planted-id',
        'tenantId': 'tt',
        'schemaCode': 'HCM-ADMIN-CONSOLE.FormConfig',
        'uniqueIdentifier': 'INVENTORY.CMP-PLANTED-1',
        'isActive': true,
        'auditDetails': {'createdBy': 'Planted Person', 'lastModifiedTime': 1760000000000},
        'data': {'name': 'INVENTORY', 'project': 'CMP-PLANTED-1', 'isSelected': true, 'flows': [], ...data},
        ...change,
      };

  await test('readRecords: a whole answer, and the list itself', () {
    for (final answer in <Object?>[
      {'ResponseInfo': null, 'mdms': [record()]},
      [record()],
    ]) {
      final one = readRecords(answer).single;
      equal([one.module, one.project, one.tenant, one.changed], ['INVENTORY', 'CMP-PLANTED-1', 'tt', 1760000000000]);
      equal([one.isActive, one.isSelected, one.counts], [true, true, true]);
      equal(one.data, record()['data']);
    }
  });

  await test('readRecords: all records, in the order of the answer', () {
    final all = readRecords([record({}, {'name': 'B'}), record({}, {'name': 'A'}), record({}, {'name': 'B'})]);
    equal([for (final one in all) one.module], ['B', 'A', 'B']);
  });

  await test('readRecords: a file without a config record', () async {
    for (final answer in <Object?>[
      null, 5, 'text', {}, [], {'mdms': null}, {'mdms': []}, {'mdms': {}}, {'mdms': record()}, record(), //
      {'Mdms': [record()]},
      [null, 5, 'text', []],
      [record({'data': null}), record({'data': 'text'}), record({'data': [record()]}), record()..remove('data')],
      [record({'schemaCode': 'HCM-ADMIN-CONSOLE.FormConfigTemplate'})],
    ]) {
      equal(
        (await throwsA<Stop>(() => readRecords(answer))).message,
        'The file has no config records. Save the whole answer of the search for HCM-ADMIN-CONSOLE.FormConfig',
      );
    }
  });

  await test('readRecords: the server answered with an error', () async {
    const fault = {'code': 'InvalidAccessTokenException', 'message': 'Planted Person', 'params': null};
    for (final answer in [
      {'ResponseInfo': null, 'Errors': [fault]},
      {'Errors': [fault], 'mdms': []},
    ]) {
      equal((await throwsA<Stop>(() => readRecords(answer))).message,
          'The server answered with an error, not with records. Is the token still valid?');
    }
    for (final answer in [{'Errors': []}, {'Errors': null, 'mdms': []}]) {
      equal((await throwsA<Stop>(() => readRecords(answer))).message,
          'The file has no config records. Save the whole answer of the search for HCM-ADMIN-CONSOLE.FormConfig');
    }
    equal(readRecords({'Errors': [], 'mdms': [record()]}).length, 1);
  });

  await test('readRecords: an answer that PowerShell cut', () async {
    const stop = 'PowerShell cut this file: its deeper parts are missing. '
        'Save the answer again with the curl command in docs/release/SETUP.md';
    // Texts of ConvertTo-Json with a depth that is too small. The last one is of PowerShell 7, the others of 5.1.
    for (final cut in [
      '@{k=v; n=}',
      '@{x=1} @{y=2}',
      'System.Object[]',
      'System.Collections.Hashtable',
      r'System.Collections.Generic.Dictionary`2[System.String,System.Object]',
      'System.Management.Automation.OrderedHashtable',
    ]) {
      for (final answer in <Object?>[
        [record({}, {'flows': cut})],
        [record({}, {'flows': [{'pages': ['a', cut]}]})],
        [record(), record({'auditDetails': cut})],
        [record({'data': cut})],
        {'mdms': cut},
        {'ResponseInfo': {'a': cut}, 'mdms': [record()]},
      ]) {
        equal((await throwsA<Stop>(() => readRecords(answer))).message, stop, cut);
      }
    }
    for (final fine in ['{{a.b}}', 'a@{b}', '@', '{a}', 'x System.Object[]', 'System', 'System.Object', ' ', '']) {
      equal(readRecords([record({}, {'flows': fine, fine: 1})]).length, 1, fine);
    }
    // A name of the config is not a cut value.
    equal(readRecords([record({}, {'@{a}': 1})]).length, 1);
  });

  await test('readRecords: what is not a config record is left out, the others stay', () {
    final all = readRecords([
      record({'schemaCode': 'HCM-PROJECT-TYPES.projectTypes'}, {'name': 'other schema'}),
      record({'schemaCode': ''}, {'name': 'empty schema'}),
      null,
      record({'data': null}),
      record()..remove('schemaCode'),
      record({'schemaCode': null}),
    ]);
    equal([for (final one in all) one.module], ['INVENTORY', 'INVENTORY']);
  });

  await test('readRecords: the module and the project, or else the unique identifier', () {
    List<String> names(Object? id, [Map<String, Object?> data = const {'name': null, 'project': null}]) {
      final one = readRecords([record({'uniqueIdentifier': id}, data)]).single;
      return [one.module, one.project];
    }

    equal(names('STOCK.CMP.PLANTED.2'), ['STOCK', 'CMP.PLANTED.2'], 'only the first dot divides');
    equal(names('STOCK.CMP-PLANTED-2', {'name': 'A', 'project': 'B'}), ['A', 'B']);
    equal(names('STOCK.CMP-PLANTED-2', {'name': 'A', 'project': null}), ['A', 'CMP-PLANTED-2']);
    equal(names('STOCK.CMP-PLANTED-2', {'name': null, 'project': 'B'}), ['STOCK', 'B']);
    equal(names('STOCK.CMP-PLANTED-2', {'name': '', 'project': ''}), ['STOCK', 'CMP-PLANTED-2']);
    equal(names('STOCK.CMP-PLANTED-2', {'name': 5, 'project': {}}), ['STOCK', 'CMP-PLANTED-2']);
    equal(names('STOCK'), ['STOCK', '']);
    equal(names('.CMP-PLANTED-2'), ['', 'CMP-PLANTED-2']);
    for (final id in <Object?>[null, '', 5, []]) {
      equal(names(id), ['', ''], '$id');
    }
  });

  await test('readRecords: the tenant, or nothing', () {
    equal(readRecords([record({'tenantId': null})]).single.tenant, '');
    equal(readRecords([record({'tenantId': 5})]).single.tenant, '');
    equal(readRecords([record()..remove('tenantId')]).single.tenant, '');
  });

  await test('readRecords: switched off only by false, selected only by true', () {
    List<bool> state(Object? active, Object? selected) {
      final one = readRecords([record({'isActive': active}, {'isSelected': selected})]).single;
      return [one.isActive, one.isSelected, one.counts];
    }

    equal(state(true, true), [true, true, true]);
    equal(state(false, true), [false, true, false]);
    equal(state(true, false), [true, false, false]);
    equal(state(false, false), [false, false, false]);
    equal(state(null, true), [true, true, true]);
    equal(state(true, null), [true, false, false]);
    equal(state(true, 'true'), [true, false, false]);
  });

  await test('readRecords: the time of the last change only if it is a whole number', () {
    int? changed(Object? audit) => readRecords([record({'auditDetails': audit})]).single.changed;
    equal(changed({'lastModifiedTime': 5}), 5);
    for (final audit in <Object?>[
      null, [], 'text', {}, {'lastModifiedTime': null}, {'lastModifiedTime': 5.5}, {'lastModifiedTime': '5'}, //
      {'createdTime': 5},
    ]) {
      equal(changed(audit), null, '$audit');
    }
  });

  // ---- placesOf

  await test('placesOf: the same data has no places, whatever the order of its keys', () {
    equal(places({'a': 1, 'b': [{'c': null, 'd': []}]}, {'b': [{'d': [], 'c': null}], 'a': 1}), <String>[]);
    equal(places(null, null), <String>[]);
    equal(places([], []), <String>[]);
    equal(places(notThere, notThere), <String>[]);
  });

  await test('placesOf: one side does not have it at all', () {
    equal(places({'a': 1}, notThere), ['onlyOnServer {"a":1} -']);
    equal(places(notThere, {'a': 1}), ['notOnServer - {"a":1}']);
    equal(places(null, notThere), ['onlyOnServer null -']);
    equal(places(notThere, null), ['notOnServer - null']);
  });

  await test('placesOf: other values, also 1 and 1.0, and another type', () {
    equal(places('a', 'b'), ['value "a" "b"']);
    equal(places({'a': 1, 'b': '1', 'c': true}, {'a': 1.0, 'b': 1, 'c': 'true'}),
        ['.a value 1 1.0', '.b value "1" 1', '.c value true "true"']);
    equal(places({'a': {'b': 1}}, {'a': [1]}), ['.a value {"b":1} [1]']);
    equal(places({'a': []}, {'a': {}}), ['.a value [] {}']);
    equal(places({'a': null}, {'a': ''}), ['.a value null ""']);
    equal(places({'a': 'x'}, {'a': ['x']}), ['.a value "x" ["x"]']);
  });

  await test('placesOf: keys in alphabetical order, and a key on one side is one place', () {
    equal(
      places({'z': 1, 'b': {'y': 1, 'x': {'q': 1, 'p': 1}}}, {'b': {'w': 1, 'y': 2}, 'a': {'c': 1, 'd': 2}}),
      [
        '.a notOnServer - {"c":1,"d":2}',
        '.b.w notOnServer - 1',
        '.b.x onlyOnServer {"q":1,"p":1} -',
        '.b.y value 1 2',
        '.z onlyOnServer 1 -',
      ],
    );
  });

  await test('placesOf: null is not the same as not there', () {
    equal(places({'a': null}, <String, Object?>{}), ['.a onlyOnServer null -']);
    equal(places(<String, Object?>{}, {'a': null}), ['.a notOnServer - null']);
  });

  // Cards with a name, and the same cards without one.
  Map<String, Object?> card(String name, [Object? body]) => {'fieldName': name, if (body != null) 'body': body};
  Map<String, Object?> plain(String label, [Object? body]) => {'label': label, if (body != null) 'body': body};

  await test('placesOf: a changed card is compared inside, with both positions', () {
    equal(places({'c': [card('new'), card('x', 1)]}, {'c': [card('x', 2)]}), [
      '.c[0|- new] onlyOnServer {"fieldName":"new"} -',
      '.c[1|0 x].body value 1 2',
    ]);
    equal(places({'c': [plain('new', 0), plain('x', 1)]}, {'c': [plain('x', 2)]}), [
      '.c[0|-] onlyOnServer {"label":"new","body":0} -',
      '.c[1|0].body value 1 2',
    ]);
  });

  await test('placesOf: a card in front of the others is one place, not all of them', () {
    equal(places([card('new'), card('a'), card('b')], [card('a'), card('b')]),
        ['[0|- new] onlyOnServer {"fieldName":"new"} -']);
    equal(places([plain('new'), plain('a'), plain('b')], [plain('a'), plain('b')]),
        ['[0|-] onlyOnServer {"label":"new"} -']);
  });

  await test('placesOf: a removed card', () {
    equal(places([card('a'), card('c')], [card('a'), card('b'), card('c')]),
        ['[-|1 b] notOnServer - {"fieldName":"b"}']);
    equal(places([plain('a'), plain('c')], [plain('a'), plain('b'), plain('c')]),
        ['[-|1] notOnServer - {"label":"b"}']);
  });

  await test('placesOf: a card that is there twice', () {
    equal(places([card('a'), card('b'), card('a')], [card('a'), card('b')]),
        ['[2|-] onlyOnServer {"fieldName":"a"} -']);
    equal(places([plain('a'), plain('a'), plain('b')], [plain('a'), plain('b')]),
        ['[1|-] onlyOnServer {"label":"a"} -']);
    equal(places([plain('a'), plain('b')], [plain('a'), plain('b'), plain('b')]),
        ['[-|2] notOnServer - {"label":"b"}']);
  });

  await test('placesOf: another order, with and without names', () {
    equal(places({'c': [card('b'), card('a')]}, {'c': [card('a'), card('b')]}),
        ['.c order [{"fieldName":"b"},{"fieldName":"a"}] [{"fieldName":"a"},{"fieldName":"b"}]']);
    equal(places([plain('b'), plain('a')], [plain('a'), plain('b')]),
        ['order [{"label":"b"},{"label":"a"}] [{"label":"a"},{"label":"b"}]']);
    equal(places(['b', 'a'], ['a', 'b']), ['order ["b","a"] ["a","b"]']);
  });

  await test('placesOf: only pairs make another order, and it comes before the items', () {
    // "new" and "old" have no partner. The order of a, b, c is the same.
    equal(places([card('a'), card('new'), card('b')], [card('a'), card('b'), card('old')]).length, 2);
    equal(places([card('c', 1), card('new'), card('a')], [card('old'), card('a'), card('c', 2)]), [
      'order [{"fieldName":"c","body":1},{"fieldName":"new"},{"fieldName":"a"}] '
          '[{"fieldName":"old"},{"fieldName":"a"},{"fieldName":"c","body":2}]',
      '[0|2 c].body value 1 2',
      '[1|- new] onlyOnServer {"fieldName":"new"} -',
      '[-|0 old] notOnServer - {"fieldName":"old"}',
    ]);
  });

  // Cards as on a real screen: the entries at the top are the same in each card, what makes it a card of its own
  // is deep inside.
  Map<String, Object?> deep(String own, {String? label, List<Object?> more = const []}) => {
        'type': 'template',
        'format': 'card',
        'children': [
          {'type': 'template', 'format': 'text', 'value': label ?? 'label $own'},
          {'type': 'template', 'format': 'button', 'onAction': [{'name': 'open $own'}, ...more]},
        ],
      };

  await test('placesOf: a new card in front of a changed one does not take its place', () {
    final result =
        placesOf([deep('a'), deep('x'), deep('b', label: 'other'), deep('c')], [deep('a'), deep('b'), deep('c')]);
    equal(result.map((p) => placeText(Place(p.address, p.kind, null, null))).toList(),
        ['[1|-] onlyOnServer null null', '[2|1].children[0|0].value value null null']);
    equal([result.last.server, result.last.other], ['other', 'label b']);
  });

  await test('placesOf: an action in front, while another one changed', () {
    Map<String, Object?> action(String type, String name, int limit) =>
        {'actionType': type, 'properties': {'to': name, 'limit': limit}};
    final ours = [action('GO', 'a', 2), action('GO', 'b', 3)];
    equal(places([action('SHOW', 'x', 1), action('GO', 'a', 2), action('GO', 'b', 5)], ours), [
      '[0|-] onlyOnServer {"actionType":"SHOW","properties":{"to":"x","limit":1}} -',
      '[2|1].properties.limit value 5 3',
    ]);
  });

  await test('placesOf: a card that moved and changed is one pair', () {
    final result = placesOf([deep('b', label: 'other'), deep('a')], [deep('a'), deep('b')]);
    equal(result.map((p) => '${p.kind.name} ${p.address.length}').toList(), ['order 0', 'value 4']);
    equal([result.last.server, result.last.other], ['other', 'label b']);
  });

  await test('placesOf: a changed copy of a card is only on the server', () {
    equal(places([plain('a', 1), plain('a', 2), plain('b', 1)], [plain('a', 1), plain('b', 1)]),
        ['[1|-] onlyOnServer {"label":"a","body":2} -']);
  });

  await test('placesOf: two different texts are never a pair', () {
    equal(places(['a', 'x', 'c'], ['a', 'b', 'c']), ['[1|-] onlyOnServer "x" -', '[-|1] notOnServer - "b"']);
    equal(places([1, null, true], [2, [], false]), [
      '[0|-] onlyOnServer 1 -', '[1|-] onlyOnServer null -', '[2|-] onlyOnServer true -', //
      '[-|0] notOnServer - 2', '[-|1] notOnServer - []', '[-|2] notOnServer - false',
    ]);
  });

  /// Are these two items a pair, if nothing else is in the lists?
  bool alike(Object? one, Object? two) {
    final pair = placesOf([one], [two]).first.address.first.other != null;
    equal(placesOf([two], [one]).first.address.first.other != null, pair, 'both ways');
    return pair;
  }

  await test('placesOf: items are alike if the bigger one has at least half of the values of the smaller one', () {
    isTrue(alike({'a': 1, 'b': 2}, {'a': 1, 'b': 9}), '1 of 2');
    isTrue(!alike({'a': 1, 'b': 2, 'c': 3}, {'a': 1, 'b': 9, 'c': 9}), '1 of 3');
    isTrue(alike({'a': 1, 'b': 2, 'c': 3}, {'a': 1, 'b': 2, 'c': 9}), '2 of 3');
    isTrue(alike({'a': 1, 'b': 2}, {'a': 1, 'b': 9, 'c': 3, 'd': 4, 'e': 5}), '1 of 2, and the other one has 5');
    isTrue(!alike({'a': 1}, {'a': 2}), '0 of 1');
  });

  await test('placesOf: a value belongs to the nearest key above it', () {
    isTrue(!alike({'a': 'x'}, {'b': 'x'}), 'another key');
    isTrue(alike({'a': {'b': 'x'}}, {'c': {'b': 'x'}}), 'the same nearest key');
    isTrue(alike({'a': [['x']]}, {'a': 'x'}), 'a list is no key');
    isTrue(!alike('x', {'a': 'x'}), 'no key');
    isTrue(!alike('x', {'': 'x'}), 'no key is not an empty key');
    isTrue(alike(['x', 'y'], ['x', 'z']), 'lists in a list');
  });

  await test('placesOf: each value counts as often as it is there', () {
    isTrue(!alike({'a': ['x', 'x', 'x', 'y']}, {'a': ['x', 'z', 'z', 'z']}), '1 of 4, not 1 of 2');
    isTrue(alike({'a': ['x', 'x', 'z', 'y']}, {'a': ['x', 'x', 'w', 'w']}), '2 of 4');
  });

  await test('placesOf: true, false, null, and empty lists and blocks are values too', () {
    for (final same in <Object?>[true, false, null, <Object?>[], <String, Object?>{}, 1, '']) {
      isTrue(alike({'a': same, 'b': 1}, {'a': same, 'b': 2}), '$same');
    }
    for (final (one, two) in [(null, false), (<Object?>[], <String, Object?>{}), (1, 1.0), (1, '1')]) {
      isTrue(!alike({'a': one}, {'a': two}), '$one and $two');
    }
  });

  await test('placesOf: the two that have the most in common are a pair first', () {
    Map<String, Object?> some(int a, int b, int c, int d) => {'a': a, 'b': b, 'c': c, 'd': d};
    List<int?> partners(List<Object?> server, List<Object?> other) {
      final found = List<int?>.filled(server.length, null);
      for (final place in placesOf(server, other)) {
        final step = place.address.isEmpty ? null : place.address.first;
        if (step?.server != null) found[step!.server!] = step.other;
      }
      return found;
    }

    equal(partners([some(1, 1, 1, 1)], [some(1, 1, 9, 9), some(1, 1, 1, 9)]), [1], 'the second one of ours is closer');
    equal(partners([some(1, 1, 9, 9), some(1, 1, 1, 9)], [some(1, 1, 1, 1)]), [null, 0], 'the second one is closer');
    equal(partners([some(1, 1, 1, 9), some(1, 1, 1, 8)], [some(1, 1, 1, 1)]), [0, null], 'as close: the first one');
    equal(partners([some(1, 1, 1, 1)], [some(1, 1, 1, 9), some(1, 1, 1, 8)]), [0], 'as close: the first one of ours');
    // The first one has as much in common with both of ours. It leaves the first of ours to the second one.
    equal(partners([some(1, 1, 8, 8), some(1, 1, 1, 9)], [some(1, 1, 1, 1), some(7, 7, 8, 8)]), [1, 0]);
  });

  await test('placesOf: an equal item is the pair, not a bigger one with the same values and more', () {
    final small = plain('a', 1), big = {...plain('a', 1), 'more': 1};
    equal(places([small], [big, small]), ['[-|0] notOnServer - {"label":"a","body":1,"more":1}']);
    equal(places([big, small], [small]), ['[0|-] onlyOnServer {"label":"a","body":1,"more":1} -']);
  });

  await test('placesOf: equal items meet in the order of both lists', () {
    equal(places(['a', 'x', 'a', 'a'], ['a', 'a', 'a']), ['[1|-] onlyOnServer "x" -']);
    equal(places(['a', 'a', 'a'], ['a', 'x', 'a', 'a']), ['[-|1] notOnServer - "x"']);
    equal(places(['a', 'a'], ['x', 'a', 'a', 'a']), [
      '[-|0] notOnServer - "x"',
      '[-|3] notOnServer - "a"',
    ]);
  });

  await test('placesOf: an empty list against a full one', () {
    equal(places([], [card('a'), card('b')]),
        ['[-|0 a] notOnServer - {"fieldName":"a"}', '[-|1 b] notOnServer - {"fieldName":"b"}']);
    equal(places([card('a')], []), ['[0|- a] onlyOnServer {"fieldName":"a"} -']);
    equal(places([plain('a')], []), ['[0|-] onlyOnServer {"label":"a"} -']);
  });

  await test('placesOf: the first name that both lists have for every item, and never twice', () {
    List<String> addresses(List<Object?> server, List<Object?> other) =>
        [for (final text in places(server, other)) text.split(' value')[0]];
    Map<String, Object?> item(Object? n, String key, {int v = 1}) => {key: n, 'v': v};

    for (final key in ['fieldName', 'page', 'name', 'key', 'code']) {
      equal(addresses([item('a', key)], [item('a', key, v: 2)]), ['[0|0 a].v'], key);
    }
    equal(addresses([item('a', 'label')], [item('a', 'label', v: 2)]), ['[0|0].v'], 'label is no name');

    // Each of the five is a better name than the ones after it.
    Map<String, Object?> five(int v) => {'code': '5', 'key': '4', 'name': '3', 'page': '2', 'fieldName': '1', 'v': v};
    final names = <String?>[];
    for (final gone in [<String>[], ['fieldName'], ['fieldName', 'page'], ['fieldName', 'page', 'name'],
        ['fieldName', 'page', 'name', 'key']]) {
      Map<String, Object?> some(int v) => five(v)..removeWhere((key, _) => gone.contains(key));
      names.add(placesOf([some(1)], [some(2)]).single.address.first.name);
    }
    equal(names, ['1', '2', '3', '4', '5']);
  });

  await test('placesOf: a name must fit every item of both lists', () {
    Map<String, Object?> two(Object? fieldName, String code, int v) => {'fieldName': fieldName, 'code': code, 'v': v};
    String? name(List<Object?> server, List<Object?> other) => placesOf(server, other).last.address.first.name;

    equal(name([two('a', 'x', 1)], [two('a', 'x', 2)]), 'a');
    equal(name([two('a', 'x', 1), two('a', 'y', 1)], [two('a', 'x', 1), two('b', 'y', 2)]), 'y', 'twice on the server');
    equal(name([two('a', 'x', 1), two('b', 'y', 2)], [two('a', 'x', 1), two('a', 'y', 1)]), 'y', 'twice in ours');
    equal(name([two(null, 'x', 1)], [two('a', 'x', 1)]), 'x', 'the server has no text');
    equal(name([two('a', 'x', 1)], [two(5, 'x', 1)]), 'x', 'ours has no text');
    equal(name([{'code': 'x', 'v': 1}], [two('a', 'x', 1)]), 'x', 'the server has no such key');
  });

  await test('placesOf: a list where only one side has names', () {
    equal(places([plain('a', 1)], [card('a', 1)]),
        ['[0|0].fieldName notOnServer - "a"', '[0|0].label onlyOnServer "a" -']);
    equal(places([card('a'), 'text'], [card('a')]), ['[1|-] onlyOnServer "text" -']);
    equal(places([card('a')], [card('a'), null]), ['[-|1] notOnServer - null']);
  });

  await test('placesOf: lists in lists', () {
    equal(places([[1, 2], [card('a', 1)]], [[1, 3], [card('a', 2)]]),
        ['[0|0][1|-] onlyOnServer 2 -', '[0|0][-|1] notOnServer - 3', '[1|1][0|0 a].body value 1 2']);
  });

  await test('placesOf: the order of keys changes nothing, neither the pairs nor the places', () {
    Object? turned(Object? value) => value is Map
        ? {for (final key in value.keys.toList().reversed) key: turned(value[key])}
        : value is List
            ? [for (final item in value) turned(item)]
            : value;
    final server = {
      'pages': [
        {'page': 'p', 'code': 'c', 'body': [{'label': 'x', 'v': 1}, {'label': 'y', 'v': {'b': 1, 'a': 2}}]},
        {'page': 'q', 'code': 'd'},
      ],
      'a': 1,
    };
    final other = {
      'b': 2,
      'pages': [
        {'code': 'd', 'page': 'q'},
        {'code': 'e', 'page': 'p', 'body': [{'v': {'a': 2, 'b': 1}, 'label': 'y'}, {'v': 3, 'label': 'x'}]},
      ],
    };
    // The values hold maps too, so here they are shown with their keys in order.
    List<String> texts(List<Place> all) => [
          for (final p in all)
            '${placeText(Place(p.address, p.kind, null, null))} ${sameText(p.server)} ${sameText(p.other)}',
        ];
    final expected = texts(placesOf(server, other));
    equal(expected.length, 6);
    equal(texts(placesOf(turned(server), other)), expected);
    equal(texts(placesOf(server, turned(other))), expected);
    equal(texts(placesOf(turned(server), turned(other))), expected);
  });

  // ---- ownPlaces

  /// The places at which the server is neither as in our config nor as in the version.
  List<String> own(Object? server, {required Object? version, required Object? ours}) =>
      ownPlaces(placesOf(server, ours), placesOf(version, ours)).map(placeText).toList();

  await test('ownPlaces: a value as in the version is not its own, another one is', () {
    equal(own({'a': 2}, version: {'a': 2}, ours: {'a': 1}), <String>[]);
    equal(own({'a': 3}, version: {'a': 2}, ours: {'a': 1}), ['.a value 3 1']);
    equal(own({'a': 2}, version: {'a': 2.0}, ours: {'a': 1}), ['.a value 2 1']);
    equal(own({'a': 2}, version: {'a': 1}, ours: {'a': 1}), ['.a value 2 1'], 'the version is as ours there');
    equal(own({'a': 2}, version: <String, Object?>{}, ours: {'a': 1}), ['.a value 2 1'], 'the version has nothing');
    equal(own({'a': {'x': 1}}, version: {'a': {'x': 1}}, ours: {'a': 5}), <String>[], 'a block');
    equal(own({'a': {'x': 5}}, version: {'a': 5}, ours: {'a': {'x': 1}}), ['.a.x value 5 1'], 'one level deeper');
  });

  await test('ownPlaces: the same value at another place is its own', () {
    equal(own({'a': 1, 'b': 2}, version: {'a': 2, 'b': 1}, ours: {'a': 1, 'b': 1}), ['.b value 2 1']);
    equal(own([card('a', 1), card('b', 2)], version: [card('a', 2), card('b', 1)], ours: [card('a', 1), card('b', 1)]),
        ['[1|1 b].body value 2 1']);
    equal(own({'p': {'a': 2}}, version: {'q': {'a': 2}, 'p': {'a': 1}}, ours: {'q': {'a': 1}, 'p': {'a': 1}}),
        ['.p.a value 2 1', '.q notOnServer - {"a":1}']);
  });

  await test('ownPlaces: a key that ours does not have', () {
    const nothing = <String, Object?>{};
    equal(own({'a': 2}, version: {'a': 2}, ours: nothing), <String>[]);
    equal(own({'a': 3}, version: {'a': 2}, ours: nothing), ['.a onlyOnServer 3 -']);
    equal(own({'a': 2}, version: {'b': 2}, ours: nothing), ['.a onlyOnServer 2 -']);
    equal(own({'a': 2}, version: nothing, ours: nothing), ['.a onlyOnServer 2 -']);
  });

  await test('ownPlaces: a key that the server does not have', () {
    const nothing = <String, Object?>{};
    equal(own(nothing, version: nothing, ours: {'a': 1}), <String>[]);
    equal(own(nothing, version: {'a': 1}, ours: {'a': 1}), ['.a notOnServer - 1']);
    equal(own(nothing, version: {'a': 2}, ours: {'a': 1}), ['.a notOnServer - 1']);
  });

  // Each case with cards that have a name, and with cards that have none.
  Future<void> withBoth(String name, void Function(Map<String, Object?> Function(String, [Object?])) body) async {
    await test('$name, with names', () => body(card));
    await test('$name, without names', () => body(plain));
  }

  await withBoth('ownPlaces: another card was removed on the server than we added', (one) {
    final result = ownPlaces(
      placesOf([one('a'), one('b')], [one('a'), one('b'), one('c')]),
      placesOf([one('a'), one('c')], [one('a'), one('b'), one('c')]),
    );
    equal([result.single.kind, sameText(result.single.other)], [PlaceKind.notOnServer, sameText(one('c'))]);
  });

  await test('ownPlaces: a list of texts', () {
    equal(own(['a', 'b'], version: ['a', 'c'], ours: ['a', 'b', 'c']), ['[-|2] notOnServer - "c"']);
    equal(own(['a', 'b', 'mine'], version: ['a'], ours: ['a', 'b', 'c']), ['[2|-] onlyOnServer "mine" -']);
  });

  await withBoth('ownPlaces: only one of two later changes is on the server', (one) {
    final ours = [one('a', 1), one('b', 2), one('c', 1), one('d', 1)];
    equal(own([one('a', 1), one('b', 2), one('c', 1)], version: [one('a', 1), one('b', 1)], ours: ours), <String>[]);
    equal(own([one('a', 1), one('b', 1), one('d', 1)], version: [one('a', 1), one('b', 1)], ours: ours), <String>[]);
  });

  await withBoth('ownPlaces: a card that we deleted', (one) {
    final ours = [one('b', 1)];
    equal(own([one('x', 1), one('b', 1)], version: [one('x', 1), one('b', 1)], ours: ours), <String>[]);
    equal(own([one('b', 1), one('x', 1)], version: [one('x', 1), one('b', 1)], ours: ours), <String>[],
        'where it stands does not count');
    equal(own([one('x', 9), one('b', 1)], version: [one('x', 1), one('b', 1)], ours: ours).length, 1, 'it changed');
    equal(own([one('b', 1), one('x', 1)], version: [one('b', 1)], ours: ours).length, 1, 'the version has none');
  });

  await test('ownPlaces: a card that the version has once and the server twice', () {
    final x = plain('x', 1), b = plain('b', 1);
    equal(own([x, b, x], version: [x, b], ours: [b]), ['[2|-] onlyOnServer {"label":"x","body":1} -']);
    equal(own([x, b, x], version: [b, x, x], ours: [b]), <String>[]);
    equal(own([x, x, x, b], version: [x, x, b], ours: [b]).length, 1);
  });

  await test('ownPlaces: a new card in another list', () {
    final x = plain('x', 1), b = plain('b', 1);
    equal(own({'p': [b], 'q': [x, b]}, version: {'p': [x, b], 'q': [b]}, ours: {'p': [b], 'q': [b]}),
        ['.q[0|-] onlyOnServer {"label":"x","body":1} -']);
  });

  await test('ownPlaces: something removed from a block that the version does not have', () {
    // The server has the block, so it is not the version that explains what is missing in it.
    final ours = {'a': {'x': 1, 'y': {'z': 2}}, 'ab': {'x': 1}};
    final version = {'ab': {'x': 1}};
    List<String> ownWith(Object? a) => own({if (a != null) 'a': a, 'ab': {'x': 1}}, version: version, ours: ours);
    equal(ownWith(null), <String>[], 'the server does not have the block either');
    equal(ownWith(ours['a']), <String>[], 'the server has all of it');
    equal(ownWith({'x': 1}), ['.a.y notOnServer - {"z":2}']);
    equal(ownWith(<String, Object?>{}), ['.a.x notOnServer - 1', '.a.y notOnServer - {"z":2}']);
    equal(ownWith({'x': 1, 'y': <String, Object?>{}}), ['.a.y.z notOnServer - 2']);
    equal(own([card('b')], version: [], ours: [card('b', {'x': 1})]).length, 1, 'a card');
  });

  await test('ownPlaces: the server does not have the block of which the version has a part', () {
    equal(own(<String, Object?>{}, version: {'a': {'x': 1}}, ours: {'a': {'x': 1, 'y': 2}}),
        ['.a notOnServer - {"x":1,"y":2}']);
  });

  await test('ownPlaces: an item is known by its position in our list', () {
    // A new card in front of the others moves the positions on the server.
    equal(own([card('n'), card('a', 1), card('b', 1)], version: [card('a', 1), card('b', 1)],
            ours: [card('a', 2), card('b', 1)]),
        ['[0|- n] onlyOnServer {"fieldName":"n"} -']);
    // In the version not every card has the first name, so the cards are paired by another one.
    Map<String, Object?> two(String? name, String code) => {if (name != null) 'fieldName': name, 'code': code};
    equal(own([two('a', '1')], version: [two(null, '1')], ours: [two('a', '1'), two('b', '2')]), <String>[]);
  });

  await withBoth('ownPlaces: the same order as in the version', (one) {
    final a = one('a'), b = one('b'), c = one('c'), ours = [a, b, c];
    equal(own([b, a, c], version: [b, a, c], ours: ours), <String>[]);
    equal(own([b, a, c], version: [b, a], ours: ours), <String>[], 'the version does not have the last card');
    equal(own([b, a], version: [b, a, c], ours: ours).length, 1, 'only the missing card');
    equal(own([one('n'), b, a, c], version: [b, a, c], ours: ours).length, 1, 'only the new card');
  });

  await withBoth('ownPlaces: an order that is the own one of the server', (one) {
    final a = one('a'), b = one('b'), c = one('c'), d = one('d'), ours = [a, b, c];
    bool isOwn(List<Object?> server, List<Object?> version, List<Object?> ours) =>
        ownPlaces(placesOf(server, ours), placesOf(version, ours)).any((place) => place.kind == PlaceKind.order);
    isTrue(isOwn([b, a, c], [a, b, c], ours), 'the version has the order of ours');
    isTrue(isOwn([c, b, a], [b, a, c], ours), 'the version has another order too');
    isTrue(isOwn([a, c, b], [b, a, c], ours), 'other cards changed places');
    isTrue(isOwn([a, b, d, c], [b, a, d, c], [a, b, c, d]), 'only a part of the order of the version');
    isTrue(!isOwn([b, a, c], [b, a], ours), 'the card that the version does not have stands as in ours');
    isTrue(isOwn([c, b, a], [b, a], ours), 'the server moved the card that the version does not have, to the front');
    isTrue(isOwn([b, c, a], [b, a], ours), 'and into the middle');
    isTrue(isOwn([b, a, d, c], [b, a], [a, b, c, d]), 'two such cards changed places');
    isTrue(isOwn([a, one('n'), b, d, c], [b, a, d, c], [a, one('n'), b, c, d]), 'a new card between a and b');
  });

  await test('ownPlaces: the order of cards with a name goes by their names', () {
    final p = deep('p'), q = deep('q');
    // In the version the two cards changed their names, not their places.
    equal(own([card('b', q), card('a', p)], version: [card('b', p), card('a', q)], ours: [card('a', p), card('b', q)]),
        <String>[]);
  });

  await test('ownPlaces: an order in another list, or where the version has no list', () {
    equal(own({'p': [1, 2], 'q': [2, 1]}, version: {'p': [2, 1], 'q': [1, 2]}, ours: {'p': [1, 2], 'q': [1, 2]}),
        ['.q order [2,1] [1,2]']);
    equal(own({'q': [2, 1]}, version: {'q': 'text'}, ours: {'q': [1, 2]}), ['.q order [2,1] [1,2]']);
    equal(own({'q': [2, 1]}, version: <String, Object?>{}, ours: {'q': [1, 2]}), ['.q order [2,1] [1,2]']);
    equal(own([[2, 1], [3, 4]], version: [[3, 4], [1, 2]], ours: [[1, 2], [3, 4]]), ['[0|0] order [2,1] [1,2]'],
        'a list in the list that has another order in the version');
  });

  await test('ownPlaces: a card that moved and changed, as in the version or not', () {
    final ours = [deep('a'), deep('b')];
    final version = [deep('b', label: 'old'), deep('a')];
    equal(own(version, version: version, ours: ours), <String>[]);
    equal(own([deep('b'), deep('a')], version: version, ours: ours), <String>[], 'moved as there, changed as ours');
    equal(own([deep('a'), deep('b', label: 'old')], version: version, ours: ours), <String>[], 'the other way round');
    equal(own([deep('b', label: 'mine'), deep('a')], version: version, ours: ours),
        ['[0|1].children[0|0].value value "mine" "label b"']);
  });

  await test('ownPlaces: a whole part that is not a screen', () {
    equal(own('x', version: 'x', ours: 'z'), <String>[]);
    equal(own('y', version: 'x', ours: 'z'), ['value "y" "z"']);
  });

  await test('ownPlaces: the places themselves, in their order, and both lists stay as they are', () {
    final places = placesOf({'a': 1, 'b': 2, 'c': 3, 'd': 4}, {'a': 0, 'b': 0, 'd': 0});
    final version = placesOf({'a': 9, 'b': 2, 'c': 3, 'd': 9}, {'a': 0, 'b': 0, 'd': 0});
    final before = [...places], versionBefore = [...version];
    equal(ownPlaces(places, version), [places[0], places[3]]);
    equal([places, version], [before, versionBefore]);
    equal(ownPlaces(places, []), places);
    equal(ownPlaces([], version), <Place>[]);
  });

  await test('ownPlaces: a mix of the version and ours has none, and each change of the server is found in it', () {
    final version = {
      'title': 'old',
      'gone later': 1,
      'body': [card('a', 1), card('b', 1), card('deleted', 1)],
    };
    final ours = {
      'title': 'new',
      'new key': {'x': 1, 'y': 2},
      'body': [card('new', 1), card('a', 2), card('b', 1)],
    };
    Map<String, Object?> mix() => {
          'title': 'new',
          'gone later': 1,
          'new key': {'x': 1, 'y': 2},
          'body': [card('a', 1), card('b', 1), card('deleted', 1)],
        };
    equal(own(mix(), version: version, ours: ours), <String>[]);
    equal(own(mix()..['title'] = 'mine', version: version, ours: ours), ['.title value "mine" "new"']);
    equal(own(mix()..['gone later'] = 2, version: version, ours: ours), ['.gone later onlyOnServer 2 -']);
    equal(own(mix()..['mine'] = 1, version: version, ours: ours), ['.mine onlyOnServer 1 -']);
    equal(own(mix()..remove('title'), version: version, ours: ours), ['.title notOnServer - "new"']);
    equal(own(mix()..['new key'] = {'x': 1}, version: version, ours: ours), ['.new key.y notOnServer - 2']);
    equal(own(mix()..['body'] = [card('a', 1), card('deleted', 1)], version: version, ours: ours),
        ['.body[-|2 b] notOnServer - {"fieldName":"b","body":1}']);
    equal(own(mix()..['body'] = [card('b', 1), card('a', 1)], version: version, ours: ours).length, 1);
  });

  // ---- PublicTexts

  PublicTexts publicTexts(List<Object?> all) {
    final public = PublicTexts();
    all.forEach(public.add);
    return public;
  }

  await test('PublicTexts: every key and every text, at each depth', () {
    final public = publicTexts([
      {'key1': {'key2': [[{'key3': 'text1'}], 'text2']}},
      ['text3'],
      'text4',
    ]);
    for (final text in ['key1', 'key2', 'key3', 'text1', 'text2', 'text3', 'text4']) {
      isTrue(public.has(text), text);
    }
  });

  await test('PublicTexts: only exactly the same text', () {
    final public = publicTexts([{'label': 'Save the household'}]);
    for (final text in ['', 'Save', 'save the household', 'Save the household ', ' Save the household', 'household',
        'Save the households', 'Save the\u00a0household', 'label:']) {
      isTrue(!public.has(text), '"$text"');
    }
    isTrue(!PublicTexts().has(''), 'nothing is public at the start');
    isTrue(publicTexts(['']).has(''), 'an empty text can be public');
  });

  await test('PublicTexts: numbers and other values are no texts', () {
    final public = publicTexts([{'a': 12345, 'b': 1.5, 'c': true, 'd': null}, 5, null, true, notThere]);
    for (final text in ['12345', '1', '5', '1.5', 'true', 'null', '(not there)', 'there']) {
      isTrue(!public.has(text) && !public.hasWord(text), text);
    }
  });

  await test('PublicTexts: each whole word of a public text or key', () {
    final public = publicTexts([{'my_key-2': '{{fn:formatDate(item.date, "dd MMM")}} Zoëlle ɗan'}]);
    for (final word in ['my_key', '2', 'fn', 'formatDate', 'item', 'date', 'dd', 'MMM', 'Zoëlle', 'ɗan']) {
      isTrue(public.hasWord(word), word);
    }
    for (final word in ['', ' ', 'format', 'Date', 'formatdate', 'formatDate(', 'fn:formatDate', 'dd MMM', 'my',
        'my_key-2', 'Zo', 'lle', 'an']) {
      isTrue(!public.hasWord(word), '"$word"');
    }
    isTrue(!public.has('formatDate'), 'a word is not a whole text');
  });

  await test('PublicTexts: a text or key with a campaign ID is never public, and no word of it', () {
    const id = 'CMP-2099-01-02-000042';
    final public = publicTexts([
      {'project': id, 'title': 'Planted Name $id', '$id.key': {'inside': 'text1'}},
      ['before-${id}after'],
    ]);
    for (final text in [id, 'Planted Name $id', '$id.key', 'before-${id}after']) {
      isTrue(!public.has(text), text);
    }
    for (final word in ['CMP', '2099', '000042', '000042after', 'Planted', 'Name', 'key', 'before']) {
      isTrue(!public.hasWord(word), word);
    }
    for (final text in ['project', 'title', 'inside', 'text1']) {
      isTrue(public.has(text) && public.hasWord(text), '$text stands next to it or below it');
    }
    isTrue(publicTexts(['Name $id', 'Name']).hasWord('Name'), 'the word stands in another public text too');
    final line = showPlaces([Place(const [Step.key(id)], PlaceKind.value, id, 1)], publicTexts([{id: id}])).single;
    equal(line, '(name that is not in our repo, 21 characters): '
        'server (text that is not in our repo, 21 characters), ours 1');
  });

  await test('PublicTexts: only a whole campaign ID hides a text', () {
    for (final text in ['CMP-', 'CMP-2099-01-02', 'CMP-2099-01-02-', 'CMP-2099-01-02-x', '2099-01-02-000042',
        'CMP-99-01-02-000042', 'CMP-2099-1-02-000042', 'CMP-2099-01-2-000042', 'CMP-2099-01-000042', 'CMP 2099']) {
      final public = publicTexts([text]);
      isTrue(public.has(text) && public.hasWord(text.contains('CMP') ? 'CMP' : '000042'), text);
    }
  });

  // ---- showAddress

  await test('showAddress: public keys and names', () {
    final public = publicTexts(['pages', 'complaintDetails', 'properties', 'contactNumber', 'pattern']);
    const address = [
      Step.key('pages'),
      Step.item(name: 'complaintDetails', server: 1, other: 1),
      Step.key('properties'),
      Step.item(name: 'contactNumber', other: 4),
      Step.key('pattern'),
    ];
    equal(showAddress(address, public), 'pages[complaintDetails].properties[contactNumber].pattern');
  });

  await test('showAddress: an item without a name has its position on the server, or else in ours', () {
    final public = publicTexts(['body', 'x']);
    equal(showAddress([const Step.key('body'), const Step.item(server: 3, other: 5)], public), 'body[3]');
    equal(showAddress([const Step.key('body'), const Step.item(server: 0)], public), 'body[0]');
    equal(showAddress([const Step.key('body'), const Step.item(other: 3)], public), 'body[ours 3]');
    equal(showAddress([const Step.item(server: 1), const Step.item(other: 2), const Step.key('x')], public),
        '[1][ours 2].x');
  });

  await test('showAddress: an item with a private or an empty name has its position too', () {
    final public = publicTexts(['body', 'Planted', '']);
    for (final name in ['Planted Person', '']) {
      equal(showAddress([const Step.key('body'), Step.item(name: name, server: 3, other: 5)], public), 'body[3]');
      equal(showAddress([const Step.key('body'), Step.item(name: name, other: 3)], public), 'body[ours 3]');
    }
  });

  await test('showAddress: a private key has only its length', () {
    final public = publicTexts(['body', 'x']);
    equal(showAddress([const Step.key('madeUpKey'), const Step.key('x')], public),
        '(name that is not in our repo, 9 characters).x');
    equal(showAddress([const Step.key('body'), const Step.item(server: 1), const Step.key('madeUpKey')], public),
        'body[1].(name that is not in our repo, 9 characters)');
    equal(showAddress([const Step.key('m')], public), '(name that is not in our repo, 1 character)');
    equal(showAddress([const Step.key('😀é')], public), '(name that is not in our repo, 2 characters)');
    equal(showAddress([const Step.key('x'), const Step.key('')], publicTexts(['x', ''])),
        'x.(name that is not in our repo, 0 characters)');
  });

  await test('showAddress: an empty address', () {
    equal(showAddress([], PublicTexts()), 'the whole screen');
  });

  await test('showAddress: a public name with a line break or many letters stays short and on one line', () {
    // Some of our items are named by a whole expression.
    final long = '{{fn:${'x' * 80}}}';
    final public = publicTexts(['a\nb\u2028c', long, 'k' * 60, 'k' * 61]);
    equal(showAddress([const Step.key('a\nb\u2028c'), const Step.item(name: 'a\nb\u2028c', server: 1)], public),
        r'a\u000ab\u2028c[a\u000ab\u2028c]');
    equal(showAddress([Step.item(name: long, server: 1)], public), '[{{fn:${'x' * 55}...]');
    equal(showAddress([Step.key('k' * 60), Step.key('k' * 61)], public), '${'k' * 60}.${'k' * 60}...');
  });

  const value = PlaceKind.value, added = PlaceKind.onlyOnServer, gone = PlaceKind.notOnServer, order = PlaceKind.order;
  const a = Step.key('a'), b = Step.key('b'), c = Step.key('c');

  // ---- showPlaces: one value

  /// What the line says about a server that has [server] and an app that has [ours], at the key "k".
  String line(Object? server, Object? ours, {List<Object?> public = const []}) {
    final lines = showPlaces([Place(const [Step.key('k')], value, server, ours)], publicTexts(['k', ...public]));
    equal(lines.length, 1, '$lines');
    isTrue(lines.single.startsWith('k: '), lines.single);
    return lines.single.substring(3);
  }

  await test('showPlaces: a public text as JSON, a private one as its length', () {
    equal(line('OLD', 'NEW', public: ['OLD', 'NEW']), 'server "OLD", ours "NEW"');
    equal(line('Planted Person', 'NEW', public: ['NEW', 'Planted']),
        'server (text that is not in our repo, 14 characters), ours "NEW"');
    equal(line('OLD', 'Planted Person', public: ['OLD']),
        'server "OLD", ours (text that is not in our repo, 14 characters)');
    equal(line('x', 1), 'server (text that is not in our repo, 1 character), ours 1');
    equal(line('😀é', 1), 'server (text that is not in our repo, 2 characters), ours 1');
  });

  await test('showPlaces: a text stays on one line, and what nobody can see is written out', () {
    equal(line('a\r\n- "b"\t\\', 1, public: ['a\r\n- "b"\t\\']), r'server "a\r\n- \"b\"\t\\", ours 1');
    equal(line('a\u2028b\u2029c\u0085d\u00a0e\ufeff', 1, public: ['a\u2028b\u2029c\u0085d\u00a0e\ufeff']),
        r'server "a\u2028b\u2029c\u0085d\u00a0e\ufeff", ours 1');
    equal(line('é ɗ 😀', 1, public: ['é ɗ 😀']), 'server "é ɗ 😀", ours 1');
  });

  await test('showPlaces: true, false, and numbers with up to 6 digits', () {
    equal(line(true, false), 'server true, ours false');
    equal(line(1, 1.0), 'server 1, ours 1.0');
    equal(line(123456, -123456), 'server 123456, ours -123456');
    equal(line(1234567, -1234567), 'server (a number with 7 digits), ours (a number with 7 digits)');
    equal(line(1234.56, 12345.67), 'server 1234.56, ours (a number with 7 digits)');
    equal(line(12345678901, 1700000000000), 'server (a number with 11 digits), ours (a number with 13 digits)');
    equal(line(123456.0, 1e21), 'server (a number with 7 digits), ours 1e+21');
  });

  await test('showPlaces: not there, and empty in four ways', () {
    equal(line(notThere, true), 'server not there, ours true');
    equal(line(true, notThere), 'server true, ours not there');
    for (final empty in <Object?>[null, '', [], {}]) {
      equal(line(empty, 5), 'server empty, ours 5');
      equal(line(5, empty), 'server 5, ours empty');
    }
  });

  await test('showPlaces: two values that are empty in another way can be told apart', () {
    equal(line(null, ''), 'server null, ours ""');
    equal(line([], {}), 'server [], ours {}');
  });

  await test('showPlaces: a list and a block with the number of their entries', () {
    equal(line([1], [1, 2, 3]), 'server a list with 1 item, ours a list with 3 items');
    equal(line({'a': 1}, {'a': 1, 'b': 2}), 'server a block with 1 entry, ours a block with 2 entries');
  });

  await test('showPlaces: a block has the first public text that tells what it is', () {
    final names = ['fieldName', 'page', 'name', 'key', 'code', 'actionType', 'format', 'label', 'heading'];
    final block = {for (final name in names.reversed) name: 'the $name', 'other': 'x'};
    for (var i = 0; i < names.length; i++) {
      equal(line(block, 1, public: ['x', for (final name in names.skip(i)) 'the $name']),
          'server a block with 10 entries, ${names[i]} "the ${names[i]}", ours 1');
    }
    equal(line(block, 1, public: ['x', ...names]), 'server a block with 10 entries, ours 1');
  });

  await test('showPlaces: what tells nothing about a block is not taken', () {
    equal(line({'fieldName': '', 'page': 5, 'name': ['a'], 'label': 'Save'}, 1, public: ['', '5', 'a', 'Save']),
        'server a block with 4 entries, label "Save", ours 1');
    equal(line({'label': 'x' * 61}, 1, public: ['x' * 61]),
        'server a block with 1 entry, label "${'x' * 60}...", ours 1');
  });

  // ---- showPlaces: long texts

  // 100 characters. The 15 before its end are fghijabcdefghij, the 15 at its start abcdefghijabcde.
  final long = 'abcdefghij' * 10;
  String both(String server, String ours) => line(server, ours, public: [server, ours]);

  await test('showPlaces: long texts that differ only at the end, at the start, or in the middle', () {
    equal(both('${long}1', '${long}22'), 'server "...fghijabcdefghij1", ours "...fghijabcdefghij22"');
    equal(both('1$long', '22$long'), 'server "1abcdefghijabcde...", ours "22abcdefghijabcde..."');
    equal(both('${long}1$long', '${long}22$long'),
        'server "...fghijabcdefghij1abcdefghijabcde...", ours "...fghijabcdefghij22abcdefghijabcde..."');
  });

  await test('showPlaces: a long text that has something more', () {
    equal(both(long, '${long}1'), 'server "...fghijabcdefghij", ours "...fghijabcdefghij1"');
    equal(both('1$long', long), 'server "1abcdefghijabcde...", ours "abcdefghijabcde..."');
    equal(both('$long$long', '${long}1$long'),
        'server "...fghijabcdefghijabcdefghijabcde...", ours "...fghijabcdefghij1abcdefghijabcde..."');
    // The same sign at both ends of the change must not count for the start and for the end.
    equal(both('x' * 70, 'x' * 75), 'server "...${'x' * 15}", ours "...${'x' * 20}"');
    equal(both('x' * 75, 'x' * 70), 'server "...${'x' * 20}", ours "...${'x' * 15}"');
  });

  await test('showPlaces: nothing is marked as left out if nothing is', () {
    final end = '0123456789' * 5;
    equal(both('${'a' * 15}1$end', '${'a' * 15}2$end'),
        'server "${'a' * 15}1012345678901234...", ours "${'a' * 15}2012345678901234..."');
    equal(both('${'a' * 16}1$end', '${'a' * 16}2$end'),
        'server "...${'a' * 15}1012345678901234...", ours "...${'a' * 15}2012345678901234..."');
    equal(both('${end}1${'a' * 15}', '${end}2${'a' * 15}'),
        'server "...5678901234567891${'a' * 15}", ours "...5678901234567892${'a' * 15}"');
    equal(both('${end}1${'a' * 16}', '${end}2${'a' * 16}'),
        'server "...5678901234567891${'a' * 15}...", ours "...5678901234567892${'a' * 15}..."');
  });

  await test('showPlaces: only texts with more than 60 characters are long', () {
    final start = 'x' * 59;
    equal(both('${start}1', '${start}2'), 'server "${start}1", ours "${start}2"');
    equal(both('${start}12', '${start}2'), 'server "...${'x' * 15}12", ours "...${'x' * 15}2"', 'the server is long');
    equal(both('${start}1', '${start}22'), 'server "...${'x' * 15}1", ours "...${'x' * 15}22"', 'ours is long');
  });

  await test('showPlaces: a piece has at most 100 characters', () {
    equal(both('1' * 100, '2' * 101), 'server "${'1' * 100}", ours "${'2' * 100}..."');
    equal(both('1' * 101, '2' * 100), 'server "${'1' * 100}...", ours "${'2' * 100}"');
    equal(both('$long${'1' * 200}', '${long}2'),
        'server "...fghijabcdefghij${'1' * 85}...", ours "...fghijabcdefghij2"');
  });

  await test('showPlaces: a long text next to something else is cut to 60', () {
    final sixty = 'x' * 60;
    for (final (other, shown) in [(notThere, 'not there'), (5, '5'), ('', 'empty'), ([1], 'a list with 1 item')]) {
      equal(line('${sixty}y', other, public: ['${sixty}y', '']), 'server "$sixty...", ours $shown');
      equal(line(other, '${sixty}y', public: ['${sixty}y', '']), 'server $shown, ours "$sixty..."');
      equal(line(sixty, other, public: [sixty, '']), 'server "$sixty", ours $shown');
    }
  });

  await test('showPlaces: a private text next to a long public one says nothing about where they differ', () {
    // The two start and end in the same way. That must not be seen.
    equal(line('$long Planted Person $long', '$long $long', public: ['$long $long']),
        'server (text that is not in our repo, 216 characters), ours "${long.substring(0, 60)}..."');
    equal(line('$long $long', '$long Planted Person $long', public: ['$long $long']),
        'server "${long.substring(0, 60)}...", ours (text that is not in our repo, 216 characters)');
  });

  await test('showPlaces: an emoji is never cut into halves', () {
    // Each text once more with one sign in front, so that each cut meets the first and the second half.
    for (final front in ['', 'x']) {
      final smiles = '$front${'😀' * 120}';
      for (final text in [
        both('${smiles}1', '${smiles}2'),
        both('1$smiles', '2$smiles'),
        both('${smiles}1$smiles', '${smiles}2$smiles'),
        both('a$smiles', 'b'),
        line(smiles, 5, public: [smiles]),
        line({'label': smiles}, 5, public: [smiles]),
      ]) {
        isTrue(text.contains('😀...') || text.contains('...😀'), 'cut next to an emoji: $text');
        isTrue(!text.contains(r'\ud'), 'no half in: $text');
      }
    }
    equal(line('😀' * 60, 5, public: ['😀' * 60]), 'server "${'😀' * 60}", ours 5', '60 characters, 120 units');
    // Two emoji that have their first half in common differ as a whole.
    equal(both('$long😀', '$long😁'), 'server "...fghijabcdefghij😀", ours "...fghijabcdefghij😁"');
    // And two that have the second half in common: U+1F600 and U+1FA00.
    equal(both('😀$long', '🨀$long'), 'server "😀abcdefghijabcde...", ours "🨀abcdefghijabcde..."');
  });

  // ---- showPlaces: all lines

  final some = publicTexts(['a', 'b', 'c', 'body', 'label', 'x', 'y']);
  Place at(List<Step> address, Object? server, Object? ours, [PlaceKind kind = value]) =>
      Place(address, kind, server, ours);

  await test('showPlaces: no places, no lines', () {
    equal(showPlaces([], some), <String>[]);
  });

  await test('showPlaces: each kind of place, with its address', () {
    equal(
      showPlaces([
        at([a, const Step.item(server: 2, other: 1), b], 'x', 'y'),
        at([a, const Step.item(server: 3)], {'label': 'x'}, notThere, added),
        at([a, const Step.item(name: 'c', other: 4)], notThere, {'label': 'y'}, gone),
        at([a], ['x', 'y'], ['y', 'x'], order),
        at([], 'x', 'y'),
      ], some),
      [
        'a[2].b: server "x", ours "y"',
        'a[3]: server a block with 1 entry, label "x", ours not there',
        'a[c]: server not there, ours a block with 1 entry, label "y"',
        'a: another order',
        'the whole screen: server "x", ours "y"',
      ],
    );
  });

  await test('showPlaces: the same change in more places is one line, where the first one is', () {
    Step item(int at) => Step.item(server: at, other: at);
    equal(
      showPlaces([
        at([item(0), b], 1, 2),
        at([item(0), c], 1, 2),
        at([item(1), b], 1, 2),
        at([item(2), a, b], 1, 2),
        at([item(3), c], 1, 2),
        at([b], 1, 2),
      ], some),
      ['[0].b: server 1, ours 2. Same in 3 more places', '[0].c: server 1, ours 2. Same in 1 more place'],
    );
  });

  await test('showPlaces: another key or another value is another change', () {
    equal(
      showPlaces([
        at([a, b], 1, 2),
        at([a, c], 1, 2),
        at([c, b], 1, 3),
        at([a, a, b], 0, 2),
        at([c, c, b], 1.0, 2),
        at([const Step.item(server: 0, other: 0)], 1, 2),
        at([], 1, 2),
      ], some).length,
      7,
    );
  });

  await test('showPlaces: the same value with its keys in another order is the same change', () {
    equal(
      showPlaces([at([a, b], {'x': 1, 'y': 2}, 5), at([c, b], {'y': 2, 'x': 1}, 5)], some),
      ['a.b: server a block with 2 entries, ours 5. Same in 1 more place'],
    );
  });

  await test('showPlaces: the same item in more places is one line, whatever its position and name', () {
    equal(
      showPlaces([
        at([a, const Step.item(name: 'c', server: 3)], {'label': 'x'}, notThere, added),
        at([a, const Step.item(name: 'x', server: 7)], {'label': 'x'}, notThere, added),
        at([b, const Step.item(server: 1)], {'label': 'x'}, notThere, added),
        at([b, const Step.item(other: 1)], notThere, {'label': 'x'}, gone),
      ], some),
      [
        'a[c]: server a block with 1 entry, label "x", ours not there. Same in 2 more places',
        'b[ours 1]: server not there, ours a block with 1 entry, label "x"',
      ],
    );
  });

  await test('showPlaces: another order is never put together', () {
    equal(
      showPlaces([at([a, c], [1, 2], [2, 1], order), at([b, c], [1, 2], [2, 1], order)], some),
      ['a.c: another order', 'b.c: another order'],
    );
  });

  await test('showPlaces: at most 10 lines, then the number of places that are not shown', () {
    List<Place> different(int number) => [for (var i = 0; i < number; i++) at([a], i, 'x')];
    final lines = [for (var i = 0; i < 10; i++) 'a: server $i, ours "x"'];
    equal(showPlaces(different(9), some), lines.take(9).toList());
    equal(showPlaces(different(10), some), lines);
    equal(showPlaces(different(11), some), [...lines, 'and 1 more']);
    equal(showPlaces(different(12), some), [...lines, 'and 2 more']);
  });

  await test('showPlaces: "more" counts places, not lines, and not those of a line that is shown', () {
    final places = [
      at([a, a], 1, 'x'), at([a, a], 2, 'x'), at([a, a], 3, 'x'), at([b, a], 3, 'x'), //
      at([c, a], 3, 'x'), at([b, a], 1, 'x'), at([a, a], 4, 'x'),
    ];
    equal(showPlaces(places, some, limit: 2), [
      'a.a: server 1, ours "x". Same in 1 more place',
      'a.a: server 2, ours "x"',
      'and 4 more',
    ]);
    equal(showPlaces(places, some, limit: 4).length, 4);
  });

  await test('showPlaces: a place that is empty on one side and not there on the other is not shown by itself', () {
    for (final empty in <Object?>[null, '', [], {}]) {
      equal(showPlaces([at([a], empty, notThere, added)], some),
          ['1 place is empty on one side and not there on the other: a']);
      equal(showPlaces([at([a], notThere, empty, gone)], some),
          ['1 place is empty on one side and not there on the other: a']);
    }
    for (final full in <Object?>[0, false, ' ', [null], {'a': null}]) {
      equal(showPlaces([at([a], full, notThere, added)], some).single.split(':').first, 'a', '$full');
    }
  });

  await test('showPlaces: the line about empty places is the last one, outside of the limit', () {
    equal(
      showPlaces([
        at([a], '', notThere, added),
        at([b], 1, 2),
        at([c], notThere, null, gone),
        at([b], 3, 4),
        at([b], 5, 6),
        at([a], [], notThere, added),
      ], some, limit: 1),
      [
        'b: server 1, ours 2',
        'and 2 more',
        '3 places are empty on one side and not there on the other, the first: a',
      ],
    );
  });
  await test('showPlaces: the line about empty places keeps to the rules for an address', () {
    const deep = [Step.key('a'), Step.item(name: 'Planted Person', server: 3), Step.key('Planted')];
    const shown = 'a[3].(name that is not in our repo, 7 characters)';
    equal(showPlaces([at(deep, '', notThere, added)], some),
        ['1 place is empty on one side and not there on the other: $shown']);
    equal(showPlaces([at(deep, '', notThere, added), at([a], '', notThere, added)], some),
        ['2 places are empty on one side and not there on the other, the first: $shown']);
  });

  await test('showPlaces and showAddress: no planted private text is in the lines', () {
    const planted = [
      'Quagmire Zebulon', '00012345678', 'zebulon@quagmire.example', 'https://quagmire.example/zebulon?id=0001', //
      'CMP-QUAGMIRE-00012345678', 'quagmire', 'line one\nquagmire',
    ];
    final note = 'Ask the head of the household for consent before you go on with the registration of a new member.';
    // Ours, and on the server the same with each private text at each kind of place.
    final ours = {
      'body': [
        {'label': 'Save', 'note': note, 'phone': 1},
        {'label': 'Back', 'note': note, 'phone': 1},
      ],
      'pages': [
        {'page': 'details', 'note': note},
        {'page': 'summary', 'note': note},
      ],
    };
    final public = publicTexts([ours]);
    for (final text in planted) {
      final server = {
        text: {'label': text},
        'body': [
          {'label': text, 'note': '$note $text', 'phone': 12345678901},
          {'label': 'Back', 'note': text, 'phone': text, text: 1},
          {'label': 'Save', 'heading': text, 'fieldName': text},
          {'fieldName': text, 'label': 'Save'},
          text,
        ],
        'pages': [
          {'page': text, 'note': note},
          {'page': 'details', 'note': '$text $note', 'body': [text]},
          {'page': 'summary', 'note': '${note.substring(0, 50)}$text${note.substring(50)}', 'body': {text: text}},
        ],
      };
      for (final places in [placesOf(server, ours), placesOf(server, notThere), placesOf(text, note)]) {
        isTrue(places.isNotEmpty, 'there is something to show');
        final lines = showPlaces(places, public, limit: 1000).join('\n').toLowerCase();
        for (final word in ['quagmire', 'zebulon', '0001234', '1234567', 'http', '@', 'cmp', 'line one']) {
          isTrue(!lines.contains(word), '"$word" is in:\n$lines');
        }
      }
    }
  });

  await finish();
}
