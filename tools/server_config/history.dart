// @dart=3.0
/// All versions of our config in git, and the group of each part of the server's copy.
library history;

import 'compare.dart';
import 'git_read.dart';

class Commit {
  const Commit({required this.id, required this.time, required this.date, required this.parents, required this.title});

  /// One line of `git log` with [_format]. The first four tabs divide it. A title can hold more of them.
  factory Commit.fromLog(String line) {
    final parts = line.split('\t');
    if (parts.length < 5) throw const FormatException('git log gave a line that is not a commit');
    return Commit(
      id: parts[0],
      time: int.parse(parts[1]),
      date: parts[2],
      parents: parts[3].isEmpty ? const [] : parts[3].split(' '),
      title: parts.skip(4).join('\t'),
    );
  }
  static const _format = '--format=%H%x09%ct%x09%cs%x09%P%x09%s';

  final String id;

  /// Seconds since 1970, and the day, such as 2026-10-02. Both of the committer.
  final int time;
  final String date;
  final List<String> parents;
  final String title;
  String get short => id.substring(0, 7);

  // Two commands can give the same commit.
  @override
  bool operator ==(Object other) => other is Commit && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

int _newestFirst(Commit a, Commit b) => a.time == b.time ? a.id.compareTo(b.id) : b.time - a.time;
int _oldestFirst(Commit a, Commit b) => a.time == b.time ? a.id.compareTo(b.id) : a.time - b.time;

/// [equal]: no part of the report. [missing]: part 1. [onlyServer]: part 2. [elsewhere]: part 3.
enum Group { equal, missing, elsewhere, onlyServer }

/// What the check found out about one screen, or one special part, of a module.
class PartResult {
  const PartResult({
    required this.module,
    required this.name,
    required this.group,
    this.version,
    this.partly = false,
    this.newer = false,
    this.missing = const [],
    this.places = const [],
    this.count = 0,
  });
  final String module, name;
  final Group group;

  /// The version that the server's part is equal or closest to. Null: our config.
  final Commit? version;

  /// The server's part is a mix of [version] and our config.
  final bool partly;

  /// Only [Group.elsewhere]: the pin is an ancestor of [version].
  final bool newer;

  /// Our commits that the server does not have, newest first.
  final List<Commit> missing;

  /// [partly]: places that differ from our config. [Group.onlyServer]: places of the server's own. Otherwise none, but
  /// if one side does not have the part at all, this one place.
  final List<Place> places;

  /// Number of places that differ from our config.
  final int count;
}

/// Gets the branches of [repo] into `refs/server-config/`. False: it did not work.
///
/// It changes nothing else in the clone, and it asks nobody for a password. A server that sends nothing for 30 seconds
/// does not stop the check for longer.
Future<bool> fetchBranches(Git git, String repo) async {
  try {
    await git.bytes([
      ...['-c', 'credential.helper=', '-c', 'http.lowSpeedLimit=1000', '-c', 'http.lowSpeedTime=30'],
      // A rule of the developer can send all of github.com elsewhere. The longest rule wins: the whole address.
      ...['-c', 'url.$repo.insteadOf=$repo'],
      ...['fetch', '-q', '--prune', '--refmap=', '--no-tags', '--no-write-fetch-head', '--no-auto-maintenance'],
      ...['--', repo, '+refs/heads/*:refs/server-config/*'],
    ]);
    return true;
  } on GitError {
    return false;
  }
}

/// One value that a part had in some version. Of each file, the same data is one object: compare with `==`.
class _Value {
  _Value(this.data);
  final Object? data;
}

/// One value of a part, for a server that has none of them: the commit that stands for it, the number of places at
/// which the server is not like it, and the places of the server's own.
typedef _Other = ({Commit commit, int distance, List<Place> own});

/// All versions of one file.
class _File {
  _File(this.path);
  final String path;

  /// The commits that have the file, with valid JSON.
  final versions = <Commit>[];

  /// The parts by name, for each of [versions] and for their parents. Empty: no file, or not valid JSON.
  final parts = <String, Map<String, _Value>>{};

  /// A commit does not have the part.
  final none = _Value(notThere);

  /// All values of all parts, by [sameText].
  late final values = {sameText(notThere): none};

  /// What [commit] has as the part [name].
  _Value at(String commit, String name) => parts[commit]![name] ?? none;
}

class History {
  History._(this._git, this._pin, this._ours, this._newer);
  final Git _git;
  final String _pin;

  /// The pin and its ancestors, and all commits that have the pin as an ancestor.
  final Set<String> _ours, _newer;
  final _files = <String, _File>{};

  /// Our config: name of the module and its decoded file at the pin. A module without a file is not in it.
  final Map<String, Object?> pinned = {};

  /// Every key and text of all versions, on all branches.
  final PublicTexts public = PublicTexts();

  /// What everybody can see, besides the pin. Not the local branches: they can hold work that is not pushed. And not
  /// all remotes: a second one can be a private fork.
  static const _branches = ['--glob=refs/server-config/*'];

  /// [files]: name of the module and its path in the config repo.
  static Future<History> read(Git git, String pin, Map<String, String> files) async {
    Future<Set<String>> ids(List<String> args) async => (await git.text(['rev-list', ...args])).split('\n').toSet();
    final history = History._(git, pin, await ids([pin]), await ids(['--ancestry-path', ..._branches, '^$pin']));

    final ours = Map.fromIterables(files.keys, await git.files([for (final path in files.values) '$pin:$path']));
    ours.forEach((module, bytes) {
      if (bytes != null) history.pinned[module] = readJson(bytes, '${files[module]} of our config');
    });
    await Future.wait([for (final e in files.entries) history._read(e.key, e.value)]);
    return history;
  }

  Future<void> _read(String module, String path) async {
    final file = _files[module] = _File(path);
    // Without --full-history git leaves out a version that a merge dropped.
    final commits = await _log(path, ['--full-history', ..._branches, _pin]);
    // Also the parents: a commit changed a screen if its parent has another one.
    final all = {_pin, for (final c in commits) ...[c.id, ...c.parents]}.toList();
    final contents = await _git.ids([for (final id in all) '$id:$path']);

    final different = contents.whereType<String>().toSet().toList();
    final bytes = await _git.files(different);
    final parts = <String?, Map<String, _Value>>{};
    for (var i = 0; i < different.length; i++) {
      final Object? json;
      try {
        json = readJson(bytes[i]!, path);
      } on Stop {
        continue; // Somebody committed a broken file. No phone could read it, so it is not a version.
      }
      public.add(json);
      parts[different[i]] = partsOf(module, json).byName.map(
            (name, data) => MapEntry(name, file.values.putIfAbsent(sameText(data), () => _Value(data))),
          );
    }
    final content = Map.fromIterables(all, contents);
    content.forEach((commit, id) => file.parts[commit] = parts[id] ?? const {});
    file.versions.addAll(commits.where((c) => parts.containsKey(content[c.id])));
  }

  final _logs = <String, Future<List<Commit>>>{};

  /// The commits that changed [path]. The same question goes to git only once.
  Future<List<Commit>> _log(String path, List<String> args) => _logs['$args $path'] ??= () async {
        // Options that a developer can switch on, and that change the answer.
        const plain = ['--no-follow', '--no-show-signature', '--encoding=UTF-8'];
        final text = await _git.text(['log', ...plain, '--topo-order', Commit._format, ...args, '--', path]);
        return [for (final line in text.split('\n')) if (line.isNotEmpty) Commit.fromLog(line)];
      }();

  /// One result for each part that our config or [server] has.
  Future<List<PartResult>> compare(String module, Object? server) {
    final file = _files[module] ?? (throw ArgumentError.value(module, 'module', 'not read'));
    final ours = partsOf(module, pinned[module]).byName, theirs = partsOf(module, server).byName;
    return Future.wait([
      for (final name in {...ours.keys, ...theirs.keys})
        _compare(module, file, name, theirs.containsKey(name) ? theirs[name] : notThere),
    ]);
  }

  Future<PartResult> _compare(String module, _File file, String name, Object? server) async {
    final ours = file.at(_pin, name), theirs = file.values[sameText(server)]; // Null: this text is in no version.
    if (theirs == ours) return PartResult(module: module, name: name, group: Group.equal);
    final toOurs = placesOf(server, ours.data);
    final onOneSide = theirs == file.none || ours == file.none;

    // The server has [version], all of it or [partly]. Or this is only the closest one: then [own] are its own places.
    Future<PartResult> result(Commit? version, {bool partly = false, List<Place>? own}) async {
      final isOurs = version != null && _ours.contains(version.id);
      return PartResult(
        module: module,
        name: name,
        group: own != null ? Group.onlyServer : isOurs ? Group.missing : Group.elsewhere,
        version: version,
        partly: partly,
        newer: own == null && _newer.contains(version!.id),
        missing: isOurs ? await _after(file, name, version) : const [],
        places: own ?? (partly || onOneSide ? toOurs : const []),
        count: toOurs.length,
      );
    }

    final commits = <_Value, List<Commit>>{};
    for (final commit in file.versions) {
      (commits[file.at(commit.id, name)] ??= []).add(commit);
    }
    final same = commits[theirs];
    if (same != null) return result(_firstOf(same));
    if (onOneSide) return result(null, own: toOurs);

    final others = [
      for (final MapEntry(key: value, value: same) in commits.entries)
        if (value != ours && value != file.none)
          (
            commit: _firstOf(same),
            distance: placesOf(server, value.data).length,
            own: ownPlaces(toOurs, placesOf(value.data, ours.data)),
          ),
    ]..sort(_closestFirst);
    for (final version in others) {
      if (version.own.isEmpty) return result(version.commit, partly: true);
    }
    if (others.isEmpty || others.first.distance >= toOurs.length) return result(null, own: toOurs);
    return result(others.first.commit, own: others.first.own);
  }

  int _closestFirst(_Other a, _Other b) {
    if (a.distance != b.distance) return a.distance - b.distance;
    final isOurs = _ours.contains(a.commit.id);
    if (isOurs != _ours.contains(b.commit.id)) return isOurs ? -1 : 1;
    return _newestFirst(a.commit, b.commit);
  }

  /// The commit that stands for all [same] versions. Of ours the newest: the server has everything up to there.
  /// Of the others the oldest: it made this version.
  Commit _firstOf(List<Commit> same) {
    final ours = same.where((c) => _ours.contains(c.id)).toList()..sort(_newestFirst);
    return ours.isNotEmpty ? ours.first : (same..sort(_oldestFirst)).first;
  }

  /// Our commits after [version] that changed the part [name].
  Future<List<Commit>> _after(_File file, String name, Commit version) async {
    // Without a parent it is the first commit: before it, there was nothing.
    bool changed(Commit c) => c.parents.isEmpty
        ? file.at(c.id, name) != file.none
        : c.parents.every((parent) => file.at(c.id, name) != file.at(parent, name));
    final range = '${version.id}..$_pin';

    var found = (await _log(file.path, ['--no-merges', range])).where(changed).toList();
    if (found.isEmpty) {
      // Then a merge made the change itself: its screen is not the one of a parent.
      found = (await _log(file.path, ['--merges', '--full-history', range])).where(changed).toList();
    }
    found.sort(_newestFirst);
    // Still none: a merge dropped what [version] changed. The report needs a commit, so it is the newest of this file.
    return found.isNotEmpty ? found : [((await _log(file.path, [_pin])).toList()..sort(_newestFirst)).first];
  }
}
