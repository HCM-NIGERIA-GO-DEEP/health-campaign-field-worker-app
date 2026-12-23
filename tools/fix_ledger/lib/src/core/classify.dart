/// Pure classification of "left-only" commits (present on the source branch,
/// absent from the target branch) into the missing list a dev can cherry-pick.
///
/// No git or IO here — inputs come from the git adapter, so every branch of
/// this logic is unit-testable.
library;

/// One commit as reported by the git adapter.
class Commit {
  final String sha;
  final String date;
  final String subject;

  const Commit({required this.sha, required this.date, required this.subject});
}

/// Result of classifying the left-only commit set.
class CompareResult {
  /// Commits genuinely absent from the target, oldest last (rev-list order).
  final List<Commit> missing;

  /// Left-only commits that ARE on the target as patch-equivalent
  /// cherry-picks — informational, never actionable.
  final int equivalentCount;

  /// Commits excluded via the ignore list.
  final int ignoredCount;

  /// Commits excluded because their subject is not a fix:/feat: (only when
  /// fixesOnly is set).
  final int skippedNonFixCount;

  const CompareResult({
    required this.missing,
    required this.equivalentCount,
    required this.ignoredCount,
    required this.skippedNonFixCount,
  });
}

/// Conventional-commit subjects that count as propagatable fixes. People also
/// write `fix :`.
final RegExp _fixSubject = RegExp(r'^(fix|feat)(\(.+\))?!? *:');

/// Classifies [leftOnly] commits (all commits on source not reachable from
/// target) using [genuinelyMissingShas] (the subset that is not even
/// patch-equivalent on the target, i.e. `rev-list --cherry-pick` output).
CompareResult classify({
  required List<Commit> leftOnly,
  required Set<String> genuinelyMissingShas,
  required Set<String> ignoredShas,
  required bool fixesOnly,
}) {
  final missing = <Commit>[];
  var equivalentCount = 0;
  var ignoredCount = 0;
  var skippedNonFixCount = 0;

  for (final commit in leftOnly) {
    if (!genuinelyMissingShas.contains(commit.sha)) {
      equivalentCount++;
      continue;
    }
    if (ignoredShas.any((entry) => commit.sha.startsWith(entry))) {
      ignoredCount++;
      continue;
    }
    if (fixesOnly && !_fixSubject.hasMatch(commit.subject)) {
      skippedNonFixCount++;
      continue;
    }
    missing.add(commit);
  }

  return CompareResult(
    missing: missing,
    equivalentCount: equivalentCount,
    ignoredCount: ignoredCount,
    skippedNonFixCount: skippedNonFixCount,
  );
}

/// Parses fixes/ignored.txt content: one sha (or unique prefix, >= 7 chars)
/// per line; `#` starts a comment; blank lines allowed. Returns an empty set
/// for missing/empty content.
Set<String> parseIgnoreFile(String? content) {
  if (content == null) return {};
  final entries = <String>{};
  for (final rawLine in content.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    if (line.length < 7) continue;
    entries.add(line);
  }
  return entries;
}
