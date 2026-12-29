#!/usr/bin/env bash
# Reads one built APK and says what is in it: package, version, signing key,
# server, Firebase project, app commit, permissions and config, and if that
# commit is green on GitHub. It only informs. The report is next to the APK.
# Passed? Then one more line says how many changes of other branches are not
# decided yet. That line never changes the result.
#   bash tools/release/check_apk.sh <state> <name>+<number> [APK]
#   bash tools/release/check_apk.sh --save <state> <APK that phones already run>
# Without a file name it takes the last release build. --save fills the private
# file tools/apk-values.env. See "Check your APK" in docs/release/SETUP.md.
# Exit code: 0 all passed, 1 not passed, 2 could not start.
set -uo pipefail
[[ "${BASH_VERSINFO[0]}" -ge 5 ]] || { echo "This needs bash 5. On a Mac: brew install bash" >&2; exit 2; }

# Other programs print folders, names and addresses. So only channels 3 and 4
# lead to the screen. They also get no keyboard: on Windows, a .bat file asks a
# question after Ctrl-C. Nobody can see it here, and the script would wait.
exec 3>&1 4>&2 </dev/null >/dev/null 2>&1
say() { printf '%s\n' "$*" >&3; }
stop() { printf 'check_apk: %s\n' "$*" >&4; exit 2; }
use() {
  stop "Use: check_apk.sh <state> <name>+<number> [APK]
   or: check_apk.sh --save <state> <APK that phones already run>
A state is for example bauchi-uat, and a version 2.2.130+130."
}

unset $(git rev-parse --local-env-vars) # set in a git hook: git then answers for the wrong repo
export LC_ALL=C
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP=apps/health_campaign_field_worker_app
VALUES="$REPO/tools/apk-values.env"
CONFIG="$REPO/$APP/assets/configs"
IN_APK=assets/flutter_assets
# Not from "origin": that can be a fork, or a folder.
ON_GITHUB=HCM-NIGERIA-GO-DEEP/health-campaign-field-worker-app
CHECKS=9
API=https://api.github.com
source "$REPO/tools/release/read_zip.sh" || stop "There is no tools/release/read_zip.sh"
source "$REPO/tools/release/read_apk.sh" || stop "There is no tools/release/read_apk.sh"

save=no
if [[ "${1:-}" == --save ]]; then
  [[ $# -eq 3 ]] || use
  save=yes state="$2" apk="$3"
else
  [[ "${1:-}" != -* ]] || use
  state="${1:-}" version="${2:-}" apk="${3:-$REPO/$APP/build/app/outputs/flutter-apk/app-release.apk}"
fi
case "$apk" in /* | [A-Za-z]:*) ;; *) apk="$PWD/$apk" ;; esac
[[ "$save" == yes ]] || rm -f "$apk.report.md" # an old one must not look like the result of this run
[[ "$state" =~ ^[a-z0-9-]+$ ]] || use
[[ "$save" == yes || ( $# -le 3 && "$version" =~ ^[0-9]+(\.[0-9]+)*\+[0-9]+$ ) ]] || use

# --- Start: what can stop the script ---

# The names in the temporary folder are short and have no spaces, because
# apksigner is a .bat file on Windows.
work="" list=""
# The only job is the list of the other branches. Minus: with all programs below it.
trap 'for job in $(jobs -p); do kill -- "-$job"; done; [[ -z "$work" ]] || rm -rf "${work:?}" ${list:+"$list"}' EXIT
trap 'exit 130' INT TERM HUP
work="$(mktemp -d)" && cd "$work" && work="$PWD" || stop "There is no temporary folder" # TMPDIR can be a relative path

see="See 'Check your APK' in SETUP.md"
[[ "$save" == yes || -f "$VALUES" ]] || stop "There is no tools/apk-values.env. $see"
tr -d '\r' <"$VALUES" >values
parts="$(grep -cxF "[$state]" values)"
if [[ "$save" == yes ]]; then
  [[ "$parts" -eq 0 ]] || stop "[$state] exists already. Change it by hand"
elif [[ "$parts" -eq 0 ]]; then
  stop "No part [$state]. Parts: $(sed -nE 's/^\[([a-z0-9-]+)\]$/\1/p' values | paste -sd , - | sed 's/,/, /g'). $see"
elif [[ "$parts" -ne 1 ]]; then
  stop "[$state] is there twice. $see"
fi
awk -v part="[$state]" '/^\[/ { on = $0 == part; next } on' values >part
rm values # it has all states, and nothing cleans up when a window is closed on Windows
# People change that file by hand too. env_value skips a line that it cannot read, and takes the first of two.
awk -F= '/^[ \t]*(#|$)/ { next } !/^[A-Z0-9_]+=/ || seen[$1]++ { bad = 1 } END { exit bad }' part ||
  stop "[$state] has a line that is not KEY=value, or a key twice. $see"

no_apk="This file is not an APK, or it cannot be read"
[[ -f "$apk" ]] || stop "There is no such APK. Build it first"
can_read_zip || stop "There is no 'unzip' here"
cp "$apk" app.apk && zip_names app.apk >names && grep -qxF AndroidManifest.xml names || stop "$no_apk"

default_sdk "$REPO/$APP"
tools="$(find_build_tools)" && AAPT2="$(tool_path "$tools" aapt2)" && APKSIGNER="$(tool_path "$tools" apksigner)" ||
  stop "No Android build tools. Set ANDROID_HOME"
"$APKSIGNER" --version || stop "$(no_java)"

# --- Read the APK ---

# Prints package, version name, version number and fingerprint of the key, one in
# each line. read_apk stops at the first problem, and then does not say
# what it has read. So the values are printed when it stops.
WORK_DIR=. APK_PATH=app.apk
identity() (
  APK_PACKAGE="" APK_VERSION="" APK_VERSION_CODE="" APK_CERT=""
  trap 'printf "%s\n" "$APK_PACKAGE" "$APK_VERSION" "$APK_VERSION_CODE" "$APK_CERT"' EXIT
  read_apk
)
read_package() { # sets package, name and number. Empty: not readable
  { read -r package; read -r name; read -r number; } < <(APKSIGNER=false identity)
  [[ "$package" =~ ^[A-Za-z0-9_.]+$ ]] || package=""
  [[ "$name $number" =~ ^[0-9A-Za-z.-]+\ [0-9]+$ ]] || name="" number=""
}
# With a made-up package and version, so that a strange one does not look like a bad signature.
made_up() { echo "package: name='x' versionCode='1' versionName='1'"; }
read_key() { # sets fingerprint. Empty: the signature is not valid, or there is not one signer
  fingerprint="$(AAPT2=made_up identity | sed -n 4p)"
  [[ "$fingerprint" =~ ^[0-9a-f]{64}$ ]] || fingerprint=""
}
read_dotenv() { zip_file app.apk "$IN_APK/.env" | sed $'1s/^\xef\xbb\xbf//' >dotenv; } # a byte order mark: the app drops it too

only_one() { # pattern: prints the one text in the compiled code that fits it
  local found; found="$(grep -aoE "$1" libapp.so | sort -u)"
  [[ -n "$found" && "$found" != *$'\n'* ]] && printf '%s' "$found"
}
# True if this is a text of its own in the compiled code, not only a part of a
# longer one. Dart writes the length in front of each text: for less than 64
# characters it is one byte, 128 + 2 x length. If a new Flutter version changes
# that, a good APK fails here, but a wrong one does not pass.
alone() { grep -aqF -- "$(printf "\\x$(printf %x $((128 + 2 * ${#1})))")$1" libapp.so; }
read_firebase() { # sets app_id, api_key and project. If they are not right: problem
  local bucket sender
  zip_file app.apk lib/arm64-v8a/libapp.so >libapp.so || { problem="no 64-bit code"; return 1; }
  app_id="$(only_one '1:[0-9]{6,}:android:[0-9a-f]{16,}')" && api_key="$(only_one 'AIza[0-9A-Za-z_-]{35}')" &&
    bucket="$(only_one '[a-z0-9-]+\.(appspot\.com|firebasestorage\.app)')" ||
    { problem="not one app ID, API key and bucket"; return 1; }
  sender="${app_id#1:}" sender="${sender%%:*}" project="${bucket%%.*}"
  # The code also has the sender ID and the project as values of their own. If
  # not, those two values are of another project.
  alone "$sender" && alone "$project" || { problem="values of two projects"; return 1; }
}

# --- Save the values of an APK ---

if [[ "$save" == yes ]]; then
  read_package; [[ -n "$package" && -n "$name" ]] || stop "$no_apk"
  read_key; [[ -n "$fingerprint" ]] || stop "The signature is not valid"
  read_firebase || stop "Firebase in this APK: $problem"
  read_dotenv
  saved=0 missing=""
  put() { # key, value. In quotes, because env_value ends other values at a #
    if [[ -n "$2" ]]; then saved=$((saved + 1)); else missing+=", $1"; return; fi
    printf '%s="%s"\n' "$1" "$2" >>new_part
  }
  put PACKAGE "$package"
  put KEY_SHA256 "$fingerprint"
  for key in BASE_URL TENANT_ID ENV_NAME; do put "$key" "$(env_value "$key" dotenv)"; done
  put FIREBASE_PROJECT "$project"
  put FIREBASE_APP_ID "$app_id"
  put FIREBASE_API_KEY "$api_key"
  umask 077
  {
    [[ -s "$VALUES" ]] || printf '# Private values of each state, for tools/release/check_apk.sh. Never commit this file.\n'
    printf '\n[%s]\n' "$state"
    cat new_part
  } >>"$VALUES" || stop "tools/apk-values.env could not be written"
  say "Saved $saved values for [$state] in tools/apk-values.env, from version $name ($number). They are not shown."
  [[ -z "$missing" ]] || say "Not in this APK: ${missing#, }"
  exit 0
fi

# --- The checks ---

failed="" not_run="" passed=0 more=""
result() { # ID, PASS / FAIL / NOT RUN, text
  printf '%-8s %-9s %s\n' "$2" "$1" "$3" >&3
  printf -- '- %s `%s`: %s\n' "$2" "$1" "$3" >>lines
  case "$2" in
    PASS) passed=$((passed + 1)) ;;
    FAIL) failed+=", $1" ;;
    *) not_run+=", $1" ;;
  esac
}

# Compares values of the APK with the values file. Shows only their names. A
# caller can put one more fault into "more".
compare() { # ID, text of a PASS, text of a FAIL, then for each value: key in the file, name, value in the APK
  local id="$1" good="$2" bad="$3" want have differs="" empty="" text="${more:+; $more}"; shift 3
  while [[ $# -gt 0 ]]; do
    want="$(env_value "$1" part)" have="$3"
    # Other tools write a fingerprint with colons and capital letters.
    [[ "$1" != KEY_SHA256 ]] || want="${want//[: ]/}" want="${want,,}"
    if [[ -z "$want" ]]; then empty+=", $1 is empty"
    elif [[ "$want" != "$have" ]]; then differs+=", $2"; fi
    shift 3
  done
  [[ -z "$differs" ]] || text+="; $bad${differs#, }"
  [[ -z "$empty" ]] || text+="; ${empty#, } in tools/apk-values.env"
  if [[ -z "$text" ]]; then result "$id" PASS "$good"; else result "$id" FAIL "${text#; }"; fi
}

check_package() {
  [[ -n "$package" ]] || { result PACKAGE FAIL "the package in the APK is not readable"; return; }
  compare PACKAGE "$package" "the APK has $package, not the package of $state" PACKAGE "" "$package"
}

check_version() {
  if [[ -z "$name" ]]; then
    result VERSION FAIL "the version in the APK is not readable"
  elif [[ "$name+$number" == "$version" ]]; then
    result VERSION PASS "$name ($number)"
  else
    result VERSION FAIL "the APK has $name ($number). An old file after a failed build?"
  fi
}

check_key() {
  read_key
  [[ -n "$fingerprint" ]] || { result KEY FAIL "signature not valid, or not one signer"; return; }
  compare KEY "the key of $state" "another key" KEY_SHA256 "" "$fingerprint"
}

check_server() {
  local key values=() more=""
  read_dotenv || { result SERVER FAIL "no .env in the APK"; return; }
  # The app packs each file of its folder, so also the .env-prod of a developer.
  ! grep -q "^$IN_APK/\.env." names || more="the APK has other .env files too"
  for key in BASE_URL TENANT_ID ENV_NAME; do
    values+=("$key" "$key" "$(env_value "$key" dotenv)")
  done
  compare SERVER "fits $state" "differs in: " "${values[@]}"
}

check_firebase() {
  read_firebase || { result FIREBASE FAIL "$problem"; return; }
  compare FIREBASE "fits $state" "differs in: " FIREBASE_APP_ID "app ID" "$app_id" \
    FIREBASE_API_KEY "API key" "$api_key" FIREBASE_PROJECT project "$project"
}

# KEY, JSON file: the values in the first line that has one. Not every computer has jq.
json_string() {
  grep -m1 -oE "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$2" | sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/' || true
}

json_number() {
  grep -m1 -oE "\"$1\"[[:space:]]*:[[:space:]]*[0-9]+" "$2" | grep -oE '[0-9]+$' || true
}

# The answer goes into a file. It is untrusted text: nothing of it may be shown as it is.
ask() { # what, after the name of the repo. Sets http: the HTTP number, or 000
  http="$(curl -sS --max-time 15 -o answer -w '%{http_code}' -H "Accept: application/vnd.github+json" \
    "$API/repos/$ON_GITHUB/$1")" && [[ "$http" =~ ^[0-9]{3}$ ]] || http=000
}
no_answer() { # ID. After 60 questions in an hour from one network, for example of an office, GitHub says 403 or 429
  case "$http" in
    403 | 429) result "$1" "NOT RUN" "GitHub takes no more questions from this network for now. Try again in an hour (HTTP $http)" ;;
    *) result "$1" "NOT RUN" "GitHub did not answer (HTTP $http)" ;;
  esac
}
answered() { # key: its first value, because the whole answer can be one long line, with the run first
  local all; all="$(json_string "$1" answer)"
  printf '%s' "${all%%$'\n'*}"
}

# android/app/build.gradle writes the commit and the number of changes that are
# in no commit into the APK: one line at the start and one at the end of the build.
commit="" # stays empty when the APK does not have one single commit
check_commit() {
  local stamp changes head text line='([0-9a-f]{40}) ([0-9]+)'
  stamp="$(zip_file app.apk assets/build_stamp.txt | tr -d '\r')" ||
    { result COMMIT FAIL "no commit in the APK: it is an old APK, or the build did not write it"; return; }
  [[ "$stamp" != *=none* ]] || { result COMMIT FAIL "git did not answer during the build"; return; }
  [[ "$stamp" =~ ^start=$line$'\n'end=$line$ ]] || { result COMMIT FAIL "the stamp is not readable"; return; }
  changes="${BASH_REMATCH[2]}"
  [[ "${BASH_REMATCH[1]}" != "${BASH_REMATCH[3]}" ]] || commit="${BASH_REMATCH[1]}"
  if [[ -z "$commit" || "$changes" != "${BASH_REMATCH[4]}" ]]; then
    result COMMIT FAIL "changed during the build"; return
  elif [[ "$changes" != 0 ]]; then
    [[ "$changes" == 1 ]] && changes+=" change" || changes+=" changes"
    result COMMIT FAIL "$changes in no commit, hidden from git, or a pubspec_overrides.yaml"; return
  fi
  ask "commits/$commit"
  case "$http" in
    200)
      text="${commit:0:9}, nothing uncommitted"
      # An old APK stays after a failed build, also when both have the same version.
      head="$(git -C "$REPO" rev-parse HEAD)" && [[ "$head" != "$commit" ]] && text+=". Your folder is at another commit"
      result COMMIT PASS "$text" ;;
    422) result COMMIT FAIL "not on GitHub, push it" ;;
    *) no_answer COMMIT ;;
  esac
}

# What the APK asks for and on which phones it runs, against the list in the app
# commit. A new plugin can add a permission, and our own code does not show that.
read_contents() { # prints lines as in apk_contents.txt
  local p="^uses-permission(-sdk-23)?: name='([^']*)'"
  "$AAPT2" dump badging app.apk >badging || return 1
  { sed -nE -e "s/^(sdk|minSdk)Version:'([^']*)'.*/minSdk \2/p" -e "s/^targetSdkVersion:'([^']*)'.*/targetSdk \1/p" \
      -e "s/$p.* maxSdkVersion='([^']*)'.*/permission \2 up to \3/p" -e "s/$p.*/permission \2/p" \
      -e "s/^application-debuggable.*/debuggable/p" badging
    sed -nE 's#^lib/([^/]*)/libapp\.so$#code \1#p' names
  } | sed "s/[^A-Za-z0-9 ._-]/_/g; s/ ${package//./\\.}\./ PACKAGE./" | sort -u
}
check_contents() {
  local list=tools/release/apk_contents.txt new gone text=""
  [[ -n "$commit" ]] || { result CONTENTS "NOT RUN" "no single commit in the APK"; return; }
  [[ -n "$package" ]] && read_contents >has || { result CONTENTS FAIL "the APK is not readable"; return; }
  git -C "$REPO" cat-file -e "$commit^{commit}" ||
    { result CONTENTS "NOT RUN" "your clone lacks the commit, run git fetch"; return; }
  git -C "$REPO" show "$commit:$list" >list ||
    { result CONTENTS "NOT RUN" "the app commit has no $list"; return; }
  tr -d '\r' <list | grep -vE '^(#|$)' | sort -u >wanted
  new="$(comm -23 has wanted | paste -sd , - | sed 's/,/, /g')"
  gone="$(comm -13 has wanted | paste -sd , - | sed 's/,/, /g')"
  if [[ -n "$new$gone" ]]; then
    result CONTENTS FAIL "${new:+new: $new; }${gone:+gone: $gone; }see $list"
  else
    result CONTENTS PASS "$(grep -c ^permission has) permissions, Android $(sed -n 's/^minSdk //p' has) and newer, code for $(
      sed -n 's/^code //p' has | paste -sd , - | sed 's/,/, /g')"
  fi
}

# The JSON files in the APK against those of the config commit that
# settings-pin.json names in the app commit. As in clean_checkout_test.sh.
check_config() {
  local pin prefix differs f
  [[ -n "$commit" ]] || { result CONFIG "NOT RUN" "no single commit in the APK"; return; }
  git -C "$REPO" cat-file -e "$commit^{commit}" ||
    { result CONFIG "NOT RUN" "your clone lacks the commit, run git fetch"; return; }
  git -C "$REPO" show "$commit:tools/release/settings-pin.json" >pin.json
  pin="$(json_string commit pin.json)"
  [[ "$pin" =~ ^[0-9a-f]{40}$ ]] || { result CONFIG "NOT RUN" "the app commit names no config commit"; return; }
  # Without a .git of its own, git answers for the app repo around this folder.
  prefix="$(git -C "$CONFIG" rev-parse --show-prefix)" && [[ -z "$prefix" ]] ||
    { result CONFIG "NOT RUN" "no config clone, run tools/release/get_settings.sh"; return; }
  git -C "$CONFIG" cat-file -e "$pin^{commit}" ||
    { result CONFIG "NOT RUN" "your config clone lacks commit ${pin:0:9}, run git fetch there"; return; }

  sed -nE "s#^$IN_APK/assets/configs/(.*[^/])\$#\1#p" names | sort >in_apk
  git -C "$CONFIG" ls-tree -r --name-only "$pin" json/ | sort >in_commit
  [[ -s in_apk ]] || { result CONFIG FAIL "no config files in the APK"; return; }
  comm -3 in_apk in_commit | tr -d '\t' >differs
  while IFS= read -r f; do
    # Line ends can differ: Windows checkouts change them.
    cmp -s <(zip_file app.apk "$IN_APK/assets/configs/$f" | tr -d '\r') \
      <(git -C "$CONFIG" show "$pin:$f" | tr -d '\r') || echo "$f" >>differs
  done < <(comm -12 in_apk in_commit)
  if [[ -s differs ]]; then
    differs="$(sort differs | sed -E 's#^json/##; s#[^A-Za-z0-9 ._/()+-]#_#g' | paste -sd , - | sed 's/,/, /g')"
    result CONFIG FAIL "differs from ${pin:0:9}: $differs"
  else
    result CONFIG PASS "$(grep -c . in_apk) files, as in config commit ${pin:0:9}"
  fi
}

# Prints the result, commit and link of the newest run in the answer that nobody
# stopped. A stopped run says nothing about the code. If all are stopped: the newest.
newest_run() {
  grep -oE '"(head_sha|conclusion|html_url)"[[:space:]]*:[[:space:]]*"[^"]*"' answer | awk -F'"' '
    $2 == "head_sha" { sha = $4 }
    $2 == "conclusion" && $4 == "cancelled" { stopped = sha }
    $2 == "conclusion" && $4 != "cancelled" { found = 1; print $4; print sha }
    $2 == "html_url" && found { print $4; exit }
    END { if (!found && stopped) { print "cancelled"; print stopped } }'
}

check_source() {
  local runs="actions/workflows/source-checks.yml/runs?head_sha=$commit" word sha link
  [[ -n "$commit" ]] || { result SOURCE "NOT RUN" "no single commit in the APK"; return; }
  ask "$runs&status=completed&per_page=10"
  { read -r word; read -r sha; read -r link; } < <(newest_run)
  if [[ "$http" == 200 && "$(json_number total_count answer)" == 0 ]]; then
    ask "$runs&per_page=1"
    word="$(answered status)" sha="$(answered head_sha)"
    [[ "$http" != 200 || "$(json_number total_count answer)" != 0 ]] ||
      { result SOURCE "NOT RUN" "no run, push the commit to ci-demo/<name>"; return; }
  fi
  [[ "$http" == 200 ]] || { no_answer SOURCE; return; }
  [[ "$sha" == "$commit" ]] || word=""
  [[ "$link" =~ ^https://github\.com/$ON_GITHUB/actions/runs/[0-9]+$ ]] && link=", $link" || link=""
  case "$word" in
    success) result SOURCE PASS "green$link" ;;
    failure) result SOURCE FAIL "red$link" ;;
    cancelled | timed_out | startup_failure | action_required | neutral | skipped | stale)
      result SOURCE "NOT RUN" "GitHub says: $word. Run it again on the Actions page" ;;
    queued | requested | waiting | pending | in_progress) result SOURCE "NOT RUN" "GitHub says: $word. Wait for it" ;;
    *) result SOURCE "NOT RUN" "GitHub's answer is not readable" ;;
  esac
}

read_package
check_package
check_version
check_key
check_server
check_firebase
check_commit
check_contents
check_config
check_source

# --- The report ---

wanted="$state ${version%+*} (${version#*+})"
if [[ "$passed" -eq "$CHECKS" ]]; then
  outcome="Passed." rest="$wanted: $CHECKS of $CHECKS checks."
elif [[ -n "$failed" ]]; then
  outcome="Not passed." rest="Failed: ${failed#, }.${not_run:+ Not run: ${not_run#, }.} Do not publish this APK."
else
  outcome="Not passed yet." rest="Not run: ${not_run#, }."
fi
file="${apk##*[/\\]}" file="${file//[^A-Za-z0-9 ._()+-]/_}"
{
  printf '**%s** %s\n\n' "$outcome" "$rest"
  cat lines
  printf -- '- File: `%s`, %s bytes\n' "$file" "$(wc -c <app.apk | tr -d ' ')"
  printf -- '- SHA-256: `%s`\n' "$( (sha256sum app.apk || shasum -a 256 app.apk) | cut -d ' ' -f 1)"
  printf -- '- Checked: %s, as %s\n' "$(date '+%Y-%m-%d %H:%M')" "$wanted"
  printf -- '- Not checked: other lines of .env, the Flutter version, and the config on the server. Phones use that config first.\n'
} >report
say "$outcome $rest"
cat report >"$apk.report.md" || { say "The report could not be written next to the APK."; exit 1; }
say "Report: $file.report.md, next to the APK"
[[ "$passed" -eq "$CHECKS" ]] || exit 1

# --- One line about the other branches ---

# Many of those changes are not for us, so only people can decide. The result is
# on the screen and in the report before this starts, and nothing here changes it.
look_at_other_branches() { # sets text
  local n='([0-9]+)' limit=() code first=""
  [[ "$(git -C "$REPO" rev-parse HEAD)" == "$commit" ]] ||
    { text="not known, your folder is at another commit than the APK"; return; }
  ! command -v timeout || limit=(timeout 120) # a Mac has none, there only git has limits
  # As a job: Ctrl-C does not wait for its end, and can end the programs below it
  # too. But a question of ssh would stop a job for ever, so ssh must not ask.
  set -m
  SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force "${limit[@]}" bash "$REPO/tools/ci/missing_fixes.sh" >"$list" &
  set +m
  wait "$!"; code=$?
  [[ "$code" -ne 124 ]] || { text="not known, it took longer than 2 minutes"; return; }
  IFS= read -r first <"$list"
  # Only numbers go on the screen: the other lines have titles of commits.
  [[ "$code" -eq 0 && "$first" =~ ^$n\ new,\ $n\ wanted\ and\ still\ missing(,\ $n\ branch(es)?\ not\ checked)?\.\ Ours:\ app\ ${commit:0:9}, ]] ||
    { text="not known, the list could not be made"; return; }
  text="${BASH_REMATCH[1]} not decided yet, ${BASH_REMATCH[2]} wanted and still missing"
  # Without a network the numbers are too small, so this comes first.
  [[ -z "${BASH_REMATCH[3]}" ]] || text="${BASH_REMATCH[3]#, }, in the others $text"
}

say "Now the other branches. This takes about a minute. The result above does not change."
report="$(cat report)"
# The folder has private values, and nothing cleans up when a window is closed on
# Windows. The list gets a file, because Windows keeps a folder that is in use.
cd .. && rm -rf "${work:?}" # if not, the end of the script tries it again
list="$(mktemp "$work.XXXXXX")"
look_at_other_branches
text="Changes of other branches: $text. To see them: bash tools/ci/missing_fixes.sh"
say "$text"
# Somebody can move the report meanwhile, or check the APK again.
{ [[ "$(cat "$apk.report.md")" == "$report" ]] && printf -- '- %s\n' "$text" >>"$apk.report.md"; } ||
  say "The report could not get this line."
exit 0
