#!/usr/bin/env bash
# Reads what a finished APK says about itself: package, version, signing key, server and tenant.
#   bash tools/release/read_apk.sh <APK>
# Prints PACKAGE, VERSION, VERSION_CODE, CERT_SHA256, BASE_URL, TENANT_ID, MDMS_API_PATH, SHA256 and SIZE as KEY=value,
# one in each line. MDMS_API_PATH is empty when the APK does not set it. A value goes to the end of its line, as it is:
# do not run these lines as code. Exit code: 0, or 1. Then the last line on the error channel is "STOP:" with the
# reason, and no value is printed.
# Other scripts load this file for its functions. They load read_zip.sh first and switch pipefail on. Then this file
# does nothing by itself.

die() {
  echo "STOP: $*" >&2
  exit 1
}

# Value of KEY in a .env file read the way flutter_dotenv does: the first
# KEY= line, optional "export", CR removed, a trailing # comment dropped
# from an unquoted value, one pair of surrounding quotes removed.
env_value() {
  local key="$1" file="$2" line value
  line=$(grep -m1 -E "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$file" || true)
  [[ -n "$line" ]] || return 0
  value="${line#*=}"
  # A CR from CRLF is dropped below: outside the quotes, or as trailing space.
  value="${value#"${value%%[![:space:]]*}"}"
  if [[ "$value" =~ ^\"(.*)\" || "$value" =~ ^\'(.*)\' ]]; then
    value="${BASH_REMATCH[1]}"
  else
    value="${value%%#*}"
    value="${value%"${value##*[![:space:]]}"}"
  fi
  printf '%s' "$value"
}

# Takes the Android SDK of Flutter, if nobody named one. For people who build, but never set ANDROID_HOME.
default_sdk() { # app folder
  [[ -z "${BUILD_TOOLS:-}${ANDROID_HOME:-}${ANDROID_SDK_ROOT:-}" ]] || return 0
  ANDROID_HOME="$(sed -nE 's/^sdk\.dir=(.*[^[:space:]])[[:space:]]*$/\1/p' "$1/android/local.properties" 2>/dev/null |
    sed -e 's/\\\\/\//g' -e 's/\\:/:/g')"
}

find_build_tools() {
  if [[ -n "${BUILD_TOOLS:-}" ]]; then
    printf '%s' "$BUILD_TOOLS"
    return
  fi
  local sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  [[ -n "$sdk" && -d "$sdk/build-tools" ]] || die "Set BUILD_TOOLS, or ANDROID_HOME to the Android SDK."
  # Version folders only: other files can sit in build-tools.
  local dir newest=""
  for dir in "$sdk"/build-tools/*/; do
    dir="${dir%/}"
    [[ "${dir##*/}" =~ ^[0-9]+(\.[0-9]+)*(-rc[0-9]+)?$ ]] && newest+="${dir##*/}"$'\n'
  done
  newest=$(sort -V <<<"$newest" | tail -1)
  [[ -n "$newest" ]] || die "No build-tools version folder in $sdk/build-tools."
  printf '%s' "$sdk/build-tools/$newest"
}

tool_path() {
  local dir="$1" name="$2" candidate
  for candidate in "$dir/$name" "$dir/$name.exe" "$dir/$name.bat"; do
    [[ -f "$candidate" ]] && { printf '%s' "$candidate"; return; }
  done
  die "$name not found in $dir."
}

no_java() { echo "apksigner does not start. It needs Java: set JAVA_HOME to your JDK folder (flutter doctor -v shows it)"; }

# An APK can hold any sign in its names, also one that changes the terminal: only plain text is shown.
plain() { LC_ALL=C tr -cd '\n\t -~'; }

# Runs a tool, and then shows what it said on the error channel.
run_tool() {
  local code=0
  "$@" 2>"$WORK_DIR/tool.err" || code=$?
  plain <"$WORK_DIR/tool.err" >&2
  return "$code"
}

# Sets APK_PACKAGE, APK_VERSION, APK_VERSION_CODE, APK_CERT, APK_BASE_URL,
# APK_TENANT_ID, and APK_MDMS_PATH (empty when the key is missing). Needs AAPT2,
# APKSIGNER, APK_PATH, and the folder WORK_DIR, where it leaves apk.env.
read_apk() {
  local badging certs env_file
  # Whole output first: grep -m1 in a pipe would cut aapt2 off (SIGPIPE).
  badging=$(run_tool "$AAPT2" dump badging "$APK_PATH") || die "aapt2 could not read $APK_PATH."
  badging=$(grep -m1 '^package:' <<<"$badging") || die "aapt2 printed no package line."
  APK_PACKAGE=$(sed -E "s/.* name='([^']*)'.*/\1/" <<<"$badging")
  APK_VERSION_CODE=$(sed -E "s/.* versionCode='([^']*)'.*/\1/" <<<"$badging")
  APK_VERSION=$(sed -E "s/.* versionName='([^']*)'.*/\1/" <<<"$badging")
  [[ "$APK_VERSION_CODE" =~ ^[0-9]+$ ]] || die "No numeric versionCode in the APK."
  # Goes into texts and the release record: letters, digits, '.', '-'.
  [[ "$APK_VERSION" =~ ^[0-9A-Za-z.-]+$ ]] || die "Unexpected versionName '$(plain <<<"$APK_VERSION")'."

  certs=$(run_tool "$APKSIGNER" verify --print-certs "$APK_PATH") || die "apksigner: the APK signature is not valid."
  [[ $(grep -c 'certificate SHA-256 digest' <<<"$certs") -eq 1 ]] || die "Expected exactly one signer."
  APK_CERT=$(grep -m1 'certificate SHA-256 digest' <<<"$certs" | sed -E 's/.*digest: *//; s/[: ]//g' | tr '[:upper:]' '[:lower:]')
  [[ "$APK_CERT" =~ ^[0-9a-f]{64}$ ]] || die "Could not read the signing certificate digest."

  env_file="$WORK_DIR/apk.env"
  # Without a byte order mark: the app drops it too.
  zip_file "$APK_PATH" assets/flutter_assets/.env 2>/dev/null | LC_ALL=C sed $'1s/^\xef\xbb\xbf//' >"$env_file" ||
    die "The APK has no bundled .env."
  APK_BASE_URL=$(env_value BASE_URL "$env_file")
  APK_TENANT_ID=$(env_value TENANT_ID "$env_file")
  APK_MDMS_PATH=$(env_value MDMS_API_PATH "$env_file")
  [[ -n "$APK_BASE_URL" ]] || die "BASE_URL is empty in the APK's .env."
  [[ -n "$APK_TENANT_ID" ]] || die "TENANT_ID is empty in the APK's .env."
}

# False if the app can read this line in another way than env_value. The app ends a quoted value at the first closing
# quote without a \ before it, and outside single quotes it replaces $NAME and \n.
clear_line() { # KEY, file
  local line value
  line="$(grep -m1 -E "^[[:space:]]*(export[[:space:]]+)?$1[[:space:]]*=" "$2")" || return 0
  value="$(env_value "$1" "$2")"
  line="${line#*=}"
  case "${line#"${line%%[![:space:]]*}"}" in
    \'*) [[ "$value" != *\'* && "$value" != *\\ ]] ;;
    \"*) [[ "$value" != *[\"\$\\]* ]] ;;
    *) [[ "$value" != *\$* ]] ;;
  esac
}

print_apk() { # APK
  local release apk="${1:-}" names tools key sha size
  [[ $# -eq 1 && -n "$apk" ]] || die "Use: read_apk.sh <APK>"
  release="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  source "$release/read_zip.sh" || die "There is no tools/release/read_zip.sh."
  can_read_zip || die "Nothing here can read a zip file. Install unzip."
  [[ -f "$apk" ]] || die "There is no such APK."
  # A copy with a short name: apksigner is a .bat file on Windows, and a build can write a new file meanwhile.
  WORK_DIR=""
  trap '[[ -z "$WORK_DIR" ]] || rm -rf "${WORK_DIR:?}"' EXIT
  WORK_DIR="$(mktemp -d)" && WORK_DIR="$(cd "$WORK_DIR" && pwd)" && cp -- "$apk" "$WORK_DIR/app.apk" && cd "$WORK_DIR" ||
    die "There is no temporary folder, or no space in it."
  APK_PATH=app.apk
  names="$(zip_names app.apk 2>/dev/null)" && grep -qxF AndroidManifest.xml <<<"$names" ||
    die "This file is not an APK, or a part of it is missing."
  default_sdk "$release/../../apps/health_campaign_field_worker_app"
  tools="$(find_build_tools)" && AAPT2="$(tool_path "$tools" aapt2)" && APKSIGNER="$(tool_path "$tools" apksigner)" || exit 1
  "$APKSIGNER" --version >/dev/null 2>&1 ||
    die "$(no_java)."
  read_apk
  [[ "$APK_PACKAGE" =~ ^[A-Za-z0-9_.]+$ ]] || die "Unexpected package name in the APK."
  # The app takes an empty path as it is, but the empty line below means "not set".
  [[ -n "$APK_MDMS_PATH" ]] || ! grep -qE '^[[:space:]]*(export[[:space:]]+)?MDMS_API_PATH[[:space:]]*=' apk.env ||
    die "MDMS_API_PATH has no value in the APK's .env. Give it one, or take the line out."
  # Another program reads these lines, so a value must not end one of them.
  # Bash cannot hold a zero byte, and for a file with one, some versions of grep print a message as the line.
  [[ "$APK_BASE_URL$APK_TENANT_ID$APK_MDMS_PATH" != *[[:cntrl:]]* && "$(tr -d '\0' <apk.env | wc -c)" -eq "$(wc -c <apk.env)" ]] ||
    die "A server value in the APK's .env has a control character."
  for key in BASE_URL TENANT_ID MDMS_API_PATH; do
    clear_line "$key" apk.env ||
      die "$key in the APK's .env is not clear. Write it in single quotes, with no remark behind it."
  done
  sha="$( (sha256sum app.apk || shasum -a 256 app.apk) 2>/dev/null | cut -d ' ' -f 1)"
  size="$(wc -c <app.apk | tr -d ' ')"
  [[ "$sha" =~ ^[0-9a-f]{64}$ && "$size" =~ ^[0-9]+$ ]] || die "Could not compute the checksum of the APK."
  printf '%s\n' "PACKAGE=$APK_PACKAGE" "VERSION=$APK_VERSION" "VERSION_CODE=$APK_VERSION_CODE" "CERT_SHA256=$APK_CERT" \
    "BASE_URL=$APK_BASE_URL" "TENANT_ID=$APK_TENANT_ID" "MDMS_API_PATH=$APK_MDMS_PATH" "SHA256=$sha" "SIZE=$size"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -uo pipefail
  export LC_ALL=C
  exec </dev/null # apksigner.bat asks a question after Ctrl-C, and the caller still needs its keyboard
  print_apk "$@"
fi
