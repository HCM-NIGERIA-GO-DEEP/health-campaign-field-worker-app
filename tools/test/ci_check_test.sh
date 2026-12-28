#!/usr/bin/env bash
# Runs tools/ci/check.sh in a small app repo, with a fake flutter and dart.
# Nothing reaches the network.
#   bash tools/test/ci_check_test.sh
set -uo pipefail
[[ "${BASH_VERSINFO[0]}" -ge 5 ]] || { echo "This needs bash 5. On a Mac: brew install bash" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CI_CHECK:-$HERE/../ci/check.sh}"
APP=apps/health_campaign_field_worker_app
unset $(git rev-parse --local-env-vars) # set in a git hook: these tests would then write to that repo
ROOT="$(mktemp -d)" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT
export GIT_CONFIG_GLOBAL="$ROOT/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t
git config --global user.email t@example.org
git config --global core.autocrlf true
git config --global core.safecrlf false
unset GITHUB_ACTIONS GITHUB_REF_NAME GITHUB_STEP_SUMMARY

# Each fake writes its arguments to $CALLS. FAKE_<ID> makes one check go wrong.
mkdir "$ROOT/bin"
cat >"$ROOT/bin/flutter" <<'EOF'
#!/usr/bin/env bash
echo "flutter $*" >>"$CALLS"
mkdir "$CALLS.busy" 2>/dev/null || echo "two at once" >>"$CALLS"
trap 'rmdir "$CALLS.busy" 2>/dev/null' EXIT
sleep "${FAKE_SLOW:-0}"
# On Windows, flutter and dart are .bat files: after Ctrl-C they ask a question, and wait for an answer.
if [[ -n "${FAKE_ASKS:-}" ]] && read -r -t 5; then echo "has a keyboard" >>"$CALLS"; fi
case "$1" in
  --version) echo "{ \"frameworkVersion\": \"${FAKE_FLUTTER-3.22.2}\", \"channel\": \"x\" }" ;;
  pub)
    [[ "${FAKE_INSTALL:-}" != changes ]] || { echo x >>pubspec.lock; exit 0; }
    [[ -z "${FAKE_INSTALL:-}" ]] || { seq -f 'step %g' 40; printf '10%%\r20%%\rthe lock file does not fit\r\n'; exit 65; } ;;
  test)
    case "$*" in
      *config_lint*) id=RULES ;;
      */packages/*) id=PACKAGES ;;
      *) id=APP ;;
    esac
    for arg; do [[ "$last" != --coverage-path ]] || lcov="$arg"; last="$arg"; done
    if [[ -n "${lcov:-}" && "$id" == APP ]]; then
      printf '%s\n' 'SF:lib\a.dart' DA:1,1 DA:2,0 DA:3,0 DA:4,0 end_of_record \
        'SF:lib\a.g.dart' DA:1,1 DA:2,1 end_of_record \
        'SF:C:\r\packages\p\lib\b.dart' DA:1,1 DA:2,0 end_of_record >"$lcov"
    elif [[ -n "${lcov:-}" ]]; then
      printf '%s\n' 'SF:C:\r\packages\p\lib\b.dart' DA:1,0 DA:2,3 end_of_record >"$lcov"
    fi
    how=FAKE_$id
    case "${!how:-}" in
      "") printf '00:01 +0: loading x\n00:02 +7: All tests passed!\n' ;;
      skip) printf '00:02 +7 ~2: All tests passed!\n' ;;
      fail)
        root="$(cd ../.. && pwd)"
        { echo "00:01 +1 -1: $(cygpath -m "$root" 2>/dev/null || echo "$root")/some/$id.dart: the one that breaks [E]"
        printf '%s\n' '  Expected: false' '    Actual: <true>' '  this is the reason' '  ```' \
          '  C:\Users\Some Body\a.txt /c/Users/somebody/b.txt' \
          '  /mnt/c/Users/somebody/c.txt /home/somebody:/home/somebody/d.txt' \
          '  c:\users\somebody\e.txt /c/users/somebody/f.txt' '  ' \
          '  package:matcher                 expect' '  test\deep\b_test.dart 287:7     main.<fn>' '  '
        for i in $(seq 60); do echo "00:02 +$i -1: b_test.dart: a good one"; done
        echo "00:03 +60 -2: b_test.dart: a long message [E]"
        for i in $(seq 40); do echo "  line $i of it"; done
        echo "00:03 +60 -3: b_test.dart: the last that breaks [E]"
        echo "00:03 +61 -3: b_test.dart: a good one"
        echo "00:03 +61 -3: Some tests failed."; } | sed 's/$/\r/' # as on Windows
        printf 'a text on the error channel\r\n' >&2
        exit 1 ;;
      notice) printf '00:02 +7: All tests passed!\n\nWelcome to Flutter!\n' ;;
      reason_first) # as Flutter 3.22.2 writes it for a widget test and for code that does not compile
        cat <<'END'
══╡ EXCEPTION CAUGHT BY FLUTTER TEST FRAMEWORK ╞═══════════
The following TestFailure was thrown running a test:
Expected: exactly one matching candidate
  Actual: _TextWidgetFinder:<Found 0 widgets with text "Balance 20": []>

When the exception was thrown, this was the stack:
#4      main.<anonymous closure> (file:///C:/r/test/w_test.dart:6:5)

The test description was:
  shows the balance
═══════════════════════════════════════════════════════════
00:07 +0 -1: C:/r/test/w_test.dart: shows the balance [E]
  Test failed. See exception logs above.
  The test description was: shows the balance

00:07 +0 -1: loading C:/r/test/c_test.dart
test/c_test.dart:3:26: Error: Method not found: 'noSuchFunction'.
  test('x', () => expect(noSuchFunction(1), 1));
                         ^^^^^^^^^^^^^^
00:08 +0 -2: loading C:/r/test/c_test.dart [E]
  Failed to load "C:/r/test/c_test.dart": Compilation failed for testPath=C:/r/test/c_test.dart
END
        exit 1 ;;
      stops) for i in $(seq 40); do echo "00:01 +$i: a_test.dart: number $i"; done
        echo "00:01 +41: a_test.dart: the last one that is seen" ;;
      none) echo "No tests ran." ;;
      skips_all) echo "00:02 +0 ~3: All tests skipped." ;;
      crash) echo "00:02 +7: All tests passed!"; exit 1 ;;
      changes) seq 40 >>pubspec.lock; echo "00:02 +7: All tests passed!" ;;
      undoes) git checkout -q -- pubspec.lock; echo "00:02 +7: All tests passed!" ;;
      writes_config) echo x >assets/configs/json/A.json; echo "00:02 +7: All tests passed!" ;;
      breaks_git) mv ../../.git ../../.git.off; echo "00:02 +7: All tests passed!" ;;
      rewrites) echo other >new/a.txt; echo "00:02 +7: All tests passed!" ;;
      writes) mkdir -p new; echo x >new/left_behind.txt; echo "00:02 +7: All tests passed!" ;;
    esac ;;
esac
EOF
cat >"$ROOT/bin/dart" <<'EOF'
#!/usr/bin/env bash
echo "dart $*" >>"$CALLS"
mkdir "$CALLS.busy" 2>/dev/null || echo "two at once" >>"$CALLS"
trap 'rmdir "$CALLS.busy" 2>/dev/null' EXIT
sleep "${FAKE_SLOW:-0}"
# On Windows, flutter and dart are .bat files: after Ctrl-C they ask a question, and wait for an answer.
if [[ -n "${FAKE_ASKS:-}" ]] && read -r -t 5; then echo "has a keyboard" >>"$CALLS"; fi
[[ "${FAKE_ANALYSIS:-}" != none ]] || exit 0
echo 'INFO|LINT|PREFER_CONST|C:\\r\\lib\\a.dart|1|2|3|Prefer const.'
echo 'WARNING|STATIC_WARNING|UNUSED_IMPORT|C:\\r\\lib\\a.dart|4|8|59|Unused import.'
echo 'INFO|LINT|PREFER_CONST|C:\\r\\lib\\a.dart|2|2|3|A text with |WARNING| in it.'
case "${FAKE_ANALYSIS:-}" in
  error) echo 'ERROR|COMPILE_TIME_ERROR|INVALID|C:\\r\\packages\\p\\lib\\b.dart|31|14|6|A text is not a number.'
    echo 'ERROR|COMPILE_TIME_ERROR|INVALID|C:\\r\\lib\\home\\card.dart|5|14|6|A folder with the name home.'; exit 3 ;;
  quiet) echo 'ERROR|COMPILE_TIME_ERROR|INVALID|C:\\r\\packages\\p\\lib\\b.dart|31|14|6|A text is not a number.' ;;
  many) echo "ERROR|COMPILE_TIME_ERROR|INVALID|C:\\\\r\\\\b.dart|1|14|6|$(printf 'y%.0s' $(seq 500))"
    for i in $(seq 200); do echo "ERROR|COMPILE_TIME_ERROR|INVALID|C:\\\\r\\\\b.dart|$i|14|6|error number $i."; done; exit 3 ;;
  flood) for i in $(seq 10000); do echo "ERROR|INVALID|X|C:\\\\r\\\\work\\\\repo\\\\apps\\\\lib\\\\b.dart|$i|14|6|an error."; done; exit 3 ;;
  crash) echo "the analysis server stopped" >&2; exit 255 ;;
  server_error) echo "Error from the analysis server: it could not read a file" >&2 ;; # and then exit 0
esac
exit 0
EOF
chmod +x "$ROOT"/bin/*
export PATH="$ROOT/bin:$PATH"

git init -q "$ROOT/config"
mkdir "$ROOT/config/json"
echo '{"v": 1}' >"$ROOT/config/json/A.json"
git -C "$ROOT/config" add -A
git -C "$ROOT/config" commit -qm config
git -C "$ROOT/config" branch -M main
PIN="$(git -C "$ROOT/config" rev-parse HEAD)"

file() { mkdir -p "$(dirname "$R/$1")"; echo x >"$R/$1"; }
start() { # name
  NAME="$1"
  T="$(mktemp -d "$ROOT/case.XXXX")"
  R="$T/my #1 & repo"
  export CALLS="$T/calls"
  mkdir -p "$R/tools/ci" "$R/tools/release"
  cp "$SCRIPT" "$R/tools/ci/check.sh"
  cp "$HERE/../release/get_settings.sh" "$R/tools/release/"
  printf '{\n  "repo": "%s",\n  "branch": "main",\n  "commit": "%s"\n}\n' "$ROOT/config" "$PIN" \
    >"$R/tools/release/settings-pin.json"
  printf '{\n  "flutter": "3.22.2"\n}\n' >"$R/.fvmrc"
  printf '%s\n' '# Lowest numbers' '' 'CONFIG-RULES 7' 'TESTS-APP 7' 'TESTS-PACKAGES 7' >"$R/tools/ci/lowest_tests.txt"
  file "$APP/pubspec.lock"
  echo "name: the_app" >"$R/$APP/pubspec.yaml"
  file "$APP/test/a_test.dart"
  file "$APP/test/deep/b_test.dart"
  file "$APP/test/helper.dart"
  file "$APP/test/config_lint/rules_test.dart"
  printf '%s\r\n' '# Format: rule | file' '' 'a | A.json' 'b | A.json' >"$R/$APP/test/config_lint/known_findings.txt"
  file packages/p/lib/b.dart
  file packages/p/test/p_test.dart
  file packages/p/example/test/widget_test.dart
  echo "name: p_name" >"$R/packages/p/pubspec.yaml"
  file packages/no_code/README.md
  file packages/dart_mappable_builder/lib/c.dart
  file packages/dart_mappable_builder/test/builder_test.dart
  printf '%s\n' build/ "$APP/assets/configs/" >"$R/.gitignore"
  git init -q "$R"
  git -C "$R" add -A
  git -C "$R" commit -qm app
  git clone -q "$ROOT/config" "$R/$APP/assets/configs"
}

IDS="FLUTTER CONFIG-PIN INSTALL CONFIG-RULES ANALYSIS TESTS-APP TESTS-PACKAGES CLEAN"
PASS=0 FAIL=0
run() {
  : >"$CALLS"
  OUT="$(cd "$T" && env "$@" bash "$R/tools/ci/check.sh" 2>&1)"; CODE=$?
  REPORT="$(cat "$R/$APP/build/ci/report.md" 2>/dev/null)"
}
check() {
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT)"
  fi
}
says() { check "says '$1'" grep -qF -- "$1" <<<"$OUT"; }
never_says() { check "never says '$1'" test "$(grep -cF -- "$1" <<<"$OUT")" -eq 0; }
reports() { check "report has '$1'" grep -qF -- "$1" <<<"$REPORT"; }
called() { check "called '$1'" grep -qF -- "$1" "$CALLS"; }
never_called() { check "never called '$1'" test "$(grep -cF -- "$1" "$CALLS")" -eq 0; }
result() { # ID, PASS / FAIL / NOT RUN
  check "$1 is $2" grep -qE "^$2 +$1 " <<<"$OUT"
  check "$1 is $2 in the report" grep -qE "^\| $2 \| \`$1\` \|" <<<"$REPORT"
}
only_fails() { # the IDs that fail; all others pass
  local id
  check "exit 1" test "$CODE" -eq 1
  for id in $IDS; do
    if [[ " $* " == *" $id "* ]]; then result "$id" FAIL; else result "$id" PASS; fi
  done
}

all_good() {
  local id
  start all_good
  run
  check "exit 0" test "$CODE" -eq 0
  for id in $IDS; do result "$id" PASS; done
  says "All checks passed."
  says "app tests: 7 tests ("; says "config is at the pinned commit: Newer commits on branch 'main': 0. ("
  says "no errors: 1 warning, 2 other remarks ("
  says "config rules: 7 tests, 2 known findings ("; reports "7 tests, 2 known findings"
  never_says "in no commit"
  check "no lock stays behind" test ! -e "$R/$APP/build/ci.running"
  reports "**All checks passed.**"
  reports "$(git -C "$R" rev-parse --short=9 HEAD)"
  reports "branch \`$(git -C "$R" branch --show-current)\`"
  reports "Pinned config commit: \`${PIN:0:9}\`"
  reports "Changes that are in no commit: none"
  start nothing_is_known; echo '# Format: rule | file' >"$R/$APP/test/config_lint/known_findings.txt"; run
  check "exit 0" test "$CODE" -eq 0; says "config rules: 7 tests, 0 known findings ("
  start no_list_of_known; rm "$R/$APP/test/config_lint/known_findings.txt"; run; only_fails CONFIG-RULES
}

what_is_run() {
  start what_is_run
  run
  called "flutter pub get --enforce-lockfile"
  called "test/config_lint"
  check "app tests, without the config rules" grep -qE \
    '^flutter test .* test/a_test.dart test/deep/b_test.dart$' "$CALLS"
  check "package tests, without example and generator" grep -qE \
    '^flutter test .* \.\./\.\./packages/p/test/p_test.dart$' "$CALLS"
  never_called "example/test"; never_called "builder_test"
  # On Windows, flutter is a .bat file: cmd reads these signs, also in quotes.
  check "no sign that cmd reads" test "$(grep -c '[|^&<>()%!]' "$CALLS")" -eq 0
  called "--no-fatal-warnings"; called "--format=machine"; called "--coverage --coverage-package"
  called "--coverage-package=the_app"; called "--coverage-package=p_name"
  check "no second install, and the same report text on GitHub" test \
    "$(grep -c '^flutter test --no-pub --reporter expanded' "$CALLS")" -eq 3
  check "analysis of the app and each package with code" grep -qE \
    '^dart analyze --packages=\.dart_tool/package_config\.json .* \. \.\./\.\./packages/dart_mappable_builder/lib \.\./\.\./packages/p/lib$' "$CALLS"
  start one_after_the_other; run FAKE_SLOW=0.5
  never_called "two at once"
}

wrong_flutter() {
  start wrong_flutter
  run FAKE_FLUTTER=3.24.0
  check "exit 1" test "$CODE" -eq 1
  result FLUTTER FAIL
  says "3.22.2"; says "3.24.0"
  result CONFIG-PIN PASS
  local id
  for id in INSTALL CONFIG-RULES ANALYSIS TESTS-APP TESTS-PACKAGES CLEAN; do result "$id" "NOT RUN"; done
  never_called "flutter pub"; never_called "flutter test"; never_called "dart analyze"
  never_says "All checks passed"
  start no_version_known; rm "$R/.fvmrc"; git -C "$R" commit -qam gone; run FAKE_FLUTTER=
  result FLUTTER FAIL
}

install_fails() {
  start install_fails
  run FAKE_INSTALL=1
  check "exit 1" test "$CODE" -eq 1
  result FLUTTER PASS; result CONFIG-PIN PASS; result INSTALL FAIL
  says "the lock file does not fit"; never_says "step 1 "; says "pubspec_overrides.yaml"; says "docs/release/SETUP.md"
  check "a progress line stays in its block" test -z "$(tr -cd '\r' <<<"$REPORT")"
  local id
  for id in CONFIG-RULES ANALYSIS TESTS-APP TESTS-PACKAGES; do result "$id" "NOT RUN"; done
  never_called "flutter test"; never_called "dart analyze"
  says "6 of 8 checks did not pass."
}

config_not_pinned() {
  start config_not_pinned
  echo '{"v": 2}' >"$R/$APP/assets/configs/json/A.json"
  run
  only_fails CONFIG-PIN
}

config_not_pushed() {
  start config_not_pushed
  local c="$R/$APP/assets/configs"
  echo '{"v": 2}' >"$c/json/A.json"; git -C "$c" commit -qam mine
  printf '{ "repo": "%s", "branch": "main", "commit": "%s" }\n' "$ROOT/config" "$(git -C "$c" rev-parse HEAD)" \
    >"$R/tools/release/settings-pin.json"
  run
  only_fails CONFIG-PIN
  says "Push the config commit"
}

config_has_newer_commits() {
  start config_has_newer_commits
  git clone -q "$ROOT/config" "$T/config" # its own: other tests run at the same time
  git -C "$T/config" commit -q --allow-empty -m newer
  sed "s#$ROOT/config#$T/config#" "$R/tools/release/settings-pin.json" >"$T/pin"
  mv "$T/pin" "$R/tools/release/settings-pin.json"
  run
  local text="Newer commits on branch 'main': 1. The app does not get them"
  check "exit 0" test "$CODE" -eq 0
  result CONFIG-PIN PASS
  says "$text"; reports "$text"
}

config_missing() {
  start config_missing
  mv "$R/$APP/assets/configs" "$T/away"
  run
  only_fails CONFIG-PIN
  says "get_settings.sh"
  says "there is no config in $APP/assets/configs"; never_says "$R"
}

each_check_fails_alone() {
  start rules_fail; run FAKE_RULES=fail; only_fails CONFIG-RULES
  says "some/RULES.dart: the one that breaks"
  start app_fails; run FAKE_APP=fail; only_fails TESTS-APP
  says "this is the reason"
  never_says "package:matcher"; never_says "main.<fn>"; never_says "a good one"
  # A long message does not hide the next test.
  says "line 1 of it"; never_says "line 40 of it"; says "the last that breaks"
  says "Full log: $APP/build/ci/TESTS-APP.log"
  check "the log has no \\r" test -z "$(tr -cd '\r' <"$R/$APP/build/ci/TESTS-APP.log")"
  check "short path" grep -q '^ *some/APP.dart: the one that breaks' <<<"$OUT"
  check "short path in the report" grep -q '^ *some/APP.dart: the one that breaks' <<<"$REPORT"
  # GitHub shows the report as a page. The text of a log must stay plain text there.
  check "the message stays in its block" test -z "$(sed '1,/^### TESTS-APP/d' <<<"$REPORT" | grep -v '^    ' | grep .)"
  says "~\\a.txt ~/b.txt"; reports "~\\a.txt ~/b.txt"
  says "~/c.txt ~:~/d.txt"
  says "~\\e.txt ~/f.txt"; reports "~\\e.txt ~/f.txt"
  start packages_fail; run FAKE_PACKAGES=fail; only_fails TESTS-PACKAGES
}

reasons() {
  start analysis_error; run FAKE_ANALYSIS=error; only_fails ANALYSIS
  says "C:/r/packages/p/lib/b.dart:31: A text is not a number."
  says "C:/r/lib/home/card.dart:5: A folder with the name home."
  never_says "Unused import."
  start reason_first; run FAKE_APP=reason_first; only_fails TESTS-APP
  says 'Found 0 widgets with text "Balance 20"'; never_says "#4 "
  says "Method not found"; says "expect(noSuchFunction(1), 1)"
}

no_false_pass_of_the_analysis() {
  start analysis_error_with_exit_0; run FAKE_ANALYSIS=quiet; only_fails ANALYSIS
  start analysis_crash; run FAKE_ANALYSIS=crash; only_fails ANALYSIS
  says "the analysis server stopped"; reports "the analysis server stopped"
  start analysis_server_has_an_error; run FAKE_ANALYSIS=server_error; only_fails ANALYSIS
  says "it could not read a file"; never_says "Unused import."
}

no_false_pass_of_the_tests() {
  start tests_stop_without_a_result; run FAKE_APP=stops; only_fails TESTS-APP
  says "the last one that is seen"
  start no_tests_ran; run FAKE_PACKAGES=none; only_fails TESTS-PACKAGES
  start all_tests_skipped; run FAKE_APP=skips_all; only_fails TESTS-APP
  start passed_but_exit_1; run FAKE_RULES=crash; only_fails CONFIG-RULES
  # flutter test without a file name would run the app tests a second time.
  start no_package_tests; rm "$R/packages/p/test/p_test.dart"; git -C "$R" commit -qam gone
  run; only_fails TESTS-PACKAGES
}

no_false_pass_when_git_fails() { # it then shows no changes, before and after
  start git_stops_during_the_run; run FAKE_APP=breaks_git; only_fails CLEAN
  start git_does_not_work; mv "$R/.git" "$T/away"; run
  check "exit 2" test "$CODE" -eq 2; never_says "All checks passed"; never_called "flutter test"
}

no_false_failure() {
  # On a new machine, Flutter ends a command with a welcome text.
  start text_after_the_result; run FAKE_APP=notice
  check "exit 0" test "$CODE" -eq 0
  says "app tests: 7 tests ("
  start no_remarks; run FAKE_ANALYSIS=none
  check "exit 0" test "$CODE" -eq 0
  says "0 warnings, 0 other remarks"
  # Git sets this for a hook. The config folder is another repo.
  start from_a_git_hook; run GIT_DIR="$R/.git"
  check "exit 0" test "$CODE" -eq 0
}

two_problems_in_one_run() {
  start two_problems; run FAKE_ANALYSIS=error FAKE_PACKAGES=fail
  only_fails ANALYSIS TESTS-PACKAGES
  says "2 of 8 checks did not pass."
  reports "**2 of 8 checks did not pass.**"
}

skipped_tests_are_shown() {
  start skipped; run FAKE_APP=skip
  check "exit 0" test "$CODE" -eq 0
  says "7 tests, 2 skipped"; reports "7 tests, 2 skipped"
}

lowest() { # ID, its new line. Without sed -i, because that is different on a Mac
  local file="$R/tools/ci/lowest_tests.txt" others
  others="$(grep -v "^$1 " "$file")"
  printf '%s\n%b\n' "$others" "$2" >"$file"
}
fewer_tests_than_before() { # a merge can lose test files, and all that are left pass
  local id
  for id in CONFIG-RULES TESTS-APP TESTS-PACKAGES; do
    start "fewer $id"; lowest "$id" "$id 8"; run
    only_fails "$id"
    says "Only 7 tests ran and passed, but at least 8 must."; says "tools/ci/lowest_tests.txt"
    reports "Only 7 tests ran and passed, but at least 8 must."
    # Else the log ends with "All tests passed!", and nobody knows why this is red.
    check "the reason is the end of the log" grep -q "^    Only 7 tests ran" <<<"$REPORT"
  done
  start skipped_do_not_count; lowest TESTS-APP "TESTS-APP 8"; run FAKE_APP=skip
  only_fails TESTS-APP
  says "Only 7 tests ran and passed (2 skipped), but at least 8 must."
  start more_than_before; lowest TESTS-APP "TESTS-APP 6"; run
  check "exit 0" test "$CODE" -eq 0
  says "app tests: 7 tests, lowest 6 ("
  start windows_line_ends
  printf '%s\r\n' 'CONFIG-RULES 7' 'TESTS-APP 7' 'TESTS-PACKAGES 7' >"$R/tools/ci/lowest_tests.txt"; run
  check "exit 0" test "$CODE" -eq 0
}

no_lowest_number() { # then nobody knows if tests are missing
  local line
  start no_file; rm "$R/tools/ci/lowest_tests.txt"; run
  only_fails CONFIG-RULES TESTS-APP TESTS-PACKAGES
  says "tools/ci/lowest_tests.txt must have one line with TESTS-APP and its number"
  for line in "" "#TESTS-APP 7" "TESTS-APP" "TESTS-APP 0" "TESTS-APP 07" "TESTS-APP x" "TESTS-APP 7 or 8" "TESTS-APP 7\nTESTS-APP 9"; do
    start "line '$line'"; lowest TESTS-APP "$line"; run
    only_fails TESTS-APP
    says "tools/ci/lowest_tests.txt must have one line with TESTS-APP and its number"
  done
}

files_that_a_test_changes() {
  start a_test_changes_a_file; run FAKE_APP=changes; only_fails CLEAN
  says "$APP/pubspec.lock"; says "> +40"; says "before the next run"
  start a_test_undoes_my_change; echo mine >>"$R/$APP/pubspec.lock"
  run FAKE_APP=undoes; only_fails CLEAN
  says "$APP/pubspec.lock"
  start a_test_changes_the_config; run FAKE_APP=writes_config; only_fails CLEAN
  says "json/A.json"
  start the_same_from_a_git_hook; run GIT_DIR="$R/.git" FAKE_APP=writes_config; only_fails CLEAN
  start the_install_changes_a_file; run FAKE_INSTALL=changes; only_fails CLEAN
}

files_of_the_developer() {
  start a_test_leaves_a_file; run FAKE_PACKAGES=writes; only_fails CLEAN
  says "> ?? $APP/new/left_behind.txt"; never_says "4294967295" # the number of an empty list
  # The report shows the end of the log. My own files must not push the reason out.
  start many_own_files
  for i in $(seq 20); do file "$APP/own/$i.txt"; done
  run FAKE_PACKAGES=writes; only_fails CLEAN
  reports "> ?? $APP/new/left_behind.txt"; never_says "own/7.txt"
  # Git warns about line endings in a changed file. That is not the problem.
  start no_other_warning; git -C "$R" config core.safecrlf warn
  echo mine >>"$R/$APP/pubspec.lock"
  run FAKE_PACKAGES=writes; only_fails CLEAN
  never_says "will be replaced"
  start own_changes_are_fine
  echo mine >>"$R/$APP/pubspec.lock"; file "$APP/new/a.txt"; file "$APP/new/b.txt"
  rm "$R/packages/no_code/README.md"
  run
  check "exit 0" test "$CODE" -eq 0
  reports "Changes that are in no commit: 4 files"
  says "Changes that are in no commit: 4 files"
  start own_changed_file_changes_again
  echo mine >>"$R/$APP/pubspec.lock"; for i in $(seq 20); do file "$APP/own/$i.txt"; done
  run FAKE_APP=changes; only_fails CLEAN
  reports "$APP/pubspec.lock"; never_says "own/7.txt"
  start own_new_file_changes; file "$APP/new/a.txt"; file "-x"
  run FAKE_APP=rewrites; only_fails CLEAN
  says "new/a.txt"
}

coverage() {
  start coverage; run
  says "app 25%"; says "packages 100%"
  reports "app 25% (1 of 4)"; reports "packages 100% (2 of 2)"; never_says "Not all tests ran"
  # A test file that does not compile loads no code: the number is then too high.
  start coverage_after_a_failure; run FAKE_APP=fail
  says "app 25%"; says "Not all tests ran and passed"; reports "Not all tests ran and passed"
}

full_log_on_github() {
  start full_log_on_github
  run GITHUB_ACTIONS=true FAKE_APP=fail
  says "::group::Full log of TESTS-APP"; says "a good one"; says "line 40 of it"
  check "the group ends on its own line" grep -qx '::endgroup::' <<<"$OUT"
  never_says "Full log of TESTS-PACKAGES"; never_says "Full log: "
}

many_errors() {
  start many_errors; run FAKE_ANALYSIS=many; only_fails ANALYSIS
  says "error number 1."; never_says "error number 200."
  says "121 more lines"; reports "121 more lines"
  check "long lines are cut" test "$(awk 'length > 320' <<<"$OUT" | grep -c .)" -eq 0
  # One broken package can give thousands. The screen must not stand still then.
  local from=$SECONDS
  start very_many_errors; run FAKE_ANALYSIS=flood; only_fails ANALYSIS
  says "9920 more lines"
  check "less than a minute" test $((SECONDS - from)) -lt 60
}

github_summary() {
  start github_summary
  echo "from an earlier step" >"$T/summary"
  run GITHUB_STEP_SUMMARY="$T/summary" FAKE_APP=fail
  check "keeps the text before it" grep -q "from an earlier step" "$T/summary"
  check "has the report" grep -qF "| FAIL | \`TESTS-APP\` |" "$T/summary"
}

old_report_is_gone() {
  start old_report
  run FAKE_APP=fail
  run
  check "exit 0" test "$CODE" -eq 0
  check "no old failure" test "$(grep -c FAIL <<<"$REPORT")" -eq 0
  says "app 25%"
  run FAKE_INSTALL=1
  says "Lines that the tests run: not known"
}

no_keyboard() { # nobody sees a question of a program, because its text goes into the log
  start no_keyboard
  run FAKE_ASKS=yes < <(yes)
  check "exit 0" test "$CODE" -eq 0
  never_called "has a keyboard"
}

two_runs_at_once() { # code analysis next to tests in the same folder can stop early
  start two_runs_at_once; run; local first="$REPORT"
  mkdir "$R/$APP/build/ci.running"
  run
  check "exit 2" test "$CODE" -eq 2
  says "Another run"; says "build/ci.running"; never_called "flutter"
  check "leaves the report of the other run" test "$REPORT" = "$first"
  check "leaves the lock of the other run" test -d "$R/$APP/build/ci.running"
}

wrong_option() {
  start wrong_option
  OUT="$(bash "$R/tools/ci/check.sh" --fast 2>&1)"; CODE=$?
  check "exit 2" test "$CODE" -eq 2
  says "--fast"
}

# Each test has its own folder, so some can run side by side.
TESTS=(all_good what_is_run wrong_flutter install_fails config_not_pinned config_not_pushed config_missing config_has_newer_commits
  each_check_fails_alone reasons no_false_pass_of_the_analysis no_false_pass_of_the_tests
  no_false_pass_when_git_fails no_false_failure two_problems_in_one_run skipped_tests_are_shown
  fewer_tests_than_before no_lowest_number
  files_that_a_test_changes files_of_the_developer coverage full_log_on_github many_errors github_summary old_report_is_gone no_keyboard two_runs_at_once wrong_option)
mkdir "$ROOT/results"
for t in "${TESTS[@]}"; do
  [[ -z "${ONLY:-}" || "$ONLY" == "$t" ]] || continue
  while [[ "$(jobs -rp | wc -l)" -ge "${JOBS:-6}" ]]; do wait -n; done
  ("$t"; echo "$PASS $FAIL" >"$ROOT/results/$t") &
done
wait
passed=0 failed=0
for t in "${TESTS[@]}"; do
  [[ -z "${ONLY:-}" || "$ONLY" == "$t" ]] || continue
  if read -r p f 2>/dev/null <"$ROOT/results/$t"; then
    passed=$((passed + p)) failed=$((failed + f))
  else
    echo "FAIL: $t stopped without a result"; failed=$((failed + 1))
  fi
done
echo "$passed passed, $failed failed"
[[ "$failed" -eq 0 && "$passed" -gt 0 ]]
