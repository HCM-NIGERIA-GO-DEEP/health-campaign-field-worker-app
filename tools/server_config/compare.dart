// @dart=3.0
/// Reads a saved answer of the server, takes it apart, compares two parts, and
/// says which texts may be shown. No git, and no files.
library compare;

import 'dart:convert';
import 'dart:math';

/// The check cannot go on: exit code 2. [message] never holds text from the
/// server, and no name of a file or folder.
class Stop implements Exception {
  const Stop(this.message);
  final String message;
  @override
  String toString() => message;
}

/// "This side does not have it." JSON `null` is a value, and not the same.
const Object notThere = _NotThere();

class _NotThere {
  const _NotThere();
  @override
  String toString() => '(not there)';
}

/// JSON from the bytes of a file. [what] is a fixed word for the messages.
Object? readJson(List<int> bytes, String what) {
  final text = _decode(bytes);
  if (text == null) throw Stop('$what is not UTF-8 text');
  final start = text.trimLeft();
  if (start.isEmpty) throw Stop('$what is empty');
  if (start.startsWith('<')) throw Stop('$what is a web page, not JSON');
  try {
    return jsonDecode(text);
  } on FormatException catch (error) {
    // Only the line. The message of Dart holds the text around the fault.
    final line = '\n'.allMatches(text.substring(0, error.offset!)).length + 1;
    throw Stop('$what is not valid JSON, line $line');
  }
}

/// UTF-8, or UTF-16 with a mark: PowerShell 5 writes that with `>`. Null: these bytes are not text.
String? _decode(List<int> bytes) {
  final mark = bytes.length < 2 ? 0 : bytes[0] << 8 | bytes[1];
  if (mark == 0xFFFE || mark == 0xFEFF) {
    if (bytes.length.isOdd) return null;
    final low = mark == 0xFFFE ? 0 : 1;
    return String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2) bytes[i + low] | bytes[i + 1 - low] << 8,
    ]);
  }
  try {
    return utf8.decode(bytes); // It also takes the mark away.
  } on FormatException {
    return null;
  }
}

/// One text for the same data, whatever the order of its keys. 1 and 1.0 differ.
String sameText(Object? value) {
  final out = StringBuffer();
  _writeSame(value, out);
  return '$out';
}

void _writeSame(Object? value, StringBuffer out) {
  if (value is Map) {
    out.write('{');
    for (final key in _sorted(value.keys)) {
      _writeSame(key, out);
      _writeSame(value[key], out);
      out.write(',');
    }
    out.write('}');
  } else if (value is List) {
    out.write('[');
    for (final item in value) {
      _writeSame(item, out);
      out.write(',');
    }
    out.write(']');
  } else if (value is String) {
    // The length in front says where a text ends, whatever is in it. Faster than JSON with its quotes.
    out
      ..write(value.length)
      ..write('"')
      ..write(value);
  } else if (value == null || value is num || value is bool || identical(value, notThere)) {
    out.write(value);
  } else {
    throw ArgumentError('not a value of JSON: ${value.runtimeType}');
  }
}

List<String> _sorted(Iterable<Object?> keys) => [for (final key in keys) key as String]..sort();

/// What a phone reads of one module. Each part is compared by itself.
class Parts {
  const Parts(this.byName, this.doubleNames);

  /// Name of the screen, or of a special part, and its value.
  final Map<String, Object?> byName;

  /// Names that more than one screen has. The app keeps the last one.
  final List<String> doubleNames;
}

/// Names of the special parts.
const initialPagePart = 'initialPage', firstScreenPart = 'first screen', disabledPart = 'disabled';

Parts partsOf(String module, Object? config) {
  final byName = <String, Object?>{};
  final doubleNames = <String>{};
  void add(String name, Object? value) {
    if (byName.containsKey(name)) doubleNames.add(name);
    byName[name] = value;
  }

  if (config is Map) {
    final flows = config['flows'];
    final screens = flows is List ? flows : const <Object?>[];
    if (module == 'PERMISSIONHANDLER') {
      if (screens.isNotEmpty) add(firstScreenPart, _asRead(screens.first));
      if (config['disabled'] == true) add(disabledPart, true);
    } else {
      for (final screen in screens) {
        if (screen is! Map) continue;
        final name = screen['name'] ?? screen['pageName']; // The same as in the app, FlowRegistry.setConfig.
        if (name != null) add('$name', _asRead(screen));
      }
      if (config.containsKey('initialPage')) add(initialPagePart, config['initialPage']);
    }
  }
  return Parts(byName, doubleNames.toList());
}

/// The screen without the options that a phone replaces: `enums` of a form field that names `module.master`.
Object? _asRead(Object? screen) {
  if (screen is! Map || screen['screenType'] != 'FORM') return screen;
  return _withItems(screen, 'pages', (page) {
    return _withItems(page, 'properties', (field) {
      if (field is! Map) return field;
      final code = '${field['schemaCode']}'.split('.');
      return code.length == 2 && code.first.isNotEmpty ? ({...field}..remove('enums')) : field;
    });
  });
}

/// A copy of [map] with [change] done to each item of the list [key]. Another shape stays as it is.
Object? _withItems(Object? map, String key, Object? Function(Object?) change) {
  if (map is! Map) return map;
  final list = map[key];
  if (list is! List) return map;
  return {...map, key: [for (final item in list) change(item)]};
}

/// One record of the server.
class ServerRecord {
  const ServerRecord({
    required this.module,
    required this.project,
    required this.tenant,
    required this.isActive,
    required this.isSelected,
    required this.changed,
    required this.data,
  });
  final String module;

  /// Private: campaign ID and tenant. Never in the report.
  final String project, tenant;
  final bool isActive, isSelected;

  /// Milliseconds since 1970, or null.
  final int? changed;
  final Map<String, Object?> data;

  /// A phone uses it.
  bool get counts => isActive && isSelected;
}

const _schema = 'HCM-ADMIN-CONSOLE.FormConfig';

/// PowerShell's ConvertTo-Json writes 2 levels, or as many as its -Depth says. A deeper object becomes a text like
/// `@{name=x}`, or the name of its type. Compared as if it were real, it looks like many changes on the server.
/// No version of our config has such a text.
bool _isCut(Object? value) => switch (value) {
      String() => value.startsWith('@{') ||
          value.startsWith('System.Object[]') ||
          value.startsWith('System.Collections.') ||
          value.startsWith('System.Management.Automation.'),
      List() => value.any(_isCut),
      Map() => value.values.any(_isCut),
      _ => false,
    };

List<ServerRecord> readRecords(Object? answer) {
  if (_isCut(answer)) {
    throw const Stop('PowerShell cut this file: its deeper parts are missing. '
        'Save the answer again with the curl command in docs/release/SETUP.md');
  }
  final list = answer is Map ? answer['mdms'] : answer;
  final records = <ServerRecord>[];
  for (final item in list is List ? list : const <Object?>[]) {
    final data = item is Map ? item['data'] : null;
    if (item is! Map || data is! Map<String, Object?>) continue;
    final schema = item['schemaCode'];
    if (schema is String && schema != _schema) continue;

    // The server makes it from the name and the project: REGISTRATION.<campaign ID>.
    final id = _text(item['uniqueIdentifier']) ?? '';
    final dot = id.indexOf('.');
    final audit = item['auditDetails'];
    final changed = audit is Map ? audit['lastModifiedTime'] : null;
    records.add(ServerRecord(
      module: _text(data['name']) ?? (dot < 0 ? id : id.substring(0, dot)),
      project: _text(data['project']) ?? (dot < 0 ? '' : id.substring(dot + 1)),
      tenant: _text(item['tenantId']) ?? '',
      isActive: item['isActive'] != false,
      isSelected: data['isSelected'] == true,
      changed: changed is int ? changed : null,
      data: data,
    ));
  }
  if (records.isEmpty && answer is Map && answer['Errors'] is List && (answer['Errors'] as List).isNotEmpty) {
    // Not the text of the error: it can hold private values.
    throw const Stop('The server answered with an error, not with records. Is the token still valid?');
  }
  if (records.isEmpty) {
    throw const Stop('The file has no config records. Save the whole answer of the search for $_schema');
  }
  return records;
}

/// Null: not a text, or an empty one.
String? _text(Object? value) => value is String && value.isNotEmpty ? value : null;

enum PlaceKind { value, onlyOnServer, notOnServer, order }

/// One step of an address: a key of an object, or an item of a list.
class Step {
  const Step.key(String this.key)
      : name = null,
        server = null,
        other = null;
  const Step.item({this.name, this.server, this.other}) : key = null;

  final String? key;

  /// What names the item: its `fieldName`, `page`, `name`, `key` or `code`.
  /// Null: the list is not paired by a name.
  final String? name;

  /// Position in the list of the server, from 0. Null: it is not there.
  final int? server;

  /// Position in the other list, from 0. Null: it is not there.
  final int? other;
}

/// One difference. [server] or [other] is [notThere] if that side does not have it.
/// For [PlaceKind.order] both are the whole lists.
class Place {
  const Place(this.address, this.kind, this.server, this.other);
  final List<Step> address;
  final PlaceKind kind;
  final Object? server, other;
}

/// Every difference, one place each. Maps by their keys, lists by [_partners].
List<Place> placesOf(Object? server, Object? other) {
  final places = <Place>[];
  _addPlaces(places, const [], server, other);
  return places;
}

void _addPlaces(List<Place> places, List<Step> address, Object? server, Object? other) {
  void inside(Step step, Object? server, Object? other) => _addPlaces(places, [...address, step], server, other);

  if (identical(server, notThere) || identical(other, notThere)) {
    if (identical(server, other)) return;
    final kind = identical(other, notThere) ? PlaceKind.onlyOnServer : PlaceKind.notOnServer;
    places.add(Place(address, kind, server, other));
  } else if (server is Map && other is Map) {
    for (final key in _sorted({...server.keys, ...other.keys})) {
      inside(
        Step.key(key),
        server.containsKey(key) ? server[key] : notThere,
        other.containsKey(key) ? other[key] : notThere,
      );
    }
  } else if (server is List && other is List) {
    final nameKey = _nameKey(server, other);
    String? name(Object? item) => nameKey == null ? null : (item as Map)[nameKey] as String;
    final partners = _partners(server, other, nameKey);
    final paired = partners.whereType<int>().toSet(); // In the order of the server's list.
    if (!_isRising(paired)) places.add(Place(address, PlaceKind.order, server, other));
    for (var i = 0; i < server.length; i++) {
      final at = partners[i];
      inside(Step.item(name: name(server[i]), server: i, other: at), server[i], at == null ? notThere : other[at]);
    }
    for (var i = 0; i < other.length; i++) {
      if (!paired.contains(i)) inside(Step.item(name: name(other[i]), other: i), notThere, other[i]);
    }
  } else if (sameText(server) != sameText(other)) {
    places.add(Place(address, PlaceKind.value, server, other));
  }
}

bool _isRising(Iterable<int> numbers) {
  var last = -1;
  for (final number in numbers) {
    if (number < last) return false;
    last = number;
  }
  return true;
}

/// What can name an item, the best one first.
const _nameKeys = ['fieldName', 'page', 'name', 'key', 'code'];

/// The first of [_nameKeys] that gives each item of both lists a name of its own.
String? _nameKey(List<Object?> server, List<Object?> other) {
  bool namesAll(List<Object?> list, String key) {
    final seen = <Object?>{};
    return list.every((item) => item is Map && item[key] is String && seen.add(item[key]));
  }

  for (final key in _nameKeys) {
    if (namesAll(server, key) && namesAll(other, key)) return key;
  }
  return null;
}

/// For each item of [server] the position of its pair in [other], or null.
///
/// Without a [nameKey]: equal items first, then those that have the most in common. The position says nothing:
/// a new card in front of a changed one would get its place, and then both look wrong.
List<int?> _partners(List<Object?> server, List<Object?> other, String? nameKey) {
  Object? same(Object? item) => nameKey == null ? sameText(item) : (item as Map)[nameKey];
  final free = <Object?, List<int>>{};
  // From the end, so that the last one of each list is the first free item.
  for (var i = other.length - 1; i >= 0; i--) {
    (free[same(other[i])] ??= []).add(i);
  }
  final partners = <int?>[];
  for (final item in server) {
    final at = free[same(item)];
    partners.add(at == null || at.isEmpty ? null : at.removeLast());
  }
  if (nameKey != null) return partners;

  final ours = {for (final at in free.values.expand((at) => at)) at: _Values(other[at])};
  final alike = <(int, int, int)>[];
  for (var i = 0; i < server.length; i++) {
    if (partners[i] != null) continue;
    final values = _Values(server[i]);
    ours.forEach((at, others) {
      final common = values.inCommon(others);
      if (common * 2 >= min(values.number, others.number)) alike.add((common, i, at));
    });
  }
  alike.sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : (a.$2 != b.$2 ? a.$2 - b.$2 : a.$3 - b.$3));
  for (final (_, i, at) in alike) {
    if (partners[i] == null && ours.remove(at) != null) partners[i] = at;
  }
  return partners;
}

/// All values in an item, at every level: how often each one is there, together with the nearest key above it.
class _Values {
  _Values(Object? item) {
    _add(null, item);
  }
  final _counts = <String, int>{};
  int number = 0;

  void _add(String? key, Object? value) {
    if (value is Map && value.isNotEmpty) {
      value.forEach((key, value) => _add(key as String, value));
    } else if (value is List && value.isNotEmpty) {
      for (final item in value) {
        _add(key, item);
      }
    } else {
      _counts.update(sameText([key, value]), (count) => count + 1, ifAbsent: () => 1);
      number++;
    }
  }

  int inCommon(_Values other) =>
      _counts.entries.fold(0, (sum, entry) => sum + min(entry.value, other._counts[entry.key] ?? 0));
}

/// The places of [toOurs] at which the server is not as in the version either: these are changes of its own.
///
/// [versionToOurs] is that version compared with ours too, so ours is the other side both times.
List<Place> ownPlaces(List<Place> toOurs, List<Place> versionToOurs) {
  final left = [...versionToOurs];
  final own = <Place>[];
  for (final place in toOurs) {
    final at = left.indexWhere((version) => _isAsIn(version, place));
    if (at < 0) {
      own.add(place);
    } else if (place.kind == PlaceKind.onlyOnServer) {
      left.removeAt(at); // One card of the version explains one card: the server can have it twice.
    }
  }
  return own;
}

bool _isAsIn(Place version, Place server) {
  final a = version.address, b = server.address;
  // Not "the version does not have the block around it": the server has this block, so a missing part was removed there.
  if (version.kind != server.kind || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    // An item is known by its position in ours. The name can be another one, and a new item has no position.
    if (a[i].key != b[i].key || a[i].other != b[i].other) return false;
  }
  return switch (server.kind) {
    PlaceKind.value || PlaceKind.onlyOnServer => sameText(version.server) == sameText(server.server),
    PlaceKind.notOnServer => true,
    PlaceKind.order => _isOrderAsIn(version, server),
  };
}

/// Two items that the version has too: in its order. Otherwise in the order of ours, because the version cannot
/// explain where the server has an item that the version does not have.
bool _isOrderAsIn(Place version, Place server) {
  final old = _positions(version), now = _positions(server);
  for (var i = 0; i < now.length; i++) {
    for (var j = i + 1; j < now.length; j++) {
      final a = old.indexOf(now[i]), b = old.indexOf(now[j]);
      if (a < 0 || b < 0 ? now[i] > now[j] : a > b) return false;
    }
  }
  return true;
}

/// The positions in our list, in the order of the other copy.
List<int> _positions(Place order) {
  final list = order.server as List<Object?>, ours = order.other as List<Object?>;
  return _partners(list, ours, _nameKey(list, ours)).whereType<int>().toList();
}

/// A campaign ID. Never public, although old versions of our config have some.
final campaignId = RegExp(r'CMP-\d{4}-\d{2}-\d{2}-\d+');

/// The texts of our public config repo. Text of the server is shown only if it is one of them.
class PublicTexts {
  final _texts = <String>{}, _words = <String>{};

  /// Letters of all languages: "Zo" is not a word of "Zoë".
  static final _word = RegExp(r'[\p{L}\p{M}\p{N}_]+', unicode: true);

  /// Every key and every text in [json], but none with a campaign ID in it.
  void add(Object? json) {
    if (json is Map) {
      json.forEach((key, value) {
        add(key);
        add(value);
      });
    } else if (json is List) {
      json.forEach(add);
    } else if (json is String && !campaignId.hasMatch(json) && _texts.add(json)) {
      _words.addAll(_word.allMatches(json).map((match) => match[0]!));
    }
  }

  /// Exactly this text is public.
  bool has(String text) => _texts.contains(text);

  /// This word (letters, digits, _) stands in a public text, for example `fn:<word>(`.
  bool hasWord(String word) => _words.contains(word);
}

/// Where a place is, for example `pages[complaintDetails].properties[contactNumber].pattern`.
String showAddress(List<Step> address, PublicTexts public) {
  if (address.isEmpty) return 'the whole screen';
  final out = StringBuffer();
  for (final step in address) {
    final key = step.key;
    final shown = _publicText(key ?? step.name, public);
    if (key != null) {
      if (out.isNotEmpty) out.write('.');
      out.write(shown == null ? '(name that is not in our repo, ${_characters(key)})' : _visible(_cut(shown)));
    } else if (shown != null) {
      out.write('[${_visible(_cut(shown))}]');
    } else {
      out.write(step.server == null ? '[ours ${step.other}]' : '[${step.server}]');
    }
  }
  return '$out';
}

/// The only way for a text of the server into a line. Null: it is private, or empty, or not a text.
String? _publicText(Object? value, PublicTexts public) =>
    value is String && value.isNotEmpty && public.has(value) ? value : null;

/// A text with more characters is not shown as a whole.
const _long = 60;

/// Counts characters, not units of UTF-16: an emoji has two of them, and half of it is no text.
String _cut(String text) =>
    text.runes.length > _long ? '${String.fromCharCodes(text.runes.take(_long))}...' : text;

String _characters(String text) => _count(text.runes.length, 'character');

String _count(int number, String one, [String? many]) => '$number ${number == 1 ? one : many ?? '${one}s'}';

final _unseen = RegExp(r'[\u0000-\u001f\u007f-\u00a0\u00ad\u2000-\u200f\u2028-\u202f\u205f-\u206f\ufeff]');

/// Signs that nobody sees, written as \u....: some of them end a line, and two texts can differ only in them.
String _visible(String text) => text.replaceAllMapped(
    _unseen, (sign) => '\\u${sign[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}');

/// One line for each change, without a dash in front.
List<String> showPlaces(List<Place> places, PublicTexts public, {int limit = 10}) {
  final changes = <Object, List<Place>>{};
  final empty = <Place>[];
  for (final place in places) {
    final server = place.server, ours = place.other;
    if (_isEmpty(server) && identical(ours, notThere) || identical(server, notThere) && _isEmpty(ours)) {
      empty.add(place);
      continue;
    }
    // The same last key, or an item, and the same on both sides: that is also the same kind of place. Of an
    // item neither the position nor the name counts. Another order is a change of its own each time.
    final last = place.address.isEmpty ? null : place.address.last;
    final change =
        place.kind == PlaceKind.order ? place : (last == null, last?.key, sameText(server), sameText(ours));
    (changes[change] ??= []).add(place);
  }
  final shown = changes.values.take(limit);
  final more = places.length - empty.length - shown.fold(0, (sum, same) => sum + same.length);
  return [
    for (final same in shown) _showChange(same, public),
    if (more > 0) 'and $more more',
    if (empty.isNotEmpty)
      '${_count(empty.length, 'place is', 'places are')} empty on one side and not there on the other'
          '${empty.length == 1 ? '' : ', the first'}: ${showAddress(empty.first.address, public)}',
  ];
}

String _showChange(List<Place> same, PublicTexts public) {
  final place = same.first;
  final address = showAddress(place.address, public);
  if (place.kind == PlaceKind.order) return '$address: another order';
  final (server, ours) = _showSides(place.server, place.other, public);
  final more = same.length == 1 ? '' : '. Same in ${_count(same.length - 1, 'more place')}';
  return '$address: server $server, ours $ours$more';
}

(String, String) _showSides(Object? server, Object? ours, PublicTexts public) {
  // null and "" are both empty, but "server empty, ours empty" would say nothing.
  if (_isEmpty(server) && _isEmpty(ours)) return (jsonEncode(server), jsonEncode(ours));
  final a = _publicText(server, public)?.runes.toList(), b = _publicText(ours, public)?.runes.toList();
  if (a != null && b != null && max(a.length, b.length) > _long) return _showDifference(a, b);
  return (_showValue(server, public), _showValue(ours, public));
}

/// The part in which two long texts differ. Only for two public texts: where a private text differs from a
/// public one is private too.
(String, String) _showDifference(List<int> a, List<int> b) {
  final shorter = min(a.length, b.length);
  var start = 0, end = 0;
  while (start < shorter && a[start] == b[start]) {
    start++;
  }
  while (end < shorter - start && a[a.length - 1 - end] == b[b.length - 1 - end]) {
    end++;
  }
  String part(List<int> text) {
    final from = max(0, start - 15);
    final to = min(min(text.length, text.length - end + 15), from + 100);
    final piece = String.fromCharCodes(text.sublist(from, to));
    return _quoted('${from > 0 ? '...' : ''}$piece${to < text.length ? '...' : ''}');
  }

  return (part(a), part(b));
}

/// What can tell a reader which block it is, the best one first.
const _tellingKeys = [..._nameKeys, 'actionType', 'format', 'label', 'heading'];

String _showValue(Object? value, PublicTexts public) {
  if (identical(value, notThere)) return 'not there';
  if (_isEmpty(value)) return 'empty';
  if (value is String) {
    final shown = _publicText(value, public);
    return shown == null ? '(text that is not in our repo, ${_characters(value)})' : _quoted(_cut(shown));
  }
  if (value is num) {
    final digits = RegExp('[0-9]').allMatches('$value').length;
    return digits > 6 ? '(a number with $digits digits)' : '$value';
  }
  if (value is List) return 'a list with ${_count(value.length, 'item')}';
  if (value is Map) {
    final block = 'a block with ${_count(value.length, 'entry', 'entries')}';
    for (final key in _tellingKeys) {
      final text = _publicText(value[key], public);
      if (text != null) return '$block, $key ${_quoted(_cut(text))}';
    }
    return block;
  }
  return '$value';
}

bool _isEmpty(Object? value) =>
    value == null || value == '' || value is List && value.isEmpty || value is Map && value.isEmpty;

String _quoted(String text) => _visible(jsonEncode(text));
