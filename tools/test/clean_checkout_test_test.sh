#!/usr/bin/env bash
# Runs tools/release/clean_checkout_test.sh in a small app repo, with a fake
# flutter, unzip and aapt2. Nothing reaches the network.
#   bash tools/test/clean_checkout_test_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CLEAN_CHECKOUT:-$HERE/../release/clean_checkout_test.sh}"
APP=apps/health_campaign_field_worker_app
unset $(git rev-parse --local-env-vars) # set in a git hook: these tests would then write to that repo
ROOT="$(mktemp -d)" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT
export GIT_CONFIG_GLOBAL="$ROOT/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t
git config --global user.email t@example.org
git config --global core.autocrlf true
git config --global core.safecrlf false

mkdir -p "$ROOT/bin" "$ROOT/sdk/build-tools/9.0.0" "$ROOT/sdk/build-tools/34.0.0"
cat >"$ROOT/bin/flutter" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --version) echo "{ \"frameworkVersion\": \"${FAKE_VERSION:-3.22.2}\", \"channel\": \"x\" }" ;;
  pub) [[ "$*" == "pub get --enforce-lockfile" ]] || exit 9; exit "${FAKE_PUB:-0}" ;;
  analyze) exit "${FAKE_ANALYZE:-0}" ;;
  test)
    if [[ -n "${FAKE_TEST:-}" ]]; then
      echo "00:01 +1 -1: a_test.dart: the one that breaks [E]"
      for i in $(seq 60); do echo "00:02 +$i -1: b_test.dart: a good one"; done
      exit 1
    fi
    [[ -z "${FAKE_CHANGE:-}" ]] || echo changed >>pubspec.lock ;;
  build)
    [[ -z "${FAKE_BUILD:-}" ]] || exit 1
    store="$(sed -n 's/^storeFile=//p' android/key.properties | tr -d '\r')"
    { cat .env "android/app/$store"; grep -c password android/key.properties; echo "$store"; } >"$SEEN"
    printf 'sdk.dir=%s\n' "$FAKE_SDK" >android/local.properties
    out=build/app/outputs/flutter-apk/app-release.apk
    in="$out/assets/flutter_assets/assets/configs/json"
    mkdir -p "$in"
    sed 's/$/\r/' assets/configs/json/A.json >"$in/A.json"
    [[ -z "${FAKE_OTHER:-}" ]] || echo other >"$in/A.json"
    [[ -z "${FAKE_EXTRA:-}" ]] || echo x >"$in/B.json"
    s="$(git rev-parse HEAD) 0"
    [[ -n "${FAKE_NO_STAMP:-}" ]] || printf 'start=%s\nend=%s\n' "$s" "$s" | sed "${FAKE_STAMP:-}" >"$out/assets/build_stamp.txt"
    [[ -z "${FAKE_ZIP:-}" ]] || { mv "$out" build/in; "$SYSTEMROOT/System32/tar.exe" --format zip -cf "$out" -C build/in "${in#"$out/"}/A.json" assets/build_stamp.txt; }
    exit 0 ;;
esac
EOF
# The fake APK is a folder. With FAKE_ZIP, it is a real zip file.
cat >"$ROOT/bin/unzip" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "-Z1 "*) cd "$2" && find . -type f | sed 's#^\./##' ;;
  "-P x -p "*) cat "$4/$5" ;;
esac
EOF
# With BASH_ENV=$ROOT/no_unzip, no script finds an unzip: as in Git for Windows 2.56.1.
cat >"$ROOT/no_unzip" <<'EOF'
command() { [[ "$*" != *unzip* ]] && builtin command "$@"; }
unzip() { return 127; }
EOF
cat >"$ROOT/sdk/build-tools/34.0.0/aapt2" <<'EOF'
#!/usr/bin/env bash
echo "package: name='x' versionCode='${FAKE_CODE:-1}' versionName='0.0.1' platformBuildVersionName='14'"
EOF
printf '#!/usr/bin/env bash\necho "the old one was used"\n' >"$ROOT/sdk/build-tools/9.0.0/aapt2"
chmod +x "$ROOT"/bin/* "$ROOT"/sdk/build-tools/*/aapt2
export PATH="$ROOT/bin:$PATH" FAKE_SDK="$ROOT/sdk"

git init -q "$ROOT/settings"
mkdir "$ROOT/settings/json"
echo '{"v": 1}' >"$ROOT/settings/json/A.json"
git -C "$ROOT/settings" add -A
git -C "$ROOT/settings" commit -qm settings
git -C "$ROOT/settings" branch -M main
PIN="$(git -C "$ROOT/settings" rev-parse HEAD)"

# "$T/my repo" is the checkout of a developer, with private files. The key is in
# android/app, or in "$T/keys" outside the repo.
start() { # name, [key folder]
  NAME="$1"
  T="$(mktemp -d "$ROOT/case.XXXX")"
  R="$T/my repo"
  KEY="${2:-$R/$APP/android/app}/k.jks"
  KEY="${KEY/#OUTSIDE/$T/keys}"
  export SEEN="$T/seen" TMPDIR="$T/tmp"
  mkdir -p "$TMPDIR" "$R/tools/release" "$R/$APP/android/app" "$(dirname "$KEY")"
  cp "$SCRIPT" "$R/tools/release/clean_checkout_test.sh"
  cp "$HERE/../release/get_settings.sh" "$HERE/../release/read_zip.sh" "$R/tools/release/"
  pin "$PIN"
  printf '{\n  "flutter": "3.22.2"\n}\n' >"$R/.fvmrc"
  echo lock >"$R/$APP/pubspec.lock"
  echo gradle >"$R/$APP/android/app/build.gradle"
  printf '%s\n' .env key.properties local.properties '*.jks' build/ "$APP/assets/configs/" >"$R/.gitignore"
  echo '*.sh text eol=lf' >"$R/.gitattributes" # as in the real repo
  git init -q "$R"
  git -C "$R" add -A
  git -C "$R" commit -qm app
  echo ENV_LINE >"$R/$APP/.env"
  echo KEY_LINE >"$KEY"
  store_file k.jks
}
pin() {
  printf '{\n  "repo": "%s",\n  "branch": "main",\n  "commit": "%s"\n}\n' "$ROOT/settings" "$1" \
    >"$R/tools/release/settings-pin.json"
}
store_file() { # the text after storeFile=, as it stands in the file
  printf 'storePassword=password\r\nstoreFile=%s\r\nkeyPassword=password' "$1" >"$R/$APP/android/key.properties"
}

PASS=0 FAIL=0
run() { OUT="$(bash "$R/tools/release/clean_checkout_test.sh" "$@" 2>&1)"; CODE=$?; }
check() {
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT)"
  fi
}
says() { check "says '$1'" grep -qF -- "$1" <<<"$OUT"; }
passes() { check "exit 0" test "$CODE" -eq 0; }
stops_at() { check "exit 1" test "$CODE" -eq 1; says "FAIL  $1"; }
refuses() { # before it makes a clone
  check "exit 1" test "$CODE" -eq 1; says "$1"
  check "nothing started" test "$(grep -c '^PASS' <<<"$OUT")" -eq 0
}
private_files() { # the originals are there, and no copy of them is left
  check "key kept" grep -q KEY_LINE "$KEY"
  check ".env kept" grep -q ENV_LINE "$R/$APP/.env"
  check "key.properties kept" grep -q storeFile "$R/$APP/android/key.properties"
  check "no copy left" test -z "$(find "$T" -path "$R" -prune -o -type f \
    \( -name '*.jks' -o -name key.properties -o -name .env \) ! -path "$KEY" -print)"
}

all_good() {
  start "all steps pass"
  run --tests --build
  passes
  check "every step" test "$(grep -c '^PASS' <<<"$OUT")" -eq 12
  check "the build got the private files" test "$(head -n 3 "$SEEN" | tr '\n' ' ')" = "ENV_LINE KEY_LINE 2 "
  check "temporary folder removed" test -z "$(ls "$TMPDIR")"
  private_files
}
key_at() { # name, key folder, storeFile
  start "key at $1" "$2"
  [[ "$3" != FULL* ]] || set -- "$1" "$2" "$(cygpath -m "$KEY" 2>/dev/null || echo "$KEY")"
  [[ "$1" != *Windows* ]] || set -- "$1" "$2" "$(sed 's#:#\\:#; s#/#\\\\#g' <<<"$3")"
  store_file "$3"
  # Beside the repo: a path with .. reaches the same key file from the clone.
  FAKE_VERSION=1.0.0 run --build "$T/first clone"
  stops_at "Flutter version"; private_files
  run --build "$T/second clone"
  passes
  check "the build got the key" grep -q KEY_LINE "$SEEN"
  check "the key was inside the clone" test "$(tail -n 1 "$SEEN" | tr -d '/\\')" = "$(tail -n 1 "$SEEN")"
  private_files
}
only_on_windows() {
  if command -v cygpath >/dev/null; then "$@"; else echo "Left out, it needs Windows: $2"; fi
}
short_key_paths() {
  key_at "android/app" "" k.jks
  key_at "a path that leaves the repo" OUTSIDE ../../../../../keys/k.jks
  only_on_windows key_at "a Windows path that leaves the repo" OUTSIDE ../../../../../keys/k.jks
}
full_key_paths() {
  key_at "a full path" OUTSIDE FULL
  only_on_windows key_at "a full Windows path" OUTSIDE FULL
}
steps_can_fail() {
  start "other Flutter version"; FAKE_VERSION=3.22.1 run; stops_at "Flutter version"; says "3.22.1"
  start "wrong lock file"; FAKE_PUB=65 run; stops_at "strict install"
  start "wrong pin"; pin 1234567890123456789012345678901234567890
  git -C "$R" commit -qam pin; run; stops_at "config"; says "Push the config commit"
  start "analysis"; FAKE_ANALYZE=1 run --tests; stops_at "code analysis"
  start "the tests change a file"; FAKE_CHANGE=1 run --tests; stops_at "git still sees"; says "pubspec.lock"
}
tests_can_fail() {
  start "a test fails"; FAKE_TEST=1 run --tests
  stops_at "app tests"; says "the one that breaks"
  check "log kept" grep -q "the one that breaks" "$(sed -n 's/^Full log: //p' <<<"$OUT")"
  check "clone kept" test -d "$(sed -n 's/^The clone is still in: //p' <<<"$OUT")"
}
build_can_fail() {
  start "build"; FAKE_BUILD=1 run --build; stops_at "signed release build"; private_files
  start "APK version"; FAKE_CODE=12 run --build; stops_at "APK has the version"; private_files
  start "APK with other config"; FAKE_OTHER=1 run --build; stops_at "APK has the config"
  start "APK with one more config file"; FAKE_EXTRA=1 run --build; stops_at "APK has the config"
}
stamp_can_be_wrong() {
  local change
  start "APK without a stamp"; FAKE_NO_STAMP=1 run --build
  stops_at "APK has the commit"; says "The build did not write the commit into the APK"
  for change in '1s/=./=x/' '2s/=./=x/' '1s/ 0$/ 1/' '2s/ 0$/ 1/'; do
    start "APK with another stamp: $change"; FAKE_STAMP="$change" run --build
    stops_at "APK has the commit"; says "The APK has:"
  done
}
refusals() {
  start "no .env"; mv "$R/$APP/.env" "$T/env"; run --build; refuses ".env"
  start "no key"; mv "$KEY" "$T/k"; run --build; refuses "key file"
  start "no storeFile line"; echo keyAlias=t >"$R/$APP/android/key.properties"; run --build; refuses "storeFile"
  start "folder exists"; mkdir "$T/there"; echo mine >"$T/there/f"; run "$T/there"
  refuses "exists already"; check "file kept" test -f "$T/there/f"
  start "wrong option"; run --tets; refuses "unknown option '--tets'"
}

no_unzip() {
  start "nothing can read a zip file"
  export BASH_ENV="$ROOT/no_unzip" SYSTEMROOT= # without SYSTEMROOT, the tar.exe of Windows is not found
  run --build; refuses "--build needs unzip: nothing here can read a zip file."
  run; passes # only --build needs it
}
tar_reads() { start "without unzip, $1"; BASH_ENV="$ROOT/no_unzip" FAKE_ZIP=yes run --build; passes; }
tar_of_windows() { only_on_windows tar_reads "the tar.exe of Windows reads the APK"; }

from_a_git_hook() { # git then says which repo to use, and that is the one of the developer
  start "started from a git hook"
  local branch; branch="$(git -C "$R" symbolic-ref HEAD)"
  export GIT_DIR="$R/.git"; run; unset GIT_DIR
  passes
  check "the developer is still on the branch" test "$(git -C "$R" symbolic-ref HEAD)" = "$branch"
}

groups="from_a_git_hook all_good short_key_paths full_key_paths steps_can_fail tests_can_fail build_can_fail
  stamp_can_be_wrong refusals
  no_unzip tar_of_windows"
for group in $groups; do
  ( $group; echo "$PASS $FAIL" >"$ROOT/result.$group" ) &
done
wait
for group in $groups; do
  read -r p f 2>/dev/null <"$ROOT/result.$group" || { echo "FAIL: $group did not finish"; p=0 f=1; }
  PASS=$((PASS + p)) FAIL=$((FAIL + f))
done
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
