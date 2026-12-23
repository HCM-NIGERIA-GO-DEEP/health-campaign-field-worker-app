#!/usr/bin/env bash
# Runs tools/ci/missing_fixes.sh with a fake dart. The real dart is not on the
# PATH here, so nothing reaches the network or the real tool.
#   bash tools/fix_ledger/test/missing_fixes_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${MISSING_FIXES:-$HERE/../../ci/missing_fixes.sh}"
PASS=0
FAIL=0
ROOT="$(mktemp -d)" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT
REPO="$ROOT/my repo" # with a space
CALLS="$ROOT/calls"
mkdir -p "$REPO/tools/ci" "$REPO/tools/fix_ledger" "$ROOT/bin" "$ROOT/dart"
cp "$SCRIPT" "$REPO/tools/ci/missing_fixes.sh" || exit 2

# The script can use these two programs and the fake dart, and nothing else.
for tool in git dirname; do
  printf '#!%s\nexec "%s" "$@"\n' "$BASH" "$(type -P "$tool")" >"$ROOT/bin/$tool"
done
# The fake writes the folder and the arguments of each call to $CALLS.
# FAKE_OFFLINE, FAKE_ONLINE and FAKE_REPORT are its exit codes. With FAKE_QUIET
# the report has no remark.
{ echo "#!$BASH"; cat <<'EOF'; } >"$ROOT/dart/dart"
echo "${PWD##*"/my repo/"}: dart $*${GIT_DIR+, GIT_DIR is set}${GIT_INDEX_FILE+, GIT_INDEX_FILE is set}" >>"$CALLS"
private='file:///C:/Users/somebody/a.dart and https://somebody@private.example.org'
case "$*" in
  "pub get --offline"*) code="${FAKE_OFFLINE:-0}" ;;
  "pub get"*) code="${FAKE_ONLINE:-0}" ;;
  *) code="${FAKE_REPORT:-0}"; echo "THE REPORT"
    case "$code" in 0 | 2) [[ -n "${FAKE_QUIET:-}" ]] || echo "a remark of the tool" >&2; exit "$code" ;; esac ;;
esac
echo "$private" >&2
[[ "$*" != pub* ]] || echo "$private"
exit "$code"
EOF
chmod +x "$ROOT"/bin/* "$ROOT/dart/dart"
export CALLS

start() { NAME="$1"; FROM="$ROOT" HOW="$REPO/tools/ci/missing_fixes.sh" BIN="$ROOT/dart:$ROOT/bin"; }
run() {
  : >"$CALLS"
  OUT="$(cd "$FROM" && PATH="$BIN" "$BASH" "$HOW" "$@" 2>"$ROOT/err")"; CODE=$?
  ERR="$(cat "$ROOT/err")"
}

check() { # what, then the condition as a command
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT $ERR; calls: $(cat "$CALLS"))"
  fi
}
ends_with() { check "exit $1" test "$CODE" -eq "$1"; }
says() { check "says '$1'" grep -qF -- "$1" <<<"$ERR"; }
nothing_private() { check "shows no address and no folder" test -z "$(grep -E '://|somebody' <<<"$OUT$ERR")"; }
calls() { check "calls dart as planned" test "$(cat "$CALLS")" = "$(printf '%s\n' "$@")"; }
OFFLINE="tools/fix_ledger: dart pub get --offline --enforce-lockfile"
ONLINE="tools/fix_ledger: dart pub get --enforce-lockfile"
REPORT="tools/fix_ledger: dart run fix_ledger report"

start "a good run"
run
ends_with 0; calls "$OFFLINE" "$REPORT"
check "only the report on the output" test "$OUT" = "THE REPORT"
check "only the remark on the error channel" test "$ERR" = "a remark of the tool"

start "a good run without a remark"
FAKE_QUIET=1 run
ends_with 0; check "nothing on the error channel" test ! -s "$ROOT/err"

start "the packages are not on this machine yet"
FAKE_OFFLINE=69 run
ends_with 0; calls "$OFFLINE" "$ONLINE" "$REPORT"
check "only the report on the output" test "$OUT" = "THE REPORT"
check "only the remark on the error channel" test "$ERR" = "a remark of the tool"

start "the packages cannot be installed"
FAKE_OFFLINE=69 FAKE_ONLINE=69 run
ends_with 1; calls "$OFFLINE" "$ONLINE"
says "network"; says "dart pub get --enforce-lockfile"; nothing_private

start "wrong use of the tool, or no list"
FAKE_REPORT=2 run
ends_with 2; says "a remark of the tool"
check "shows the output" test "$OUT" = "THE REPORT"

for code in 1 3 64 254 255; do
  start "the tool stops with $code"
  FAKE_REPORT=$code run
  ends_with 1; says "exit code $code"; says "dart run fix_ledger report"; nothing_private
done

start "started in its own folder"
FROM="$REPO/tools/ci" HOW=missing_fixes.sh; run
ends_with 0; calls "$OFFLINE" "$REPORT"

start "started in the top folder of the repo"
FROM="$REPO" HOW=tools/ci/missing_fixes.sh; run
ends_with 0; calls "$OFFLINE" "$REPORT"

start "started in the top folder of the machine"
FROM=/; run
ends_with 0; calls "$OFFLINE" "$REPORT"

start "no dart on this machine"
BIN="$ROOT/bin"; run
ends_with 1; says "Flutter"; says "docs/release/SETUP.md"
check "no message of bash" test "$(wc -l <<<"$ERR")" -eq 1

# Git sets these for a hook. Every git command then works on that repo.
start "started by a git hook"
GIT_DIR=/nowhere GIT_INDEX_FILE=/nowhere/index run
ends_with 0; calls "$OFFLINE" "$REPORT"

start "an option"
run --all
ends_with 2; says "--all"; check "does not start dart" test ! -s "$CALLS"

# Without its folder the commands would run in the folder of the caller.
start "the tool is not there"
mv "$REPO/tools/fix_ledger" "$REPO/tools/away"; run
ends_with 1; check "does not start dart" test ! -s "$CALLS"

echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
