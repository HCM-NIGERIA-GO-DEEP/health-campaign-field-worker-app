import 'package:fix_ledger/src/core/classify.dart';
import 'package:fix_ledger/src/core/decisions.dart';
import 'package:test/test.dart';

const branches = {
  'App': ['azm-develop', 'smc-mc-base'],
  'Config': ['azm-develop'],
};

const header = '''
Text above the table | is not read. https://example.invalid

| Repo | Commit | Branch | Decision | Reason | Title |
| --- | --- | --- | --- | --- | --- |
''';

/// Reads one line below the header. The line is line 5 of the file.
({List<Decision> decisions, Map<int, String> wrong}) read(String line) =>
    readDecisions('$header$line\n', branches);

void main() {
  group('cleanTitle', () {
    test('keeps a normal title', () {
      expect(cleanTitle('fix(stock): show “name”, not id'),
          'fix(stock): show “name”, not id');
    });

    test('a web address or an e-mail becomes (address)', () {
      expect(cleanTitle('fix: use https://x.example.invalid/a?b=1, not v2'),
          'fix: use (address) not v2');
      expect(
          cleanTitle('fix: open WWW.example.invalid/a'), 'fix: open (address)');
      expect(cleanTitle('fix: mail to some.one@example.invalid now'),
          'fix: mail to (address) now');
    });

    test('a login becomes (address), also without a dot in the host', () {
      expect(cleanTitle('fix: ssh user@host now'), 'fix: ssh (address) now');
      expect(
          cleanTitle('fix: clone git@host:team/repo'), 'fix: clone (address)');
      expect(cleanTitle('fix: login name:password@host fails'),
          'fix: login (address) fails');
    });

    test('an @ that is no e-mail stays', () {
      expect(
          cleanTitle('fix @freezed class, 2 @ 3'), 'fix @freezed class, 2 @ 3');
    });

    test('a pipe becomes /, also when that makes an address', () {
      expect(cleanTitle('a | b'), 'a / b');
      expect(cleanTitle('see x:||example.invalid'), 'see (address)');
    });

    test('control characters and line breaks become spaces', () {
      expect(cleanTitle('a\x1B[31mb\rc\u2028d\u202Ee\tf'), 'a [31mb c d e f');
    });

    test('the old GitHub command form ##[...] is broken up', () {
      expect(cleanTitle('fix ##[error]x'), isNot(contains('##[')));
    });

    test('is cut to 100 characters, and no character is cut in half', () {
      expect(cleanTitle('😀' * 101), '😀' * 100);
    });
  });

  group('readDecisions', () {
    test('reads the six columns, and the text above the table is no line', () {
      final list = read(
          '| App | 1ad08c341 | azm-develop | later | with the other | fix : a |');
      expect(list.wrong, isEmpty);
      final line = list.decisions.single;
      expect(line.line, 5);
      expect(line.repo, 'App');
      expect(line.number, '1ad08c341');
      expect(line.branch, 'azm-develop');
      expect(line.decision, 'later');
      expect(line.reason, 'with the other');
      expect(line.title, 'fix : a');
    });

    test('accepts Windows line ends and empty lines', () {
      final list = readDecisions(
          '$header\n| Config | ${'a' * 40} | azm-develop | not needed | r | t |\n\n'
              .replaceAll('\n', '\r\n'),
          branches);
      expect(list.wrong, isEmpty);
      expect(list.decisions.single.line, 6);
      expect(list.decisions.single.title, 't');
    });

    test('without the | --- | row no line is lost without a word', () {
      final list = readDecisions('| App | 1ad08c341\n', branches);
      expect(list.wrong, {1: 'needs 6 columns'});
    });

    const good = '| App | 1ad08c341 | azm-develop | later | r | t |';
    final wrongLines = {
      '| App | 1ad08c341 | azm-develop | later | t |': 'needs 6 columns',
      '| App | 1ad08c341 | azm-develop | later | a | b | t |':
          'needs 6 columns',
      'App | 1ad08c341 | azm-develop | later | r | t': 'needs 6 columns',
      '<<<<<<< HEAD': 'needs 6 columns',
      good.replaceAll('| r |', '| see https://example.invalid |'):
          'holds a web or e-mail address',
      good.replaceAll('| t |', '| a.b@example.invalid |'):
          'holds a web or e-mail address',
      good.replaceAll('| r |', '| name:password@host |'):
          'holds a web or e-mail address',
      good.replaceAll('App', 'app'): 'the repo must be App or Config',
      good.replaceAll('1ad08c341', '1ad08c34'):
          'the number must be 9 to 40 characters, 0-9 and a-f',
      good.replaceAll('1ad08c341', 'a' * 41):
          'the number must be 9 to 40 characters, 0-9 and a-f',
      good.replaceAll('1ad08c341', '1ad08c34g'):
          'the number must be 9 to 40 characters, 0-9 and a-f',
      good.replaceAll('App', 'Config').replaceAll('azm-develop', 'smc-mc-base'):
          'this repo has no such branch in the report',
      good.replaceAll('later', ''): 'the decision must be later or not needed',
      good.replaceAll('| r |', '|  |'): 'no reason',
    };
    wrongLines.forEach((line, reason) {
      test('wrong line: $reason ($line)', () {
        final list = read(line);
        expect(list.wrong, {5: reason});
        expect(list.decisions, isEmpty);
      });
    });

    test('the first reason that fits is given', () {
      expect(read('| x | y | z | | | www.example.invalid |').wrong,
          {5: 'holds a web or e-mail address'});
      expect(read('| x | y | z | | | t |').wrong,
          {5: 'the repo must be App or Config'});
      expect(read('| App | y | z | | | t |').wrong,
          {5: 'the number must be 9 to 40 characters, 0-9 and a-f'});
      expect(read('| App | 1ad08c341 | z | | | t |').wrong,
          {5: 'this repo has no such branch in the report'});
      expect(read('| App | 1ad08c341 | azm-develop | | | t |').wrong,
          {5: 'the decision must be later or not needed'});
    });
  });

  group('findCommits', () {
    const sha = '1ad08c3412222222222222222222222222222222';

    /// What is wrong with [lines] when azm-develop has one commit, with [title].
    Map<int, String> faults(String title, List<String> lines) {
      final (:decisions, :wrong) =
          readDecisions('$header${lines.join('\n')}\n', branches);
      findCommits(
          decisions,
          [
            Branch('App', 'azm-develop',
                commits: [Commit(sha: sha, date: '1', subject: title)],
                open: {},
                ours: [])
          ],
          wrong);
      return wrong;
    }

    test('a title of more than 100 characters is accepted, cut and in full',
        () {
      final title = 'fix: ${'many words ' * 20}';
      expect(
          faults(title, [
            '| App | 1ad08c341 | azm-develop | later | r | ${cleanTitle(title)} |',
            '| App | 1ad08c341 | azm-develop | later | r | $title |',
          ]),
          isEmpty);
    });

    test('a title that somebody made shorter is wrong', () {
      expect(
          faults('fix: a and b',
              ['| App | 1ad08c341 | azm-develop | later | r | fix: a |']),
          {5: 'the title is not the title of 1ad08c341'});
    });

    test('two decisions for a commit are wrong, also with the full number', () {
      expect(
          faults('fix: a', [
            '| App | 1ad08c341 | azm-develop | later | r | fix: a |',
            '| App | $sha | azm-develop | not needed | r | fix: a |',
          ]),
          {
            5: 'another line has a different decision for 1ad08c341',
            6: 'another line has a different decision for $sha',
          });
    });
  });

  test('only an equal author time, title and content make a copy', () {
    Commit commit(String letter, String date, String subject) =>
        Commit(sha: letter * 40, date: date, subject: subject);
    Branch branch(String name, List<Commit> commits) => Branch('App', name,
        commits: commits,
        open: {for (final commit in commits) commit.sha: false},
        ours: []);

    final changes = SortedChanges([
      branch('azm-develop', [commit('a', '1', 'fix: a')]),
      branch('smc-mc-base', [
        commit('b', '1', 'fix: a'), // The copy.
        commit('c', '2', 'fix: a'),
        commit('d', '1', 'fix: b'),
        commit('e', '1', 'fix: a'),
      ]),
    ], {}, {
      for (final letter in ['a', 'b', 'c', 'd']) letter * 40: 'equal',
      'e' * 40: 'other',
    });
    expect([for (final line in changes.newLines) line.split(' | ')[1][0]],
        ['a', 'c', 'd', 'e']);
  });
}
