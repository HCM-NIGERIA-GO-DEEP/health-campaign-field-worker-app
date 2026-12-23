#!/usr/bin/env bash
# Shows the changes of other branches that this branch does not have, in the
# app and in the config:
#   bash tools/ci/missing_fixes.sh
# It needs the network, and changes no branch and no file of yours. What to do
# with the report: docs/release/SETUP.md, "Fixes of other branches".
# Exit codes: 0 there is a report, 2 wrong use or no list, 1 anything else.
set -uo pipefail
unset $(git rev-parse --local-env-vars) # set in a git hook: git then answers for the wrong repo

die() { echo "missing_fixes: $*" >&2; exit 1; }

[[ $# -eq 0 ]] || { echo "missing_fixes: unknown option '$1'. Use no options." >&2; exit 2; }
cd "$(dirname "${BASH_SOURCE[0]}")/../fix_ledger" || exit 1
command -v dart >/dev/null || die "there is no 'dart' here. It comes with Flutter, see docs/release/SETUP.md."

# The log on GitHub is public. What dart itself says after a fault can hold an
# address or a folder, so the text only says how to see it.
dart pub get --offline --enforce-lockfile >/dev/null 2>&1 ||
  dart pub get --enforce-lockfile >/dev/null 2>&1 ||
  die "could not get the packages of the tool. Is there a network? To see the reason, run in tools/fix_ledger: dart pub get --enforce-lockfile"
{ messages="$(dart run fix_ledger report 2>&1 >&3)"; code=$?; } 3>&1
[[ "$code" == 0 || "$code" == 2 ]] ||
  die "the tool stopped with exit code $code. To see the reason, run in tools/fix_ledger: dart run fix_ledger report"
[[ -z "$messages" ]] || echo "$messages" >&2
exit "$code"
