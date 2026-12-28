#!/usr/bin/env bash
# Checks the source code: config, install, code analysis and all tests. GitHub
# runs this after each push. Run it yourself before you push:
#   bash tools/ci/check.sh
# It goes on after a failure, so one run shows all problems. It takes some
# minutes. The report is in apps/health_campaign_field_worker_app/build/ci.
set -uo pipefail
[[ "${BASH_VERSINFO[0]}" -ge 5 ]] || { echo "This needs bash 5. On a Mac: brew install bash" >&2; exit 2; }
unset $(git rev-parse --local-env-vars) # set in a git hook: git then answers for the wrong repo

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP=apps/health_campaign_field_worker_app
OUT=build/ci # not the full path: cmd on Windows would read an & in it
LOWEST=tools/ci/lowest_tests.txt
IDS=(FLUTTER CONFIG-PIN INSTALL CONFIG-RULES ANALYSIS TESTS-APP TESTS-PACKAGES CLEAN)
# Tests that do not run here, as patterns for find:
# - example apps of the packages
# - dart_mappable_builder: tests a code generator that is not in the APK, and
#   needs a package that the app does not have
NOT_HERE=(-not -path '*/example/*' -not -path '*/dart_mappable_builder/*')

[[ $# -eq 0 ]] || { echo "check: unknown option '$1'. Use no options." >&2; exit 2; }
cd "$REPO/$APP" && mkdir -p build || exit 2
# Code analysis that runs next to tests in the same folder can stop early, and
# then still shows no error. So only one run at a time.
mkdir "$OUT.running" 2>/dev/null ||
  { echo "Another run is active in this folder. If not, delete $APP/$OUT.running" >&2; exit 2; }
trap 'rmdir "$OUT.running" 2>/dev/null' EXIT
rm -rf "${OUT:?}" && mkdir -p "$OUT" || exit 2

declare -A state text
note="" # what a check adds to its line in the report

check() { # ID, what is right when it passes, what to do when it fails, command
  local id="$1" good="$2" todo="$3" from=$SECONDS log="$OUT/$1.log"; shift 3
  note=""
  # No keyboard: on Windows, a .bat file asks a question after Ctrl-C. It would
  # be in the log, so nobody can see it, and the script would wait.
  if "$@" </dev/null >"$log" 2>&1; then
    state[$id]=PASS text[$id]="$good${note:+: $note}"
  else
    state[$id]=FAIL text[$id]="$todo"
  fi
  printf '%-8s %-15s %s (%s s)\n' "${state[$id]}" "$id" "${text[$id]}" "$((SECONDS - from))"
  [[ "${state[$id]}" == FAIL ]] || return
  cause "$id"
  if [[ -z "${GITHUB_ACTIONS:-}" ]]; then
    echo "    Full log: $APP/$OUT/$id.log"
  else # nobody can open that file there
    echo "::group::Full log of $id"; cat "$log"; printf '\n::endgroup::\n'
  fi
}

# The lines of a log that say what is wrong: each failed test with the start of
# its message, errors of the analysis, or else the end of the log. Four spaces
# before each line, so that the report shows them as they are. People share the
# report, so the home folder (with a name in it) becomes ~.
cause() { # ID
  local log="$OUT/$1.log" lines root
  lines="$(awk '
      /^[0-9:]+ \+[0-9]/ { left = 0 }
      # Flutter writes these reasons before the name of the test.
      /EXCEPTION CAUGHT BY/ { left = 15; next }
      /\.dart:[0-9]+:[0-9]+: Error: / { left = 15 }
      / \[E\]$/ { sub(/^[^+]*\+[0-9]+( ~[0-9]+)?( -[0-9]+)?: /, ""); sub(/ \[E\]$/, ""); print; left = 15; next }
      # Not where it is in the code.
      /^  (package|dart):|\.dart [0-9]+:[0-9]+ |^When the exception was thrown/ { left = 0 }
      left > 0 && NF { print; left-- }' "$log"
    sed -nE '/^Error from the analysis server/p; s/^ERROR\|[^|]*\|[^|]*\|([^|]*)\|([0-9]+)\|[0-9]+\|[0-9]+\|(.*)$/\1:\2: \3/p' "$log")"
  [[ -n "$lines" ]] || lines="$(tail -n 15 "$log")"
  # First cut, then change the text: that is slow for thousands of lines.
  lines="$(awk 'NR <= 80 { print substr($0, 1, 2000) }
    END { if (NR > 80) print "... and " NR - 80 " more lines" }' <<<"$lines")"
  root="$(cygpath -m "$REPO" 2>/dev/null || echo "$REPO")/"
  lines=${lines//'\\'/'/'} # the analysis writes C:\\x\\y on Windows
  lines=${lines//"$root"/} lines=${lines//"$REPO/"/}
  tr -d '\r' <<<"$lines" | cut -c 1-300 | sed 's/^/    /' |
    sed -E 's#([^[:alnum:]_.-])([A-Za-z]:|(/mnt)?/[a-z])?[\\/]+([Uu]sers|home)[\\/]+[^\\/:]+#\1~#g'
}

flutter_version() {
  local want have
  want="$(sed -nE 's/.*"flutter"[^"]*"([^"]+)".*/\1/p' "$REPO/.fvmrc")"
  have="$(flutter --version --machine | sed -nE 's/.*"frameworkVersion"[^"]*"([^"]+)".*/\1/p')"
  note="$have"
  [[ -n "$want" && "$have" == "$want" ]] && return
  echo "This repo needs Flutter '$want' (file .fvmrc). This machine has '$have'."
  return 1
}

config_pin() {
  bash "$REPO/tools/release/get_settings.sh" --check || return 1
  note="$(sed -n 2p "$OUT/CONFIG-PIN.log")" # how many newer commits the branch has
}

run_tests() { # ID, then the test files
  local id="$1" result ran skipped lowest; shift
  [[ $# -gt 0 ]] || { echo "There are no test files."; return 1; }
  # Without --reporter the text differs on GitHub.
  flutter test --no-pub --reporter expanded --coverage "${our_packages[@]}" \
    --coverage-path "$OUT/$id.lcov" "$@" 2>&1 | tr -d '\r' || return 1
  # A run that stops early can end without an error, but not with this line.
  result="$(grep ': All tests passed!$' "$OUT/$id.log")"
  [[ "$result" =~ \+([0-9]+)(\ ~([0-9]+))?: ]] || return 1
  ran="${BASH_REMATCH[1]}" skipped="${BASH_REMATCH[3]:-}"
  note="$ran tests${skipped:+, $skipped skipped}"
  # When a merge loses test files, all tests that are left still pass.
  lowest="$(tr -d '\r' <"$REPO/$LOWEST" | sed -nE "s/^$id ([1-9][0-9]*)$/\1/p")"
  # todo is the one of check(): here the code and the tests are not the problem.
  if [[ ! "$lowest" =~ ^[0-9]+$ ]]; then
    todo="$LOWEST must have one line with $id and its number"
  elif [[ "$ran" -lt "$lowest" ]]; then
    todo="Only $ran tests ran and passed${skipped:+ ($skipped skipped)}, but at least $lowest must. Put the missing tests back. Removed on purpose? Then change the number in $LOWEST"
  else
    [[ "$ran" -eq "$lowest" ]] || note+=", lowest $lowest"
    return 0
  fi
  echo "$todo"
  return 1
}

config_rules() {
  local known
  run_tests CONFIG-RULES "${rule_tests[@]}" || return 1
  # A new line there also makes a red rule green. So people must see that the list gets longer.
  known="$(grep -c '^[^#]*|' test/config_lint/known_findings.txt)"
  [[ -n "$known" ]] || return 1 # no such file. With 0 lines, grep also ends with an error
  note+=", $known known findings"
}

analysis() {
  local log="$OUT/ANALYSIS.log" warnings
  dart analyze --packages=.dart_tool/package_config.json --format=machine --no-fatal-warnings \
    . "${package_code[@]}" || return 1
  warnings="$(grep -c '^WARNING|' "$log")"
  [[ "$warnings" == 1 ]] && note="1 warning" || note="$warnings warnings"
  note+=", $(grep -c '^INFO|' "$log") other remarks"
  # After an error of its own it can still end with 0.
  ! grep -qE '^(ERROR\||Error from the analysis server)' "$log"
}

changes() { # all that is in no commit; the file names last, so that a report shows them
  git -C "$REPO" -c core.safecrlf=false diff HEAD && # no warning about line endings
    { [[ ! -e assets/configs/.git ]] || git -C assets/configs status --porcelain; } &&
    git -C "$REPO" status --porcelain --untracked-files=all &&
    { # A number for the content of each file: my own changed file can change again. Never an empty list.
      { git -C "$REPO" diff -z --name-only HEAD; git -C "$REPO" ls-files -z --others --exclude-standard; } |
        (cd "$REPO" && xargs -0 cksum -- .fvmrc)
      true # a deleted file has no content
    } 2>/dev/null
}
nothing_changed() {
  local after; after="$(changes)" || return 1
  [[ "$after" != "$before" ]] || return 0
  echo "What is different in 'git diff' and 'git status' (< before, > after):"
  diff <(echo "$before") <(echo "$after") | grep '^[<>]'
  return 1
}

coverage() { # of lines in files that a test loads, without generated code
  cat "$OUT"/*.lcov 2>/dev/null | tr -d '\r' | awk '
    /^SF:/ { f = substr($0, 4); gsub(/\\/, "/", f); own = f !~ /\.(g|gr|gm|freezed|mapper)\.dart$/
             side = f ~ /(^|\/)packages\// ? "packages" : "app"; sub(/.*\/packages\//, "", f) }
    /^DA:/ && own { split(substr($0, 4), d, ","); k = side "/" f ":" d[1]
             if (!(k in seen)) { seen[k]; all[side]++ }
             if (d[2] > 0 && !(k in hit)) { hit[k]; run[side]++ } }
    function part(s) { return s " " int(100 * run[s] / all[s]) "% (" run[s] + 0 " of " all[s] ")" }
    END { if (all["app"]) t = part("app"); if (all["packages"]) t = t (t ? ", " : "") part("packages")
          print t ? t : "not known" }'
}

find_tests() { find "$@" -name '*_test.dart' | sort; }
mapfile -t rule_tests < <(find_tests test/config_lint)
mapfile -t app_tests < <(find_tests test -not -path 'test/config_lint/*')
mapfile -t package_tests < <(find_tests ../../packages "${NOT_HERE[@]}")
mapfile -t package_code < <(find ../../packages -mindepth 2 -maxdepth 2 -name lib | sort)
# One option for each package: cmd on Windows would read the | of one long pattern.
mapfile -t our_packages < <(sed -nE 's/^name:[[:space:]]*([a-z0-9_]+).*/--coverage-package=\1/p' \
  pubspec.yaml ../../packages/*/pubspec.yaml 2>/dev/null)

commit="$(git rev-parse --short=9 HEAD)"
branch="${GITHUB_REF_NAME:-$(git branch --show-current)}"
config="$(sed -nE 's/.*"commit"[^"]*"([0-9a-f]{9}).*/\1/p' "$REPO/tools/release/settings-pin.json")"
before="$(changes)" || { echo "check: git cannot read this repo." >&2; exit 2; }
uncommitted="$(git -C "$REPO" status --porcelain --untracked-files=all | grep -c .)"
echo "Commit $commit, branch ${branch:-none}, pinned config commit $config. This takes some minutes."

check FLUTTER "Flutter version" "Use the Flutter version in .fvmrc, see docs/release/SETUP.md" flutter_version
check CONFIG-PIN "config is at the pinned commit" "Put the config at the pinned commit, or change the pin" config_pin
if [[ "${state[FLUTTER]}" == PASS ]]; then
  check INSTALL "pubspec.lock fits" "Delete an old pubspec_overrides.yaml, or run 'flutter pub get' and look at pubspec.lock. See docs/release/SETUP.md" \
    flutter pub get --enforce-lockfile
fi
if [[ "${state[INSTALL]:-}" == PASS ]]; then
  check CONFIG-RULES "config rules" "The config and the app do not fit together. Correct one of them" config_rules
  check ANALYSIS "code analysis, no errors" "Correct the errors" analysis
  check TESTS-APP "app tests" "Correct the code or the test" run_tests TESTS-APP "${app_tests[@]}"
  # From the app folder, so that the packages use the versions of the app.
  check TESTS-PACKAGES "package tests" "Correct the code or the test" run_tests TESTS-PACKAGES "${package_tests[@]}"
  check CLEAN "the checks changed no file" "A test wrote these files, or you saved them during the run. Undo that before the next run" nothing_changed
fi

bad=0
for id in "${IDS[@]}"; do
  if [[ -z "${state[$id]:-}" ]]; then
    state[$id]="NOT RUN" text[$id]="an earlier check must pass first"
    printf '%-8s %-15s %s\n' "NOT RUN" "$id" "${text[$id]}"
  fi
  [[ "${state[$id]}" == PASS ]] || bad=$((bad + 1))
done
covered="$(coverage)"
# A test file that does not compile loads no code, and then the number is too high.
[[ "${state[TESTS-APP]} ${state[TESTS-PACKAGES]}" == "PASS PASS" ]] || covered+=". Not all tests ran and passed"
open="none"
[[ "$uncommitted" -eq 0 ]] || open="$uncommitted files. GitHub does not have them"
result="All checks passed."
[[ "$bad" -eq 0 ]] || result="$bad of ${#IDS[@]} checks did not pass."

{
  echo "## Source checks"
  echo
  echo "**$result**"
  echo
  echo "| Result | Check | |"
  echo "| --- | --- | --- |"
  for id in "${IDS[@]}"; do echo "| ${state[$id]} | \`$id\` | ${text[$id]} |"; done
  echo
  echo "- Commit: \`$commit\`, branch \`${branch:-none}\`"
  echo "- Pinned config commit: \`$config\`"
  echo "- Changes that are in no commit: $open"
  echo "- Lines that the tests run, in the files that they load: $covered"
  for id in "${IDS[@]}"; do
    [[ "${state[$id]}" == FAIL ]] || continue
    printf '\n### %s\n\n' "$id"
    cause "$id"
  done
} >"$OUT/report.md"
[[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || cat "$OUT/report.md" >>"$GITHUB_STEP_SUMMARY"

echo "Lines that the tests run: $covered"
[[ "$uncommitted" -eq 0 ]] || echo "Changes that are in no commit: $open"
echo "Report: $APP/$OUT/report.md"
echo "$result"
[[ "$bad" -eq 0 ]]
