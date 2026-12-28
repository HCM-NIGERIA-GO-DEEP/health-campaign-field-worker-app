#!/usr/bin/env bash
# Runs tools/ci/android.sh in a small app repo, with a fake flutter, java and
# gradlew. Nothing reaches the network.
#   bash tools/test/android_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${ANDROID_CHECK:-$HERE/../ci/android.sh}"
APP=apps/health_campaign_field_worker_app
unset $(git rev-parse --local-env-vars) # set in a git hook: these tests would then write to that repo
ROOT="$(mktemp -d)" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT
unset GITHUB_ACTIONS GITHUB_STEP_SUMMARY

# Each fake writes its arguments to $CALLS.
mkdir -p "$ROOT/bin" "$ROOT/jdk/bin"
cat >"$ROOT/bin/flutter" <<'EOF'
#!/usr/bin/env bash
! read -r || exit 9 # the real one is a .bat file on Windows: after Ctrl-C it asks a question, and waits
echo "flutter $* GIT_DIR=${GIT_DIR:-}" >>"$CALLS"
case "$*" in
  "pub get --enforce-lockfile") [[ -z "${FAKE_INSTALL:-}" ]] || { echo "the lock file does not fit"; exit 65; } ;;
  "build apk --config-only --no-pub") cp "$GRADLEW" android/gradlew; echo jar >android/gradle/wrapper/gradle-wrapper.jar ;;
  *) exit 9 ;;
esac
EOF
cat >"$ROOT/bin/java" <<'EOF'
#!/usr/bin/env bash
printf 'openjdk version "%s" 2026-10-20\nOpenJDK Runtime\n' "${FAKE_JAVA:-17.0.21}" >&2
EOF
sed 's/FAKE_JAVA:-17.0.21/FAKE_JAVA_HOME:-17.0.9/' "$ROOT/bin/java" >"$ROOT/jdk/bin/java"
export JAVA_HOME="$ROOT/jdk" GRADLEW="$ROOT/gradlew"
# FAKE_CODE and FAKE_TESTS make the compiler or the Kotlin tests go wrong. The
# messages are those of the real programs.
cat >"$GRADLEW" <<'EOF'
#!/usr/bin/env bash
! read -r || exit 9
echo "gradlew $* GIT_DIR=${GIT_DIR:-}" >>"$CALLS"
[[ -f key.properties ]] || { echo "* What went wrong:"; echo "path may not be null"; exit 1; }
cat key.properties >"$SEEN"
root="$(cd ../../.. && pwd)"; root="$(cygpath -m "$root" 2>/dev/null || echo "$root")"
stop() { printf '\nFAILURE: Build failed with an exception.\n\n* What went wrong:\n%s\n\n* Try:\n> Run with --stacktrace\n\nBUILD FAILED in 9s\n' "$1"; exit 1; }
# android.gradle names the build folder. Without it, a build replaces the files of the last release build.
build=../build
[[ "$*" != *" -I ../../../tools/ci/android.gradle "* ]] ||
  build="../$(sed -nE 's#.*/\.\./(build/[a-z-]+)/.*#\1#p' ../../../tools/ci/android.gradle)"
mkdir -p "$build/app/outputs/mapping/release"; echo new >"$build/app/outputs/mapping/release/mapping.txt"
results() { # package, tests, skipped, failures, errors
  local to="$build/$1/test-results/testReleaseUnitTest"
  mkdir -p "$to"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<testsuite name="a.B" tests="%s" skipped="%s" failures="%s" errors="%s" time="0.1">\n  <testcase name="x"/>\n</testsuite>\n' \
    "$2" "$3" "$4" "${5:-0}" >"$to/TEST-a.B.xml"
}
if [[ "$*" == *UnitTest* ]]; then
  case "${FAKE_TESTS:-}" in
    fail) results one 2 0 1; results two 3 0 0
      printf '\nBTest > first() PASSED\n\nBTest > it breaks() FAILED\n    org.opentest4j.AssertionFailedError: expected: <1> but was: <2>\n        at a.B.x(B.kt:5)\n\n3 tests completed, 1 failed\n'
      stop "Execution failed for task ':one:testReleaseUnitTest'." ;;
    none) ;; # Gradle also says this when the task found no test
    one_none) results one 5 0 0 ;;
    one_empty) results one 5 0 0; results two 0 0 0 ;;
    skipped) results one 2 0 0; results two 3 3 0 ;;
    fewer) results one 2 0 0; results two 2 0 0 ;;
    more) results one 2 0 0; results two 4 1 0; cp "$build/two/test-results/testReleaseUnitTest/TEST-a.B.xml" "$build/two/test-results/testReleaseUnitTest/TEST-a.C.xml" ;;
    failure_but_exit_0) results one 2 0 0; results two 9 0 1 ;; # with ignoreFailures in a Gradle file
    error_but_exit_0) results one 9 0 0 1; results two 3 0 0 ;;
    app_too) results one 2 0 0; results two 3 0 0; results app 4 0 0 ;;
    exit_1) results one 2 0 0; results two 3 0 0; exit 1 ;;
    *) results one 2 0 0; results two 3 0 0 ;;
  esac
else
  manifest="$build/app/intermediates/packaged_manifests/release/AndroidManifest.xml"
  mkdir -p "$(dirname "$manifest")"
  [[ ! -e "$manifest" ]] || { echo "an old manifest was still there"; exit 1; }
  [[ -n "${FAKE_NO_MANIFEST:-}" ]] || sed -E "${FAKE_MANIFEST:-}" "$GOOD_MANIFEST" >"$manifest"
  case "${FAKE_CODE:-}" in
    kotlin) echo "> Task :one:compileReleaseKotlin FAILED"
      echo "w: file:///$root/packages/one/android/src/main/kotlin/A.kt:3:9 Variable 'x' is never used"
      echo "e: file:///$root/packages/one/android/src/main/kotlin/A.kt:7:5 Unresolved reference: noSuchThing"
      stop "Execution failed for task ':one:compileReleaseKotlin'." ;;
    java) printf '%s\n' "${root//'/'/'\'}\packages\one\A.java:7: error: cannot find symbol"; stop "Compilation failed" ;; # as on Windows
    slow) trap 'exit 1' INT TERM; echo started >"$STARTED"; sleep 30 & wait ;; # Java ends in this way, so bash does not see that it was stopped
    key_arrives) printf 'storeFile=mine.jks\nstorePassword=x\n' >key.properties ;;
  esac
fi
echo "BUILD SUCCESSFUL in 9s"
EOF
chmod +x "$ROOT"/bin/* "$ROOT/jdk/bin/java" "$GRADLEW"
# As Gradle writes it: long elements have a line for each attribute.
export GOOD_MANIFEST="$ROOT/AndroidManifest.xml"
cat >"$GOOD_MANIFEST" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.digit.hcm"
    android:versionCode="113" >

    <uses-sdk
        android:minSdkVersion="21"
        android:targetSdkVersion="34" />

    <uses-permission android:name="android.permission.CAMERA" />
    <uses-permission
        android:name="android.permission.BLUETOOTH_SCAN"
        android:minSdkVersion="31" /> <!-- Required by <uses-permission android:name="not.THIS" /> older phones -->
    <!--
      <uses-permission android:name="not.THIS_EITHER" />
    -->
    <uses-permission
        android:name="android.permission.WRITE_EXTERNAL_STORAGE"
        android:maxSdkVersion="28" />
    <uses-permission-sdk-23 android:name="android.permission.VIBRATE" />
    <uses-feature android:name="android.hardware.camera.any" />

    <permission
        android:name="com.digit.hcm.OWN"
        android:protectionLevel="signature" />

    <uses-permission android:name="com.digit.hcm.OWN" />
    <application android:permission="not.asked.FOR" />
</manifest>
EOF
export PATH="$ROOT/bin:$PATH"

file() { mkdir -p "$(dirname "$R/$1")"; echo x >"$R/$1"; }
start() { # name
  NAME="$1"
  T="$(mktemp -d "$ROOT/case.XXXX")" || exit
  R="$T/my #1 & repo"
  A="$R/$APP"
  export CALLS="$T/calls" SEEN="$T/seen" STARTED="$T/started"
  mkdir -p "$R/tools/ci" "$A/android/gradle/wrapper" "$A/build/app/outputs/flutter-apk" "$A/build/app/outputs/mapping/release"
  cp "$SCRIPT" "$R/tools/ci/android.sh"
  cp "$HERE/../ci/android.gradle" "$R/tools/ci/"
  printf '%s\n' 'TESTS-APP 7' 'TESTS-KOTLIN 5' >"$R/tools/ci/lowest_tests.txt"
  mkdir -p "$R/tools/release"
  printf '%s\n' '# a comment' '' 'minSdk 21' 'targetSdk 34' 'code arm64-v8a' 'permission PACKAGE.OWN' \
    'permission android.permission.BLUETOOTH_SCAN' 'permission android.permission.CAMERA' \
    'permission android.permission.READ_EXTERNAL_STORAGE up to 28' 'permission android.permission.VIBRATE' \
    'permission android.permission.WRITE_EXTERNAL_STORAGE up to 28' >"$R/tools/release/apk_contents.txt"
  file "$APP/pubspec.lock"
  file packages/one/android/src/test/kotlin/ATest.kt
  file packages/two/android/src/test/java/BTest.java
  file packages/two/example/android/src/test/kotlin/CTest.kt
  file packages/no_tests/android/src/main/kotlin/D.kt
  # The files of the last release build. They belong to an APK that phones may run.
  file "$APP/build/app/outputs/flutter-apk/app-release.apk"
  file "$APP/build/app/outputs/flutter-apk/app-release.apk.report.md"
  file "$APP/build/app/outputs/mapping/release/mapping.txt"
  git init -q "$R"
}
private_files() { # as on the machine of a developer, with Windows line ends and no line end after the last line
  printf 'BASE_URL=https://example.invalid\r\nTENANT_ID=x' >"$A/.env"
  printf 'storePassword=private1\r\nstoreFile=C:\\\\keys\\\\k.jks\r\nkeyPassword=private2' >"$A/android/key.properties"
  mkdir -p "$A/android/app"; echo KEY >"$A/android/app/k.jks"
}

IDS="JAVA INSTALL CODE PERMISSIONS TESTS-KOTLIN"
PASS=0 FAIL=0
state() { (cd "$R" && find . -path './.git' -prune -o -path "./$APP/build/ci-android" -prune -o -type f -exec cksum {} + | sort -k 3); }
run() {
  : >"$CALLS"; rm -f "$SEEN"
  local before; before="$(state)"
  OUT="$(cd "$T" && env "$@" bash "$R/tools/ci/android.sh" 2>&1 <<<"a key")"; CODE=$?
  # Flutter makes these two for each build, and git ignores them.
  CHANGED="$(diff <(echo "$before") <(state) | grep '^[<>]' | grep -vE '/(gradlew|gradle-wrapper\.jar)$')"
}
check() {
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT)"
  fi
}
says() { check "says '$1'" grep -qF -- "$1" <<<"$OUT"; }
never_says() { check "never says '$1'" test "$(grep -cF -- "$1" <<<"$OUT")" -eq 0; }
called() { check "called '$1'" grep -qF -- "$1" "$CALLS"; }
never_called() { check "never called '$1'" test "$(grep -cF -- "$1" "$CALLS")" -eq 0; }
result() { check "$1 is $2" grep -qE "^$2 +$1 " <<<"$OUT"; } # ID, PASS / FAIL / NOT RUN
nothing_left() {
  check "no file is new, changed or gone: $CHANGED" test -z "$CHANGED"
  check "no lock stays behind" test ! -e "$A/build/ci.running"
}
passes() { local id; check "exit 0" test "$CODE" -eq 0; for id in $IDS; do result "$id" PASS; done; nothing_left; }
stops_at() { # ID: those before it pass, those after it do not run
  local id want=PASS
  check "exit 1" test "$CODE" -eq 1
  for id in $IDS; do
    [[ "$id" != "$1" ]] || want=FAIL
    result "$id" "$want"
    [[ "$want" == PASS ]] || want="NOT RUN"
  done
  never_says "All checks passed"
  nothing_left
}

all_good() {
  start all_good; run
  passes
  says "All checks passed."; says "Java: 17.0.9 ("; says "Kotlin tests: 5 tests ("
  # The code first. Then the tests of each package that has some, and not those of an example app.
  check "two runs of Gradle" test "$(grep -c '^gradlew' "$CALLS")" -eq 2
  called ":app:minifyReleaseWithR8"; called ":app:checkReleaseDuplicateClasses"
  called ":app:mergeReleaseNativeLibs"; called ":app:lintVitalRelease"
  local option # both runs need each of them
  for option in "-I ../../../tools/ci/android.gradle" "--project-cache-dir ../build/ci-android/.gradle" \
    "-Pkotlin.compiler.execution.strategy=in-process" "--continue" "-x :app:compileFlutterBuildRelease"; do
    check "$option in both runs" test "$(grep -cF -- " $option " "$CALLS")" -eq 2
  done
  check "the tests of both packages" grep -qE ' :one:testReleaseUnitTest :two:testReleaseUnitTest ' "$CALLS"
  never_called "example"; never_called "no_tests"
  # No daemon stays behind, and nobody stops the one of another program.
  check "no daemon" test "$(grep -c '^gradlew .*--no-daemon' "$CALLS")" -eq 2
  never_called "--stop"
  # A build that writes an APK would replace the one of the last release.
  never_called "assemble"; never_called "package"
}

fresh_clone() { # no private files, and no start files of Gradle: git ignores them
  start fresh_clone; run
  passes
  called "flutter build apk --config-only --no-pub"
  check "Gradle got a storeFile line" grep -q '^storeFile=.' "$SEEN"
  check "no .env is made" test ! -e "$A/.env"
  check "the invented file is gone" test ! -e "$A/android/key.properties"
  run
  passes
  never_called "config-only"
}

files_of_the_developer() { # the most important one
  local how
  for how in "" FAKE_INSTALL=1 FAKE_JAVA_HOME=21.0.1 FAKE_CODE=kotlin FAKE_TESTS=fail FAKE_TESTS=none; do
    start "files_of_the_developer $how"; private_files
    run "${how:-A=1}"
    nothing_left
    check "the build used the real file" test -z "$(cmp "$A/android/key.properties" "$SEEN" 2>&1 | grep -v "$SEEN: No such")"
    never_says private1; never_says private2; never_says example.invalid
  done
  start only_an_env; private_files; rm "$A/android/key.properties"; run; passes
  start only_a_key; private_files; rm "$A/.env"; run; passes
  start an_empty_key_file; : >"$A/android/key.properties"; run; nothing_left
  start the_file_arrives_during_the_run; run FAKE_CODE=key_arrives
  check "my new file is kept" grep -q '^storeFile=mine.jks' "$A/android/key.properties"
}

left_by_a_run_that_was_killed() { # nothing cleans up after a power cut
  start left_by_a_run_that_was_killed
  run FAKE_CODE=x; cp "$SEEN" "$A/android/key.properties"
  run
  check "exit 0" test "$CODE" -eq 0
  check "the invented file is gone" test ! -e "$A/android/key.properties"
}

stopped_by_hand() {
  local signal pid i own
  trap - INT # this case runs in the background, and bash 5.3 lets each program there ignore Ctrl-C
  for signal in INT TERM HUP; do for own in no yes; do
    start "stopped_by_$signal, own files: $own"; [[ "$own" == no ]] || private_files
    CALLS="$T/calls"; : >"$CALLS"
    local before; before="$(state)"
    set -m # an own group of processes, as in a terminal
    FAKE_CODE=slow bash "$R/tools/ci/android.sh" >"$T/out" 2>&1 &
    pid=$!
    set +m
    for i in $(seq 200); do [[ ! -e "$STARTED" ]] || break; sleep 0.1; done
    check "the key file is there during the build" test -s "$A/android/key.properties"
    kill "-$signal" -- "-$pid"; wait "$pid"; CODE=$?
    OUT="$(cat "$T/out")"
    check "exit 130" test "$CODE" -eq 130
    CHANGED="$(diff <(echo "$before") <(state) | grep '^[<>]' | grep -vE '/(gradlew|gradle-wrapper\.jar)$')"
    nothing_left
    never_says "All checks passed"
  done; done
}

compile_errors() {
  start kotlin_error; run FAKE_CODE=kotlin
  stops_at CODE
  check "says where, without the folder of this machine" \
    grep -qx '    e: packages/one/android/src/main/kotlin/A.kt:7:5 Unresolved reference: noSuchThing' <<<"$OUT"
  says "Execution failed for task ':one:compileReleaseKotlin'."
  never_says "never used"; never_says "stacktrace"
  says "Full log: $APP/build/ci-android/CODE.log"
  start java_error; run FAKE_CODE=java; stops_at CODE
  check "says where, also with the \\ of Windows" grep -qx '    packages/one/A.java:7: error: cannot find symbol' <<<"$OUT"
}

other_permissions() { # the text that the report must have
  check "exit 1" test "$CODE" -eq 1
  result CODE PASS; result PERMISSIONS FAIL
  check "says '$1'" grep -qxF "    $1; see tools/release/apk_contents.txt" <<<"$OUT"
  result TESTS-KOTLIN PASS # it is another problem, so one run shows both
  never_says "All checks passed"; nothing_left
}
permissions() { # a new plugin can add one without a line in our code
  local list=tools/release/apk_contents.txt
  start same_list; run; passes; says "6 permissions, Android 21 and newer ("; never_says not.
  start windows_line_ends_in_the_list; sed 's/$/\r/' "$R/$list" >"$T/list"; mv "$T/list" "$R/$list"; run; passes
  start one_on_one_line; run FAKE_MANIFEST='s#^( *)<uses-feature .*#\1<uses-permission android:name="a.NEW"/>#'
  other_permissions "new: permission a.NEW"
  start one_on_several_lines; run FAKE_MANIFEST='s#^( *)<uses-feature .*#\1<uses-permission\n\tandroid:maxSdkVersion="30"\r\n android:name="a.NEW"\n/>#'
  other_permissions "new: permission a.NEW up to 30"
  start two_new; run FAKE_MANIFEST='s#^( *)<uses-feature .*#<uses-permission android:name="a.X" /><uses-permission android:name="a.Y" />#'
  other_permissions "new: permission a.X, permission a.Y"
  start one_gone; run FAKE_MANIFEST='/CAMERA/d'; other_permissions "gone: permission android.permission.CAMERA"
  start only_in_a_comment; run FAKE_MANIFEST='s/(<uses.*CAMERA.*)/<!-- \1 -->/'; other_permissions "gone: permission android.permission.CAMERA"
  # Android gives the right to read to each app that can write.
  start another_max; run FAKE_MANIFEST='s/maxSdkVersion="28"/maxSdkVersion="29"/'
  other_permissions "new: permission android.permission.READ_EXTERNAL_STORAGE up to 29, permission android.permission.WRITE_EXTERNAL_STORAGE up to 29; gone: permission android.permission.READ_EXTERNAL_STORAGE up to 28, permission android.permission.WRITE_EXTERNAL_STORAGE up to 28"
  start its_own_read; run FAKE_MANIFEST='s#^( *)<uses-feature .*#<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" />#'
  other_permissions "new: permission android.permission.READ_EXTERNAL_STORAGE; gone: permission android.permission.READ_EXTERNAL_STORAGE up to 28"
  start no_max; run FAKE_MANIFEST='/maxSdkVersion/s#.*#/>#'
  other_permissions "new: permission android.permission.READ_EXTERNAL_STORAGE, permission android.permission.WRITE_EXTERNAL_STORAGE; gone: permission android.permission.READ_EXTERNAL_STORAGE up to 28, permission android.permission.WRITE_EXTERNAL_STORAGE up to 28"
  # aapt2 does this only for uses-permission, not for uses-permission-sdk-23.
  start write_as_sdk_23; run FAKE_MANIFEST='/<uses-permission$/{N;/WRITE/s/uses-permission/&-sdk-23/}'
  other_permissions "gone: permission android.permission.READ_EXTERNAL_STORAGE up to 28"
  start read_as_sdk_23; run FAKE_MANIFEST='s#^( *)<uses-feature .*#<uses-permission-sdk-23 android:name="android.permission.READ_EXTERNAL_STORAGE" />#'
  other_permissions "new: permission android.permission.READ_EXTERNAL_STORAGE"
  start another_min_sdk; run FAKE_MANIFEST='s/minSdkVersion="21"/minSdkVersion="23"/'; other_permissions "new: minSdk 23; gone: minSdk 21"
  start another_target_sdk; run FAKE_MANIFEST='s/targetSdkVersion="34"/targetSdkVersion="35"/'; other_permissions "new: targetSdk 35; gone: targetSdk 34"
  start no_name; run FAKE_MANIFEST='s/ android:name="android.permission.CAMERA"//'
  other_permissions "new: permission without a name; gone: permission android.permission.CAMERA"
  start no_list; rm "$R/$list"; run; result PERMISSIONS FAIL; says "$list"; never_says "All checks passed"
}
no_manifest() { # never green when there was nothing to compare
  local how
  for how in FAKE_NO_MANIFEST=1 FAKE_MANIFEST=d FAKE_MANIFEST=/uses-permission/d 'FAKE_MANIFEST=s/.*/not xml/'; do
    start "no_manifest $how"; run "$how"
    check "exit 1" test "$CODE" -eq 1
    result PERMISSIONS FAIL; says "The merged manifest has no permissions."; never_says "All checks passed"
    # Also not when the list is empty too.
    : >"$R/tools/release/apk_contents.txt"; run "$how"; result PERMISSIONS FAIL
  done
  start old_manifest; run; passes; run FAKE_NO_MANIFEST=1; result PERMISSIONS FAIL
}

kotlin_tests() {
  start a_test_fails; run FAKE_TESTS=fail; stops_at TESTS-KOTLIN
  says "it breaks() FAILED"; says "expected: <1> but was: <2>"; never_says "first()"
  local how
  for how in failure_but_exit_0 error_but_exit_0; do
    start "$how"; run FAKE_TESTS="$how"; stops_at TESTS-KOTLIN; says "A test of the package "
  done
  start tests_of_the_app; file "$APP/android/app/src/test/kotlin/com/ETest.kt"; run FAKE_TESTS=app_too
  passes; says "Kotlin tests: 9 tests, lowest 5 ("; called ":app:testReleaseUnitTest"
  start no_test_of_the_app_ran; file "$APP/android/app/src/test/kotlin/com/ETest.kt"; run
  stops_at TESTS-KOTLIN; says "No test of the package app ran."
  start empty_folders; mkdir -p "$A/android/app/src/test/kotlin" "$R/packages/no_tests/android/src/test/kotlin"; run
  passes; never_called ":app:test"; never_called "no_tests"
  start passed_but_exit_1; run FAKE_TESTS=exit_1; stops_at TESTS-KOTLIN
  start no_test_ran; run FAKE_TESTS=none; stops_at TESTS-KOTLIN; says "No test of the package one ran."
  start no_test_ran_in_one_package; run FAKE_TESTS=one_none; stops_at TESTS-KOTLIN; says "No test of the package two ran."
  start zero_tests; run FAKE_TESTS=one_empty; stops_at TESTS-KOTLIN; says "No test of the package two ran."
  start all_skipped; run FAKE_TESTS=skipped; stops_at TESTS-KOTLIN; says "No test of the package two ran."
  start old_results_do_not_count; run; passes; run FAKE_TESTS=none; stops_at TESTS-KOTLIN
  start no_test_files; rm -r "$R"/packages/*/android/src/test; run; stops_at TESTS-KOTLIN; says "There are no Kotlin tests."
  start fewer_than_before; run FAKE_TESTS=fewer; stops_at TESTS-KOTLIN
  says "Only 4 tests ran and passed, but at least 5 must."; says "tools/ci/lowest_tests.txt"
  start more_than_before; run FAKE_TESTS=more; passes; says "Kotlin tests: 8 tests, lowest 5 ("
  local line
  for line in "" "TESTS-KOTLIN" "TESTS-KOTLIN 0" "#TESTS-KOTLIN 5" "TESTS-KOTLIN 5\nTESTS-KOTLIN 6"; do
    start "line '$line'"; printf 'TESTS-APP 7\n%b\n' "$line" >"$R/tools/ci/lowest_tests.txt"; run; stops_at TESTS-KOTLIN
    says "tools/ci/lowest_tests.txt must have one line with TESTS-KOTLIN and its number"
  done
  start windows_line_ends; printf 'TESTS-KOTLIN 5\r\n' >"$R/tools/ci/lowest_tests.txt"; run; passes
}

before_the_build() {
  start wrong_java; run FAKE_JAVA_HOME=21.0.1; stops_at JAVA; says "21.0.1"; says "JAVA_HOME"
  never_called flutter; never_called gradlew
  start java_1_8; run FAKE_JAVA_HOME=1.8.0_17; stops_at JAVA
  start java_170; run FAKE_JAVA_HOME=170.0.1; stops_at JAVA
  start no_java_home; run JAVA_HOME=; passes; says "Java: 17.0.21 ("
  start java_home_is_wrong; run JAVA_HOME=/no/such/folder; stops_at JAVA
  start install_fails; run FAKE_INSTALL=1; stops_at INSTALL; says "the lock file does not fit"; never_called gradlew
}

from_a_git_hook() { # Flutter asks git for its own version, and would damage its folder
  start from_a_git_hook; run GIT_DIR="$R/.git" GIT_WORK_TREE="$R"
  passes
  check "nothing got GIT_DIR" test "$(grep -vc 'GIT_DIR=$' "$CALLS")" -eq 0
}

two_runs_at_once() { # check.sh uses the same lock: both install packages in this folder
  start two_runs_at_once; mkdir "$A/build/ci.running"; run
  check "exit 2" test "$CODE" -eq 2
  says "Another run"; says "build/ci.running"
  check "nothing started" test ! -s "$CALLS"
  check "leaves the lock of the other run" test -d "$A/build/ci.running"
}

on_github() {
  start on_github; echo "from an earlier step" >"$T/summary"
  run GITHUB_ACTIONS=true GITHUB_STEP_SUMMARY="$T/summary" FAKE_CODE=kotlin
  stops_at CODE
  says "::group::Full log of CODE"; says "never used"; never_says "Full log: "
  check "the group ends on its own line" grep -qx '::endgroup::' <<<"$OUT"
  check "keeps the text before it" grep -q "from an earlier step" "$T/summary"
  check "the summary says what failed" grep -q "^    FAIL  *CODE " "$T/summary"
  check "the summary says why" grep -q "Unresolved reference: noSuchThing" "$T/summary"
  check "the summary has no log" test "$(grep -c "never used" "$T/summary")" -eq 0
}

wrong_option() {
  start wrong_option; : >"$CALLS"
  OUT="$(bash "$R/tools/ci/android.sh" --fast 2>&1)"; CODE=$?
  check "exit 2" test "$CODE" -eq 2; says "--fast"
  check "nothing started" test ! -s "$CALLS"
}

# Each test has its own folder, so they can run side by side.
TESTS=(all_good fresh_clone files_of_the_developer left_by_a_run_that_was_killed stopped_by_hand compile_errors
  kotlin_tests before_the_build from_a_git_hook two_runs_at_once on_github wrong_option permissions no_manifest)
mkdir "$ROOT/results"
for t in "${TESTS[@]}"; do ("$t"; echo "$PASS $FAIL" >"$ROOT/results/$t") & done
wait
for t in "${TESTS[@]}"; do
  read -r p f 2>/dev/null <"$ROOT/results/$t" || { echo "FAIL: $t stopped without a result"; p=0 f=1; }
  PASS=$((PASS + p)) FAIL=$((FAIL + f))
done
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 && "$PASS" -gt 0 ]]
