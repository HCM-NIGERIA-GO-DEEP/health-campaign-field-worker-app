#!/usr/bin/env bash
# Offers a finished APK to phones through the DIGIT server that it was built for, and changes or tests that offer.
#   bash tools/release/filestore_publish.sh publish <APK>
#   bash tools/release/filestore_publish.sh unlock  <server> <tenant> <package>    takes back the lock of Home
#   bash tools/release/filestore_publish.sh retire  <server> <tenant> <package>    stops the live release
#   bash tools/release/filestore_publish.sh check   <server> <tenant> <package> [--full]    needs no account
# What it does: docs/release/PUBLISH.md
# It publishes only an APK that tools/release/check_apk.sh passed. The report of that check must be next to the APK, as
# <APK>.report.md, and have its SHA-256. No setting changes that.
#
# It asks for what is not set in the environment:
#   PUBLISHER_USER, PUBLISHER_PASSWORD   the account. Never an argument: other programs can see arguments
#   REQUIRED=yes|no|clear                publish: must older builds update? "clear" removes an earlier requirement
#   LOCK_HOME=yes|no                     publish, only when it is required
#   RELEASE_NOTES_FILE=<text file>       publish
#   CONFIRM=<server name>/<tenant>       publish, unlock, retire
# It does not ask for these:
#   FIRST_RELEASE=yes                    publish: there is no record of this app on the server yet
#   REPAIR=yes                           publish: the live record was broken by hand
#   CHECK_INTERVAL=10 to 120             publish: minutes between two background checks of a phone
#   DOWNLOAD_URL=https://...             publish: the APK is there already, do not upload it
#   UPLOAD_BASE_URL, UPLOAD_MINUTES      publish: another address for the upload, and its time limit (30)
#   MDMS_API_PATH=<path>                 as in the .env of the APKs there. It is only for unlock, retire and check. For
#                                        publish the APK decides.
#   BUILD_TOOLS, ANDROID_HOME, JAVA_HOME publish: as for read_apk.sh
# Exit codes: 0 done, or nothing to change; 1 stopped, or phones could not update; 2 wrong use, nothing was sent.
set -uo pipefail
# Only the tool gets the login: not git, not "dart pub", not the Android tools. A "dart" that a version manager puts in
# front of the real one gets it too.
publisher_user="${PUBLISHER_USER:-}" publisher_password="${PUBLISHER_PASSWORD:-}"
unset PUBLISHER_USER PUBLISHER_PASSWORD
unset $(git rev-parse --local-env-vars) # set in a git hook: git then answers for the wrong repo

die() { echo "STOP: $*" >&2; exit 1; }

use() {
  cat >&2 <<'TEXT'
Use: filestore_publish.sh publish <APK>
     filestore_publish.sh unlock  <server> <tenant> <package>
     filestore_publish.sh retire  <server> <tenant> <package>
     filestore_publish.sh check   <server> <tenant> <package> [--full]
The settings are at the top of this script.
MDMS_API_PATH is only for unlock, retire and check. For publish the APK decides.
TEXT
  exit 2
}

# Stops unless check_apk.sh passed the file that read_apk.sh read. The report stays next to the APK when somebody builds
# again, so its sum decides. The tool compares the uploaded file with the same sum.
only_checked() {
  local report="$APP_RELEASE_APK.report.md" sum="${APP_RELEASE_FACTS#*$'\n'SHA256=}" first="" line same="" when=""
  local run="Run: bash tools/release/check_apk.sh <state> <name>+<number> <APK>. Nothing was changed on the server."
  [[ -f "$report" ]] || die "Nobody checked this APK. $run"
  sum="- SHA-256: \`${sum%%$'\n'*}\`"
  {
    IFS= read -r first
    while IFS= read -r line; do
      [[ "${line%$'\r'}" != "$sum" ]] || same=yes
      [[ "$line" != '- Checked: '* ]] || when="${line#- Checked: }"
    done
  } <"$report"
  [[ "$first" == '**Passed.** '* ]] || die "The check of this APK did not pass. Look at the report next to it. $run"
  [[ -n "$same" ]] || die "This APK is not the one that was checked. $run"
  # check_apk.sh writes only simple letters there. Anything else could change what the terminal shows. LC_ALL: for " -~",
  # an old bash asks the language of the computer which letters are between the two.
  when="${when%%,*}" when="${when//[!0-9: -]/}"
  (LC_ALL=C first="${first#'**Passed.** '}"; echo "Checked: ${first//[^ -~]/}${when:+ ($when)}") >&2
}

mode="${1:-}" full=""
case "$mode $#" in
  "publish 2") export APP_RELEASE_APK="$2" ;;
  "unlock 4" | "retire 4" | "check 4" | "check 5")
    [[ $# -eq 4 || "$5" == --full ]] || use
    full="${5:-}"
    export APP_RELEASE_SERVER="$2" APP_RELEASE_TENANT="$3" APP_RELEASE_PACKAGE="$4"
    ;;
  *) use ;;
esac

# No "cd" here: a.apk is the file next to the person.
release="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" && tool="$(cd "$release/../app_release" && pwd)" || exit 1
dart="$(command -v dart)" || die "there is no 'dart' here. It comes with Flutter, see docs/release/SETUP.md."
# Flutter's dart only starts the program behind it. On Windows it is a .bat file: it breaks an argument with "&", and asks
# a question after Ctrl-C. Elsewhere it is a script that calls git and others, and they would get the login. A "dart" that is not Flutter's is
# taken as it is.
use_real_dart() {
  local file="$dart" name
  while [[ -L "$file" ]]; do # "readlink -f" is not on each Mac
    name="$(readlink "$file")" || return 0
    [[ "$name" == /* ]] || name="${file%/*}/$name"
    file="$name"
  done
  for name in dart.exe dart; do
    [[ ! -x "${file%/*}/cache/dart-sdk/bin/$name" ]] || { dart="${file%/*}/cache/dart-sdk/bin/$name"; return 0; }
  done
}
use_real_dart

# What dart itself says after a fault can hold an address or a folder, so the text only says how to see it.
packages() { (cd "$tool" && "$dart" pub get "$@" --enforce-lockfile) </dev/null >/dev/null 2>&1; }
packages --offline || packages ||
  die "could not get the packages of the tool. Is there a network? To see the reason, run in tools/app_release: dart pub get --enforce-lockfile"
use_real_dart # a new Flutter gets the program only with its first call

if [[ "$mode" == publish ]]; then
  APP_RELEASE_FACTS="$(bash "$release/read_apk.sh" "$APP_RELEASE_APK")" || exit 1 # it says why
  export APP_RELEASE_FACTS
  only_checked
  server="${APP_RELEASE_FACTS#*BASE_URL=}"
else
  server="$APP_RELEASE_SERVER"
fi

if [[ "$mode" != check ]]; then
  server="${server%%$'\n'*}" server="${server#*://}" server="${server%%/*}"
  if [[ -z "$publisher_user" ]]; then
    printf 'Publisher account: ' >&2
    IFS= read -r publisher_user || die "PUBLISHER_USER is not set, and nobody typed it."
  fi
  if [[ -z "$publisher_password" ]]; then
    printf 'Password for %s on %s (not shown): ' "$publisher_user" "$server" >&2
    IFS= read -rs publisher_password || { echo >&2; die "PUBLISHER_PASSWORD is not set, and nobody typed it."; }
    echo >&2
  elif [[ -n "$publisher_user" ]]; then
    echo "Login of $publisher_user on $server" >&2 # nobody was asked, so this is the only sign before the password goes out
  fi
  [[ -n "$publisher_user" && -n "$publisher_password" ]] || die "the account or the password is empty."
fi

# Git Bash turns a value that starts with "/" into a Windows path. Only the two file names may change.
export MSYS2_ENV_CONV_EXCL="PUBLISHER_USER;PUBLISHER_PASSWORD;MDMS_API_PATH;CONFIRM;APP_RELEASE_FACTS;APP_RELEASE_SERVER;APP_RELEASE_TENANT;APP_RELEASE_PACKAGE${MSYS2_ENV_CONV_EXCL:+;$MSYS2_ENV_CONV_EXCL}"
if [[ "$mode" == check ]]; then
  "$dart" "$tool/bin/app_release.dart" check ${full:+"$full"}
else
  PUBLISHER_USER="$publisher_user" PUBLISHER_PASSWORD="$publisher_password" "$dart" "$tool/bin/app_release.dart" "$mode"
fi
code=$?
[[ $code -le 2 ]] || die "the tool ended with code $code. Run 'check' to see what phones see."
exit $code
