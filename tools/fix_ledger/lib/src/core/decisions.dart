/// The list of decisions (`decisions.md`): reads its lines, judges them, and
/// matches them with the open changes.
///
/// No git and no files in here. What a person can type wrong gets a reason,
/// and such a line hides nothing.
library;

import 'dart:convert';

import 'classify.dart';

/// One line of the list that has the right form.
class Decision {
  /// Its place in the file, counted from 1.
  final int line;
  final String repo, number, branch, decision, reason, title;

  Decision(this.line, List<String> columns)
      : repo = columns[0],
        number = columns[1],
        branch = columns[2],
        decision = columns[3],
        reason = columns[4],
        title = columns[5];
}

const String later = 'later';
const String notNeeded = 'not needed';

final RegExp _word = RegExp(r'\S+');
final RegExp _address =
    RegExp(r'://|www\.|[^\s@]@[^\s@]', caseSensitive: false);
final RegExp _invisible = RegExp(r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', unicode: true);
final RegExp _tableStart = RegExp(r'^\s*\|\s*---');
final RegExp _number = RegExp(r'^[0-9a-f]{9,40}$');

/// [text] as this tool may print it, in one table column. Titles come from
/// other branches, so nothing in them is trusted: no address, no line break,
/// and not the old form of a GitHub command, `##[...]`, which works anywhere
/// in a line of the log.
String cleanText(String text) => text
    .replaceAll(_invisible, ' ')
    .replaceAll('|', '/')
    .replaceAll('##[', '## [')
    .replaceAllMapped(
        _word, (word) => _address.hasMatch(word[0]!) ? '(address)' : word[0]!)
    .trim();

/// [title] as the report prints it: clean, and cut to 100 characters.
String cleanTitle(String title) =>
    String.fromCharCodes(cleanText(title).runes.take(100));

/// Reads the list. [branches] holds the branches of the report for each repo.
/// The result has the lines with the right form, and for each other line its
/// place in the file with the first reason that fits.
({List<Decision> decisions, Map<int, String> wrong}) readDecisions(
    String list, Map<String, List<String>> branches) {
  final decisions = <Decision>[];
  final wrong = <int, String>{};
  final rows = const LineSplitter().convert(list);
  // Without a `| --- |` row this starts at the top, so the lines are named.
  for (var i = rows.indexWhere(_tableStart.hasMatch) + 1;
      i < rows.length;
      i++) {
    final row = rows[i].trim();
    if (row.isEmpty) continue;
    final cells = [for (final cell in row.split('|')) cell.trim()];
    final fault = _faultInForm(row, cells, branches);
    if (fault == null) {
      decisions.add(Decision(i + 1, cells.sublist(1, 7)));
    } else {
      wrong[i + 1] = fault;
    }
  }
  return (decisions: decisions, wrong: wrong);
}

String? _faultInForm(
    String row, List<String> cells, Map<String, List<String>> branches) {
  // A row starts and ends with a pipe, so there is an empty cell on each side.
  if (cells.length != 8 || cells.first.isNotEmpty || cells.last.isNotEmpty) {
    return 'needs 6 columns';
  }
  if (_address.hasMatch(row)) return 'holds a web or e-mail address';
  final [_, repo, number, branch, decision, reason, ...] = cells;
  if (!branches.containsKey(repo)) return 'the repo must be App or Config';
  if (!_number.hasMatch(number)) {
    return 'the number must be 9 to 40 characters, 0-9 and a-f';
  }
  if (!branches[repo]!.contains(branch)) {
    return 'this repo has no such branch in the report';
  }
  if (decision != later && decision != notNeeded) {
    return 'the decision must be later or not needed';
  }
  if (reason.isEmpty) return 'no reason';
  return null;
}

/// One branch of the report. The date of its commits is the author time.
class Branch {
  final String repo, name;

  /// Why it was not compared. Null: it was.
  final String? notChecked;

  /// All commits on it, the newest first, and all commits of our branch in
  /// this repo.
  final List<Commit> commits, ours;

  /// The numbers of the changes on it that are not in ours. True: ours has
  /// another change with the same text. No merge is in here, no empty commit,
  /// and no change of only `pubspec.yaml`.
  final Map<String, bool> open;

  Branch(this.repo, this.name,
      {required this.commits, required this.open, required this.ours})
      : notChecked = null;

  Branch.notChecked(this.repo, this.name, String this.notChecked)
      : commits = const [],
        ours = const [],
        open = const {};
}

/// The number as the report prints it.
String short(String sha) => sha.substring(0, 9);

String _lettersAndDigits(String text) =>
    text.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// The commit of each line. A line that does not fit its commit is not in the
/// result, and [wrong] gets the reason. When the branch of a line was not
/// compared, nothing is said about the line. It still counts for a commit that
/// is on another branch too.
Map<Decision, Commit> findCommits(
    List<Decision> decisions, List<Branch> branches, Map<int, String> wrong) {
  final found = <Decision, Commit>{};
  for (final line in decisions) {
    final inRepo = branches.where((branch) => branch.repo == line.repo);
    final own = inRepo.firstWhere((branch) => branch.name == line.branch);
    final commit = (own.notChecked == null ? [own] : inRepo)
        .expand((branch) => branch.commits)
        .where((commit) => commit.sha.startsWith(line.number))
        .firstOrNull;
    if (commit != null &&
        _lettersAndDigits(cleanTitle(line.title)) ==
            _lettersAndDigits(cleanTitle(commit.subject))) {
      found[line] = commit;
    } else if (own.notChecked == null) {
      wrong[line.line] = commit == null
          ? '${line.number} is not on ${line.branch}'
          : 'the title is not the title of ${line.number}';
    }
  }
  final conflicts = [
    for (final MapEntry(key: line, value: commit) in found.entries)
      if (found.entries.any((other) =>
          other.value.sha == commit.sha && other.key.decision != line.decision))
        line
  ];
  for (final line in conflicts) {
    found.remove(line);
    wrong[line.line] =
        'another line has a different decision for ${line.number}';
  }
  return found;
}

/// The numbers of all [commits] that share author time and title with another
/// one. Only their content tells if they are copies.
Set<String> withSameTimeAndTitle(Iterable<Commit> commits) {
  final groups = <(String, String), Set<String>>{};
  for (final commit in commits) {
    (groups[(commit.date, commit.subject)] ??= {}).add(commit.sha);
  }
  return {
    for (final group in groups.values)
      if (group.length > 1) ...group
  };
}

/// The open changes, sorted with the lines of the list.
class SortedChanges {
  /// For each branch the line that decides about each open change, or null
  /// for a new one.
  final Map<Branch, List<Decision?>> lines = {};

  /// Each new change once, as a line to copy to the list.
  final List<String> newLines = [];

  /// Each change once that we want and do not have yet, as its line. When ours
  /// has a commit with the same author time and title, the reason names it.
  final Set<String> laterLines = {};

  /// [found] is the result of [findCommits]. [patchIds] holds the content of
  /// all commits that [withSameTimeAndTitle] names.
  SortedChanges(List<Branch> branches, Map<Decision, Commit> found,
      Map<String, String> patchIds) {
    final printed = <Object, Branch>{};
    for (final branch in branches) {
      final wanted = {
        for (final MapEntry(key: line, value: commit) in found.entries)
          if (line.decision == later) commit.sha
      }.difference({for (final commit in branch.ours) commit.sha});
      for (final change in branch.commits) {
        // A wanted merge, for example, is never in `open`. It stays until ours
        // has it, or the line changes.
        if (!branch.open.containsKey(change.sha) &&
            !wanted.contains(change.sha)) {
          continue;
        }
        bool sameTimeAndTitle(Commit other) =>
            other.date == change.date && other.subject == change.subject;

        final ours = branch.ours.where(sameTimeAndTitle).firstOrNull;
        final equal = branch.open[change.sha] ?? false;
        final content = patchIds[change.sha];
        // Ours has it: a clean pick. Git does not compare the two when this
        // branch merged ours after the pick.
        if (ours != null &&
            (equal || content != null && content == patchIds[ours.sha])) {
          continue;
        }

        final copies = found.entries.where((entry) =>
            entry.key.repo == branch.repo && sameTimeAndTitle(entry.value));
        final line = (copies
                    .where((entry) => entry.value.sha == change.sha)
                    .firstOrNull ??
                copies
                    .where((entry) =>
                        entry.key.branch != branch.name &&
                        content != null &&
                        patchIds[entry.value.sha] == content)
                    .firstOrNull)
            ?.key;
        (lines[branch] ??= []).add(line);

        if (line?.decision == notNeeded) continue;
        // One line covers the copies on other branches, not on its own.
        final first = printed.putIfAbsent(
            (change.date, change.subject, content ?? change.sha), () => branch);
        if (first != branch) continue;
        final like = [if (ours != null) 'like our ${short(ours.sha)}'];
        if (line != null) {
          laterLines.add(_row([
            line.repo,
            line.number,
            line.branch,
            line.decision,
            [
              cleanText(line.reason),
              // It is there already when a person kept it from the new line.
              ...like.where((text) => !line.reason.contains(text)),
            ].join(', '),
            cleanTitle(line.title),
          ]));
          continue;
        }
        final other = copies.firstOrNull;
        newLines.add(_row([
          branch.repo,
          short(change.sha),
          branch.name,
          '',
          [
            ...like,
            if (equal) 'ours has an equal change, maybe at another place',
            if (other != null)
              'like line ${other.key.line} (${other.key.number})',
          ].join(', '),
          cleanTitle(change.subject),
        ]));
      }
    }
  }
}

String _row(List<String> cells) => '| ${cells.join(' | ')} |';
