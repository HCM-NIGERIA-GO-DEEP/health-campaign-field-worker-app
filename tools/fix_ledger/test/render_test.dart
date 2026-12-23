import 'package:fix_ledger/src/core/classify.dart';
import 'package:fix_ledger/src/core/render.dart';
import 'package:test/test.dart';

Commit c(String sha, String subject, {String date = '2026-08-01'}) =>
    Commit(sha: sha, date: date, subject: subject);

CompareResult r({
  List<Commit> missing = const [],
  int equivalent = 0,
  int ignored = 0,
  int skipped = 0,
}) =>
    CompareResult(
      missing: missing,
      equivalentCount: equivalent,
      ignoredCount: ignored,
      skippedNonFixCount: skipped,
    );

void main() {
  group('renderReport', () {
    test('lists each missing commit with sha, date and subject', () {
      final out = renderReport(
        headline: 'Fixes on base missing from feat/x',
        result: r(missing: [
          c('ca3ee4703', 'fix: refine task status checks', date: '2026-08-05'),
        ]),
        applyHint: 'To apply on feat/x (oldest first):',
        showAllHint: true,
      );
      expect(out, contains('Fixes on base missing from feat/x: 1'));
      expect(out, contains('ca3ee4703  2026-08-05  fix: refine task status checks'));
    });

    test('full 40-char shas are abbreviated to 12 chars in list and pick line',
        () {
      final full = 'ca3ee4703d6a52eb5515ebd9e3b3c75905638088';
      final out = renderReport(
        headline: 'h',
        result: r(missing: [c(full, 'fix: x')]),
        applyHint: 'a',
        showAllHint: false,
      );
      expect(out, contains('ca3ee4703d6a  '));
      expect(out, contains('git cherry-pick ca3ee4703d6a'));
      expect(out, isNot(contains(full)));
    });

    test('cherry-pick suggestion is oldest first (input is newest first)', () {
      final out = renderReport(
        headline: 'h',
        result: r(missing: [
          c('newest11f', 'fix: newest'),
          c('middle22f', 'fix: middle'),
          c('oldest33f', 'fix: oldest'),
        ]),
        applyHint: 'To apply (oldest first):',
        showAllHint: false,
      );
      expect(out, contains('git cherry-pick oldest33f middle22f newest11f'));
    });

    test('clean result prints all-present message, no cherry-pick line', () {
      final out = renderReport(
        headline: 'Fixes on base missing from feat/x',
        result: r(equivalent: 9),
        applyHint: 'To apply:',
        showAllHint: true,
      );
      expect(out, contains('Fixes on base missing from feat/x: 0'));
      expect(out, contains('Nothing to do'));
      expect(out, isNot(contains('git cherry-pick')));
    });

    test('count lines appear only when nonzero', () {
      final withCounts = renderReport(
        headline: 'h',
        result: r(equivalent: 9, ignored: 2, skipped: 5),
        applyHint: 'a',
        showAllHint: true,
      );
      expect(withCounts, contains('cherry-picks): 9'));
      expect(withCounts, contains('ignored.txt): 2'));
      expect(withCounts, contains('skipped: 5'));

      final noCounts = renderReport(
        headline: 'h',
        result: r(),
        applyHint: 'a',
        showAllHint: true,
      );
      expect(noCounts, isNot(contains('cherry-picks)')));
      expect(noCounts, isNot(contains('ignored.txt)')));
      expect(noCounts, isNot(contains('skipped:')));
    });

    test('color mode paints fix prefix yellow and feat prefix cyan', () {
      final out = renderReport(
        headline: 'h',
        result: r(missing: [
          c('aaaa111aaaa11', 'fix: stock cursor'),
          c('bbbb222bbbb22', 'feat(stock): viewer'),
          c('cccc333cccc33', 'fix : height'),
        ]),
        applyHint: 'a',
        showAllHint: false,
        color: true,
      );
      expect(out, contains('\x1B[33mfix :\x1B[0m height'));
      expect(out, contains('\x1B[33mfix:\x1B[0m stock cursor'));
      expect(out, contains('\x1B[36mfeat(stock):\x1B[0m viewer'));
    });

    test('color mode paints nonzero missing count red, zero count green', () {
      final red = renderReport(
        headline: 'h',
        result: r(missing: [c('aaaa111aaaa11', 'fix: x')]),
        applyHint: 'a',
        showAllHint: false,
        color: true,
      );
      expect(red, contains('h: \x1B[31m1\x1B[0m'));

      final green = renderReport(
        headline: 'h',
        result: r(),
        applyHint: 'a',
        showAllHint: false,
        color: true,
      );
      expect(green, contains('h: \x1B[32m0\x1B[0m'));
      expect(green, contains('\x1B[32mNothing to do.\x1B[0m'));
    });

    test('without color mode the output has no escape codes', () {
      final out = renderReport(
        headline: 'h',
        result: r(missing: [c('aaaa111aaaa11', 'fix: x')]),
        applyHint: 'a',
        showAllHint: false,
      );
      expect(out, isNot(contains('\x1B')));
    });

    test('a title cannot send codes to the terminal', () {
      for (final color in [false, true]) {
        final out = renderReport(
          headline: 'h',
          result: r(missing: [
            c('aaaa111aaaa11', 'fix: a\x1B[2J\x1B]0;x\x07 b\rc'),
            c('bbbb222bbbb22', 'show \u202Ename'),
          ]),
          applyHint: 'a',
          showAllHint: false,
          color: color,
        );
        final ours = RegExp('\x1B\\[(0|31|32|33|36)m');
        expect(out.replaceAll(ours, ''),
            isNot(matches(RegExp('[\x00-\x09\x0B-\x1F\x7F\u202E]'))));
        // The list itself stays the same.
        expect(out, contains('  aaaa111aaaa1  2026-08-01  '));
        expect(out, contains('  bbbb222bbbb2  2026-08-01  show  name'));
        expect(out, contains('git cherry-pick bbbb222bbbb2 aaaa111aaaa1'));
      }
    });

    test('--all hint only shown when commits were skipped and hint enabled',
        () {
      final shown = renderReport(
        headline: 'h',
        result: r(skipped: 3),
        applyHint: 'a',
        showAllHint: true,
      );
      expect(shown, contains('--all'));

      final suppressed = renderReport(
        headline: 'h',
        result: r(skipped: 3),
        applyHint: 'a',
        showAllHint: false,
      );
      expect(suppressed, isNot(contains('--all')));
    });
  });
}
