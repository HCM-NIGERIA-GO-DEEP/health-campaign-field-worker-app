#!/usr/bin/env bash
# Builds the release APK and publishes it, with a manifest.json, as a GitHub
# Release that phones read for in-app updates.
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
# build-tools (aapt2, apksigner), curl, unzip, sha256sum.
#   FLUTTER=...        flutter to build with (default: fvm 3.22.2, else PATH)
#   BUILD_TOOLS=...    build-tools folder (default: newest under ANDROID_HOME)
#   FIRST_RELEASE=yes  the repo has no release yet, or its live manifest
#                      predates the identity fields
#   SKIP_BUILD=yes     publish the APK already built (tests, re-runs)
set -euo pipefail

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

  certs=$("$APKSIGNER" verify --print-certs "$APK_PATH") || die "apksigner: the APK signature is not valid."
  [[ $(grep -c 'certificate SHA-256 digest' <<<"$certs") -eq 1 ]] || die "Expected exactly one signer."
  APK_CERT=$(grep -m1 'certificate SHA-256 digest' <<<"$certs" | sed -E 's/.*digest: *//; s/[: ]//g' | tr '[:upper:]' '[:lower:]')
  [[ "$APK_CERT" =~ ^[0-9a-f]{64}$ ]] || die "Could not read the signing certificate digest."

  env_file="$WORK_DIR/apk.env"
  unzip -p "$APK_PATH" assets/flutter_assets/.env >"$env_file" 2>/dev/null || die "The APK has no bundled .env."
  APK_REPO=$(env_value UPDATE_RELEASE_REPO "$env_file")
  APK_BASE_URL=$(env_value BASE_URL "$env_file")
  APK_TENANT_ID=$(env_value TENANT_ID "$env_file")
  [[ "$APK_REPO" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ && "${APK_REPO#*/}" != "." && "${APK_REPO#*/}" != ".." ]] ||
    die "UPDATE_RELEASE_REPO in the APK's .env is '$APK_REPO', not owner/repo. Set it in .env and build again."
  [[ -n "$APK_BASE_URL" ]] || die "BASE_URL is empty in the APK's .env."
  [[ -n "$APK_TENANT_ID" ]] || die "TENANT_ID is empty in the APK's .env."
}

github() { # METHOD URL [curl args...] -> body in $WORK_DIR/response, prints HTTP code
  local method="$1" url="$2"
  shift 2
  local code
  # On a failed connection curl still prints its own "000".
  code=$(curl -sS -o "$WORK_DIR/response" -w '%{http_code}' -X "$method" \
    -H "Authorization: Bearer $GITHUB_TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$@" "$url") || true
  printf '%s' "${code:-000}"
}

# Compares the new APK with the release live now. Stops on a lower or equal
# version, or another server, tenant, package or key.
check_against_live() {
  local live="$WORK_DIR/live.json" code
  code=$(curl -sSL -o "$live" -w '%{http_code}' "https://github.com/$APK_REPO/releases/latest/download/manifest.json") || true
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
  cat >"$MANIFEST_PATH" <<EOF
{
  "version": "$APK_VERSION",
  "versionCode": $APK_VERSION_CODE,
  "downloadUrl": "https://github.com/$APK_REPO/releases/download/$TAG/$ASSET_NAME",
  "sha256": "$APK_SHA256",
  "size": $APK_SIZE,
  "releaseNotes": "- In-app updates: download and install new versions from the home screen\n- The update card now appears only when a new version is available\n- Added Check for updates to the side menu\n- Update checks run automatically during background sync\n- Long release notes can be expanded with Show more",
  "mandatory": false,
  "baseUrl": "$APK_BASE_URL",
  "tenantId": "$APK_TENANT_ID",
  "packageName": "$APK_PACKAGE",
  "publishedCertSha256": "$APK_CERT"
}
EOF
}

confirm() {
  cat <<EOF

  Repo        $APK_REPO
  Release     $TAG  (versionCode $APK_VERSION_CODE)
  Server      $APK_BASE_URL
  Tenant      $APK_TENANT_ID
  Package     $APK_PACKAGE
  Signing key $APK_CERT
  APK         $ASSET_NAME  ($APK_SIZE bytes, sha256 $APK_SHA256)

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
PUBLISHED=no
PUBLISH_SENT=no

# On any exit before the release is public, delete the draft, but only
# while GitHub still shows it as a draft and the publish request was never
# sent (it may still land after this check).
cleanup() {
  [[ -n "$RELEASE_ID" && "$PUBLISHED" != yes ]] || return 0
  local release="https://github.com/$APK_REPO/releases"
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
  else
    echo "==> Release $TAG is not a draft (HTTP $code): check it at $release." >&2
  fi
}

upload() {
  local file="$1" name="$2" type="$3" code
  echo "==> Uploading $name"
  code=$(github POST "$UPLOADS/repos/$APK_REPO/releases/$RELEASE_ID/assets?name=$name" \
    -H "Content-Type: $type" --data-binary @"$file")
  [[ "$code" == 201 ]] || die "Upload of $name failed (HTTP $code): $(head -c 300 "$WORK_DIR/response")"
}

publish() {
  local code
  echo "==> Creating draft release $TAG"
  code=$(github POST "$API/repos/$APK_REPO/releases" \
    -d "{\"tag_name\":\"$TAG\",\"name\":\"$TAG\",\"body\":\"$APK_VERSION (versionCode $APK_VERSION_CODE)\",\"draft\":true,\"prerelease\":false}")
  [[ "$code" == 201 ]] || die "Could not create the draft (HTTP $code): $(head -c 300 "$WORK_DIR/response")"
  # The release's own "id" comes before the author's; compact JSON can put
  # every id on one line, so take the first match only.
  local ids first
  ids=$(grep -oE '"id"[[:space:]]*:[[:space:]]*[0-9]+' "$WORK_DIR/response" || true)
  first="${ids%%$'\n'*}"
  RELEASE_ID="${first##*[!0-9]}"
  [[ "$RELEASE_ID" =~ ^[0-9]+$ ]] || die "No release id in GitHub's answer: $(head -c 300 "$WORK_DIR/response")"

  # The APK first: a manifest must never point at a missing file.
  upload "$APK_PATH" "$ASSET_NAME" "application/vnd.android.package-archive"
  upload "$MANIFEST_PATH" "manifest.json" "application/json"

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
    if curl -sSL -o "$live" "https://github.com/$APK_REPO/releases/latest/download/manifest.json" &&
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

  [[ -f "$script_dir/secrets.env" ]] || die "Missing tools/secrets.env: create it with a GITHUB_TOKEN=... line."
  GITHUB_TOKEN=$(env_value GITHUB_TOKEN "$script_dir/secrets.env")
  [[ -n "$GITHUB_TOKEN" ]] || die "GITHUB_TOKEN is not set in tools/secrets.env."

  WORK_DIR=$(mktemp -d)
  MANIFEST_PATH="$WORK_DIR/manifest.json"
  trap 'cleanup; rm -rf "$WORK_DIR"' EXIT

  local build_tools
  build_tools=$(find_build_tools)
  AAPT2=$(tool_path "$build_tools" aapt2)
  APKSIGNER=$(tool_path "$build_tools" apksigner)

  if [[ "${SKIP_BUILD:-}" != yes ]]; then
    local flutter="${FLUTTER:-}"
    if [[ -z "$flutter" ]]; then
      flutter="$HOME/fvm/versions/3.22.2/bin/flutter"
      [[ -x "$flutter" ]] || flutter=flutter
    fi
    echo "==> Building with $flutter"
    "$flutter" build apk --release
  fi
  [[ -f "$APK_PATH" ]] || die "No APK at $APK_PATH."

  read_apk_identity
  TAG="v$APK_VERSION"
  ASSET_NAME="app-v$APK_VERSION-release.apk"
  APK_SHA256=$(sha256sum "$APK_PATH" | cut -d' ' -f1)
  APK_SIZE=$(wc -c <"$APK_PATH" | tr -d ' ')

  check_against_live
  check_tag_free
  write_manifest
  confirm
  publish
  echo "==> Done: https://github.com/$APK_REPO/releases/tag/$TAG"
  check_live_after
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
