#!/usr/bin/env bash
# Runs tools/release/check_apk.sh and read_apk.sh on small APKs, with a fake aapt2, apksigner
# and curl. Needs no Android tools, Java, key or network. All values are made up.
#   bash tools/test/check_apk_test.sh
set -uo pipefail
[[ "${BASH_VERSINFO[0]}" -ge 5 ]] || { echo "This needs bash 5. On a Mac: brew install bash" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../release/read_zip.sh"
can_read_zip || { echo "This needs unzip" >&2; exit 2; }
SCRIPT="${CHECK_APK:-$HERE/../release/check_apk.sh}"
READER="${READ_APK:-$HERE/../release/read_apk.sh}"
APP=apps/health_campaign_field_worker_app
ONLINE=HCM-NIGERIA-GO-DEEP/health-campaign-field-worker-app
unset $(git rev-parse --local-env-vars) # set in a git hook: these tests would then write to that repo
unset ANDROID_HOME ANDROID_SDK_ROOT JAVA_HOME BUILD_TOOLS
# The space is on purpose. No text may show a folder, and each one has this name in it.
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/hcm-private-folder XXXXXX")" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT
export GIT_CONFIG_GLOBAL="$ROOT/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t
git config --global user.email t@example.org
git config --global core.safecrlf false
git config --global core.excludesFile /dev/null # else your own ignore list keeps files out of the fake APKs
export GIT_TEMPLATE_DIR="$ROOT/no_template" # else each repo gets 14 example files
mkdir "$GIT_TEMPLATE_DIR"

# The values of two states. The keys are made here, because GitHub reports
# each text in a public repo that looks like a Google key.
repeat() { printf "$1%.0s" $(seq "$2"); }
PACKAGE=org.example.one
VERSION=2.2.130 NUMBER=130
CERT="$(repeat a1 32)" CERT_2="$(repeat b2 32)"
URL=https://server-one.example.invalid/ URL_2=https://server-two.example.invalid/
TENANT=tenantone TENANT_2=tenanttwo
ENVIRONMENT=ENVONE ENVIRONMENT_2=ENVTWO
UPDATES=owner-one/updates-one UPDATES_2=owner-two/updates-two # a setting that older APKs and values files still have
PROJECT=project-one PROJECT_2=project-two
SENDER=111111111111 SENDER_2=222222222222
APP_ID="1:$SENDER:android:$(repeat c3 11)" APP_ID_2="1:$SENDER_2:android:$(repeat d4 11)"
API_KEY="AIza$(repeat K 35)" API_KEY_2="AIza$(repeat L 35)"
PERSON="CN=Some Person"  # apksigner shows the owner of a key
ADDRESS=203.0.113.7      # GitHub shows your network address in an error
PRIVATE=("$CERT" "$CERT_2" server-one server-two "$TENANT" "$TENANT_2" "$ENVIRONMENT" "$ENVIRONMENT_2"
  "$UPDATES" "$UPDATES_2" "$PROJECT" "$PROJECT_2" "$SENDER" "$SENDER_2" "$API_KEY" "$API_KEY_2"
  "$PERSON" "$ADDRESS" hcm-private-folder)

# Each fake also says private things on both channels, as the real ones do.
mkdir -p "$ROOT/bin" "$ROOT/sdk/build-tools/9.0.0" "$ROOT/sdk/build-tools/34.0.0" "$ROOT/sdk/build-tools/old-copy" "$ROOT/tmp" "$ROOT/apk"
echo x >"$ROOT/sdk/build-tools/zzz.apk" # people leave other files there
TOOLS="$ROOT/sdk/build-tools/34.0.0"
export CERT PACKAGE VERSION NUMBER NOISE="${PRIVATE[*]}"
cat >"$TOOLS/aapt2" <<'EOF'
#!/usr/bin/env bash
echo "$0 $PWD $NOISE" >&2
[[ "$*" == "dump badging app.apk" && -f app.apk ]] || exit 9
[[ "${FAKE_AAPT2:-}" != fails && ! ("${FAKE_AAPT2:-}" == fails_later && -f badging) ]] || { echo "app.apk: error in $PWD"; exit 1; }
[[ -z "${FAKE_NEW_BUILD:-}" ]] || echo "another APK" >"$FAKE_NEW_BUILD" # a build that ends while the APK is read
echo "package: name='${FAKE_PACKAGE:-$PACKAGE}' versionCode='${FAKE_NUMBER:-$NUMBER}' versionName='${FAKE_VERSION:-$VERSION}' platformBuildVersionName='14'"
p="uses-permission: name='android.permission"
grep -vF -- "${FAKE_WITHOUT:-no line has this}" <<END
${FAKE_SDK_NAME:-sdkVersion}:'${FAKE_SDK:-21}'
targetSdkVersion:'34'
$p.INTERNET'
$p.CAMERA'
$p.STORAGE' maxSdkVersion='28'
uses-permission: name='${FAKE_PACKAGE:-$PACKAGE}.OWN_PERMISSION'
uses-implied-permission: name='android.permission.IMPLIED' reason='$NOISE'
END
[[ -z "${FAKE_MORE:-}" ]] || printf '%b\n' "$FAKE_MORE"
echo "a file: $PWD/app.apk $NOISE"
EOF
cat >"$TOOLS/apksigner" <<'EOF'
#!/usr/bin/env bash
echo "$0 $PWD $NOISE" >&2
! read -r || exit 9 # the real one is a .bat file on Windows: after Ctrl-C it asks a question, and waits
[[ "${FAKE_SIGNER:-}" != no_java ]] || exit 1
[[ "$1" != --version ]] || { echo "0.9 $NOISE"; exit 0; }
[[ "$*" == "verify --print-certs app.apk" && -f app.apk ]] || exit 9
case "${FAKE_SIGNER:-}" in
  broken) echo "DOES NOT VERIFY"; echo "ERROR: $PWD/app.apk $NOISE"; exit 1 ;;
  two) echo "Signer #2 certificate SHA-256 digest: $(sed s/a1/b2/g <<<"$CERT")" ;;
  slow) # Java ends in this way, so bash does not see that it was stopped
    sleep 30 & trap 'kill $!; exit 130' INT TERM; echo started >"$STARTED"; wait ;;
esac
echo "Signer #1 certificate DN: CN=Some Person"
echo "Signer #1 certificate SHA-256 digest: ${FAKE_CERT:-$CERT}"
EOF
printf '#!/usr/bin/env bash\nexit 9\n' | tee "$ROOT/sdk/build-tools/9.0.0/aapt2" >"$ROOT/sdk/build-tools/9.0.0/apksigner"
# FAKE_COMMIT and FAKE_RUN: a HTTP number, or for a run the word that GitHub says.
# More runs: cancelled,success - the newest first, as GitHub does it.
cat >"$ROOT/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "$PWD $NOISE" >&2
out="" url="" format="" limit=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -w) format="$2"; shift ;;
    --max-time) limit="$2"; shift ;;
    -H) shift ;;
    http*) url="$1" ;;
  esac
  shift
done
[[ "$limit" -gt 0 ]] || exit 2 # without a limit, a bad network can hold the command for ever
number() { printf '%s' "${format//'%{http_code}'/$1}"; }
echo "$url" >>"$CALLS"
R="https://api.github.com/repos/$ONLINE"
runs="$R/actions/workflows/source-checks.yml/runs?head_sha="
sha="${url#"$runs"}" sha="${sha%%&*}"
answer() { # HTTP number, body
  printf '%s\n' "$2" | if [[ -n "${FAKE_ONE_LINE:-}" ]]; then tr -d '\n'; else cat; fi >"$out"; number "$1"
  [[ "$1" != 000 ]] || exit 7
  exit 0
}
run() { # status, conclusion of each run: as GitHub writes it, the run first and then other links
  local status="$1" id=7 all="" word; shift
  local total=$#
  for word in "${@:1:${url##*per_page=}}"; do
    [[ "$word" == null ]] || word="\"$word\""
    all+="${all:+,}
    {
      \"id\": $id, \"display_title\": \"say \\\"conclusion\\\": \\\"success\\\"\",
      \"head_sha\": \"${FAKE_SHA:-$sha}\",
      \"status\": \"$status\",
      \"conclusion\": $word,
      \"html_url\": \"${FAKE_LINK:-https://github.com/$ONLINE/actions/runs/$id}\",
      \"actor\": { \"html_url\": \"https://github.com/some-person\" }
    }"
    id=$((id - 1))
  done
  answer 200 "{
  \"total_count\": $total,
  \"workflow_runs\": [$all
  ]
}"
}
error="{ \"message\": \"API rate limit exceeded for 203.0.113.7\", \"status\": \"success\", \"conclusion\": \"success\" }"
case "$url" in
  "$R/commits/"*)
    [[ "${FAKE_COMMIT:-200}" != cut ]] || { echo '{' >"$out"; number 200; exit 28; }
    answer "${FAKE_COMMIT:-200}" "$error" ;;
  "$runs"*)
    case "${FAKE_RUN:-success} ${url#"$runs$sha"}" in
      [0-9][0-9][0-9]\ *) answer "$FAKE_RUN" "$error" ;;
      "no_run &"* | in_progress*"&status=completed&per_page="* | strange_status*"&status=completed&per_page="*)
        answer 200 '{ "total_count": 0, "workflow_runs": [] }' ;;
      "in_progress &per_page=1") run in_progress null ;;
      "strange_status &per_page=1") run "$NOISE" null ;;
      "not_json "*) answer 200 "<html>$NOISE</html>" ;;
      *"&status=completed&per_page="*) IFS=, read -ra words <<<"${FAKE_RUN:-success}"; run completed "${words[@]}" ;;
      *) answer 400 "$error" ;;
    esac ;;
  *) answer 400 "$error" ;;
esac
EOF
chmod +x "$ROOT"/bin/* "$ROOT"/sdk/build-tools/*/*
export PATH="$ROOT/bin:$PATH" ONLINE

# All tools that the command needs, but no unzip: as in Git for Windows 2.56.1.
mkdir "$ROOT/few"
for tool in awk bash cat cmp comm cp curl cut date dirname git grep mktemp od paste rm sed sha256sum sort tail tr wc; do
  printf '#!%s\nexec "%s" "$@"\n' "$BASH" "$(type -P "$tool")" >"$ROOT/few/$tool"
done
chmod +x "$ROOT/few"/*
NO_UNZIP="PATH=$ROOT/few"

# The config repo, the app repo with the config clone in it, and the values file.
git init -q "$ROOT/config"
mkdir "$ROOT/config/json"
printf '{\n  "A": 1\n}\n' >"$ROOT/config/json/A.json"
printf '{\r\n  "B": 1\r\n}\r\n' >"$ROOT/config/json/B.json" # some are saved with Windows line ends
echo "not in the APK" >"$ROOT/config/README.md"
git -C "$ROOT/config" add -A
git -C "$ROOT/config" commit -qm config
PIN="$(git -C "$ROOT/config" rev-parse HEAD)"

BASE="$ROOT/my repo"
mkdir -p "$BASE/tools/release" "$BASE/$APP/android"
git init -q "$BASE"
cp "$READER" "$BASE/tools/release/read_apk.sh"
cp "$SCRIPT" "$BASE/tools/release/check_apk.sh"
cp "$HERE/../release/read_zip.sh" "$BASE/tools/release/"
# The list of the changes of other branches. The real one needs the network and the real tool.
mkdir "$BASE/tools/ci"
cat >"$BASE/tools/ci/missing_fixes.sh" <<'EOF'
echo "temporary files: $(find "$TMPDIR" -mindepth 1 | wc -l | tr -d ' '), empty: $(find "$TMPDIR" -type f -empty | wc -l | tr -d ' '), ssh asks: $SSH_ASKPASS $SSH_ASKPASS_REQUIRE" >>"$CALLS.list"
[[ -z "${FAKE_LIST_DOES:-}" ]] || eval "$FAKE_LIST_DOES"
echo "${FAKE_LIST-12 new, 3 wanted and still missing. Ours: app $(git -C "$(dirname "$0")" rev-parse --short=9 HEAD), config 123456789}"
echo "$PWD $NOISE"
echo "$PWD $NOISE" >&2
exit "${FAKE_LIST_CODE:-0}"
EOF
printf '%s\n' "$APP/assets/configs/" tools/apk-values.env build/ local.properties >"$BASE/.gitignore"
git -C "$BASE" add -A
git -C "$BASE" commit -qm "no list of the contents yet"
OLDEST="$(git -C "$BASE" rev-parse HEAD)"
cat >"$BASE/tools/release/apk_contents.txt" <<'EOF'
# A line for people.

targetSdk 34
minSdk 21
code arm64-v8a
code armeabi-v7a
permission PACKAGE.OWN_PERMISSION
permission android.permission.CAMERA
permission android.permission.INTERNET
permission android.permission.STORAGE up to 28
EOF
git -C "$BASE" add -A
git -C "$BASE" commit -qm "no config commit yet"
OLD="$(git -C "$BASE" rev-parse HEAD)"
printf '{\n  "repo": "x",\n  "commit": "%s"\n}\n' "$PIN" >"$BASE/tools/release/settings-pin.json"
git -C "$BASE" add -A
git -C "$BASE" commit -qm app
COMMIT="$(git -C "$BASE" rev-parse HEAD)"
git clone -q "$ROOT/config" "$BASE/$APP/assets/configs"

part() { # name of the part, [line that is different]
  local line
  echo "[$1]"
  for line in "PACKAGE=\"$PACKAGE\"" "KEY_SHA256=\"$CERT\"" "BASE_URL=\"$URL\"" "TENANT_ID=\"$TENANT\"" \
    "ENV_NAME=\"$ENVIRONMENT\"" "FIREBASE_PROJECT=\"$PROJECT\"" \
    "FIREBASE_APP_ID=\"$APP_ID\"" "FIREBASE_API_KEY=\"$API_KEY\""; do
    [[ "${line%%=*}" != "${2%%=*}" ]] || line="$2"
    echo "$line"
  done
}
{ part other-uat "PACKAGE=org.example.two"
  part demo-uat x
  printf '\n  \n# BASE_URL="%s"\n\t# by hand\n' "$URL_2"
  part windows-uat x | sed 's/$/\r/'
  part package-differs PACKAGE=org.example.two
  part key-differs "KEY_SHA256=$CERT_2"
  part url-differs "BASE_URL=$URL_2"
  part tenant-differs "TENANT_ID=$TENANT_2"
  part env-differs "ENV_NAME=${ENVIRONMENT,,}"
  part old-line x; echo "UPDATE_RELEASE_REPO=\"$UPDATES_2\""
  part old-empty-line x; echo 'UPDATE_RELEASE_REPO=""'
  part empty-lines x | sed -E 's/^(BASE_URL|TENANT_ID|ENV_NAME)=.*/\1=""/'
  part project-differs "FIREBASE_PROJECT=$PROJECT_2"
  part app-id-differs "FIREBASE_APP_ID=$APP_ID_2"
  part api-key-differs "FIREBASE_API_KEY=$API_KEY_2"
  part key-by-hand "KEY_SHA256=$(sed 's/../&: /g' <<<"${CERT^^}")"
  part space-in-front x; echo " [next-uat]"
  part no-equals x; echo "BASE_URL $URL_2"
  part key-twice x; echo "TENANT_ID=$TENANT_2"
  echo "[empty-uat]"
  part twice-uat x; part twice-uat x
  echo "[Not A Part $URL]"
} >"$BASE/tools/apk-values.env"

# The files in a good APK. A test changes a copy of them.
IN_APK=assets/flutter_assets
mkdir -p "$ROOT/apk/$IN_APK/assets/configs" "$ROOT/apk/lib/arm64-v8a" "$ROOT/apk/lib/armeabi-v7a"
echo x >"$ROOT/apk/AndroidManifest.xml"
cp -r "$ROOT/config/json" "$ROOT/apk/$IN_APK/assets/configs/"
printf 'start=%s 0\nend=%s 0\n' "$COMMIT" "$COMMIT" >"$ROOT/apk/assets/build_stamp.txt"
dotenv() { # url, tenant, environment
  printf '# Server\r\n#BASE_URL="%s"\r\nBASE_URL="%s"\r\nTENANT_ID="%s"\r\nENV_NAME="%s" \r\n' "$URL_2" "$@"
}
old_dotenv() { dotenv "$URL" "$TENANT" "$ENVIRONMENT"; printf 'UPDATE_RELEASE_REPO="%s"\r\n' "$UPDATES"; }
dotenv "$URL" "$TENANT" "$ENVIRONMENT" >"$ROOT/apk/$IN_APK/.env"
echo x >"$ROOT/apk/$IN_APK/_env.json" # not an .env file
code() { # app ID, sender ID, API key, project, bucket: the texts in compiled code
  local text n
  printf 'ELF\0\1\2\r\n'
  for text in "$@" "$3"; do # a value can be there more than once
    # As Dart writes a text: 2 x its length, 7 bits in a byte, 128 more in the last one.
    n=$((2 * ${#text}))
    [[ "$n" -lt 128 ]] || { printf "\\x$(printf %x $((n % 128)))"; n=$((n / 128)); }
    printf "\\x$(printf %x $((n + 128)))%s" "$text"
  done
}
code "$APP_ID" "$SENDER" "$API_KEY" "$PROJECT" "$PROJECT.appspot.com" >"$ROOT/apk/lib/arm64-v8a/libapp.so"
echo x | tee "$ROOT/apk/lib/armeabi-v7a/libapp.so" >"$ROOT/apk/lib/armeabi-v7a/libother.so"

make_apk() { # folder with the files, name of the APK: a real zip file
  local git=(git --git-dir="$T/zip" --work-tree="$1" -c core.autocrlf=false)
  git init -q --bare "$T/zip"
  "${git[@]}" add -A && "${git[@]}" archive --format=zip -o "$2" "$("${git[@]}" write-tree)"
}

PASS=0 FAIL=0
start() { # name, ["own" for an own copy of the repo]
  NAME="$1" CODE="" OUT="" REPORT=""
  T="$(mktemp -d "$ROOT/case.XXXX")" || exit # after Ctrl-C, for example
  R="$BASE" APK="$T/my app.apk"
  export CALLS="$T/calls" TMPDIR="$T/tmp"
  mkdir "$TMPDIR"; : >"$CALLS"
  cp "$ROOT/good.apk" "$APK"
  [[ "${2:-}" != own ]] || { R="$T/own repo"; cp -r "$BASE" "$R"; }
}
change_apk() { # command that runs in a copy of the files of the good APK
  cp -r "$ROOT/apk/." "$T/in"
  change_apk_again "$@"
}
change_apk_again() { # command that runs in that copy
  (cd "$T/in" && "$@") && make_apk "$T/in" "$APK"
}
with_code() { code "$@" >"$T/code"; change_apk cp "$T/code" lib/arm64-v8a/libapp.so; }
stamp() { # start, end
  printf 'start=%s\nend=%s\n' "$@" >"$T/stamp"
  change_apk cp "$T/stamp" assets/build_stamp.txt
}
old_report() { echo "**Passed.** of an old run" >"$APK.report.md"; }
private_in() { # text: prints the first private value in it
  local text="${1,,}" value
  for value in "${PRIVATE[@]}"; do
    [[ "$text" != *"${value,,}"* ]] || { echo "$value"; return 0; }
  done
  return 1
}
check() { # what, command
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT)"
  fi
}
run_in() { # folder, then variables and arguments of the command
  local folder="$1" vars=(); shift
  while [[ "${1:-}" == *=* ]]; do vars+=("$1"); shift; done
  [[ "${vars[*]}" == *BUILD_TOOLS=* || "${vars[*]}" == *ANDROID_* ]] || vars+=("BUILD_TOOLS=$TOOLS")
  OUT="$(cd "$folder" && env "${vars[@]}" bash "$R/tools/release/check_apk.sh" "$@" 2>&1)"; CODE=$?
  REPORT="$(cat "$APK.report.md" 2>/dev/null)"
  check "shows nothing private" test -z "$(private_in "$OUT$REPORT")"
  check "sends nothing private" test -z "$(private_in "$(cat "$CALLS")")"
  check "leaves no temporary folder" test -z "$(ls -A "$TMPDIR")"
}
run() { run_in "$T" "$@"; }
apk() { run "$@" demo-uat "$VERSION+$NUMBER" "$APK"; }
has() { [[ "$1" == *"$2"* ]]; }
lacks() { [[ "$1" != *"$2"* ]]; }
says() { check "says '$1'" has "$OUT" "$1"; }
never_says() { check "never says '$1'" lacks "$OUT$REPORT" "$1"; }
result() { # ID, PASS / FAIL / NOT RUN, [text]
  local line
  printf -v line '%-8s %-9s %s' "$2" "$1" "${3:-}"
  check "$1 is $2${3:+: $3}" has "$OUT" "$line"
  check "$1 is $2 in the report${3:+: $3}" has "$REPORT" "- $2 \`$1\`: ${3:-}"
}

asked_about() { # commit: GitHub got these two questions, and no other
  check "asks about ${1:0:9}" test "$(cat "$CALLS")" = "https://api.github.com/repos/$ONLINE/commits/$1
https://api.github.com/repos/$ONLINE/actions/workflows/source-checks.yml/runs?head_sha=$1&status=completed&per_page=10"
}
TOO_MANY="GitHub takes no more questions from this network for now. Try again in an hour"

IDS="PACKAGE VERSION KEY SERVER FIREBASE COMMIT CONTENTS CONFIG SOURCE"
only() { # the IDs that do not pass; all others pass
  local id
  check "exit 1" test "$CODE" -eq 1
  for id in $IDS; do [[ " $* " == *" $id "* ]] || result "$id" PASS; done
  check "does not look at other branches" test ! -e "$CALLS.list"
}
could_not_start() { # text
  check "exit 2" test "$CODE" -eq 2
  says "$1"
  check "no report" test ! -e "$APK.report.md"
  check "asked nothing" test ! -s "$CALLS"
  check "does not look at other branches" test ! -e "$CALLS.list"
}
OTHERS="Changes of other branches"
passed_and() { # what the line about other branches says: on the screen after the result, in the report at the end
  local line="$OTHERS: $1. To see them: bash tools/ci/missing_fixes.sh"
  check "exit 0" test "$CODE" -eq 0
  check "says at the end '$1'" has "$OUT" "Report: my app.apk.report.md, next to the APK
Now the other branches. This takes about a minute. The result above does not change.
$line"
  check "still passed" test "${REPORT%%$'\n'*}" = "**Passed.** demo-uat 2.2.130 (130): 9 of 9 checks."
  check "last line of the report: '$1'" test "${REPORT##*$'\n'}" = "- $line"
}

all_good() {
  local day; day="$(date +%Y-%m-%d)"
  start all_good; apk
  check "exit 0" test "$CODE" -eq 0
  result PACKAGE PASS "$PACKAGE"
  result VERSION PASS "2.2.130 (130)"
  result KEY PASS "the key of demo-uat"
  result SERVER PASS "fits demo-uat"
  result FIREBASE PASS "fits demo-uat"
  result COMMIT PASS "${COMMIT:0:9}, nothing uncommitted"; never_says "Your folder"
  result CONTENTS PASS "4 permissions, Android 21 and newer, code for arm64-v8a, armeabi-v7a"
  result CONFIG PASS "2 files, as in config commit ${PIN:0:9}"
  result SOURCE PASS "green, https://github.com/$ONLINE/actions/runs/7"
  says "Passed. demo-uat 2.2.130 (130): 9 of 9 checks."
  says "Report: my app.apk.report.md"
  check "first line of the report" test "${REPORT%%$'\n'*}" = "**Passed.** demo-uat 2.2.130 (130): 9 of 9 checks."
  check "file and size" has "$REPORT" "\`my app.apk\`, $(wc -c <"$APK" | tr -d ' ') bytes"
  check "SHA-256" has "$REPORT" "$(sha256sum <"$APK" | cut -d' ' -f1)"
  check "date" grep -qE "Checked: ($day|$(date +%Y-%m-%d)) " "$APK.report.md"
  check "what is not checked" has "$REPORT" \
    "Not checked: other lines of .env, the Flutter version, and the config on the server. Phones use that config first."
  asked_about "$COMMIT"
  passed_and "12 not decided yet, 3 wanted and still missing"
  # In the background a question of ssh would stop the list, and nobody would see the question.
  check "has no private file any more while it waits, and ssh cannot ask" \
    test "$(cat "$CALLS.list")" = "temporary files: 1, empty: 1, ssh asks: false force"
}

other_branches() {
  local ours=". Ours: app ${COMMIT:0:9}, config ${PIN:0:9}" text
  start other_branches
  apk "FAKE_LIST=0 new, 0 wanted and still missing$ours"; passed_and "0 not decided yet, 0 wanted and still missing"
  # Without a network the numbers are too small, so that comes first.
  apk "FAKE_LIST=162 new, 0 wanted and still missing, 1 branch not checked$ours"
  passed_and "1 branch not checked, in the others 162 not decided yet, 0 wanted and still missing"
  # The line that the test of the real list expects, so nobody can change only one of the two.
  text="$(sed -nE "s/^([0-9]+ new, .* Ours: app )[^,]*,/\1${COMMIT:0:9},/p" "$HERE/../fix_ledger/test/report_test.dart")"
  apk "FAKE_LIST=$text"; passed_and "2 branches not checked, in the others 1 not decided yet, 1 wanted and still missing"
  for text in "" "$NOISE" "12 new$ours" "12 new, 3 wanted and still missing" "x12 new, 3 wanted and still missing$ours" \
    "12 new, 3 wanted and still missing, $NOISE$ours" "12 new, 3 wanted and still missing. Ours: app 123456789, config ${PIN:0:9}"; do
    apk "FAKE_LIST=$text"; passed_and "not known, the list could not be made"
  done
  apk FAKE_LIST_CODE=1; passed_and "not known, the list could not be made"
  apk FAKE_LIST_CODE=2; passed_and "not known, the list could not be made"

  start no_list own; rm "$R/tools/ci/missing_fixes.sh"; apk; passed_and "not known, the list could not be made"

  start the_list_takes_too_long; mkdir "$T/bin"
  printf '#!%s\necho "$*" >"%s"\nexit 124\n' "$BASH" "$T/limit" >"$T/bin/timeout"; chmod +x "$T/bin/timeout"
  apk "PATH=$T/bin:$PATH"; passed_and "not known, it took longer than 2 minutes"
  check "has a limit" test "$(cat "$T/limit")" = "120 bash $(cd "$R" && pwd)/tools/ci/missing_fixes.sh"

  # The list is about the commit of the folder.
  start another_commit_than_the_apk own; git -C "$R" commit -q --allow-empty -m newer; apk
  passed_and "not known, your folder is at another commit than the APK"
  check "does not make a list" test ! -e "$CALLS.list"

  # A virus scanner can hold a file for a moment, and Windows does not remove it then.
  start folder_is_in_use; mkdir "$T/bin"
  printf '#!%s\n[[ "$1" != -rf || -e "%s" ]] || { : >"%s"; exit 1; }\nexec "%s" "$@"\n' \
    "$BASH" "$T/held" "$T/held" "$(type -P rm)" >"$T/bin/rm"
  chmod +x "$T/bin/rm"; apk "PATH=$T/bin:$PATH"; passed_and "12 not decided yet, 3 wanted and still missing"
  check "was in use" test -e "$T/held"

  # Somebody moved the report, or a second run made its own one.
  start report_gone_meanwhile; apk "FAKE_LIST_DOES=rm '$APK.report.md'"
  check "makes no report of one line" test ! -e "$APK.report.md"
  check "exit 0" test "$CODE" -eq 0
  says "$OTHERS: 12 not decided yet"; says "The report could not get this line."
  start another_report_meanwhile; apk "FAKE_LIST_DOES=echo '**Not passed.** Failed: KEY.' >'$APK.report.md'"
  check "exit 0" test "$CODE" -eq 0
  check "does not touch it" test "$REPORT" = "**Not passed.** Failed: KEY."
  says "The report could not get this line."
}

wrong_options() {
  start wrong_options
  local args
  for args in "" "demo-uat" "demo-uat 2.2.130" "demo-uat 2.2.130+" "demo-uat +130" "demo-uat 2.2.x+130" "demo-uat 2.2.130+13a" \
    "demo-uat 2.2.130+130 a.apk b.apk" "Demo 2.2.130+130" "a/../b 2.2.130+130" "--fast 2.2.130+130" \
    "--save" "--save demo-uat" "--save Demo a.apk" "--save demo-uat a.apk b.apk"; do
    run $args
    could_not_start "Use: check_apk.sh <state> <name>+<number> [APK]"
    says "check_apk.sh --save <state> <APK"
  done
}

no_values() {
  local state
  start no_file own
  rm "$R/tools/apk-values.env"; old_report; apk
  could_not_start "There is no tools/apk-values.env. See 'Check your APK' in SETUP.md"
  start no_part; old_report; run not-there "$VERSION+$NUMBER" "$APK"
  could_not_start "No part [not-there]. Parts: other-uat, demo-uat, windows-uat, "
  never_says "Not A Part"; says "See 'Check your APK' in SETUP.md"
  start part_of_a_name; run demo "$VERSION+$NUMBER" "$APK"
  could_not_start "No part [demo]."
  start twice; old_report; run twice-uat "$VERSION+$NUMBER" "$APK"
  could_not_start "[twice-uat] is there twice"; says "See 'Check your APK' in SETUP.md"
  for state in space-in-front no-equals key-twice; do
    start "$state"; old_report; run "$state" "$VERSION+$NUMBER" "$APK"
    could_not_start "[$state] has a line that is not KEY=value, or a key twice. See 'Check your APK' in SETUP.md"
  done
}

no_apk() {
  start no_such_file; rm "$APK"; old_report; apk
  could_not_start "There is no such APK. Build it first"
  start a_folder; rm "$APK"; mkdir "$APK"; apk
  could_not_start "There is no such APK. Build it first"
  start no_build_yet own; run demo-uat "$VERSION+$NUMBER"
  could_not_start "There is no such APK. Build it first"
  start a_text; echo x >"$APK"; old_report; apk
  could_not_start "This file is not an APK"
  start another_zip; change_apk rm AndroidManifest.xml; apk
  could_not_start "This file is not an APK"
  start half_of_an_apk; head -c 700 "$ROOT/good.apk" >"$APK"; apk
  could_not_start "This file is not an APK"
  start wrong_version_typed; old_report; run demo-uat 2.2.130 "$APK"
  could_not_start "Use: check_apk.sh"
}

no_tools() {
  start no_reader own; rm "$R/tools/release/read_apk.sh"; apk
  could_not_start "There is no tools/release/read_apk.sh"
  start no_zip_script own; rm "$R/tools/release/read_zip.sh"; apk
  could_not_start "There is no tools/release/read_zip.sh"
  start no_sdk own; old_report; apk ANDROID_HOME=
  could_not_start "No Android build tools. Set ANDROID_HOME"
  start wrong_sdk; apk "ANDROID_HOME=$T"
  could_not_start "No Android build tools. Set ANDROID_HOME"
  start half_of_the_tools; mkdir "$T/bt"; cp "$TOOLS/aapt2" "$T/bt/"; apk "BUILD_TOOLS=$T/bt"
  could_not_start "No Android build tools. Set ANDROID_HOME"
  start no_unzip; old_report; apk "$NO_UNZIP" SYSTEMROOT= # so the tar.exe of Windows is not found
  could_not_start "There is no 'unzip' here"
  start no_java; old_report; apk FAKE_SIGNER=no_java
  could_not_start "apksigner does not start. It needs Java: set JAVA_HOME to your JDK folder (flutter doctor -v shows it)"
}

finds_the_sdk() {
  start android_home; apk "ANDROID_HOME=$ROOT/sdk"
  check "exit 0" test "$CODE" -eq 0
  start sdk_root; apk "ANDROID_SDK_ROOT=$ROOT/sdk"
  check "exit 0" test "$CODE" -eq 0
  start sdk_dir own # as Flutter writes it on Windows
  sed 's#:#\\:#g; s#/#\\\\#g; s#^#sdk.dir=#; s#$#\r#' <<<"$(cygpath -m "$ROOT/sdk" 2>/dev/null || echo "$ROOT/sdk")" \
    >"$R/$APP/android/local.properties"
  apk ANDROID_HOME=
  check "exit 0" test "$CODE" -eq 0
}

finds_the_apk() {
  start last_build own
  mkdir -p "$R/$APP/build/app/outputs/flutter-apk"
  mv "$APK" "$R/$APP/build/app/outputs/flutter-apk/app-release.apk"
  APK="$R/$APP/build/app/outputs/flutter-apk/app-release.apk"
  run demo-uat "$VERSION+$NUMBER"
  check "exit 0" test "$CODE" -eq 0
  check "the report is next to it" has "$REPORT" "\`app-release.apk\`"
  start short_path; mkdir "$T/x"; mv "$APK" "$T/x/-a'\$b.apk"; APK="$T/x/-a'\$b.apk"
  run_in "$T/x" demo-uat "$VERSION+$NUMBER" "-a'\$b.apk"
  check "exit 0" test "$CODE" -eq 0
  check "a name that cannot break the report" has "$REPORT" "\`-a__b.apk\`"
  check "the APK is still there" test -s "$APK"
}

windows() { [[ "$OSTYPE" == msys* || "$OSTYPE" == cygwin* ]]; }
on_windows() {
  windows || return 0
  start windows_path; run demo-uat "$VERSION+$NUMBER" "$(cygpath -w "$APK")"
  check "exit 0" test "$CODE" -eq 0
  start windows_tools # the real one is a .bat file, and its lines end with \r\n
  mkdir "$T/b t"
  cp "$TOOLS/aapt2" "$T/b t/aapt2"
  printf '@echo off\r\nif "%%1"=="--version" exit /b 0\r\necho %%0 1>&2\r\necho Signer #1 certificate SHA-256 digest: %s\r\n' \
    "$CERT" >"$T/b t/apksigner.bat"
  apk "BUILD_TOOLS=$(cygpath -w "$T/b t")"
  check "exit 0" test "$CODE" -eq 0
}

windows_line_ends() {
  start values_file; run windows-uat "$VERSION+$NUMBER" "$APK"
  check "exit 0" test "$CODE" -eq 0
  start config_and_stamp
  change_apk sed -i.old 's/$/\r/' "$IN_APK/assets/configs/json/A.json" assets/build_stamp.txt
  change_apk_again rm "$IN_APK/assets/configs/json/A.json.old"
  apk
  check "exit 0" test "$CODE" -eq 0
}

byte_order_mark() { # an editor can write one at the start of .env, and the app drops it
  start byte_order_mark
  { printf '\357\273\277'; tail -n +3 "$ROOT/apk/$IN_APK/.env"; } >"$T/env"
  change_apk cp "$T/env" "$IN_APK/.env"; apk
  check "exit 0" test "$CODE" -eq 0
}

from_a_git_hook() { # git sets GIT_DIR there, and then answers for the wrong repo
  start from_a_git_hook; apk "GIT_DIR=$BASE/.git"
  check "exit 0" test "$CODE" -eq 0
}

git_config_is_broken() { # each git command then says where that file is
  start git_config_is_broken; echo '[' >"$T/broken"; apk "GIT_CONFIG_GLOBAL=$T/broken"; only CONTENTS CONFIG
}

temporary_folder() {
  start relative_path; apk TMPDIR=tmp
  passed_and "12 not decided yet, 3 wanted and still missing"
  # The command must not go on in the current folder: it writes private values.
  start no_temporary_folder; apk "TMPDIR=$T/none"
  could_not_start "There is no temporary folder"
}

fake_tar() { # lines of a script. With SYSTEMROOT=$T, it runs in the place of the tar.exe of Windows
  mkdir "$T/System32"; printf '%s\n' "#!$BASH" "$@" >"$T/System32/tar.exe"; chmod +x "$T/System32/tar.exe"
}

asks_nothing() { # a question is not on the screen, and the command waits for ever
  # unzip and tar.exe ask for a password, if an entry of the APK is locked.
  if command -v unzip >/dev/null; then
    start unzip_asks_nothing; mkdir "$T/bin"
    printf '#!%s\n[[ "$1" == -Z1 || "$1" == -P ]] || exit 9\nexec "%s" "$@"\n' "$BASH" "$(type -P unzip)" >"$T/bin/unzip"
    chmod +x "$T/bin/unzip"; apk "PATH=$T/bin:$PATH" <<<"an answer"
    check "exit 0" test "$CODE" -eq 0
  fi
  windows || return 0
  start tar_asks_nothing
  fake_tar '[[ "$1" == -tf || "$1" == --passphrase ]] || exit 9' "exec '$SYSTEMROOT/System32/tar.exe' \"\$@\""
  apk "$NO_UNZIP" "SYSTEMROOT=$T" <<<"an answer"
  check "exit 0" test "$CODE" -eq 0
}

without_unzip() { # the tar.exe of Windows reads the APK then, and the results must be the same
  local json="$IN_APK/assets/configs/json"
  windows || return 0
  start without_unzip; apk "$NO_UNZIP"
  check "exit 0" test "$CODE" -eq 0
  says "Passed. demo-uat 2.2.130 (130): 9 of 9 checks."
  # The grep and sed of Git Bash would hide a Windows line end.
  check "no Windows line ends" lacks "$(PATH="$ROOT/few" zip_names "$APK" | od -c)" '\r'
  start faults_without_unzip
  faults() { rm "$IN_APK/.env"; mv "$json/A.json" "$json/-n \$w.json"; echo '{}' >"$json/B.json"; }
  change_apk faults; apk "$NO_UNZIP"; only SERVER CONFIG
  result SERVER FAIL "no .env in the APK"
  result CONFIG FAIL "differs from ${PIN:0:9}: -n _w.json, A.json, B.json"
  start half_without_unzip; head -c 700 "$ROOT/good.apk" >"$APK"; apk "$NO_UNZIP"
  could_not_start "This file is not an APK"
  # For tar.exe alone, the next two are good files.
  start no_last_byte_without_unzip; head -c -1 "$ROOT/good.apk" >"$APK"; apk "$NO_UNZIP"
  could_not_start "This file is not an APK"
  start no_middle_without_unzip; { head -c 300 "$ROOT/good.apk"; tail -c +401 "$ROOT/good.apk"; } >"$APK"; apk "$NO_UNZIP"
  could_not_start "This file is not an APK"
  start tar_cannot_read_a_name # it leaves that name out, and ends with 1
  fake_tar 'echo AndroidManifest.xml' 'exit 1'; apk "$NO_UNZIP" "SYSTEMROOT=$T"
  could_not_start "This file is not an APK"
}

package() {
  # A variable of your shell must not get into the result: the command has one called "more".
  start another_package; apk FAKE_PACKAGE=org.example.three more=x; only PACKAGE
  result PACKAGE FAIL "the APK has org.example.three, not the package of demo-uat"
  says "Not passed. Failed: PACKAGE. Do not publish this APK."
  check "first line of the report" test "${REPORT%%$'\n'*}" = "**Not passed.** Failed: PACKAGE. Do not publish this APK."
  check "for which version" has "$REPORT" "demo-uat 2.2.130 (130)"
  start another_state; run package-differs "$VERSION+$NUMBER" "$APK"; only PACKAGE
  result PACKAGE FAIL "the APK has $PACKAGE, not the package of package-differs"
  start aapt2_fails; apk FAKE_AAPT2=fails; only PACKAGE VERSION CONTENTS
  result PACKAGE FAIL "the package in the APK is not readable"
  result VERSION FAIL "the version in the APK is not readable"
  start aapt2_fails_later; apk FAKE_AAPT2=fails_later; only CONTENTS
  result CONTENTS FAIL "the APK is not readable"
}

version() {
  start start_of_the_number; run demo-uat "$VERSION+13" "$APK"; only VERSION
  result VERSION FAIL "the APK has 2.2.130 (130). An old file after a failed build?"
  start another_name; apk FAKE_VERSION=2.2.13; only VERSION
  result VERSION FAIL "the APK has 2.2.13 (130)."
  start another_number; apk FAKE_NUMBER=13; only VERSION
  result VERSION FAIL "the APK has 2.2.130 (13)."
  # read_apk stops at such a name, before it looks at the key.
  start strange_name; apk "FAKE_VERSION=2.2 $ROOT" "FAKE_PACKAGE=$ROOT"; only PACKAGE VERSION CONTENTS
  result PACKAGE FAIL "the package in the APK is not readable"
  result VERSION FAIL "the version in the APK is not readable"
}

key() {
  start another_key; run key-differs "$VERSION+$NUMBER" "$APK"; only KEY
  result KEY FAIL "another key"
  start key_by_hand; run "FAKE_CERT=${CERT^^}" key-by-hand "$VERSION+$NUMBER" "$APK"
  check "colons, spaces and capital letters are no difference" test "$CODE" -eq 0
  start two_signers; apk FAKE_SIGNER=two; only KEY
  result KEY FAIL "signature not valid, or not one signer"
  start broken; apk FAKE_SIGNER=broken; only KEY
  result KEY FAIL "signature not valid, or not one signer"
}

server() {
  start url; run url-differs "$VERSION+$NUMBER" "$APK"; only SERVER
  result SERVER FAIL "differs in: BASE_URL"; never_says "TENANT_ID"
  # The other checks do not need the server, so these runs also try an answer of GitHub.
  start tenant; run FAKE_RUN=404 tenant-differs "$VERSION+$NUMBER" "$APK"; only SERVER SOURCE
  result SOURCE "NOT RUN" "GitHub did not answer (HTTP 404)"
  result SERVER FAIL "differs in: TENANT_ID"
  start environment; run FAKE_RUN=403 env-differs "$VERSION+$NUMBER" "$APK"; only SERVER SOURCE
  result SOURCE "NOT RUN" "$TOO_MANY (HTTP 403)"
  result SERVER FAIL "differs in: ENV_NAME" # the app reads prod and PROD as different
  start old_line; run FAKE_RUN=500 old-line "$VERSION+$NUMBER" "$APK"; only SOURCE
  result SOURCE "NOT RUN" "GitHub did not answer (HTTP 500)"
  result SERVER PASS "fits old-line"
  start nearly_the_same # the app puts address and path together, so it needs the last /
  dotenv "${URL%/}" "${TENANT^}" "$ENVIRONMENT" >"$T/env"
  change_apk cp "$T/env" "$IN_APK/.env"; apk; only SERVER
  result SERVER FAIL "differs in: BASE_URL, TENANT_ID"
  start no_env; change_apk rm "$IN_APK/.env"; apk; only SERVER
  result SERVER FAIL "no .env in the APK"
  start another_env_file; change_apk cp "$IN_APK/.env" "$IN_APK/.env-prod"; apk; only SERVER
  result SERVER FAIL "the APK has other .env files too"; never_says .env-prod
  start example_file_and_another_url; change_apk cp "$IN_APK/.env" "$IN_APK/.env.example"
  run url-differs "$VERSION+$NUMBER" "$APK"; only SERVER
  result SERVER FAIL "the APK has other .env files too; differs in: BASE_URL"; never_says .env.example
  start env_of_another_state
  dotenv "$URL_2" "$TENANT_2" "$ENVIRONMENT" >"$T/env"
  change_apk cp "$T/env" "$IN_APK/.env"; apk; only SERVER
  result SERVER FAIL "differs in: BASE_URL, TENANT_ID"
}

empty_in_the_file() {
  start empty; run empty-uat "$VERSION+$NUMBER" "$APK"; only PACKAGE KEY SERVER FIREBASE
  result PACKAGE FAIL "PACKAGE is empty in tools/apk-values.env"
  result KEY FAIL "KEY_SHA256 is empty in tools/apk-values.env"
  result SERVER FAIL "BASE_URL is empty, TENANT_ID is empty, ENV_NAME is empty in tools/apk-values.env"
  result FIREBASE FAIL "FIREBASE_APP_ID is empty, FIREBASE_API_KEY is empty, FIREBASE_PROJECT is empty in tools/apk-values.env"
  says "Not passed. Failed: PACKAGE, KEY, SERVER, FIREBASE. Do not publish this APK."
  start empty_on_both_sides; echo x >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"
  run empty-uat "$VERSION+$NUMBER" "$APK"
  result SERVER FAIL "BASE_URL is empty, TENANT_ID is empty, ENV_NAME is empty in tools/apk-values.env"
  run empty-lines "$VERSION+$NUMBER" "$APK"; only SERVER
  result SERVER FAIL "BASE_URL is empty, TENANT_ID is empty, ENV_NAME is empty in tools/apk-values.env"
}

old_update_setting() { # APKs and values files from before the file service have it. Nothing reads it now
  local state
  for state in demo-uat old-line old-empty-line; do
    start "old_apk_$state"; old_dotenv >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"
    run "$state" "$VERSION+$NUMBER" "$APK"
    check "exit 0" test "$CODE" -eq 0
    result SERVER PASS "fits $state"; never_says UPDATE_
  done
}

firebase() {
  start app_id; run app-id-differs "$VERSION+$NUMBER" "$APK"; only FIREBASE
  result FIREBASE FAIL "differs in: app ID"
  start api_key; run api-key-differs "$VERSION+$NUMBER" "$APK"; only FIREBASE
  result FIREBASE FAIL "differs in: API key"
  start project; run project-differs "$VERSION+$NUMBER" "$APK"; only FIREBASE
  result FIREBASE FAIL "differs in: project"
  start new_bucket; with_code "$APP_ID" "$SENDER" "$API_KEY" "$PROJECT" "$PROJECT.firebasestorage.app"; apk
  check "exit 0" test "$CODE" -eq 0
}

firebase_of_two_projects() {
  local long
  start sender_of_another # as in one real APK
  with_code "$APP_ID" "$SENDER_2" "$API_KEY_2" "$PROJECT" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "values of two projects"
  start project_of_another
  with_code "$APP_ID" "$SENDER" "$API_KEY" "$PROJECT_2" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "values of two projects"
  start project_with_a_longer_name
  with_code "$APP_ID" "$SENDER" "$API_KEY" "$PROJECT-uat" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "values of two projects"
  start sender_only_in_longer_texts
  with_code "$APP_ID" "$SENDER-x.apps.example.invalid" "$API_KEY" "$PROJECT" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "values of two projects"
  start long_name; long="$(repeat p 64)" # no project has one, and its length needs two bytes
  with_code "$APP_ID" "$SENDER" "$API_KEY" "$long" "$long.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "values of two projects"
  start key_of_another
  with_code "$APP_ID" "$SENDER" "$API_KEY_2" "$PROJECT" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "differs in: API key"
}

firebase_not_one_of_each() {
  local none="not one app ID, API key and bucket"
  start two_app_ids
  with_code "$APP_ID $APP_ID_2" "$SENDER" "$API_KEY" "$PROJECT" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "$none"
  start two_keys
  with_code "$APP_ID" "$SENDER" "$API_KEY $API_KEY_2" "$PROJECT" "$PROJECT.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "$none"
  start two_buckets
  with_code "$APP_ID" "$SENDER" "$API_KEY" "$PROJECT" "$PROJECT.appspot.com $PROJECT_2.appspot.com"; apk; only FIREBASE
  result FIREBASE FAIL "$none"
  start no_values_in_the_code; with_code a b c d e; apk; only FIREBASE
  result FIREBASE FAIL "$none"
  start only_32_bit; change_apk rm -r lib/arm64-v8a; apk; only FIREBASE CONTENTS
  result FIREBASE FAIL "no 64-bit code"
}

commit() {
  local good="$COMMIT 0"
  start no_stamp; change_apk rm assets/build_stamp.txt; apk; only COMMIT CONTENTS CONFIG SOURCE
  result COMMIT FAIL "no commit in the APK: it is an old APK, or the build did not write it"
  result CONTENTS "NOT RUN" "no single commit in the APK"
  result CONFIG "NOT RUN" "no single commit in the APK"
  result SOURCE "NOT RUN" "no single commit in the APK"
  says "Not passed. Failed: COMMIT. Not run: CONTENTS, CONFIG, SOURCE. Do not publish this APK."
  check "asks nothing without a commit" test ! -s "$CALLS"
  start no_git; stamp none none; apk; only COMMIT CONTENTS CONFIG SOURCE
  result COMMIT FAIL "git did not answer during the build"
  start git_stopped; stamp "$good" none; apk; only COMMIT CONTENTS CONFIG SOURCE
  result COMMIT FAIL "git did not answer during the build"
  start short_commit; stamp "${COMMIT:0:9} 0" "${COMMIT:0:9} 0"; apk; only COMMIT CONTENTS CONFIG SOURCE
  result COMMIT FAIL "the stamp is not readable"
  start one_line; stamp "$good" ""; apk; only COMMIT CONTENTS CONFIG SOURCE
  result COMMIT FAIL "the stamp is not readable"
  start other_commit; stamp "$good" "$OLD 0"; apk; only COMMIT CONTENTS CONFIG SOURCE
  result COMMIT FAIL "changed during the build"
  result CONFIG "NOT RUN" "no single commit in the APK"
}

contents() { # what the APK asks for, and on which phones it runs, against the list in the app commit
  local list="see tools/release/apk_contents.txt" p="uses-permission: name="
  start new_permission; apk "FAKE_MORE=$p'android.permission.READ_SMS'"; only CONTENTS
  result CONTENTS FAIL "new: permission android.permission.READ_SMS; $list"
  says "Not passed. Failed: CONTENTS. Do not publish this APK."
  start the_same_twice; apk "FAKE_MORE=$p'android.permission.CAMERA'"
  check "exit 0" test "$CODE" -eq 0
  start only_for_newer_phones; apk "FAKE_MORE=uses-permission-sdk-23: name='android.permission.READ_SMS'"; only CONTENTS
  result CONTENTS FAIL "new: permission android.permission.READ_SMS; $list"
  start on_more_phones; apk "FAKE_WITHOUT=STORAGE" "FAKE_MORE=$p'android.permission.STORAGE'"; only CONTENTS
  result CONTENTS FAIL \
    "new: permission android.permission.STORAGE; gone: permission android.permission.STORAGE up to 28; $list"
  start one_less; apk FAKE_WITHOUT=CAMERA; only CONTENTS
  result CONTENTS FAIL "gone: permission android.permission.CAMERA; $list"
  start of_another_app; apk "FAKE_MORE=$p'org.example.three.OWN_PERMISSION'"; only CONTENTS
  result CONTENTS FAIL "new: permission org.example.three.OWN_PERMISSION; $list"
  start almost_our_own; apk "FAKE_MORE=$p'${PACKAGE//./x}.OWN_PERMISSION'"; only CONTENTS
  result CONTENTS FAIL "new: permission ${PACKAGE//./x}.OWN_PERMISSION; $list"
  start build_tools_35; apk FAKE_SDK_NAME=minSdkVersion # its aapt2 has another word for it
  check "exit 0" test "$CODE" -eq 0
  start newer_android; apk FAKE_SDK=24; only CONTENTS
  result CONTENTS FAIL "new: minSdk 24; gone: minSdk 21; $list"
  start debug_build; apk FAKE_MORE=application-debuggable; only CONTENTS
  result CONTENTS FAIL "new: debuggable; $list"
  start one_processor_less; change_apk rm lib/armeabi-v7a/libapp.so; apk; only CONTENTS
  result CONTENTS FAIL "gone: code armeabi-v7a; $list"
  start one_processor_more; change_apk cp -r lib/arm64-v8a lib/x86_64; apk; only CONTENTS
  result CONTENTS FAIL "new: code x86_64; $list"
  start strange_text; apk "FAKE_MORE=$p'a\`b\$(c)<d>'"; only CONTENTS
  result CONTENTS FAIL "new: permission a_b__c__d_; $list"
  start no_list_yet; stamp "$OLDEST 0" "$OLDEST 0"; apk; only CONTENTS CONFIG
  result CONTENTS "NOT RUN" "the app commit has no tools/release/apk_contents.txt"
  start windows_line_ends_in_the_list own; local list_file="$R/tools/release/apk_contents.txt" new
  sed -i.old 's/$/\r/' "$list_file"; rm "$list_file.old"
  git -C "$R" -c core.autocrlf=false commit -qam crlf; new="$(git -C "$R" rev-parse HEAD)"
  check "the list has them" has "$(git -C "$R" show "$new:tools/release/apk_contents.txt" | od -c)" '\r'
  stamp "$new 0" "$new 0"; apk
  check "exit 0" test "$CODE" -eq 0
}

the_list_of_this_repo() { # each line has a form that the check can write. If not, no APK can pass
  local file="$HERE/../release/apk_contents.txt" bad
  start the_list_of_this_repo; CODE=0
  bad="$(tr -d '\r' <"$file" | grep -vE \
    '^(#.*|(minSdk|targetSdk) [0-9]+|code [a-z0-9_-]+|permission [A-Za-z0-9_.]+( up to [0-9]+)?|)$')"
  check "no other lines: $bad" test -z "$bad"
  check "both Android versions" test "$(grep -cE '^(minSdk|targetSdk) ' "$file")" -eq 2
  check "64-bit phones" grep -q '^code arm64-v8a' "$file"
  check "permissions" test "$(grep -c '^permission ' "$file")" -gt 10
}

uncommitted() { # the commit is known, so the other two checks still say something
  start two_changes; stamp "$COMMIT 2" "$COMMIT 2"; apk; only COMMIT
  result COMMIT FAIL "2 changes in no commit, hidden from git, or a pubspec_overrides.yaml"
  start changed_during_the_build; stamp "$COMMIT 0" "$COMMIT 1"; apk; only COMMIT
  result COMMIT FAIL "changed during the build"
  start changed_config_too; stamp "$COMMIT 1" "$COMMIT 1"
  echo '{}' >"$T/in/$IN_APK/assets/configs/json/B.json"; change_apk_again true
  apk; only COMMIT CONFIG
  result COMMIT FAIL "1 change in no commit, hidden"
  result CONFIG FAIL "differs from ${PIN:0:9}: B.json"
}

commit_on_github() {
  local answers number word what
  start not_pushed; apk FAKE_COMMIT=422 FAKE_RUN=no_run; only COMMIT SOURCE
  result COMMIT FAIL "not on GitHub, push it"
  result SOURCE "NOT RUN" "no run, push the commit to ci-demo/<name>"
  check "3 questions" test "$(wc -l <"$CALLS")" -eq 3
  start too_many_questions; apk FAKE_COMMIT=429 FAKE_RUN=429; only COMMIT SOURCE
  result COMMIT "NOT RUN" "$TOO_MANY (HTTP 429)"
  result SOURCE "NOT RUN" "$TOO_MANY (HTTP 429)"
  start no_answer; apk FAKE_COMMIT=403; only COMMIT
  result COMMIT "NOT RUN" "$TOO_MANY (HTTP 403)"
  says "Not passed yet. Not run: COMMIT."
  check "first line of the report" test "${REPORT%%$'\n'*}" = "**Not passed yet.** Not run: COMMIT."
  for answers in "404 cancelled" "500 timed_out" "000 startup_failure" "cut in_progress"; do
    read -r number word <<<"$answers"
    [[ "$word" == in_progress ]] && what="Wait for it" || what="Run it again on the Actions page"
    start "commit_${number}_run_$word"; apk "FAKE_COMMIT=$number" "FAKE_RUN=$word"; only COMMIT SOURCE
    result COMMIT "NOT RUN" "GitHub did not answer (HTTP ${number/cut/000})"
    result SOURCE "NOT RUN" "GitHub says: $word. $what"
    says "Not passed yet. Not run: COMMIT, SOURCE."
  done
}

config() {
  local json="$IN_APK/assets/configs/json" folder
  start clone_has_newer_work own; folder="$R/$APP/assets/configs"
  echo '{}' | tee "$folder/json/B.json" >"$folder/json/C.json"
  git -C "$folder" add -A; git -C "$folder" commit -qm newer; echo '[]' >"$folder/json/A.json"
  apk; check "compares with the commit that the app names" test "$CODE" -eq 0
  start both_changed; change_apk sed -i.old 's/1/2/' "$json/A.json" "$json/B.json"
  change_apk_again rm "$json/A.json.old" "$json/B.json.old"; apk; only CONFIG
  result CONFIG FAIL "differs from ${PIN:0:9}: A.json, B.json"
  start one_missing; change_apk rm "$json/A.json"; apk; only CONFIG
  result CONFIG FAIL "differs from ${PIN:0:9}: A.json"; never_says "B.json"
  start one_too_many; change_apk cp "$json/A.json" "$json/-n \$w.json"; apk; only CONFIG
  result CONFIG FAIL "differs from ${PIN:0:9}: -n _w.json"; never_says "A.json"
}

config_commit_not_known() {
  start not_in_the_app_clone own; rm -rf "${R:?}/.git"; git init -q "$R"; apk; only CONTENTS CONFIG
  result CONTENTS "NOT RUN" "your clone lacks the commit, run git fetch"
  result CONFIG "NOT RUN" "your clone lacks the commit, run git fetch"; never_says "Your folder" # git cannot say
  start not_in_the_config_clone own; rm -rf "${R:?}/${APP:?}/assets/configs/.git"
  git init -q "$R/$APP/assets/configs"; apk; only CONFIG
  result CONFIG "NOT RUN" "your config clone lacks commit ${PIN:0:9}, run git fetch there"
  # Git then answers for the app repo around it.
  start config_without_git own; rm -rf "${R:?}/${APP:?}/assets/configs/.git"; apk; only CONFIG
  result CONFIG "NOT RUN" "no config clone, run tools/release/get_settings.sh"
  start no_config_folder own; rm -rf "${R:?}/${APP:?}/assets/configs"; apk; only CONFIG
  result CONFIG "NOT RUN" "no config clone, run tools/release/get_settings.sh"
  start commit_names_no_config; stamp "$OLD 0" "$OLD 0"; apk; only CONFIG
  result COMMIT PASS "${OLD:0:9}, nothing uncommitted. Your folder is at another commit"; asked_about "$OLD"
  result CONFIG "NOT RUN" "the app commit names no config commit"
}

config_commit_without_files() { # an empty list on both sides is not the same config
  start no_files own
  local new folder="$R/$APP/assets/configs"
  git -C "$folder" rm -rq json; git -C "$folder" commit -qm gone
  sed -i.old "s/$PIN/$(git -C "$folder" rev-parse HEAD)/" "$R/tools/release/settings-pin.json"
  git -C "$R" commit -qam pin; new="$(git -C "$R" rev-parse HEAD)"
  stamp "$new 0" "$new 0"; change_apk_again rm -r "$IN_APK/assets/configs"
  apk; only CONFIG
  result CONFIG FAIL "no config files in the APK"
}

source_checks() {
  start red; apk FAKE_RUN=failure; only SOURCE
  result SOURCE FAIL "red, https://github.com/$ONLINE/actions/runs/7"
  start one_long_line; apk FAKE_ONE_LINE=yes
  check "exit 0" test "$CODE" -eq 0
  result SOURCE PASS "green, https://github.com/$ONLINE/actions/runs/7"
  start no_run; apk FAKE_RUN=no_run; only SOURCE
  result SOURCE "NOT RUN" "no run, push the commit to ci-demo/<name>"
  start stopped_and_green; apk FAKE_RUN=cancelled,success
  check "exit 0" test "$CODE" -eq 0
  result SOURCE PASS "green, https://github.com/$ONLINE/actions/runs/6"
  start stopped_and_green_in_one_line; apk FAKE_ONE_LINE=yes FAKE_RUN=cancelled,cancelled,success
  check "exit 0" test "$CODE" -eq 0
  result SOURCE PASS "green, https://github.com/$ONLINE/actions/runs/5"
  start stopped_and_red; apk FAKE_RUN=cancelled,failure,success; only SOURCE
  result SOURCE FAIL "red, https://github.com/$ONLINE/actions/runs/6"
  start red_after_green; apk FAKE_RUN=failure,success; only SOURCE
  result SOURCE FAIL "red, https://github.com/$ONLINE/actions/runs/7"
  start all_stopped; apk FAKE_RUN=cancelled,cancelled; only SOURCE
  result SOURCE "NOT RUN" "GitHub says: cancelled. Run it again on the Actions page"
  start too_long_after_green; apk FAKE_RUN=timed_out,success; only SOURCE
  result SOURCE "NOT RUN" "GitHub says: timed_out. Run it again on the Actions page"
  start no_network; apk FAKE_COMMIT=000 FAKE_RUN=000; only COMMIT SOURCE
  result SOURCE "NOT RUN" "GitHub did not answer (HTTP 000)"
}

strange_answers() { # of GitHub, or of something that says it is GitHub
  local text="GitHub's answer is not readable" link
  start strange_word; apk "FAKE_RUN=<b>${PRIVATE[0]}</b>"; only SOURCE
  result SOURCE "NOT RUN" "$text"
  start strange_status; apk FAKE_RUN=strange_status; only SOURCE
  result SOURCE "NOT RUN" "$text"
  start not_json; apk FAKE_RUN=not_json; only SOURCE
  result SOURCE "NOT RUN" "$text"
  start run_of_another_commit; apk "FAKE_SHA=$OLD"; only SOURCE
  result SOURCE "NOT RUN" "$text"
  for link in "https://example.invalid/$ONLINE/actions/runs/7" "https://github.com/$ONLINE/actions/runs/7/../x" \
    "https://github.com/some/repo/actions/runs/7"; do
    start strange_link; apk "FAKE_LINK=$link"
    check "exit 0" test "$CODE" -eq 0
    result SOURCE PASS green; never_says "runs/7"
  done
}

report() {
  start old_report; old_report; apk
  never_says "of an old run"
  start report_cannot_be_written; mkdir "$APK.report.md"; apk
  check "exit 1" test "$CODE" -eq 1
  says "The report could not be written"
  check "nothing in that folder" test -z "$(ls -A "$APK.report.md")"
}

stopped_by_hand() {
  local signal pid i
  export STARTED="$ROOT/started"
  trap - INT # this case runs in the background, and bash 5.3 lets each program there ignore Ctrl-C
  for signal in INT TERM; do
    start "stopped_by_$signal"; old_report; rm -f "$STARTED"
    set -m # an own group of processes, as in a terminal
    FAKE_SIGNER=slow BUILD_TOOLS="$TOOLS" bash "$R/tools/release/check_apk.sh" demo-uat "$VERSION+$NUMBER" "$APK" \
      >"$T/out" 2>&1 &
    pid=$!
    set +m
    for i in $(seq 200); do [[ ! -e "$STARTED" ]] || break; sleep 0.1; done
    # Closing the window can leave this folder behind.
    check "has a temporary folder, with the values of this state only" \
      test "$(grep -raohE 'org\.example\.(one|two)' "$TMPDIR" | sort -u)" = "$PACKAGE"
    kill "-$signal" -- "-$pid"; wait "$pid"; CODE=$?
    OUT="$(cat "$T/out")" REPORT=""
    check "exit 130" test "$CODE" -eq 130
    check "leaves no temporary folder" test -z "$(ls -A "$TMPDIR")"
    check "no report" test ! -e "$APK.report.md"
    says PACKAGE; never_says KEY
  done
}

gone() { # number of a process
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$1" 2>/dev/null || return 0; sleep 0.2; done
  return 1
}
stopped_during_the_list() { # the APK passed already
  local how pid i
  export STARTED="$ROOT/started_list"
  trap - INT # see stopped_by_hand
  for how in INT TERM INT_without_timeout INT_at_the_start; do
    start "stopped_during_the_list_$how"; rm -f "$STARTED"; : >"$T/env"
    case "$how" in
    *without_timeout) # as on a Mac
      echo 'command() { [[ "$*" != "-v timeout" ]] && builtin command "$@"; }' >"$T/env" ;;
    *at_the_start) # Ctrl-C comes before the next command after the start of the list
      echo 'set() { [[ "$*" != +m ]] || { until [[ -e "$STARTED" ]]; do sleep 0.1; done; kill -INT $$; }; builtin set "$@"; }' >"$T/env" ;;
    esac
    set -m
    # The real list has programs below it, dart and git. They must end too.
    FAKE_LIST_DOES='sleep 30 & echo "$!" >"$STARTED.part"; mv "$STARTED.part" "$STARTED"; wait' BASH_ENV="$T/env" \
      BUILD_TOOLS="$TOOLS" bash "$R/tools/release/check_apk.sh" demo-uat "$VERSION+$NUMBER" "$APK" >"$T/out" 2>&1 &
    pid=$!
    set +m
    for i in $(seq 300); do [[ ! -e "$STARTED" ]] && kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    i=$SECONDS; [[ "$how" == *at_the_start && -e "$STARTED" ]] || kill "-${how%%_*}" -- "-$pid"
    wait "$pid"; CODE=$?
    OUT="$(cat "$T/out")" REPORT="$(cat "$APK.report.md")"
    check "exit 130" test "$CODE" -eq 130
    check "at once" test $((SECONDS - i)) -lt 10
    check "the list was running" test -s "$STARTED"
    check "ends the programs of the list too" gone "$(cat "$STARTED")"
    check "leaves no temporary file" test -z "$(ls -A "$TMPDIR")"
    check "the report stays" test "${REPORT%%$'\n'*}" = "**Passed.** demo-uat 2.2.130 (130): 9 of 9 checks."
    never_says "$OTHERS"
  done
}

save() {
  start first_time own; local file="$R/tools/apk-values.env"
  rm "$file"; run --save new-uat "$APK"
  check "exit 0" test "$CODE" -eq 0
  says "Saved 8 values for [new-uat] in tools/apk-values.env, from version 2.2.130 (130)"
  windows || check "only you can read it" test "$(ls -l "$file" | cut -c1-10)" = "-rw-------"
  check "no report" test ! -e "$APK.report.md"
  check "asked nothing" test ! -s "$CALLS"
  run new-uat "$VERSION+$NUMBER" "$APK"
  check "the APK fits its own values" test "$CODE" -eq 0
  rm "$APK.report.md" "$CALLS.list"; : >"$CALLS"; cp "$file" "$T/before"
  run --save new-uat "$APK"; could_not_start "[new-uat] exists already. Change it by hand"
  check "changes nothing" cmp -s "$file" "$T/before"
}

save_next_to_others() {
  start no_line_end own; local file="$R/tools/apk-values.env"
  printf '[old-uat]\nPACKAGE="x"' >"$file"; cp "$file" "$T/before"
  # Without quotes, the text after a # would be lost.
  dotenv "$URL#/one" "$TENANT" "$ENVIRONMENT" >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"
  run --save new-uat "$APK"
  check "exit 0" test "$CODE" -eq 0
  check "keeps the other part" cmp -s <(head -c "$(wc -c <"$T/before")" "$file") "$T/before"
  check "has the whole address" grep -qF "$URL#/one" "$file"
  run new-uat "$VERSION+$NUMBER" "$APK"
  check "the APK fits its own values" test "$CODE" -eq 0
  start part_is_there_twice own; cp "$R/tools/apk-values.env" "$T/before"
  run --save twice-uat "$APK"; could_not_start "[twice-uat] exists already. Change it by hand"
  check "changes nothing" cmp -s "$R/tools/apk-values.env" "$T/before"
}

save_what_is_there() {
  start old_apk own; local file="$R/tools/apk-values.env"
  old_dotenv >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"; run --save old-uat "$APK"
  check "exit 0" test "$CODE" -eq 0
  says "Saved 8 values"; never_says "Not in this APK"
  check "does not save the old setting" test -z "$(sed '1,/old-uat/d' "$file" | grep UPDATE_)"
  start no_env own; file="$R/tools/apk-values.env"; change_apk rm "$IN_APK/.env"; run --save no-env "$APK"
  check "exit 0" test "$CODE" -eq 0
  says "Saved 5 values"; says "Not in this APK: BASE_URL, TENANT_ID, ENV_NAME"
  check "no empty line" test -z "$(sed '1,/no-env/d' "$file" | grep '=""')"
}

save_refused() {
  start bad_values own; local file="$R/tools/apk-values.env"; rm "$file"
  run FAKE_SIGNER=broken --save new-uat "$APK"; could_not_start "The signature is not valid"
  run FAKE_SIGNER=two --save new-uat "$APK"; could_not_start "The signature is not valid"
  run FAKE_CERT=a1 --save new-uat "$APK"; could_not_start "The signature is not valid"
  run FAKE_AAPT2=fails --save new-uat "$APK"; could_not_start "This file is not an APK"
  run --save new-uat "$T/none.apk"; could_not_start "There is no such APK"
  run FAKE_SIGNER=no_java --save new-uat "$APK"; could_not_start "It needs Java"
  with_code "$APP_ID" "$SENDER_2" "$API_KEY_2" "$PROJECT" "$PROJECT.appspot.com"
  run --save new-uat "$APK"; could_not_start "Firebase in this APK: values of two projects"
  with_code a b c d e; run --save new-uat "$APK"; could_not_start "Firebase in this APK: not one app ID, API key and bucket"
  change_apk_again rm -r lib/arm64-v8a
  run --save new-uat "$APK"; could_not_start "Firebase in this APK: no 64-bit code"
  check "made no file" test ! -e "$file"
  start file_cannot_be_written own; rm "$R/tools/apk-values.env"; mkdir "$R/tools/apk-values.env"
  run --save new-uat "$APK"; could_not_start "tools/apk-values.env could not be written"
}

kept_out_of_git() { # in this repo, not in a test repo
  local file
  start kept_out_of_git
  [[ "$(git -C "$HERE/../.." rev-parse --show-prefix 2>&1)" == "" ]] ||
    { echo "SKIPPED: $NAME: this folder is not a git repo"; return 0; }
  for file in tools/apk-values.env tools/apk-values.env.bak "$APP/.env-prod" "$APP/x.apk.report.md"; do
    check "git ignores $file" git -C "$HERE/../.." check-ignore -q "$file"
  done
}

the_search_for_private_values() { # finds each of them, also in capital letters
  local value
  start search; CODE=0 OUT=""
  for value in "${PRIVATE[@]}" "$T" "$BASE" "$TOOLS"; do
    check "finds a private value" test -n "$(private_in "a line"$'\n'"with ${value^^}: x")"
  done
  check "finds nothing in a good text" test -z "$(private_in "PASS KEY the key of demo-uat")"
}

# --- tools/release/read_apk.sh, started by itself ---

reader() { # variables, then the arguments. Sets OUT, ERR and CODE
  local vars=("BUILD_TOOLS=$TOOLS")
  while [[ "${1:-}" == [A-Z]*=* ]]; do vars+=("$1"); shift; done
  OUT="$(cd "$T" && env "${vars[@]}" bash "$R/tools/release/read_apk.sh" "$@" 2>"$T/err")"; CODE=$?
  ERR="$(cat "$T/err")"
  check "leaves no temporary folder" test -z "$(ls -A "$TMPDIR" 2>/dev/null)"
}
lines() { # url, tenant, path of MDMS or nothing: what the reader prints for the APK of this test
  printf '%s\n' "PACKAGE=$PACKAGE" "VERSION=$VERSION" "VERSION_CODE=$NUMBER" "CERT_SHA256=$CERT" "BASE_URL=$1" "TENANT_ID=$2" \
    "MDMS_API_PATH=${3:-}" "SHA256=$(sha256sum <"$APK" | cut -d' ' -f1)" "SIZE=$(wc -c <"$APK" | tr -d ' ')"
}
prints() { # url, tenant, path of MDMS or nothing
  check "exit 0" test "$CODE" -eq 0
  check "prints the nine lines, and no other" test "$OUT" = "$(lines "$@")"
}
stops() { # reason
  check "exit 1" test "$CODE" -eq 1
  check "prints no value" test -z "$OUT"
  check "says why: '$1' (says '${ERR##*$'\n'}')" test "${ERR##*$'\n'}" = "STOP: $1"
}
env_file() { # lines of a .env: puts it into the APK
  printf '%s\r\n' "$@" >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"
}

reader_reads() {
  start reader_good; reader "$APK"; prints "$URL" "$TENANT"
  start reader_short_path; mv "$APK" "$T/-a b.apk"; APK="$T/-a b.apk"; reader "-a b.apk"; prints "$URL" "$TENANT"
  start reader_old_apk; old_dotenv >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"
  reader "$APK"; prints "$URL" "$TENANT"
  start reader_new_build; local want; want="$(lines "$URL" "$TENANT")"; reader "FAKE_NEW_BUILD=$APK" "$APK"
  check "size and checksum are of the file that was read" test "$CODE$OUT" = "0$want"
  start reader_relative_folder; reader TMPDIR=tmp "$APK"; prints "$URL" "$TENANT"
  start reader_colons; reader "FAKE_CERT=$(sed 's/../&:/g; s/:$//' <<<"${CERT^^}")" "$APK"; prints "$URL" "$TENANT"
  windows || return 0
  start reader_windows_path; reader "$(cygpath -w "$APK")"; prints "$URL" "$TENANT"
  start reader_without_unzip; reader "$NO_UNZIP" "$APK"; prints "$URL" "$TENANT"
  check "no Windows line ends" lacks "$(bash "$R/tools/release/read_apk.sh" "$APK" 2>/dev/null | od -c)" '\r'
}

reader_values() { # as the app reads them, and to the end of the line
  local odd="${URL}a=b?c=d&e=\$HOME#f \"g"
  start reader_odd; env_file "BASE_URL='$odd'" 'TENANT_ID=ten=ant  # a remark'; reader "$APK"; prints "$odd" "ten=ant"
  start reader_first_wins; env_file "#BASE_URL=$URL_2" "BASE_URL=$URL" "BASE_URL=$URL_2" "export TENANT_ID=\"$TENANT\""
  reader "$APK"; prints "$URL" "$TENANT"
  start reader_byte_order_mark; env_file $'\xef\xbb\xbf'"BASE_URL=$URL" "TENANT_ID=$TENANT"
  reader "$APK"; prints "$URL" "$TENANT"
  start reader_mdms_path; env_file "BASE_URL=$URL" "TENANT_ID=$TENANT" 'MDMS_API_PATH="other/v1/_search"'
  reader "$APK"; prints "$URL" "$TENANT" "other/v1/_search"
  start reader_no_mdms_path; env_file "BASE_URL=$URL" "TENANT_ID=$TENANT" "#MDMS_API_PATH=other/v1/_search"
  reader "$APK"; prints "$URL" "$TENANT" ""
}

reader_stops() {
  start reader_aapt2_fails; reader FAKE_AAPT2=fails "$APK"; stops "aapt2 could not read app.apk."
  start reader_package; reader "FAKE_PACKAGE=org.example one" "$APK"; stops "Unexpected package name in the APK."
  start reader_number; reader FAKE_NUMBER=13a "$APK"; stops "No numeric versionCode in the APK."
  start reader_version; reader FAKE_VERSION=2.2.130+5 "$APK"; stops "Unexpected versionName '2.2.130+5'."
  start reader_control_in_version; reader $'FAKE_VERSION=2.2\e]0;x\a\xc2\x9b' "$APK"; stops "Unexpected versionName '2.2]0;x'."
  start reader_words_of_tools # a name in the APK must not change the terminal of the person who reads it
  reader $'NOISE=one\e[31m\xc2\x9btwo' FAKE_AAPT2=fails "$APK"; stops "aapt2 could not read app.apk."
  check "shows what aapt2 says, as plain text" has "$ERR" "one[31mtwo"
  reader $'NOISE=one\e[31m\xc2\x9btwo' FAKE_SIGNER=broken "$APK"; stops "apksigner: the APK signature is not valid."
  check "shows what both say, as plain text" test "$(grep -c 'one\[31mtwo$' <<<"$ERR")" -eq 2
  start reader_two_signers; reader FAKE_SIGNER=two "$APK"; stops "Expected exactly one signer."
  start reader_broken; reader FAKE_SIGNER=broken "$APK"; stops "apksigner: the APK signature is not valid."
  start reader_short_key; reader FAKE_CERT=a1 "$APK"; stops "Could not read the signing certificate digest."
  start reader_no_env; change_apk rm "$IN_APK/.env"; reader "$APK"; stops "The APK has no bundled .env."
  start reader_no_url; env_file 'BASE_URL=""' "TENANT_ID=$TENANT"; reader "$APK"; stops "BASE_URL is empty in the APK's .env."
  start reader_no_tenant; env_file "BASE_URL=$URL" "#TENANT_ID=$TENANT"; reader "$APK"; stops "TENANT_ID is empty in the APK's .env."
  start reader_control_character; env_file "BASE_URL=\"$URL"$'\e'"\"" "TENANT_ID=$TENANT"; reader "$APK"
  stops "A server value in the APK's .env has a control character."
  start reader_control_in_tenant; env_file "BASE_URL=$URL" "TENANT_ID=ten"$'\e'"ant"; reader "$APK"
  stops "A server value in the APK's .env has a control character."
  start reader_zero_byte # grep then does not print the line. An older one says "Binary file ... matches", a newer one nothing
  printf 'BASE_URL=%s\0x\r\nTENANT_ID=%s\r\n' "$URL" "$TENANT" >"$T/env"; change_apk cp "$T/env" "$IN_APK/.env"; reader "$APK"
  check "exit 1" test "$CODE" -eq 1
  check "prints no value" test -z "$OUT"
  check "says why (says '${ERR##*$'\n'}')" has "${ERR##*$'\n'}" "STOP: "
  start reader_empty_mdms_path; env_file "BASE_URL=$URL" "TENANT_ID=$TENANT" "MDMS_API_PATH="; reader "$APK"
  stops "MDMS_API_PATH has no value in the APK's .env. Give it one, or take the line out."
  start reader_control_in_path; env_file "BASE_URL=$URL" "TENANT_ID=$TENANT" "MDMS_API_PATH=other"$'\e'"/v1"; reader "$APK"
  stops "A server value in the APK's .env has a control character."
}

reader_does_not_guess() { # lines that env_value reads in another way than the app. Then no value is better than a wrong one
  local key line n=0
  while read -r key line; do
    n=$((n + 1)); start "reader_unclear_$n"
    # The line comes first, so it wins over the good one of the same key.
    env_file "$key=$line" "BASE_URL=$URL" "TENANT_ID=$TENANT"; reader "$APK"
    stops "$key in the APK's .env is not clear. Write it in single quotes, with no remark behind it."
  done <<'LINES'
TENANT_ID 'ng' # don't change
TENANT_ID "ng" # "old"
TENANT_ID a$B
TENANT_ID "a${B}"
TENANT_ID "a\nb"
TENANT_ID 'a\'b'
TENANT_ID 'ng\'
BASE_URL "https://server.example.invalid/$PART"
MDMS_API_PATH 'other/v1/_search' # it's new
LINES
  # The app reads these as env_value does.
  start reader_clear; env_file "BASE_URL=${URL}?a=\"b\"" "TENANT_ID=\"$TENANT\" # it's \$5" "MDMS_API_PATH='a\$b\\c\"d' # new"
  reader "$APK"; prints "${URL}?a=\"b\"" "$TENANT" "a\$b\\c\"d"
}

reader_files() {
  local broken="This file is not an APK, or a part of it is missing."
  start reader_no_option; reader; stops "Use: read_apk.sh <APK>"
  start reader_two_options; reader "$APK" "$APK"; stops "Use: read_apk.sh <APK>"
  start reader_no_such_file; reader "$T/none.apk"; stops "There is no such APK."
  start reader_a_folder; reader "$T"; stops "There is no such APK."
  start reader_a_text; echo x >"$APK"; reader "$APK"; stops "$broken"
  start reader_another_zip; change_apk rm AndroidManifest.xml; reader "$APK"; stops "$broken"
  start reader_no_temporary_folder; TMPDIR="$T/none" reader "$APK"; stops "There is no temporary folder, or no space in it."
  windows || return 0 # for tar.exe alone, these two are good files
  start reader_no_last_byte; head -c -1 "$ROOT/good.apk" >"$APK"; reader "$NO_UNZIP" "$APK"; stops "$broken"
  start reader_no_middle; { head -c 300 "$ROOT/good.apk"; tail -c +401 "$ROOT/good.apk"; } >"$APK"
  reader "$NO_UNZIP" "$APK"; stops "$broken"
}

reader_tools() {
  start reader_no_unzip; reader "$NO_UNZIP" SYSTEMROOT= "$APK"; stops "Nothing here can read a zip file. Install unzip."
  start reader_no_zip_script own; rm "$R/tools/release/read_zip.sh"; reader "$APK"; stops "There is no tools/release/read_zip.sh."
  start reader_no_java; reader FAKE_SIGNER=no_java "$APK"
  stops "apksigner does not start. It needs Java: set JAVA_HOME to your JDK folder (flutter doctor -v shows it)."
  start reader_no_sdk; reader BUILD_TOOLS= "$APK"; stops "Set BUILD_TOOLS, or ANDROID_HOME to the Android SDK."
  start reader_newest_tools; reader BUILD_TOOLS= "ANDROID_HOME=$ROOT/sdk" "$APK"; prints "$URL" "$TENANT"
  start reader_sdk_of_flutter own; echo "sdk.dir=$ROOT/sdk" >"$R/$APP/android/local.properties"
  reader BUILD_TOOLS= "$APK"; prints "$URL" "$TENANT"
}

reader_is_quiet() { # the publisher asks for a password after it
  local left
  start reader_keyboard
  left="$({ BUILD_TOOLS="$TOOLS" bash "$R/tools/release/read_apk.sh" "$APK" >/dev/null 2>&1; read -r l; echo "$l"; } <<<"for the publisher")"
  check "takes nothing from the keyboard (left: '$left')" test "$left" = "for the publisher"
}

reader_is_a_library() { # loaded with source: only functions
  start library
  # Into files: a subshell does not show the EXIT trap.
  OUT="$(cd "$T" && bash -c 'now() { set +o; shopt -p; trap; pwd; compgen -v | grep -vE "^(BASH_|PIPESTATUS|_$|RANDOM|SRANDOM|EPOCH|SECONDS|LINENO)"; }
    source "$1/read_zip.sh"; now >"$3/before"; source "$1/read_apk.sh" "$2"; now >"$3/after"; diff "$3/before" "$3/after"
    read -r line; [[ "$line" == "for the caller" ]] || echo "took the keyboard"' x "$R/tools/release" "$APK" "$T" 2>&1 <<<"for the caller")"; CODE=$?
  check "prints nothing, and changes no option, trap, folder, variable or keyboard" test "$CODE$OUT" = 0
}

env_value_as_the_app() {
  local want="x # y|plain|c1|spaced||quoted"
  start env_value
  printf 'A="x # y"\r\nB=plain # note\r\nexport C=c1\r\nC=c2\r\n D = spaced \r\nE='\''quoted'\'' \r\n' >"$T/env"
  OUT="$(source "$R/tools/release/read_apk.sh"
    for key in A B C D MISSING E; do env_value "$key" "$T/env"; printf '|'; done)"
  check "quotes, remarks, spaces, export, the first of two" test "$OUT" = "$want|"
}

# --- tools/release/filestore_publish.sh, with the report that check_apk.sh wrote ---

publisher() { # with the real reader, and a dart that only writes down how it was started
  rm -f "$T/started"
  OUT="$(PATH="$T/dart:$PATH" BUILD_TOOLS="$TOOLS" PUBLISHER_USER=u PUBLISHER_PASSWORD=p \
    bash "$HERE/../release/filestore_publish.sh" publish "$1" 2>&1)"; CODE=$?
}
publisher_starts() {
  check "exit 0" test "$CODE" -eq 0
  says "Checked: demo-uat 2.2.130 (130): 9 of 9 checks. ("
  check "when it was checked" grep -qE 'checks\. \([0-9]{4}(-[0-9]{2}){2} [0-9]{2}:[0-9]{2}\)' <<<"$OUT"
  check "starts the tool" grep -q 'app_release\.dart publish$' "$T/started"
}
publisher_stops() { # text
  check "exit 1" test "$CODE" -eq 1
  says "STOP: $1 Run: "; says "Nothing was changed on the server."
  check "does not start the tool" lacks "$(cat "$T/started")" app_release.dart
}
publisher_reads_the_report() {
  start publisher; mkdir "$T/dart"
  printf '#!/usr/bin/env bash\necho "$*" >>"%s"\n' "$T/started" >"$T/dart/dart"; chmod +x "$T/dart/dart"
  publisher "$APK"; publisher_stops "Nobody checked this APK."
  apk; publisher "$APK"; publisher_starts
  if windows; then publisher "$(cygpath -w "$APK")"; publisher_starts; fi
  change_apk rm "$IN_APK/_env.json"; publisher "$APK"; publisher_stops "This APK is not the one that was checked."
  run url-differs "$VERSION+$NUMBER" "$APK"; publisher "$APK"
  publisher_stops "The check of this APK did not pass. Look at the report next to it."
}

# Each test has its own folder, so some can run side by side.
TESTS=(all_good other_branches wrong_options no_values no_apk no_tools finds_the_sdk finds_the_apk on_windows windows_line_ends
  byte_order_mark from_a_git_hook git_config_is_broken temporary_folder asks_nothing without_unzip
  package version key server empty_in_the_file old_update_setting firebase firebase_of_two_projects
  firebase_not_one_of_each commit contents the_list_of_this_repo uncommitted commit_on_github config config_commit_not_known
  config_commit_without_files source_checks strange_answers report stopped_by_hand stopped_during_the_list save
  save_next_to_others save_what_is_there save_refused kept_out_of_git the_search_for_private_values
  reader_reads reader_values reader_stops reader_does_not_guess reader_files reader_tools reader_is_quiet reader_is_a_library env_value_as_the_app
  publisher_reads_the_report)
T="$ROOT" && make_apk "$ROOT/apk" "$ROOT/good.apk"
mkdir "$ROOT/results"
for t in "${TESTS[@]}"; do
  [[ -z "${ONLY:-}" || " $ONLY " == *" $t "* ]] || continue
  while [[ "$(jobs -rp | wc -l)" -ge "${JOBS:-6}" ]]; do wait -n; done
  ("$t"; echo "$PASS $FAIL" >"$ROOT/results/$t") &
done
wait
passed=0 failed=0
for t in "${TESTS[@]}"; do
  [[ -z "${ONLY:-}" || " $ONLY " == *" $t "* ]] || continue
  if read -r p f 2>/dev/null <"$ROOT/results/$t"; then
    passed=$((passed + p)) failed=$((failed + f))
  else
    echo "FAIL: $t stopped without a result"; failed=$((failed + 1))
  fi
done
echo "$passed passed, $failed failed"
[[ "$failed" -eq 0 && "$passed" -gt 0 ]]
