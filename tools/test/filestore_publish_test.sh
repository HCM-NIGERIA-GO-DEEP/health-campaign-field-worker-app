#!/usr/bin/env bash
# Runs tools/release/filestore_publish.sh with a fake dart and a fake reader of the APK. Nothing reaches a server.
#   bash tools/test/filestore_publish_test.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${FILESTORE_PUBLISH:-$HERE/../release/filestore_publish.sh}"
PASS=0 FAIL=0
ROOT="$(mktemp -d)" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT
REPO="$ROOT/my & repo"
mkdir -p "$REPO/tools/release" "$REPO/tools/app_release" "$ROOT/bin" "$ROOT/dart"
cp "$SCRIPT" "$REPO/tools/release/filestore_publish.sh" || exit 2
# Only the tool may get the login. Every other program that finds it in its environment writes itself down.
leak='[[ -z "${PUBLISHER_USER+x}${PUBLISHER_PASSWORD+x}" ]] || echo "$0" >>"$LEAKS"'
for tool in git dirname cat bash env grep readlink; do
  case $tool in env | grep) first=: ;; *) first="$leak" ;; esac # these two are for the fake tool
  printf '#!%s\n%s\nexec "%s" "$@"\n' "$BASH" "$first" "$(type -P "$tool")" >"$ROOT/bin/$tool"
done
{ echo "#!$BASH"; echo "leak='$leak'"; cat <<'FAKE'; } >"$ROOT/dart/dart"
echo "dart $*${GIT_DIR+ GIT_DIR}" >>"$CALLS"
if [[ "$1" == pub ]]; then eval "$leak"; echo "https://private.example.org" >&2; [[ "$*" == *--offline* ]] && exit "${FAKE_OFFLINE:-0}"; exit "${FAKE_ONLINE:-0}"; fi
env | grep -E '^(PUBLISHER|APP_RELEASE|MSYS2)' >"$CALLS.env"
read -r typed && echo "typed: $typed" >>"$CALLS"
[[ -f my-folder ]] && echo "same folder" >>"$CALLS"
echo "THE LINE"
exit "${FAKE_CODE:-0}"
FAKE
{ echo "$leak"; cat <<'FAKE'; } >"$REPO/tools/release/read_apk.sh"
[[ "$1" != broken.apk ]] || { echo "STOP: two signers" >&2; exit 1; }
printf '%s\n' PACKAGE=org.egov.app VERSION=2.2.115 VERSION_CODE=115 "CERT_SHA256=$KEY_SUM" \
  BASE_URL=https://uat.example.org:8443/x/ TENANT_ID=ng MDMS_API_PATH= "SHA256=$SUM" SIZE=3
FAKE
chmod +x "$ROOT"/bin/* "$ROOT/dart/dart"
export CALLS="$ROOT/calls" LEAKS="$ROOT/leaks"
: >"$LEAKS"
: >"$ROOT/my-folder"
sum() { printf "$1%.0s" {1..32}; }
export SUM="$(sum a1)" KEY_SUM="$(sum b2)"
CHECKED="demo-uat 2.2.115 (115): 8 of 8 checks."
report() { # APK, first line, [SHA-256]: as check_apk.sh writes it next to the APK
  printf '%s\n' "$2" '' '- PASS `KEY`: the key of demo-uat' "- SHA-256: \`${3-$SUM}\`" "- Checked: ${4-2026-12-24 10:15}, as demo-uat 2.2.115 (115)" >"$ROOT/$1.report.md"
}
report a.apk "**Passed.** $CHECKED"
report "a b.apk" "**Passed.** $CHECKED"

run() { # input, then the arguments
  local input="$1"; shift
  : >"$CALLS"; : >"$CALLS.env"
  OUT="$(cd "$ROOT" && printf "$input" | PATH="${BIN:-$ROOT/dart:$ROOT/bin}" "$BASH" "$REPO/tools/release/filestore_publish.sh" "$@" 2>"$ROOT/err")"; CODE=$?
  ERR="$(cat "$ROOT/err")"
}
check() { # what, then the condition as a command
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT $ERR; calls: $(cat "$CALLS"))"; fi
}
ends_with() { check "exit $1" test "$CODE" -eq "$1"; }
says() { check "says '$1'" grep -qF -- "$1" <<<"$ERR"; }
has() { check "gives $1" grep -qxF -- "$1" "$CALLS.env"; }
started() { check "starts the tool with '$1'" grep -qF -- "bin/app_release.dart $1" "$CALLS"; }
not_started() { check "does not start the tool" test -z "$(grep app_release.dart "$CALLS")"; }
asks_nothing() {
  check "asks nothing; says what the APK was checked as, and where the login goes" \
    test "$ERR" = "Checked: $CHECKED (2026-12-24 10:15)"$'\n'"Login of u on uat.example.org:8443"
}
SERVER=https://uat.example.org/
unset PUBLISHER_USER PUBLISHER_PASSWORD FIRST_RELEASE REPAIR

NAME="publish with typed account and password"
run 'me@x\n/p &%%w^"$x\nyes\n' publish "a b.apk"
ends_with 0; started publish
has "APP_RELEASE_APK=a b.apk"; has "APP_RELEASE_FACTS=PACKAGE=org.egov.app"; has "PUBLISHER_USER=me@x"; has 'PUBLISHER_PASSWORD=/p &%w^"$x'
says "Password for me@x on uat.example.org:8443 (not shown): "
check "the next line of the input is left for the tool" grep -qxF "typed: yes" "$CALLS"
check "a.apk still means the file next to the person" grep -qxF "same folder" "$CALLS"
check "only the line of the tool on the output" test "$OUT" = "THE LINE"
check "the password is in no argument and no output" test -z "$(grep -F '%w' "$CALLS" <(echo "$OUT$ERR"))"
check "Git Bash leaves the password alone" grep -q '^MSYS2_ENV_CONV_EXCL=.*PUBLISHER_PASSWORD' "$CALLS.env"
for name in PUBLISHER_USER MDMS_API_PATH CONFIRM APP_RELEASE_FACTS APP_RELEASE_SERVER APP_RELEASE_TENANT APP_RELEASE_PACKAGE; do
  check "Git Bash leaves $name alone" grep -qE "^MSYS2_ENV_CONV_EXCL=(.*;)?$name(;|$)" "$CALLS.env"
done
check "Git Bash still changes the names of the two files" test -z "$(grep -E '^MSYS2.*(APP_RELEASE_APK|RELEASE_NOTES_FILE)' "$CALLS.env")"
check "only the versions of the lock file" test -z "$(grep ' pub get' "$CALLS" | grep -v -- --enforce-lockfile)"

NAME="spaces and backslashes in a typed login"
run ' m\\\\e \n p\\\\w \n' publish a.apk
ends_with 0; has 'PUBLISHER_USER= m\\e '; has 'PUBLISHER_PASSWORD= p\\w '
# A test has no terminal, so nobody could see the letters here.
check "the password is read without showing it" grep -qE 'read -rs publisher_password' "$SCRIPT"

NAME="publish, everything from the environment"
PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish a.apk
ends_with 0; has "PUBLISHER_USER=u"; has "PUBLISHER_PASSWORD=p"; asks_nothing

NAME="the input ends"
run '' publish a.apk; ends_with 1; says "PUBLISHER_USER is not set"; not_started
run 'me\n' publish a.apk; ends_with 1; says "PUBLISHER_PASSWORD is not set"; not_started
run 'me\n\n' publish a.apk; ends_with 1; says "empty"; not_started

NAME="an APK that cannot be read"
run '' publish broken.apk; ends_with 1; says "two signers"; not_started # and not "nobody typed it": it is read before the questions
PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish broken.apk; ends_with 1; says "two signers"; not_started

# Only the APK that check_apk.sh passed. The login is there to be read, so an end of the input is not the reason.
refused() { # text. It is all that the script says: there was no question before it
  ends_with 1; not_started
  check "says only '$1', and what to do" test "$OUT$ERR" = \
    "STOP: $1 Run: bash tools/release/check_apk.sh <state> <name>+<number> <APK>. Nothing was changed on the server."
}
NOT_PASSED="The check of this APK did not pass. Look at the report next to it."
ANOTHER="This APK is not the one that was checked."
NAME="what the APK was checked as comes before the questions"
run 'me\npw\n' publish a.apk
ends_with 0; check "in the first line" test "${ERR%%$'\n'*}" = "Checked: $CHECKED (2026-12-24 10:15)"
NAME="an APK without a report"
run 'me\npw\n' publish new.apk; refused "Nobody checked this APK."
SKIP_BUILD=yes FIRST_RELEASE=yes REPAIR=yes DOWNLOAD_URL=https://files.example.org/a.apk PUBLISHER_USER=u PUBLISHER_PASSWORD=p \
  run '' publish new.apk; refused "Nobody checked this APK." # no setting is a way around it
for line in "**Not passed.** Failed: KEY. Do not publish this APK." "**Not passed yet.** Not run: SOURCE." \
  "Text before **Passed.** x" " **Passed.** x" "**Passed.**x" "" $'**Not passed.** x\n**Passed.** x'; do
  NAME="a report that starts with '$line'"
  report new.apk "$line"; run 'me\npw\n' publish new.apk; refused "$NOT_PASSED"
done
NAME="an empty report"; : >"$ROOT/new.apk.report.md"; run 'me\npw\n' publish new.apk; refused "$NOT_PASSED"
# A new build replaces the APK, and the old report stays.
for other in "$(sum c3)" "$KEY_SUM" " " "" "$SUM\` x" "${SUM%?}" "x$SUM"; do
  NAME="a report with the SHA-256 '$other'"
  report new.apk "**Passed.** $CHECKED" "$other"; run 'me\npw\n' publish new.apk; refused "$ANOTHER"
done
NAME="a report with the right SHA-256 in another line"
report new.apk "**Passed.** $CHECKED" x; echo "x - SHA-256: \`$SUM\`" >>"$ROOT/new.apk.report.md"
run 'me\npw\n' publish new.apk; refused "$ANOTHER"
windows_report() { report new.apk "$@"; sed $'s/$/\r/' "$ROOT/new.apk.report.md" >"$ROOT/r"; mv "$ROOT/r" "$ROOT/new.apk.report.md"; }
NAME="a report with Windows line ends"
windows_report "**Passed.** $CHECKED"; PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish new.apk
ends_with 0; started publish; asks_nothing
windows_report "**Passed.** $CHECKED" "$(sum c3)"; run 'me\npw\n' publish new.apk; refused "$ANOTHER"
windows_report "**Not passed.** x"; run 'me\npw\n' publish new.apk; refused "$NOT_PASSED"
NAME="control characters in a report"
report new.apk $'**Passed.** demo\e[31m-u\aat\b \x7f2.2.115\xc2\x9b (115): 8\t of 8 checks.'
PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish new.apk
ends_with 0; check "are not shown" test "${ERR%%$'\n'*}" = "Checked: demo[31m-uat 2.2.115 (115): 8 of 8 checks. (2026-12-24 10:15)"
NAME="a report with a strange date, or without one"
report new.apk "**Passed.** $CHECKED" "$SUM" $'2026-12-24\e[31m 10:15 <b>'
PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish new.apk
ends_with 0; check "only digits" test "${ERR%%$'\n'*}" = "Checked: $CHECKED (2026-12-2431 10:15 )"
sed '/^- Checked: /d' "$ROOT/new.apk.report.md" >"$ROOT/r"; mv "$ROOT/r" "$ROOT/new.apk.report.md"
PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish new.apk
ends_with 0; check "no empty brackets" test "${ERR%%$'\n'*}" = "Checked: $CHECKED"
NAME="an old bash, where the order of the letters depends on the language"
if locale -a 2>/dev/null | grep -qixE 'en_US\.utf-?8'; then
  echo 'shopt -u globasciiranges' >"$ROOT/old_bash"
  LC_ALL=en_US.UTF-8 BASH_ENV="$ROOT/old_bash" PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish a.apk
  ends_with 0; asks_nothing
else
  echo "SKIPPED: $NAME: there is no en_US.UTF-8 here"
fi
NAME="the top of the script"; check "names the report" grep -qF '<APK>.report.md' <(sed '/^set /q' "$SCRIPT")

for mode in unlock retire; do
  NAME="$mode"
  run 'me\npw\n' "$mode" "$SERVER" ng org.egov.app
  ends_with 0; started "$mode"; has "APP_RELEASE_SERVER=$SERVER"; has "APP_RELEASE_TENANT=ng"; has "APP_RELEASE_PACKAGE=org.egov.app"
  says "Password for me on uat.example.org (not shown): "
  check "does not read an APK" test -z "$(grep FACTS= "$CALLS.env")"
  check "asks only for the login, not for a report" test "$ERR" = "Publisher account: Password for me on uat.example.org (not shown): "
done

NAME="check"
run '' check "$SERVER" ng org.egov.app
ends_with 0; started check; check "asks for no account" test -z "$ERR"
run '' check "$SERVER" ng org.egov.app --full; ends_with 0; started "check --full"
PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' check "$SERVER" ng org.egov.app; ends_with 0; check "a check gets no password" test -z "$(grep PUBLISHER_PASSWORD= "$CALLS.env")"
for code in 1 2; do FAKE_CODE=$code run '' check "$SERVER" ng org.egov.app; ends_with $code; done
FAKE_CODE=255 run '' check "$SERVER" ng org.egov.app; ends_with 1; says "code 255"

NAME="wrong use"
for wrong in "" "publish" "publish a.apk b" "unlock $SERVER ng" "check $SERVER ng app --ful" "retire $SERVER ng app --full" "Publish a.apk"; do
  run '' $wrong; ends_with 2; says "Use: filestore_publish.sh publish <APK>"; says "For publish the APK decides"; check "starts nothing" test ! -s "$CALLS"
done

NAME="the packages"
FAKE_ONLINE=69 run '' check "$SERVER" ng org.egov.app; ends_with 0 # no network is needed when they are here already
FAKE_OFFLINE=69 run '' check "$SERVER" ng org.egov.app; ends_with 0
FAKE_OFFLINE=69 FAKE_ONLINE=69 run '' check "$SERVER" ng org.egov.app
ends_with 1; says "dart pub get --enforce-lockfile"; check "shows no address" test -z "$(grep '://' <<<"$ERR")"; not_started

NAME="no dart"; BIN="$ROOT/bin" run '' check "$SERVER" ng org.egov.app; ends_with 1; says "docs/release/SETUP.md"
NAME="in a git hook"; GIT_DIR=/nowhere run '' check "$SERVER" ng org.egov.app; ends_with 0; check "git's settings are gone" test -z "$(grep GIT_DIR "$CALLS")"

NAME="the dart.exe behind Flutter's dart is used, because dart.bat breaks on Ctrl-C"
mkdir -p "$ROOT/dart/cache/dart-sdk/bin"; sed 's/echo "dart /echo "real /' "$ROOT/dart/dart" >"$ROOT/dart/cache/dart-sdk/bin/dart.exe"; chmod +x "$ROOT/dart/cache/dart-sdk/bin/dart.exe"
run '' check "$SERVER" ng org.egov.app; ends_with 0; check "only the real one" test -z "$(grep '^dart' "$CALLS")"

# Flutter's dart is a bash script on Linux and macOS. It calls git and more before it starts the program behind it.
SDK="$ROOT/flutter/bin/cache/dart-sdk/bin"
mkdir -p "$SDK" "$ROOT/links" "$ROOT/more-links"
{ echo "#!$BASH"; cat <<'FAKE'; } >"$ROOT/flutter/bin/dart"
echo "start script $*" >>"$CALLS"
git --version >/dev/null
[[ ! -e "$SDK/not-here-yet" ]] || "$MV" "$SDK/not-here-yet" "$SDK/dart"
exec "$SDK/dart" "$@"
FAKE
cp "$ROOT/dart/dart" "$SDK/dart"; chmod +x "$ROOT/flutter/bin/dart" "$SDK/dart"; export SDK MV="$(type -P mv)"
# Git Bash makes a copy instead of a link, except with this setting.
MSYS=winsymlinks:sys ln -s ../flutter/bin/dart "$ROOT/links/dart"; MSYS=winsymlinks:sys ln -s "$ROOT/links/dart" "$ROOT/more-links/dart"
for folder in flutter/bin links more-links; do
  NAME="the program behind Flutter's dart is used, found in $folder"
  BIN="$ROOT/$folder:$ROOT/bin" PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish a.apk
  ends_with 0; started publish; has "PUBLISHER_PASSWORD=p"; asks_nothing
  check "not the start script" test -z "$(grep '^start script' "$CALLS")"
done
NAME="a new Flutter gets its program with the first call"; mv "$SDK/dart" "$SDK/not-here-yet"
BIN="$ROOT/flutter/bin:$ROOT/bin" PUBLISHER_USER=u PUBLISHER_PASSWORD=p run '' publish a.apk
ends_with 0; has "PUBLISHER_PASSWORD=p"
check "the start script gets the packages, not the tool" test "$(grep '^start script' "$CALLS")" = "start script pub get --offline --enforce-lockfile"

NAME="the login"; check "no other program got it" test ! -s "$LEAKS"; cat "$LEAKS"
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
