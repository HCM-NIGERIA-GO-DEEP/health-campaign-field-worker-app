#!/usr/bin/env bash
# Proves that the current commit installs, tests and builds from git alone: it
# clones the commit into a new folder and works only there. Changes that you
# did not commit are not in the clone, so they are not tested.
#   bash tools/release/clean_checkout_test.sh [--tests] [--build] [new folder]
# --tests  also code analysis and all app tests
# --build  also a signed release APK. Uses the .env, the android/key.properties
#          and the key file of the checkout that you run this from.
# Without a folder name it uses a temporary folder, and removes it after a pass.
set -uo pipefail
unset $(git rev-parse --local-env-vars) # set in a git hook: git would then change your checkout

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP=apps/health_campaign_field_worker_app
# Version 1, so that nobody can install this APK over a real one.
NAME=0.0.1 NUMBER=1

die() { echo "clean_checkout_test: $*" >&2; exit 1; }

tests=no build=no new=""
for arg in "$@"; do
  case "$arg" in
    --tests) tests=yes ;;
    --build) build=yes ;;
    -*) die "unknown option '$arg'." ;;
    *) [[ -z "$new" ]] || die "give one folder only."; new="$arg" ;;
  esac
done

key=""
if [[ "$build" == yes ]]; then
  source "$REPO/tools/release/read_zip.sh" && can_read_zip ||
    die "--build needs unzip: nothing here can read a zip file."
  for f in .env android/key.properties; do
    [[ -f "$REPO/$APP/$f" ]] || die "--build needs $APP/$f. See docs/release/SETUP.md."
  done
  key="$(sed -nE 's/^[[:space:]]*storeFile[[:space:]]*[=:][[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' \
    "$REPO/$APP/android/key.properties" | sed 's/\\:/:/g')"
  # Gradle reads a short path from android/app.
  case "$key" in
    "") die "android/key.properties has no storeFile line." ;;
    /* | [A-Za-z]:*) ;;
    *) key="$REPO/$APP/android/app/$key" ;;
  esac
  [[ -f "$key" ]] || die "the key file that android/key.properties names is missing."
fi

temporary=no
if [[ -z "$new" ]]; then
  # The space is on purpose: some machines have one in the user name.
  temporary=yes new="$(mktemp -d "${TMPDIR:-/tmp}/hcm clean XXXXXX")" || die "no temporary folder."
else
  [[ ! -e "$new" ]] || die "'$new' exists already. Give the name of a new folder."
  mkdir -p "$new" || die "could not make '$new'."
fi
new="$(cd "$new" && pwd)"
LOG="$(mktemp)"
KEY_COPY=clean-checkout-test.jks

finish() {
  local code=$?
  # Only names inside the new folder, never the path in key.properties: that one
  # can lead out of the clone, to the real key.
  rm -f "$new/$APP/.env" "$new/$APP/android/key.properties" "$new/$APP/android/app/$KEY_COPY"
  [[ "$code" -ne 0 ]] || rm -f "$LOG"
  if [[ "$temporary" == yes && "$code" -eq 0 ]] && rm -rf "${new:?}" 2>/dev/null; then return; fi
  echo "The clone is still in: $new"
  [[ "$build" == no ]] || echo "Its build folder can hold a copy of your .env. Delete it when you are done."
}
trap finish EXIT

step() { # text, then the command
  local text="$1" from=$SECONDS; shift
  if "$@" >"$LOG" 2>&1; then
    echo "PASS  $text ($((SECONDS - from)) s)"
  else
    echo "FAIL  $text"
    # A failed Flutter test ends with [E], often far above the last lines.
    grep -F '[E]' "$LOG" | cut -c 1-300
    tail -n 25 "$LOG"
    echo "Full log: $LOG"
    exit 1
  fi
}

clone() {
  git clone -q "$REPO" "$new" && git -C "$new" -c advice.detachedHead=false checkout -q --detach "$commit"
}

flutter_version() {
  local want have
  want="$(sed -nE 's/.*"flutter"[^"]*"([^"]+)".*/\1/p' "$new/.fvmrc")"
  have="$(flutter --version --machine | sed -nE 's/.*"frameworkVersion"[^"]*"([^"]+)".*/\1/p')"
  [[ -n "$want" && "$have" == "$want" ]] && return
  echo "This repo needs Flutter '$want' (file .fvmrc). This machine has '$have'."
  return 1
}

settings() {
  bash "$new/tools/release/get_settings.sh" && bash "$new/tools/release/get_settings.sh" --check
}

in_app() { cd "$new/$APP" && "$@"; }

nothing_changed() {
  local repo changed
  for repo in "$new" "$new/$APP/assets/configs"; do
    changed="$(git -C "$repo" status --porcelain)" || return 1
    [[ -z "$changed" ]] || { echo "Changed in $repo:"; echo "$changed"; return 1; }
  done
}

build_apk() {
  local from="$REPO/$APP" to="$new/$APP"
  cp "$from/.env" "$to/.env" && cp "$key" "$to/android/app/$KEY_COPY" || return 1
  { grep -vE '^[[:space:]]*storeFile[[:space:]]*[=:]' "$from/android/key.properties"; echo "storeFile=$KEY_COPY"; } \
    >"$to/android/key.properties"
  in_app flutter build apk --release --build-name "$NAME" --build-number "$NUMBER"
}

apk_version() {
  local sdk tools line
  sdk="$(sed -nE 's/^sdk\.dir=(.*[^[:space:]])[[:space:]]*$/\1/p' "$new/$APP/android/local.properties" |
    sed -e 's/\\\\/\//g' -e 's/\\:/:/g')"
  tools="$(ls -d "$sdk"/build-tools/*/ | sort -V | tail -n 1)"
  line="$("${tools}aapt2" dump badging "$apk" | sed -n 1p)"
  echo "$line"
  [[ "$line" == *"versionCode='$NUMBER' versionName='$NAME'"* ]]
}

apk_settings() {
  local settings="$new/$APP/assets/configs" inside=assets/flutter_assets/assets/configs files f
  files="$(git -C "$settings" ls-tree -r --name-only HEAD json/ | sort)"
  [[ -n "$files" ]] || { echo "The config commit has no json files."; return 1; }
  diff <(zip_names "$apk" | sed -n "s#^$inside/##p" | sort) <(echo "$files") ||
    { echo "The APK has other config files than the commit."; return 1; }
  while read -r f; do
    # Line endings can differ: Windows checkouts change them.
    cmp <(zip_file "$apk" "$inside/$f" | tr -d '\r') <(git -C "$settings" show "HEAD:$f" | tr -d '\r') || return 1
  done <<<"$files"
}

apk_commit() { # check_apk.sh needs it. android/app/build.gradle writes it at the start and at the end of a build
  local stamp good="start=$commit 0"$'\n'"end=$commit 0"
  stamp="$(zip_file "$apk" assets/build_stamp.txt | tr -d '\r')" ||
    { echo "The build did not write the commit into the APK. See android/app/build.gradle."; return 1; }
  [[ "$stamp" != "$good" ]] || return 0
  printf 'The APK has:\n%s\nIt must have, with 0 changes:\n%s\n' "$stamp" "$good"
  return 1
}

commit="$(git -C "$REPO" rev-parse HEAD)" || die "$REPO is not a git clone."
echo "Commit ${commit:0:9}, clone in: $new"
step "clone" clone
step "Flutter version is the one in .fvmrc" flutter_version
step "config is at the commit in settings-pin.json" settings
step "strict install: pubspec.lock is right" in_app flutter pub get --enforce-lockfile
step "git sees no changed file" nothing_changed
if [[ "$tests" == yes ]]; then
  # One after the other: analysis that runs next to the tests in the same
  # folder can stop early, and then still says that there are no errors.
  step "code analysis: no errors" in_app flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings
  step "app tests" in_app flutter test --no-pub
fi
if [[ "$build" == yes ]]; then
  apk="$new/$APP/build/app/outputs/flutter-apk/app-release.apk"
  step "signed release build" build_apk
  step "APK has the version of the build command" apk_version
  step "APK has the config of the commit" apk_settings
  step "APK has the commit, with no changes" apk_commit
fi
[[ "$tests$build" == nono ]] || step "git still sees no changed file" nothing_changed
echo "All steps passed."
