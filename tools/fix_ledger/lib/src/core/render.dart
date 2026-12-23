/// Pure text rendering of a comparison result. ASCII only - output must stay
/// readable in Windows consoles and CI logs alike. Optional ANSI coloring;
/// the caller decides (terminal detection lives in the CLI layer).
library;

import 'classify.dart';
import 'decisions.dart' show cleanText;

/// 12 hex chars is unambiguous in both repos and keeps lines readable.
String _short(String sha) => sha.length > 12 ? sha.substring(0, 12) : sha;

const String _reset = '\x1B[0m';
const String _red = '\x1B[31m';
const String _green = '\x1B[32m';
const String _yellow = '\x1B[33m';
const String _cyan = '\x1B[36m';

/// Matches a conventional-commit prefix up to and including the colon,
/// e.g. `fix:`, `feat(stock):`, `fix!:`, `fix :`.
final RegExp _subjectPrefix = RegExp(r'^(fix|feat)(\(.+?\))?!? *:');

String _paint(String text, String ansi) => '$ansi$text$_reset';

String _colorSubject(String subject) {
  final match = _subjectPrefix.firstMatch(subject);
  if (match == null) return subject;
  final prefix = match.group(0)!;
  final ansi = match.group(1) == 'fix' ? _yellow : _cyan;
  return _paint(prefix, ansi) + subject.substring(prefix.length);
}

/// Renders the report for one branch comparison.
///
/// [headline] and [applyHint] are supplied by the command layer so the same
/// renderer serves both directions (check / pending). Missing commits are
/// expected newest-first (git rev-list order); the cherry-pick suggestion is
/// emitted oldest-first so it can be run verbatim. With [color], fix/feat
/// prefixes and the result counts get ANSI colors.
String renderReport({
  required String headline,
  required CompareResult result,
  required String applyHint,
  required bool showAllHint,
  bool color = false,
}) {
  final count = result.missing.length;
  final countText = !color
      ? '$count'
      : _paint('$count', count == 0 ? _green : _red);

  final buffer = StringBuffer();
  buffer.writeln('$headline: $countText');
  buffer.writeln();

  if (result.missing.isEmpty) {
    buffer.writeln(color ? _paint('Nothing to do.', _green) : 'Nothing to do.');
  } else {
    for (final commit in result.missing) {
      final title = cleanText(commit.subject);
      final subject = color ? _colorSubject(title) : title;
      buffer.writeln('  ${_short(commit.sha)}  ${commit.date}  $subject');
    }
  }
  buffer.writeln();

  if (result.equivalentCount > 0) {
    buffer.writeln(
        'Already present (patch-equivalent cherry-picks): ${result.equivalentCount}');
  }
  if (result.ignoredCount > 0) {
    buffer.writeln('Ignored (ignored.txt): ${result.ignoredCount}');
  }
  if (result.skippedNonFixCount > 0) {
    final hint = showAllHint ? ' (use --all to include)' : '';
    buffer.writeln('Non-fix commits skipped: ${result.skippedNonFixCount}$hint');
  }

  if (result.missing.isNotEmpty) {
    final oldestFirst =
        result.missing.reversed.map((c) => _short(c.sha)).join(' ');
    buffer.writeln();
    buffer.writeln(applyHint);
    buffer.writeln('  git cherry-pick $oldestFirst');
  }

  return buffer.toString();
}
