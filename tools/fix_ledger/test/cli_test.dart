import 'package:fix_ledger/src/cli.dart';
import 'package:test/test.dart';

void main() {
  group('resolveRef', () {
    test('returns ref as-is when it resolves locally', () {
      final resolved = resolveRef(
        'feat/smc-mc-oyo',
        (ref) => ref == 'feat/smc-mc-oyo' ? 'sha' : null,
      );
      expect(resolved, 'feat/smc-mc-oyo');
    });

    test('falls back to origin/<ref> when local ref is absent', () {
      final resolved = resolveRef(
        'feat/smc-mc-jigawa',
        (ref) => ref == 'origin/feat/smc-mc-jigawa' ? 'sha' : null,
      );
      expect(resolved, 'origin/feat/smc-mc-jigawa');
    });

    test('returns null when neither local nor origin ref exists', () {
      expect(resolveRef('nope', (_) => null), isNull);
    });

    test('does not double-prefix a ref already under origin/', () {
      expect(resolveRef('origin/x', (_) => null), isNull);
    });
  });

  group('warnIfLocalDiffersFromOrigin', () {
    test('returns null when local and origin tips match', () {
      expect(
        warnIfLocalDiffersFromOrigin('feat/x', (ref) => 'same-sha'),
        isNull,
      );
    });

    test('returns a warning naming both refs when tips differ', () {
      final warning = warnIfLocalDiffersFromOrigin(
        'feat/x',
        (ref) => ref == 'feat/x' ? 'aaa' : 'bbb',
      );
      expect(warning, contains('feat/x'));
      expect(warning, contains('origin/feat/x'));
    });

    test('returns null for a ref already under origin/', () {
      expect(
        warnIfLocalDiffersFromOrigin(
            'origin/feat/x', (ref) => ref == 'origin/feat/x' ? 'a' : 'b'),
        isNull,
      );
    });

    test('returns null when there is no origin counterpart', () {
      expect(
        warnIfLocalDiffersFromOrigin(
            'feat/x', (ref) => ref == 'feat/x' ? 'aaa' : null),
        isNull,
      );
    });
  });

  group('parseTabbedCommits', () {
    test('parses tab-separated log lines into commits', () {
      const raw = 'aaa111\t2026-08-14\tfix: one\n'
          'bbb222\t2026-08-13\tfeat: two\n';
      final commits = parseTabbedCommits(raw);
      expect(commits, hasLength(2));
      expect(commits.first.sha, 'aaa111');
      expect(commits.first.date, '2026-08-14');
      expect(commits.first.subject, 'fix: one');
    });

    test('keeps tabs inside the subject intact', () {
      const raw = 'aaa111\t2026-08-14\tfix: weird\tsubject\n';
      final commits = parseTabbedCommits(raw);
      expect(commits.single.subject, 'fix: weird\tsubject');
    });

    test('skips blank lines', () {
      expect(parseTabbedCommits('\n\n'), isEmpty);
    });
  });
}
