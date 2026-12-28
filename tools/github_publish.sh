#!/usr/bin/env bash
# Publishes the release APK, with a manifest.json, as a GitHub Release that
# phones read for in-app updates. It does not build: it takes the APK of the
# last release build, and only if tools/release/check_apk.sh passed that file.
# See "Release" in docs/release/SETUP.md.
#
# The APK decides everything: the release repo (UPDATE_RELEASE_REPO), server
# (BASE_URL) and tenant (TENANT_ID) come from its bundled .env; the package
# name, version and signing certificate come from the APK itself. Before
# anything is uploaded, these must match the release that is live now, and
# you must type the repo name to confirm.
#
# Publishing order: a draft release, then the APK, then the manifest, then
# the draft is made public. Any failure deletes the draft, so phones never
# see a half-published release.
#
# Needs: tools/secrets.env (gitignored) with GITHUB_TOKEN=..., Android SDK
# build-tools (aapt2, apksigner), curl, unzip, sha256sum or shasum.
#   BUILD_TOOLS=...    build-tools folder (default: newest under ANDROID_HOME)
#   FIRST_RELEASE=yes  the repo has no release yet, or its live manifest
#                      predates the identity fields
#   SKIP_BUILD=...     of older versions: it has no effect now
#   REQUIRED=yes|no|clear  answers "is this release required for every
#                      older build" without the prompt. yes: required below
#                      this APK's version code. no (default): an earlier
#                      requirement is kept. clear: removes it.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/release/read_zip.sh"

APK_PATH="build/app/outputs/flutter-apk/app-release.apk"
API="https://api.github.com"
UPLOADS="https://uploads.github.com"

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

# String value of KEY in our own manifest.json (one "key": value per line).
json_string() {
  grep -m1 -oE "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$2" | sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/' || true
}

json_number() {
  grep -m1 -oE "\"$1\"[[:space:]]*:[[:space:]]*[0-9]+" "$2" | grep -oE '[0-9]+$' || true
}

# The value of KEY as it is written: the text after the colon, up to the
# comma, the closing brace or the end of the line. For a number a hand edit
# can have changed: json_number reads 110.5 as 110, and the phone reads it
# as "not set" (as it does "110", 1e2, and a number too large for 64 bits).
# The caller checks the text.
json_raw() {
  grep -m1 -oE "\"$1\"[[:space:]]*:[^,}]*" "$2" | sed -E 's/^[^:]*:[[:space:]]*//; s/[[:space:]]+$//' || true
}

# Same comparison the phone makes: trimmed, no trailing '/', any case.
normalized() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  while [[ "$v" == */ ]]; do v="${v%/}"; done
  printf '%s' "$v" | tr '[:upper:]' '[:lower:]'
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

apk_sha256() { { sha256sum <"$APK_PATH" 2>/dev/null || shasum -a 256 <"$APK_PATH"; } | cut -d' ' -f1; }

# Stops unless check_apk.sh passed this file. Its report is next to the APK, and
# stays there when somebody builds again. Sets APK_SHA256 and CHECKED_AS.
require_checked_apk() {
  local report="$APK_PATH.report.md" first=""
  local see="See 'Release' in docs/release/SETUP.md. Nothing was published."
  local run="Run: bash tools/release/check_apk.sh <state> <name>+<number>. $see"
  [[ -f "$APK_PATH" ]] || die "There is no APK at $APK_PATH. Build one and check it. $see"
  [[ -f "$report" ]] || die "Nobody checked this APK. $run"
  read -r first <"$report" || true
  [[ "$first" == '**Passed.** '* ]] || die "The check of this APK did not pass. Look at the report next to it. $run"
  CHECKED_AS="${first#'**Passed.** '}, $(sed -nE 's/^- Checked: ([0-9: -]+),.*/\1/p' "$report")"
  APK_SHA256=$(apk_sha256)
  grep -qxF -- "- SHA-256: \`$APK_SHA256\`" "$report" || die "This APK is not the one that was checked. $run"
}

# check_apk.sh says this too.
NO_JAVA="apksigner does not start. It needs Java: set JAVA_HOME to your JDK folder (flutter doctor -v shows it)"

# Sets APK_PACKAGE, APK_VERSION, APK_VERSION_CODE, APK_CERT, APK_REPO,
# APK_BASE_URL, APK_TENANT_ID from the built APK.
read_apk_identity() {
  local badging certs env_file
  # Whole output first: grep -m1 in a pipe would cut aapt2 off (SIGPIPE).
  badging=$("$AAPT2" dump badging "$APK_PATH") || die "aapt2 could not read $APK_PATH."
  badging=$(grep -m1 '^package:' <<<"$badging") || die "aapt2 printed no package line."
  APK_PACKAGE=$(sed -E "s/.* name='([^']*)'.*/\1/" <<<"$badging")
  APK_VERSION_CODE=$(sed -E "s/.* versionCode='([^']*)'.*/\1/" <<<"$badging")
  APK_VERSION=$(sed -E "s/.* versionName='([^']*)'.*/\1/" <<<"$badging")
  [[ "$APK_VERSION_CODE" =~ ^[0-9]+$ ]] || die "No numeric versionCode in the APK."
  # Goes into the tag, the asset name and a regex: letters, digits, '.', '-'.
  [[ "$APK_VERSION" =~ ^[0-9A-Za-z.-]+$ ]] || die "Unexpected versionName '$APK_VERSION'."

  if ! certs=$("$APKSIGNER" verify --print-certs "$APK_PATH"); then
    "$APKSIGNER" --version >/dev/null 2>&1 || die "$NO_JAVA"
    die "apksigner: the APK signature is not valid."
  fi
  [[ $(grep -c 'certificate SHA-256 digest' <<<"$certs") -eq 1 ]] || die "Expected exactly one signer."
  APK_CERT=$(grep -m1 'certificate SHA-256 digest' <<<"$certs" | sed -E 's/.*digest: *//; s/[: ]//g' | tr '[:upper:]' '[:lower:]')
  [[ "$APK_CERT" =~ ^[0-9a-f]{64}$ ]] || die "Could not read the signing certificate digest."

  env_file="$WORK_DIR/apk.env"
  zip_file "$APK_PATH" assets/flutter_assets/.env >"$env_file" 2>/dev/null || die "The APK has no bundled .env."
  APK_REPO=$(env_value UPDATE_RELEASE_REPO "$env_file")
  APK_BASE_URL=$(env_value BASE_URL "$env_file")
  APK_TENANT_ID=$(env_value TENANT_ID "$env_file")
  [[ "$APK_REPO" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ && "${APK_REPO#*/}" != "." && "${APK_REPO#*/}" != ".." ]] ||
    die "UPDATE_RELEASE_REPO in the APK's .env is '$APK_REPO', not owner/repo. Set it in .env and build again."
  [[ -n "$APK_BASE_URL" ]] || die "BASE_URL is empty in the APK's .env."
  [[ -n "$APK_TENANT_ID" ]] || die "TENANT_ID is empty in the APK's .env."
}

# No request waits without an end: 30 seconds to connect, 2 minutes in which
# nothing moves. A slow upload goes on as long as something moves.
LIMITS=(--connect-timeout 30 --speed-limit 1 --speed-time "${GITHUB_WAIT_SECONDS:-120}")

github() { # METHOD URL [curl args...] -> body in $WORK_DIR/response, prints HTTP code
  local method="$1" url="$2"
  shift 2
  local code
  # On a failed connection curl still prints its own "000". The token is no
  # argument, because other programs can read the arguments of a program.
  code=$(curl "${LIMITS[@]}" -sS -o "$WORK_DIR/response" -w '%{http_code}' -X "$method" \
    -H @- \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$@" "$url" <<<"Authorization: Bearer $GITHUB_TOKEN") || true
  printf '%s' "${code:-000}"
}

# Compares the new APK with the release live now. Stops on a lower or equal
# version, or another server, tenant, package or key.
check_against_live() {
  local live="$WORK_DIR/live.json" code
  code=$(curl "${LIMITS[@]}" -sSL -o "$live" -w '%{http_code}' "https://github.com/$APK_REPO/releases/latest/download/manifest.json") || true
  code="${code:-000}"
  case "$code" in
    200) ;;
    404)
      [[ "${FIRST_RELEASE:-}" == yes ]] || die "$APK_REPO has no live manifest. If this is its first release, run again with FIRST_RELEASE=yes."
      echo "==> No live release; publishing the first one (FIRST_RELEASE=yes)."
      return
      ;;
    *) die "Could not read the live manifest (HTTP $code). Nothing was published." ;;
  esac

  # As written, not as a number: ask_required checks it before it is carried.
  LIVE_REQUIRED_BELOW=$(json_raw requiredBelowVersionCode "$live")
  # Read only to warn when this release drops a live lock; never kept.
  LIVE_LOCK_HOME=$(json_raw lockHome "$live")
  LIVE_VERSION=$(json_string version "$live")
  LIVE_VERSION_CODE=$(json_number versionCode "$live")
  LIVE_SIZE=$(json_number size "$live")

  local live_code
  live_code=$(json_number versionCode "$live")
  [[ -n "$live_code" ]] || die "The live manifest has no versionCode."
  ((APK_VERSION_CODE > live_code)) || die "versionCode $APK_VERSION_CODE is not greater than the live $live_code."

  local live_package live_cert live_base live_tenant
  live_package=$(json_string packageName "$live")
  live_cert=$(json_string publishedCertSha256 "$live")
  live_base=$(json_string baseUrl "$live")
  live_tenant=$(json_string tenantId "$live")
  if [[ -z "$live_package$live_cert$live_base$live_tenant" ]]; then
    [[ "${FIRST_RELEASE:-}" == yes ]] || die "The live manifest has no identity fields (made by an older script). Check the values below by hand and run again with FIRST_RELEASE=yes."
    echo "==> Live manifest has no identity fields; trusting FIRST_RELEASE=yes."
    return
  fi
  [[ "$live_package" == "$APK_PACKAGE" ]] || die "Package '$APK_PACKAGE' is not the live '$live_package'."
  [[ "$live_cert" == "$APK_CERT" ]] || die "The APK is signed with another key than the live release."
  [[ "$(normalized "$live_base")" == "$(normalized "$APK_BASE_URL")" ]] || die "BASE_URL '$APK_BASE_URL' is not the live '$live_base'."
  [[ "$(normalized "$live_tenant")" == "$(normalized "$APK_TENANT_ID")" ]] || die "TENANT_ID '$APK_TENANT_ID' is not the live '$live_tenant'."
}

# Prints the tag of GitHub's latest release. Nothing: the repo has none yet.
newest_tag() {
  local code tag
  code=$(github GET "$API/repos/$APK_REPO/releases/latest")
  case "$code" in
    200)
      tag=$(json_string tag_name "$WORK_DIR/response")
      [[ -n "$tag" ]] || die "GitHub's latest release has no readable tag. Nothing was published."
      echo "$tag" ;;
    404) ;;
    *) die "Could not read GitHub's latest release (HTTP $code). Nothing was published." ;;
  esac
}

# GitHub can serve the old /latest manifest for a while after a publish. A
# release published in that time would read the older manifest and drop a
# requirement, so stop unless the live manifest is GitHub's latest release.
check_live_is_newest() {
  NEWEST_TAG=$(newest_tag)
  [[ -z "$LIVE_VERSION" || "$NEWEST_TAG" == "v$LIVE_VERSION" ]] ||
    die "The download address serves v$LIVE_VERSION but GitHub's latest release is ${NEWEST_TAG:-unknown}. Wait a minute and run again."
}

# Prints yes, no or clear for an answer to "is this release required".
required_choice() {
  case "$1" in
    y | Y | yes) echo yes ;;
    "" | n | N | no) echo no ;;
    clear) echo clear ;;
    *) die "REQUIRED must be yes, no or clear, not '$1'. Nothing was published." ;;
  esac
}

# Sets REQUIRED_BELOW: builds below it must take this update. The publisher
# never types a number, and an empty answer keeps an earlier requirement.
ask_required() {
  local answer="" choice
  if [[ -n "${REQUIRED:-}" ]]; then
    answer="$REQUIRED"
  elif [[ -t 0 ]]; then
    read -r -p "Is this release required for every older build? [y/N] " answer || answer=""
  fi
  # Not "local choice=$(...)": that would hide the stop.
  choice=$(required_choice "$answer")
  case "$choice" in
    yes) REQUIRED_BELOW="$APK_VERSION_CODE" ;;
    no)
      # Only a number this script could have written is carried forward.
      # At most 10 digits: a longer one is above every build number, and
      # bash's 64-bit arithmetic would wrap it and let it pass (2^63 did).
      if [[ -n "$LIVE_REQUIRED_BELOW" ]]; then
        [[ "$LIVE_REQUIRED_BELOW" =~ ^[1-9][0-9]{0,9}$ ]] && ((LIVE_REQUIRED_BELOW <= APK_VERSION_CODE)) ||
          die "The live release requires builds below '$LIVE_REQUIRED_BELOW', which is not a build number up to this release's ($APK_VERSION_CODE). Run again with REQUIRED=yes or REQUIRED=clear. Nothing was published."
      fi
      REQUIRED_BELOW="$LIVE_REQUIRED_BELOW"
      ;;
    clear) REQUIRED_BELOW="" ;;
  esac
}

# Stops unless FILE's requiredBelowVersionCode is EXPECTED (empty: no key).
check_required_written() {
  local written
  written=$(json_raw requiredBelowVersionCode "$1")
  [[ "$written" == "$2" ]] ||
    die "The manifest says required below '${written:-nothing}', not '${2:-nothing}'. Nothing was published."
}

# Prints yes or no for an answer to "lock Home on older builds".
lock_choice() {
  case "$1" in
    y | Y | yes) echo yes ;;
    "" | n | N | no) echo no ;;
    *) die "LOCK_HOME must be yes or no, not '$1'. Nothing was published." ;;
  esac
}

# Sets LOCK_HOME_CHOICE: whether this release locks Home on the builds
# below REQUIRED_BELOW until they update. Each release decides again: a
# live lock is never carried. With no terminal and no LOCK_HOME the lock
# is off, but a live lock stops the script, so no unattended run drops it.
ask_lock() {
  local answer=""
  if [[ -z "$REQUIRED_BELOW" ]]; then
    [[ "${LOCK_HOME:-}" != y && "${LOCK_HOME:-}" != Y && "${LOCK_HOME:-}" != yes ]] ||
      die "A release can lock Home only when it is required. Nothing was published."
    LOCK_HOME_CHOICE=no
    return
  fi
  if [[ -n "${LOCK_HOME:-}" ]]; then
    answer="$LOCK_HOME"
  elif [[ -t 0 ]]; then
    read -r -p "Lock Home on older builds until they update? [y/N] " answer || answer=""
  elif [[ "$LIVE_LOCK_HOME" == true ]]; then
    die "The live release locks Home. Set LOCK_HOME=yes or LOCK_HOME=no. Nothing was published."
  fi
  # Not "local x=$(...)": that would hide the stop.
  LOCK_HOME_CHOICE=$(lock_choice "$answer")
}

# Stops unless FILE's lockHome is EXPECTED (true, or empty: no key).
check_lock_written() {
  local written
  written=$(json_raw lockHome "$1")
  [[ "$written" == "$2" ]] ||
    die "The manifest says lockHome '${written:-nothing}', not '${2:-nothing}'. Nothing was published."
}

# Stops if tag v<version> exists, or any release (drafts too) uses it.
check_tag_free() {
  local code
  code=$(github GET "$API/repos/$APK_REPO/git/ref/tags/$TAG")
  case "$code" in
    404) ;;
    200) die "Tag $TAG already exists in $APK_REPO. Raise the version name, or delete the tag if no release uses it." ;;
    *) die "Could not check tag $TAG (HTTP $code). Is the token allowed on $APK_REPO?" ;;
  esac
  code=$(github GET "$API/repos/$APK_REPO/releases?per_page=100")
  [[ "$code" == 200 ]] || die "Could not list releases (HTTP $code)."
  if grep -qE "\"tag_name\"[[:space:]]*:[[:space:]]*\"$TAG\"" "$WORK_DIR/response"; then
    die "A release (maybe a draft) already uses $TAG. Delete it on GitHub first."
  fi
}

write_manifest() {
  # Builds in the field read only "mandatory" (a tag on their card).
  local mandatory=false required_line="" lock_line=""
  if [[ -n "$REQUIRED_BELOW" ]]; then
    mandatory=true
    required_line=$'\n'"  \"requiredBelowVersionCode\": $REQUIRED_BELOW,"
  fi
  if [[ "$LOCK_HOME_CHOICE" == yes ]]; then
    lock_line=$'\n'"  \"lockHome\": true,"
  fi
  cat >"$MANIFEST_PATH" <<EOF
{
  "version": "$APK_VERSION",
  "versionCode": $APK_VERSION_CODE,
  "downloadUrl": "https://github.com/$APK_REPO/releases/download/$TAG/$ASSET_NAME",
  "sha256": "$APK_SHA256",
  "size": $APK_SIZE,
  "releaseNotes": "- In-app updates: download and install new versions from the home screen\n- The update card now appears only when a new version is available\n- Added Check for updates to the side menu\n- Update checks run automatically during background sync\n- Long release notes can be expanded with Show more",
  "mandatory": $mandatory,$required_line$lock_line
  "baseUrl": "$APK_BASE_URL",
  "tenantId": "$APK_TENANT_ID",
  "packageName": "$APK_PACKAGE",
  "publishedCertSha256": "$APK_CERT"
}
EOF
}

size_change() { # a new library or picture can make the download much bigger
  local percent
  [[ "$LIVE_SIZE" =~ ^[1-9][0-9]{0,11}$ ]] || return 0
  percent=$(((APK_SIZE - LIVE_SIZE) * 100 / LIVE_SIZE))
  if ((percent > 0)); then
    printf ', %s%% bigger than the live one' "$percent"
  elif ((percent < 0)); then
    printf ', %s%% smaller than the live one' "${percent#-}"
  fi
}

confirm() {
  local live_now=none required=no lock=no
  if [[ "$LOCK_HOME_CHOICE" == yes ]]; then
    lock="yes (builds below $REQUIRED_BELOW cannot start work from Home until they update)"
  elif [[ "$LIVE_LOCK_HOME" == true ]]; then
    lock="no (the live release's lock is removed)"
  fi
  [[ -n "$LIVE_VERSION" ]] && live_now="v$LIVE_VERSION (versionCode $LIVE_VERSION_CODE)"
  if [[ -n "$REQUIRED_BELOW" ]]; then
    required="for builds below $REQUIRED_BELOW"
  elif [[ -n "$LIVE_REQUIRED_BELOW" ]]; then
    required="no (requirement below $LIVE_REQUIRED_BELOW removed)"
  fi
  cat <<EOF

  Repo        $APK_REPO
  Release     $TAG  (versionCode $APK_VERSION_CODE)
  Server      $APK_BASE_URL
  Tenant      $APK_TENANT_ID
  Package     $APK_PACKAGE
  Signing key $APK_CERT
  APK         $ASSET_NAME  ($APK_SIZE bytes$(size_change), sha256 $APK_SHA256)
  Checked     $CHECKED_AS
  Live now    $live_now
  Newest release  ${NEWEST_TAG:-none}
  Required    $required
  Lock Home   $lock

Phones reading $APK_REPO will be offered this build.
EOF
  local typed=""
  if [[ -t 0 ]]; then
    read -r -p "Type the repo name to publish: " typed
  else
    typed="${CONFIRM_REPO:-}"
  fi
  [[ "$typed" == "$APK_REPO" ]] || die "Not confirmed. Nothing was published."
}

RELEASE_ID=""
# The live manifest's values, GitHub's latest release, and the number this
# release is required below (empty: not required).
LIVE_REQUIRED_BELOW=""
LIVE_VERSION=""
LIVE_VERSION_CODE=""
LIVE_SIZE=""
NEWEST_TAG=""
REQUIRED_BELOW=""
# The live manifest's lockHome as written, and this release's yes or no.
LIVE_LOCK_HOME=""
LOCK_HOME_CHOICE=""
PUBLISHED=no
PUBLISH_SENT=no
# yes: GitHub can have a draft, but its answer with the id is not here.
DRAFT_UNKNOWN=no

# On any exit before the release is public, delete the draft, but only
# while GitHub still shows it as a draft and the publish request was never
# sent (it may still land after this check).
cleanup() {
  local release="https://github.com/$APK_REPO/releases"
  if [[ "$DRAFT_UNKNOWN" == yes ]]; then
    echo "==> GitHub may have a draft of $TAG. Look at $release and delete it. Phones do not see a draft." >&2
  fi
  [[ -n "$RELEASE_ID" && "$PUBLISHED" != yes ]] || return 0
  if [[ "$PUBLISH_SENT" == yes ]]; then
    echo "==> The publish answer was lost: open $release and delete release $TAG if it is a draft, or check it if it is public." >&2
    return 0
  fi
  local code
  code=$(github GET "$API/repos/$APK_REPO/releases/$RELEASE_ID")
  if [[ "$code" == 200 ]] && grep -qE '"draft"[[:space:]]*:[[:space:]]*true' "$WORK_DIR/response"; then
    code=$(github DELETE "$API/repos/$APK_REPO/releases/$RELEASE_ID")
    if [[ "$code" == 204 ]]; then
      echo "==> Deleted draft release $TAG." >&2
    else
      echo "==> Could not delete draft $TAG (HTTP $code): delete it at $release." >&2
    fi
  elif [[ "$code" == 200 ]]; then
    echo "==> Release $TAG is not a draft: check it at $release." >&2
  else
    echo "==> Could not ask GitHub about the draft $TAG (HTTP $code): delete it at $release. Phones do not see a draft." >&2
  fi
}

upload() {
  local file="$1" name="$2" type="$3" code
  echo "==> Uploading $name"
  code=$(github POST "$UPLOADS/repos/$APK_REPO/releases/$RELEASE_ID/assets?name=$name" \
    -H "Content-Type: $type" --data-binary @"$file")
  [[ "$code" == 201 ]] || die "Upload of $name failed (HTTP $code): $(head -c 300 "$WORK_DIR/response")"
}

# The text of the release: the version, and what the APK was made from. As a
# JSON text, so without the signs that would end it.
release_text() {
  local line
  printf '%s\\n' "$APK_VERSION (versionCode $APK_VERSION_CODE)"
  while IFS= read -r line; do
    line="${line//[\"\\[:cntrl:]]/}" line="${line%. Your folder is at another commit}"
    printf '%s\\n' "- ${line#- PASS }"
  done < <(grep -E '^- PASS `(COMMIT|CONFIG|SOURCE)`: ' "$APK_PATH.report.md")
}

publish() {
  local code text
  echo "==> Creating draft release $TAG"
  text=$(release_text)
  DRAFT_UNKNOWN=yes
  code=$(github POST "$API/repos/$APK_REPO/releases" \
    -d "{\"tag_name\":\"$TAG\",\"name\":\"$TAG\",\"body\":\"$text\",\"draft\":true,\"prerelease\":false}")
  [[ "$code" != 4?? ]] || DRAFT_UNKNOWN=no # GitHub refused it
  [[ "$code" == 201 ]] || die "Could not create the draft (HTTP $code): $(head -c 300 "$WORK_DIR/response")"
  # The release's own "id" comes before the author's; compact JSON can put
  # every id on one line, so take the first match only.
  local ids first
  ids=$(grep -oE '"id"[[:space:]]*:[[:space:]]*[0-9]+' "$WORK_DIR/response" || true)
  first="${ids%%$'\n'*}"
  RELEASE_ID="${first##*[!0-9]}"
  [[ "$RELEASE_ID" =~ ^[0-9]+$ ]] || die "No release id in GitHub's answer: $(head -c 300 "$WORK_DIR/response")"
  DRAFT_UNKNOWN=no

  # A build can replace the file while you answer the questions.
  [[ "$(apk_sha256)" == "$APK_SHA256" ]] || die "The APK changed after the check. Check it again. Nothing was published."
  # The APK first: a manifest must never point at a missing file.
  upload "$APK_PATH" "$ASSET_NAME" "application/vnd.android.package-archive"
  upload "$MANIFEST_PATH" "manifest.json" "application/json"

  # Somebody else can publish while you answer the questions. Their release can
  # be newer than this one, or required, and this one would replace it.
  local newest
  newest=$(newest_tag)
  [[ "$newest" == "$NEWEST_TAG" ]] ||
    die "${newest:-Another release} was published in the meantime. Nothing was published here. Look at it, and run this again."

  echo "==> Publishing $TAG"
  # From here a lost answer may hide a release that did go public: cleanup
  # must not delete it.
  PUBLISH_SENT=yes
  code=$(github PATCH "$API/repos/$APK_REPO/releases/$RELEASE_ID" -d '{"draft":false,"make_latest":"true"}')
  [[ "$code" == 200 ]] || die "Could not publish the draft (HTTP $code): $(head -c 300 "$WORK_DIR/response")"
  PUBLISHED=yes
}

# GitHub can serve the old /latest manifest for a while; say what phones see.
check_live_after() {
  local try live="$WORK_DIR/after.json"
  for try in 1 2 3 4 5 6; do
    if curl "${LIMITS[@]}" -sSL -o "$live" "https://github.com/$APK_REPO/releases/latest/download/manifest.json" &&
      [[ "$(json_string sha256 "$live")" == "$APK_SHA256" ]]; then
      echo "==> Live: phones now get $TAG."
      return
    fi
    sleep "${LIVE_POLL_SECONDS:-10}"
  done
  echo "WARNING: /latest still serves another manifest. Check https://github.com/$APK_REPO/releases before telling anyone." >&2
}

main() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  cd "$script_dir/../apps/health_campaign_field_worker_app"
  require_checked_apk

  [[ -f "$script_dir/secrets.env" ]] || die "Missing tools/secrets.env: create it with a GITHUB_TOKEN=... line."
  GITHUB_TOKEN=$(env_value GITHUB_TOKEN "$script_dir/secrets.env")
  [[ -n "$GITHUB_TOKEN" ]] || die "GITHUB_TOKEN is not set in tools/secrets.env."

  # A mistyped REQUIRED stops here, before any request.
  required_choice "${REQUIRED:-}" >/dev/null
  lock_choice "${LOCK_HOME:-}" >/dev/null
  can_read_zip || die "Nothing here can read a zip file. Install unzip."

  WORK_DIR=$(mktemp -d)
  MANIFEST_PATH="$WORK_DIR/manifest.json"
  trap 'cleanup; rm -rf "$WORK_DIR"' EXIT

  local build_tools
  build_tools=$(find_build_tools)
  AAPT2=$(tool_path "$build_tools" aapt2)
  APKSIGNER=$(tool_path "$build_tools" apksigner)

  read_apk_identity
  TAG="v$APK_VERSION"
  ASSET_NAME="app-v$APK_VERSION-release.apk"
  APK_SIZE=$(wc -c <"$APK_PATH" | tr -d ' ')

  check_against_live
  check_live_is_newest
  check_tag_free
  ask_required
  ask_lock
  write_manifest
  check_required_written "$MANIFEST_PATH" "$REQUIRED_BELOW"
  local lock_written=""
  [[ "$LOCK_HOME_CHOICE" == yes ]] && lock_written=true
  check_lock_written "$MANIFEST_PATH" "$lock_written"
  confirm
  publish
  echo "==> Done: https://github.com/$APK_REPO/releases/tag/$TAG"
  check_live_after
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
