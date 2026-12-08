#!/usr/bin/env bash
# Runs tools/github_publish.sh against fake curl, unzip, aapt2 and apksigner
# and checks every stop and the publish order. Nothing reaches GitHub.
#   bash tools/test/github_publish_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../github_publish.sh"
PASS=0
FAIL=0

CERT=1111111111111111111111111111111111111111111111111111111111111111
OTHER_CERT=2222222222222222222222222222222222222222222222222222222222222222

# Fake tools ---------------------------------------------------------------

make_fakes() {
  mkdir -p "$T/bin" "$T/build-tools" "$T/uploaded"
  cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" method=GET url="" wfmt="" upload="" data=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) wfmt="$2"; shift 2 ;;
    -X) method="$2"; shift 2 ;;
    --data-binary) upload="${2#@}"; shift 2 ;;
    -d) data="$2"; shift 2 ;;
    -H) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "$method $url $data" >>"$CALLS"
if [[ -n "$upload" ]]; then cp "$upload" "$UPLOADED/${url##*name=}"; fi
while IFS='|' read -r m pat code body; do
  [[ -z "$m" || "$m" == \#* ]] && continue
  if [[ "$m" == "$method" && "$url" == *"$pat"* ]]; then
    if [[ -n "$out" ]]; then
      if [[ "$body" == - ]]; then : >"$out"; else cat "$FIXTURES/$body" >"$out"; fi
    fi
    [[ -n "$wfmt" ]] && printf '%s' "$code"
    [[ "$code" == 000 ]] && exit 7
    exit 0
  fi
done <"$RULES"
echo "fake curl: no rule for $method $url" >&2
exit 7
EOF
  cat >"$T/bin/unzip" <<'EOF'
#!/usr/bin/env bash
[[ -f "$FAKE_ENV" ]] || exit 11
cat "$FAKE_ENV"
EOF
  cat >"$T/build-tools/aapt2" <<'EOF'
#!/usr/bin/env bash
echo "package: name='$FAKE_PACKAGE' versionCode='$FAKE_VERSION_CODE' versionName='${FAKE_VERSION_NAME:-2.2.114}' platformBuildVersionName='14' compileSdkVersion='34'"
echo "sdkVersion:'21'"
EOF
  cat >"$T/build-tools/apksigner" <<'EOF'
#!/usr/bin/env bash
echo "Signer #1 certificate DN: CN=Test"
echo "Signer #1 certificate SHA-256 digest: $FAKE_CERT"
[[ -n "${FAKE_SECOND_SIGNER:-}" ]] && echo "Signer #2 certificate SHA-256 digest: $OTHER"
exit 0
EOF
  chmod +x "$T/bin/"* "$T/build-tools/"*
}

# One test tree per case -----------------------------------------------------

setup_case() {
  T=$(mktemp -d)
  export CALLS="$T/calls" RULES="$T/rules" FIXTURES="$T/fixtures" UPLOADED="$T/uploaded"
  export FAKE_ENV="$T/apk.env" FAKE_PACKAGE=org.egov.app FAKE_VERSION_CODE=115 FAKE_CERT=$CERT OTHER=$OTHER_CERT
  export BUILD_TOOLS="$T/build-tools" SKIP_BUILD=yes CONFIRM_REPO=egov/hcm-releases LIVE_POLL_SECONDS=0
  unset FIRST_RELEASE FAKE_SECOND_SIGNER FAKE_VERSION_NAME
  : >"$CALLS"
  mkdir -p "$T/repo/tools" "$T/repo/apps/health_campaign_field_worker_app/build/app/outputs/flutter-apk" "$FIXTURES"
  cp "$SCRIPT" "$T/repo/tools/github_publish.sh"
  printf 'GITHUB_TOKEN=github_pat_test\r\n' >"$T/repo/tools/secrets.env"
  APK="$T/repo/apps/health_campaign_field_worker_app/build/app/outputs/flutter-apk/app-release.apk"
  printf 'fake apk bytes' >"$APK"
  APK_SHA=$(sha256sum "$APK" | cut -d' ' -f1)
  make_fakes
  # The real .env shape: CRLF, quotes, comments, a trailing '/'.
  printf '# Server\r\nBASE_URL="https://uat.example.org/"\r\n#BASE_URL="https://prod.example.org/"\r\nTENANT_ID="ng"\r\nUPDATE_RELEASE_REPO="egov/hcm-releases" \r\n' >"$FAKE_ENV"
  live_manifest 114 "https://uat.example.org" ng org.egov.app $CERT
  printf '[]' >"$FIXTURES/no-releases.json"
  # GitHub's real shape, compact: the release id first, then the author's.
  printf '{"url":"https://api.github.com/repos/egov/hcm-releases/releases/77","upload_url":"x","id":77,"author":{"login":"bot","id":5},"draft":true}' >"$FIXTURES/created.json"
  printf '{"id": 77, "draft": true}' >"$FIXTURES/draft.json"
  printf '{"id": 77, "draft": false}' >"$FIXTURES/public.json"
  rules_happy
}

live_manifest() { # versionCode baseUrl tenantId package cert
  cat >"$FIXTURES/live.json" <<EOF
{
  "version": "2.2.113",
  "versionCode": $1,
  "sha256": "old",
  "baseUrl": "$2",
  "tenantId": "$3",
  "packageName": "$4",
  "publishedCertSha256": "$5"
}
EOF
}

rules_happy() {
  cat >"$RULES" <<'EOF'
GET|releases/latest/download/manifest.json|200|live.json
GET|git/ref/tags/v2.2.114|404|-
GET|releases?per_page=100|200|no-releases.json
POST|api.github.com/repos/egov/hcm-releases/releases|201|created.json
POST|name=app-v2.2.114-release.apk|201|-
POST|name=manifest.json|201|-
PATCH|releases/77|200|public.json
GET|releases/77|200|draft.json
DELETE|releases/77|204|-
EOF
}

# Puts RULE first, so it wins over the happy-path rule for the same call.
rule_first() {
  { echo "$1"; cat "$RULES"; } >"$RULES.new" && mv "$RULES.new" "$RULES"
}

run() {
  OUTPUT=$(PATH="$T/bin:$PATH" bash "$T/repo/tools/github_publish.sh" 2>&1)
  STATUS=$?
}

# Assertions -----------------------------------------------------------------

check() { # name condition-result
  if [[ "$2" == ok ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $1"
    echo "  status=$STATUS"
    echo "$OUTPUT" | sed 's/^/  | /' | tail -8
    echo "  calls:"
    sed 's/^/    /' "$CALLS"
    [[ -n "${STOP_ON_FIRST_FAIL:-}" ]] && exit 1
  fi
}

called() { grep -qF "$1" "$CALLS"; }
line_of() { grep -nF "$1" "$CALLS" | head -1 | cut -d: -f1; }

expect_stop() { # name message-fragment
  if [[ $STATUS -ne 0 ]] && grep -qF "$2" <<<"$OUTPUT" && ! called "POST" && ! called "PATCH"; then
    check "$1" ok
  else
    check "$1" "no stop with '$2' before any upload"
  fi
}

# Cases ----------------------------------------------------------------------

test_happy_path() {
  setup_case
  run
  local ok=ok
  [[ $STATUS -eq 0 ]] || ok="exit $STATUS"
  local draft apk manifest patch
  draft=$(line_of "POST https://api.github.com/repos/egov/hcm-releases/releases")
  apk=$(line_of "name=app-v2.2.114-release.apk")
  manifest=$(line_of "name=manifest.json")
  patch=$(line_of "PATCH")
  [[ -n "$draft" && -n "$apk" && -n "$manifest" && -n "$patch" ]] || ok="missing call"
  [[ "$ok" == ok ]] && { ((draft < apk && apk < manifest && manifest < patch)) || ok="order draft<apk<manifest<patch broken"; }
  called DELETE && ok="deleted a release on success"
  called '"draft":true' || ok="release not created as a draft"
  called '"make_latest":"true"' || ok="make_latest must be the string \"true\""
  local m="$UPLOADED/manifest.json"
  grep -qF '"downloadUrl": "https://github.com/egov/hcm-releases/releases/download/v2.2.114/app-v2.2.114-release.apk"' "$m" || ok="downloadUrl is not the release's own"
  grep -qF '"versionCode": 115' "$m" || ok="versionCode not from the APK"
  grep -qF '"baseUrl": "https://uat.example.org/"' "$m" || ok="baseUrl not from the APK .env (quotes/CRLF)"
  grep -qF '"tenantId": "ng"' "$m" || ok="tenantId"
  grep -qF "\"publishedCertSha256\": \"$CERT\"" "$m" || ok="cert"
  grep -qF "\"sha256\": \"$APK_SHA\"" "$m" || ok="sha256"
  grep -q 'signingCertSha256' "$m" && ok="phones would require the manifest cert (Android 9 may not read it)"
  check "happy path: draft, APK, manifest, publish; manifest from the APK" "$ok"
}

test_manifest_upload_fails_deletes_draft() {
  setup_case
  rule_first "POST|name=manifest.json|500|-"
  run
  if [[ $STATUS -ne 0 ]] && called "DELETE https://api.github.com/repos/egov/hcm-releases/releases/77" && ! called PATCH; then
    check "manifest upload fails: draft deleted, never published" ok
  else
    check "manifest upload fails: draft deleted, never published" bad
  fi
}

test_apk_upload_fails_deletes_draft_before_manifest() {
  setup_case
  rule_first "POST|name=app-v2.2.114-release.apk|502|-"
  run
  if [[ $STATUS -ne 0 ]] && called DELETE && ! called "name=manifest.json" && ! called PATCH; then
    check "APK upload fails: no manifest upload, draft deleted" ok
  else
    check "APK upload fails: no manifest upload, draft deleted" bad
  fi
}

test_publish_answer_lost_nothing_deleted() {
  # GitHub may still show a draft and then apply the publish: never delete.
  local shown
  for shown in draft.json public.json; do
    setup_case
    rule_first "GET|releases/77|200|$shown"
    rule_first "PATCH|releases/77|000|-"
    run
    if [[ $STATUS -ne 0 ]] && ! called DELETE && grep -qF "publish answer was lost" <<<"$OUTPUT"; then
      check "publish answer lost (GitHub shows $shown): nothing deleted, told to check" ok
    else
      check "publish answer lost (GitHub shows $shown): nothing deleted, told to check" bad
    fi
  done
}

test_draft_delete_fails_is_reported() {
  setup_case
  rule_first "DELETE|releases/77|500|-"
  rule_first "POST|name=manifest.json|500|-"
  run
  if [[ $STATUS -ne 0 ]] && grep -qF "Could not delete draft" <<<"$OUTPUT" && ! grep -qF "Deleted draft" <<<"$OUTPUT"; then
    check "draft delete fails: says so, does not claim it deleted" ok
  else
    check "draft delete fails: says so, does not claim it deleted" bad
  fi
}

test_create_answer_without_id() {
  setup_case
  printf '{"message":"odd"}' >"$FIXTURES/created.json"
  run
  if [[ $STATUS -ne 0 ]] && grep -qF "No release id" <<<"$OUTPUT" && ! called "name="; then
    check "create answer without an id: stops with a message, no upload" ok
  else
    check "create answer without an id: stops with a message, no upload" bad
  fi
}

test_version_name_with_plus() {
  setup_case
  export FAKE_VERSION_NAME=2.2.114+5
  run
  expect_stop "versionName with '+'" "Unexpected versionName"
}

test_build_tools_picks_newest_version_folder() {
  local sdk found
  sdk=$(mktemp -d)
  mkdir -p "$sdk/build-tools/30.0.3" "$sdk/build-tools/34.0.0" "$sdk/build-tools/9.0.0" "$sdk/build-tools/old-copy"
  printf 'x' >"$sdk/build-tools/zzz-prod-1.6.53.apk"
  found=$(
    source "$SCRIPT"
    unset BUILD_TOOLS
    ANDROID_HOME="$sdk" find_build_tools
  )
  rm -rf "$sdk"
  STATUS=0 OUTPUT="$found" CALLS=/dev/null
  [[ "$found" == */build-tools/34.0.0 ]] && check "build-tools: newest version folder, files ignored" ok ||
    check "build-tools: newest version folder, files ignored" bad
}

test_create_fails_nothing_to_delete() {
  setup_case
  rule_first "POST|api.github.com/repos/egov/hcm-releases/releases|422|-"
  run
  if [[ $STATUS -ne 0 ]] && ! called "name=" && ! called DELETE; then
    check "draft not created: no upload, no delete" ok
  else
    check "draft not created: no upload, no delete" bad
  fi
}

test_version_not_newer() {
  setup_case
  live_manifest 115 "https://uat.example.org" ng org.egov.app $CERT
  run
  expect_stop "same versionCode as live" "is not greater than the live 115"
}

test_other_server() {
  setup_case
  live_manifest 114 "https://prod.example.org" ng org.egov.app $CERT
  run
  expect_stop "UAT APK to a PROD repo" "BASE_URL"
}

test_other_tenant() {
  setup_case
  live_manifest 114 "https://uat.example.org" sl org.egov.app $CERT
  run
  expect_stop "other tenant" "TENANT_ID"
}

test_other_package() {
  setup_case
  live_manifest 114 "https://uat.example.org" ng org.other.app $CERT
  run
  expect_stop "other package" "Package"
}

test_other_key() {
  setup_case
  live_manifest 114 "https://uat.example.org" ng org.egov.app $OTHER_CERT
  run
  expect_stop "other signing key" "another key"
}

test_no_live_release_needs_first_release() {
  setup_case
  rule_first "GET|releases/latest/download/manifest.json|404|-"
  run
  expect_stop "no live release without FIRST_RELEASE" "FIRST_RELEASE=yes"
  setup_case
  rule_first "GET|releases/latest/download/manifest.json|404|-"
  export FIRST_RELEASE=yes
  run
  if [[ $STATUS -eq 0 ]] && called PATCH; then check "no live release with FIRST_RELEASE=yes publishes" ok; else check "no live release with FIRST_RELEASE=yes publishes" bad; fi
}

test_old_live_manifest_needs_first_release() {
  setup_case
  printf '{\n  "version": "2.2.113",\n  "versionCode": 113\n}\n' >"$FIXTURES/live.json"
  run
  expect_stop "live manifest from the old script" "no identity fields"
}

test_live_unreadable() {
  setup_case
  rule_first "GET|releases/latest/download/manifest.json|500|-"
  export FIRST_RELEASE=yes
  run
  expect_stop "live manifest unreadable (even with FIRST_RELEASE)" "HTTP 500"
  setup_case
  rule_first "GET|releases/latest/download/manifest.json|000|-"
  run
  expect_stop "no network" "(HTTP 000)"
}

test_tag_exists() {
  setup_case
  rule_first "GET|git/ref/tags/v2.2.114|200|-"
  run
  expect_stop "tag exists" "already exists"
}

test_draft_with_same_tag() {
  setup_case
  printf '[{"id": 5, "tag_name": "v2.2.114", "draft": true}]' >"$FIXTURES/no-releases.json"
  run
  expect_stop "a leftover draft uses the tag" "already uses v2.2.114"
}

test_wrong_confirmation() {
  setup_case
  export CONFIRM_REPO=egov/other
  run
  expect_stop "repo name typed wrong" "Not confirmed"
}

test_env_without_repo() {
  setup_case
  printf 'BASE_URL="https://uat.example.org/"\r\nTENANT_ID="ng"\r\n#UPDATE_RELEASE_REPO=egov/hcm-releases\r\n' >"$FAKE_ENV"
  run
  expect_stop "APK .env has no UPDATE_RELEASE_REPO" "UPDATE_RELEASE_REPO"
  [[ ! -s "$CALLS" ]] && check "  ... and nothing was asked of GitHub" ok || check "  ... and nothing was asked of GitHub" bad
}

test_apk_without_env() {
  setup_case
  rm "$FAKE_ENV"
  run
  expect_stop "APK without a .env" "no bundled .env"
}

test_two_signers() {
  setup_case
  export FAKE_SECOND_SIGNER=yes
  run
  expect_stop "APK with two signers" "exactly one signer"
}

test_missing_token() {
  setup_case
  rm "$T/repo/tools/secrets.env"
  run
  expect_stop "no secrets.env" "secrets.env"
}

test_env_value_parsing() {
  local f ok
  f=$(mktemp)
  printf 'A="x # y"\r\nB=plain # note\r\nexport C=c1\r\nC=c2\r\n D = spaced \r\n' >"$f"
  # A subshell: sourcing the script turns on its set -e.
  ok=$(
    # shellcheck source=../github_publish.sh
    source "$SCRIPT"
    set +e
    r=ok
    [[ "$(env_value A "$f")" == "x # y" ]] || r="quoted value with #: '$(env_value A "$f")'"
    [[ "$(env_value B "$f")" == "plain" ]] || r="trailing comment: '$(env_value B "$f")'"
    [[ "$(env_value C "$f")" == "c1" ]] || r="export, first value wins: '$(env_value C "$f")'"
    [[ "$(env_value D "$f")" == "spaced" ]] || r="spaces: '$(env_value D "$f")'"
    [[ -z "$(env_value MISSING "$f")" ]] || r="missing key"
    [[ "$(normalized ' HTTPS://Uat.example.org// ')" == "https://uat.example.org" ]] || r="normalized"
    echo "$r"
  )
  rm -f "$f"
  STATUS=0 OUTPUT="$ok" CALLS=/dev/null
  check "env_value reads .env like flutter_dotenv; normalized matches the phone" "$ok"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
  "$t"
done
echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
