#!/usr/bin/env bash
# Checks the Android side: compiles all Kotlin and Java code as for a release,
# compares what the app asks for with tools/release/apk_contents.txt, and runs the
# Kotlin tests. It makes no APK. GitHub runs this after each push. Run it yourself
# after a change in Kotlin, Gradle, a manifest or the plugins:
#   bash tools/ci/android.sh
# It takes about 10 minutes, the next time less. It needs Java 17 and the Android
# SDK, but no .env and no key. Your own ones, and the APK of your last release
# build, stay as they are. Its files are in
# apps/health_campaign_field_worker_app/build/ci-android.
set -uo pipefail
unset $(git rev-parse --local-env-vars) # set in a git hook: git then answers for the wrong repo
exec </dev/null # on Windows, a .bat file asks a question after Ctrl-C, and waits

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP=apps/health_campaign_field_worker_app
OUT=build/ci-android # the same folder as in android.gradle
LOWEST=tools/ci/lowest_tests.txt
CONTENTS=tools/release/apk_contents.txt
MANIFEST="$OUT/app/intermediates/packaged_manifests/release/AndroidManifest.xml" # the one that goes into the APK
KEY=android/key.properties
# Gradle stops without a storeFile line, also when it signs nothing.
INVENTED="# Invented by tools/ci/android.sh, which deletes it again. You can delete it too.
storeFile=there-is-no-key.jks"

[[ $# -eq 0 ]] || { echo "android: unknown option '$1'. Use no options." >&2; exit 2; }
cd "$REPO/$APP" && mkdir -p build || exit 2
# The lock of check.sh: both install the packages of this folder.
mkdir build/ci.running 2>/dev/null ||
  { echo "Another run is active in this folder. If not, delete $APP/build/ci.running" >&2; exit 2; }
finish() {
  # Only the invented file: a real one can also arrive during the run.
  [[ "$(cat "$KEY" 2>/dev/null)" != "$INVENTED" ]] || rm -f "$KEY"
  rmdir build/ci.running 2>/dev/null
}
trap finish EXIT
trap 'exit 130' INT TERM HUP
mkdir -p "$OUT" && rm -f "$OUT"/*.log || exit 2

bad=0 blocked=no lines=""
check() { # ID, what is right when it passes, what to do when it fails, command
  local id="$1" good="$2" todo="$3" from=$SECONDS log="$OUT/$1.log" line why=""; shift 3
  note="" # what a check adds to its line
  if [[ "$blocked" == yes ]]; then
    line="$(printf '%-8s %-13s %s' "NOT RUN" "$id" "an earlier check must pass first")"
  elif "$@" >"$log" 2>&1; then
    line="$(printf '%-8s %-13s %s (%s s)' PASS "$id" "$good${note:+: $note}" "$((SECONDS - from))")"
  else
    bad=1
    [[ "$id" == PERMISSIONS ]] || blocked=yes # the tests can still run after that one
    line="$(printf '%-8s %-13s %s (%s s)' FAIL "$id" "$todo" "$((SECONDS - from))")"
    why="$(cause "$log")"
  fi
  echo "$line${why:+$'\n'$why}"
  lines+="$line${why:+$'\n'$why}"$'\n'
  [[ -n "$why" ]] || return
  if [[ -z "${GITHUB_ACTIONS:-}" ]]; then
    echo "    Full log: $APP/$log"
  else # nobody can open that file there
    echo "::group::Full log of $id"; cat "$log"; printf '\n::endgroup::\n'
  fi
}

cause() { # the lines of a log that say what is wrong, or else its end
  local found root
  found="$(tr -d '\r' <"$1" | awk '
    /^\* Try:/ { left = 0 }
    /^e: |: error: / { print; next }
    / FAILED$/ && !/^> Task / { print; left = 3; next } # a test, and the start of its message
    /^\* What went wrong:/ { left = 15; next }
    left > 0 && NF { print; left-- }' | head -n 60)"
  [[ -n "$found" ]] || found="$(tail -n 15 "$1" | tr -d '\r')"
  root="$(cygpath -m "$REPO" 2>/dev/null || echo "$REPO")/"
  found=${found//'\'/'/'} # javac on Windows
  found=${found//"file:///$root"/} found=${found//"file://$root"/} found=${found//"$root"/}
  cut -c 1-1000 <<<"$found" | sed 's/^/    /'
}

java_17() {
  local java=java
  [[ -z "${JAVA_HOME:-}" ]] || java="$JAVA_HOME/bin/java"
  "$java" -version || return 1
  note="$(sed -nE 's/^.* version "([^"]*)".*/\1/p' "$OUT/JAVA.log")"
  [[ "$note" == 17 || "$note" == 17.* ]]
}

install() {
  flutter pub get --enforce-lockfile || return 1
  # Git ignores the files that start Gradle. Flutter writes them before a build.
  [[ -f android/gradlew && -f android/gradle/wrapper/gradle-wrapper.jar ]] ||
    flutter build apk --config-only --no-pub
}

# No program of Gradle or Kotlin stays behind (--no-daemon, in-process). Without
# the Dart code, because check.sh looks at that.
gradle() { # tasks
  (cd android && bash gradlew --no-daemon --console=plain --continue \
    -I ../../../tools/ci/android.gradle --project-cache-dir "../$OUT/.gradle" \
    -Pkotlin.compiler.execution.strategy=in-process "$@" -x :app:compileFlutterBuildRelease)
}

code() {
  # Someone who has a key.properties keeps it: with noclobber, bash only makes a new file.
  (set -o noclobber; echo "$INVENTED" >"$KEY") 2>/dev/null || [[ -f "$KEY" ]] || return 1
  # All that a release build does with Android code, up to the APK. R8 needs the
  # code of each plugin and the manifest, so Gradle compiles and merges them too.
  rm -f "$MANIFEST" # an old one must not count
  gradle :app:minifyReleaseWithR8 :app:checkReleaseDuplicateClasses :app:mergeReleaseNativeLibs :app:lintVitalRelease
}

asks_for() { # prints lines as in apk_contents.txt, from the manifest
  tr -d '\r' <"$MANIFEST" | awk '
    function value(name,   v) { # of an attribute of this element
      if (!match(e, "[ \t]" name "=\"[^\"]*\"")) return ""
      v = substr(e, RSTART, RLENGTH); sub(/^[^"]*"/, "", v); sub(/"$/, "", v)
      gsub(/[^A-Za-z0-9 ._-]/, "_", v); return v }
    function permission(name, max) { print "permission " name (max == "" ? "" : " up to " max) }
    { all = all " " $0 } # an element can have a line for each attribute
    END {
      while ((from = index(all, "<!--")) && (to = index(substr(all, from), "-->")))
        all = substr(all, 1, from - 1) substr(all, from + to + 2)
      count = split(all, elements, "<")
      for (i = 1; i <= count; i++) {
        e = elements[i]; kind = e; sub(/[ \t\/>].*/, "", kind)
        if (kind == "manifest") app = value("package")
        if (kind == "uses-sdk") { print "minSdk " value("android:minSdkVersion"); print "targetSdk " value("android:targetSdkVersion") }
        if (kind != "uses-permission" && kind != "uses-permission-sdk-23") continue
        name = value("android:name"); max = value("android:maxSdkVersion")
        if (name == "") name = "without a name"
        if (app != "" && index(name, app ".") == 1) name = "PACKAGE" substr(name, length(app) + 1)
        permission(name, max)
        if (kind != "uses-permission") continue
        if (name == "android.permission.WRITE_EXTERNAL_STORAGE") { write = 1; write_max = max }
        if (name == "android.permission.READ_EXTERNAL_STORAGE") read = 1
      }
      # Android lets each app with this uses-permission also read. The list has that
      # line, because aapt2 shows it for an APK, but it is not in the manifest.
      if (write && !read) permission("android.permission.READ_EXTERNAL_STORAGE", write_max)
    }' | sort -u
}

permissions() { # as check_contents in check_apk.sh, but long before there is an APK
  local has wanted new gone
  has="$(asks_for)"
  grep -q '^permission ' <<<"$has" || { echo "The merged manifest has no permissions."; return 1; }
  # Only a real APK shows the lines with "code".
  wanted="$(tr -d '\r' <"$REPO/$CONTENTS" | grep -E '^(permission|minSdk|targetSdk) ' | sort -u)"
  new="$(comm -23 <(echo "$has") <(echo "$wanted") | paste -sd , - | sed 's/,/, /g')"
  gone="$(comm -13 <(echo "$has") <(echo "$wanted") | paste -sd , - | sed 's/,/, /g')"
  [[ -z "$new$gone" ]] || { echo "${new:+new: $new; }${gone:+gone: $gone; }see $CONTENTS"; return 1; }
  note="$(grep -c ^permission <<<"$has") permissions, Android $(sed -n 's/^minSdk //p' <<<"$has") and newer"
}

kotlin_tests() {
  local folder name ran=0 one bad_ones lowest tasks=() names=()
  for folder in ../../packages/*/android/src/test android/app/src/test; do
    [[ -n "$(find "$folder" -type f 2>/dev/null)" ]] || continue
    name="${folder#../../packages/}" name="${name%%/*}"
    [[ "$folder" != android/app/* ]] || name=app
    names+=("$name") tasks+=(":$name:testReleaseUnitTest")
    rm -rf "${OUT:?}/$name/test-results" # old results must not count
  done
  [[ "${#tasks[@]}" -gt 0 ]] || { echo "There are no Kotlin tests."; return 1; }
  gradle "${tasks[@]}" || return 1
  # Gradle also says that all is well when it found no test, or with ignoreFailures.
  for name in "${names[@]}"; do
    read -r one bad_ones < <(cat "$OUT/$name"/test-results/testReleaseUnitTest/*.xml 2>/dev/null |
      sed -nE 's/^<testsuite .* tests="([0-9]+)" skipped="([0-9]+)" failures="([0-9]+)" errors="([0-9]+)".*/\1 \2 \3 \4/p' |
      awk '{ n += $1 - $2; bad += $3 + $4 } END { print n + 0, bad + 0 }')
    [[ "$one" -gt 0 ]] || { echo "No test of the package $name ran."; return 1; }
    [[ "$bad_ones" -eq 0 ]] || { echo "A test of the package $name failed, but Gradle did not stop."; return 1; }
    ran=$((ran + one))
  done
  note="$ran tests"
  lowest="$(tr -d '\r' <"$REPO/$LOWEST" | sed -nE 's/^TESTS-KOTLIN ([1-9][0-9]*)$/\1/p')"
  if [[ ! "$lowest" =~ ^[0-9]+$ ]]; then
    echo "$LOWEST must have one line with TESTS-KOTLIN and its number"; return 1
  elif [[ "$ran" -lt "$lowest" ]]; then
    echo "Only $ran tests ran and passed, but at least $lowest must. Put the missing tests back. Removed on purpose? Then change the number in $LOWEST"
    return 1
  fi
  [[ "$ran" -eq "$lowest" ]] || note+=", lowest $lowest"
}

echo "Commit $(git rev-parse --short=9 HEAD 2>/dev/null). This takes some minutes."
check JAVA "Java" "Install JDK 17 and set JAVA_HOME to its folder, see docs/release/SETUP.md" java_17
check INSTALL "pubspec.lock fits" "Look at your Flutter version and at pubspec.lock, see docs/release/SETUP.md" install
check CODE "Kotlin, Java, manifest and R8 as in a release" "Correct the Android code, the Gradle files or the manifest" code
check PERMISSIONS "the app asks for the same as before" "The app asks for something else than before. Is that wanted? Then change the list in the same commit" permissions
check TESTS-KOTLIN "Kotlin tests" "Correct the code or the test" kotlin_tests

result="All checks passed."
[[ "$bad" -eq 0 ]] || result="Not all checks passed."
[[ -z "${GITHUB_STEP_SUMMARY:-}" ]] ||
  { printf '## Android\n\n**%s**\n\n' "$result"; sed 's/^/    /' <<<"$lines"; } >>"$GITHUB_STEP_SUMMARY"
echo "$result"
[[ "$bad" -eq 0 ]]
