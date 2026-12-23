import 'package:fix_ledger/src/core/classify.dart';
import 'package:test/test.dart';

Commit c(String sha, String subject, {String date = '2026-08-01'}) =>
    Commit(sha: sha, date: date, subject: subject);

void main() {
  group('classify', () {
    test('commit absent from target is missing', () {
      final result = classify(
        leftOnly: [c('aaaa111aaaa111aaaa111', 'fix: stock cursor poisoning')],
        genuinelyMissingShas: {'aaaa111aaaa111aaaa111'},
        ignoredShas: {},
        fixesOnly: true,
      );
      expect(result.missing, hasLength(1));
      expect(result.missing.single.sha, 'aaaa111aaaa111aaaa111');
      expect(result.equivalentCount, 0);
    });

    test('cherry-picked commit (patch-equivalent) is not missing, only counted',
        () {
      final result = classify(
        leftOnly: [
          c('aaaa111aaaa111aaaa111', 'fix: stock cursor poisoning'),
          c('bbbb222bbbb222bbbb222', 'fix: eligibility boundary age'),
        ],
        // Only aaaa is genuinely missing; bbbb was cherry-picked to target.
        genuinelyMissingShas: {'aaaa111aaaa111aaaa111'},
        ignoredShas: {},
        fixesOnly: true,
      );
      expect(result.missing.map((m) => m.sha), ['aaaa111aaaa111aaaa111']);
      expect(result.equivalentCount, 1);
    });

    test('ignored sha is excluded from missing and counted', () {
      final result = classify(
        leftOnly: [
          c('aaaa111aaaa111aaaa111', 'fix: real fix'),
          c('cccc333cccc333cccc333', 'fix: package name changed to org.egov.borno'),
        ],
        genuinelyMissingShas: {
          'aaaa111aaaa111aaaa111',
          'cccc333cccc333cccc333',
        },
        ignoredShas: {'cccc333cccc333cccc333'},
        fixesOnly: true,
      );
      expect(result.missing.map((m) => m.sha), ['aaaa111aaaa111aaaa111']);
      expect(result.ignoredCount, 1);
    });

    test('ignore entries match by prefix (short sha in ignored.txt)', () {
      final result = classify(
        leftOnly: [c('cccc333cccc333cccc333', 'fix: campaign identity commit')],
        genuinelyMissingShas: {'cccc333cccc333cccc333'},
        ignoredShas: {'cccc333cc'},
        fixesOnly: true,
      );
      expect(result.missing, isEmpty);
      expect(result.ignoredCount, 1);
    });

    test('fixesOnly keeps fix:/feat: subjects incl. scoped, skips the rest',
        () {
      final result = classify(
        leftOnly: [
          c('a111111a111111a111111', 'fix: plain fix'),
          c('b222222b222222b222222', 'feat(stock): scoped feat'),
          c('c333333c333333c333333', 'chore: bump version to 2.2.100'),
          c('d444444d444444d444444', 'update readme'),
          c('e555555e555555e555555', 'fix!: breaking fix'),
        ],
        genuinelyMissingShas: {
          'a111111a111111a111111',
          'b222222b222222b222222',
          'c333333c333333c333333',
          'd444444d444444d444444',
          'e555555e555555e555555',
        },
        ignoredShas: {},
        fixesOnly: true,
      );
      expect(result.missing.map((m) => m.sha), [
        'a111111a111111a111111',
        'b222222b222222b222222',
        'e555555e555555e555555',
      ]);
      expect(result.skippedNonFixCount, 2);
    });

    test('a space before the colon still makes a fix', () {
      final result = classify(
        leftOnly: [
          c('a111111a111111a111111', 'fix : height issue'),
          c('b222222b222222b222222', 'fix the height: issue'),
        ],
        genuinelyMissingShas: {
          'a111111a111111a111111',
          'b222222b222222b222222',
        },
        ignoredShas: {},
        fixesOnly: true,
      );
      expect(result.missing.map((m) => m.sha), ['a111111a111111a111111']);
    });

    test('fixesOnly=false keeps every non-ignored missing commit', () {
      final result = classify(
        leftOnly: [
          c('a111111a111111a111111', 'fix: plain fix'),
          c('c333333c333333c333333', 'chore: bump version'),
        ],
        genuinelyMissingShas: {
          'a111111a111111a111111',
          'c333333c333333c333333',
        },
        ignoredShas: {},
        fixesOnly: false,
      );
      expect(result.missing, hasLength(2));
      expect(result.skippedNonFixCount, 0);
    });

    test('equivalent commit is never listed missing even if it matches filters',
        () {
      final result = classify(
        leftOnly: [c('a111111a111111a111111', 'fix: ported via cherry-pick')],
        genuinelyMissingShas: {},
        ignoredShas: {},
        fixesOnly: true,
      );
      expect(result.missing, isEmpty);
      expect(result.equivalentCount, 1);
    });

    test('everything clean yields empty result', () {
      final result = classify(
        leftOnly: [],
        genuinelyMissingShas: {},
        ignoredShas: {},
        fixesOnly: true,
      );
      expect(result.missing, isEmpty);
      expect(result.equivalentCount, 0);
      expect(result.ignoredCount, 0);
      expect(result.skippedNonFixCount, 0);
    });
  });

  group('parseIgnoreFile', () {
    test('parses shas, skips comments and blank lines, keeps inline comment sha only',
        () {
      const content = '''
# campaign-identity commits, never propagate
a9eef7d46
6cd69acd3  # application id relabel

6dc5a707f
''';
      expect(parseIgnoreFile(content), {
        'a9eef7d46',
        '6cd69acd3',
        '6dc5a707f',
      });
    });

    test('empty or missing file content yields empty set', () {
      expect(parseIgnoreFile(''), isEmpty);
      expect(parseIgnoreFile(null), isEmpty);
    });

    test('rejects entries shorter than 7 chars (too ambiguous)', () {
      expect(parseIgnoreFile('abc123\nabcd1234'), {'abcd1234'});
    });
  });
}
