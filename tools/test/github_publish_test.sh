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
echo "$*" >>"$ARGUMENTS"
out="" method=GET url="" wfmt="" upload="" data=""
[[ "$*" != *api.github.com* && "$*" != *uploads.github.com* ]] || grep -qxF "Authorization: Bearer github_pat_test" ||
  echo "NO TOKEN $*" >>"$CALLS"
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
[[ -z "${FAKE_BUILD_NOW:-}" || "$method" != POST ]] || printf 'another build' >"$FAKE_BUILD_NOW"
if [[ -n "${FAKE_OTHER_RELEASE:-}" && "$url" == *name=manifest.json ]]; then # somebody else was faster
  printf '{"tag_name":"%s"}' "$FAKE_OTHER_RELEASE" >"$FIXTURES/other.json"
  { echo "GET|api.github.com/repos/egov/hcm-releases/releases/latest|${FAKE_OTHER_CODE:-200}|other.json"; cat "$RULES"; } >"$RULES.2"
  mv "$RULES.2" "$RULES"
fi
if [[ -n "${FAKE_STOP_AT:-}" && "$method $url" == *"$FAKE_STOP_AT" ]]; then # as when the window is closed
  kill -TERM "$(<"$T/pid")"; sleep 1; exit 0
fi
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
[[ "$*" == "-P x -p build/app/outputs/flutter-apk/app-release.apk assets/flutter_assets/.env" ]] || exit 10
[[ -f "$FAKE_ENV" ]] || exit 11
cat "$FAKE_ENV"
EOF
  # With BASH_ENV=$T/no_unzip, no script finds an unzip: as in Git for Windows 2.56.1.
  cat >"$T/no_unzip" <<'EOF'
command() { [[ "$*" != *unzip* ]] && builtin command "$@"; }
unzip() { return 127; }
EOF
  cat >"$T/build-tools/aapt2" <<'EOF'
#!/usr/bin/env bash
echo "package: name='$FAKE_PACKAGE' versionCode='$FAKE_VERSION_CODE' versionName='${FAKE_VERSION_NAME:-2.2.114}' platformBuildVersionName='14' compileSdkVersion='34'"
echo "sdkVersion:'21'"
EOF
  cat >"$T/build-tools/apksigner" <<'EOF'
#!/usr/bin/env bash
[[ "${FAKE_SIGNER:-}" != no_java ]] || exit 1
[[ "$1" != --version ]] || { echo 0.9; exit 0; }
[[ "${FAKE_SIGNER:-}" != not_valid ]] || { echo "DOES NOT VERIFY"; exit 1; }
echo "Signer #1 certificate DN: CN=Test"
echo "Signer #1 certificate SHA-256 digest: $FAKE_CERT"
[[ -n "${FAKE_SECOND_SIGNER:-}" ]] && echo "Signer #2 certificate SHA-256 digest: $OTHER"
exit 0
EOF
  printf '#!/usr/bin/env bash\necho "BUILD $*" >>"$CALLS"\n' >"$T/bin/flutter"
  chmod +x "$T/bin/"* "$T/build-tools/"*
}

# One test tree per case -----------------------------------------------------

setup_case() {
  T=$(mktemp -d)
  export T ARGUMENTS="$T/arguments" CALLS="$T/calls" RULES="$T/rules" FIXTURES="$T/fixtures" UPLOADED="$T/uploaded"
  export FAKE_ENV="$T/apk.env" FAKE_PACKAGE=org.egov.app FAKE_VERSION_CODE=115 FAKE_CERT=$CERT OTHER=$OTHER_CERT
  export BUILD_TOOLS="$T/build-tools" FLUTTER="$T/bin/flutter" CONFIRM_REPO=egov/hcm-releases LIVE_POLL_SECONDS=0
  unset FIRST_RELEASE FAKE_SIGNER FAKE_SECOND_SIGNER FAKE_VERSION_NAME FAKE_BUILD_NOW SKIP_BUILD
  unset FAKE_OTHER_RELEASE FAKE_OTHER_CODE FAKE_STOP_AT
  export REQUIRED=no LOCK_HOME=no
  : >"$CALLS"
  mkdir -p "$T/repo/tools/release" "$T/repo/apps/health_campaign_field_worker_app/build/app/outputs/flutter-apk" "$FIXTURES"
  cp "$SCRIPT" "$T/repo/tools/github_publish.sh"
  cp "$HERE/../release/read_zip.sh" "$T/repo/tools/release/"
  printf 'GITHUB_TOKEN=github_pat_test\r\n' >"$T/repo/tools/secrets.env"
  APK="$T/repo/apps/health_campaign_field_worker_app/build/app/outputs/flutter-apk/app-release.apk"
  printf 'fake apk bytes' >"$APK"
  APK_SHA=$(sha256sum "$APK" | cut -d' ' -f1)
  report "**Passed.** demo-uat 2.2.114 (115): 8 of 8 checks."
  make_fakes
  # The real .env shape: CRLF, quotes, comments, a trailing '/'.
  printf '# Server\r\nBASE_URL="https://uat.example.org/"\r\n#BASE_URL="https://prod.example.org/"\r\nTENANT_ID="ng"\r\nUPDATE_RELEASE_REPO="egov/hcm-releases" \r\n' >"$FAKE_ENV"
  live_manifest 114 "https://uat.example.org" ng org.egov.app $CERT
  printf '[]' >"$FIXTURES/no-releases.json"
  # GitHub's "latest release": the version of the live fixture.
  printf '{"url":"x","tag_name": "v2.2.113","draft":false}' >"$FIXTURES/latest.json"
  # GitHub's real shape, compact: the release id first, then the author's.
  printf '{"url":"https://api.github.com/repos/egov/hcm-releases/releases/77","upload_url":"x","id":77,"author":{"login":"bot","id":5},"draft":true}' >"$FIXTURES/created.json"
  printf '{"id": 77, "draft": true}' >"$FIXTURES/draft.json"
  printf '{"id": 77, "draft": false}' >"$FIXTURES/public.json"
  rules_happy
}

report() { # first line, [SHA-256]: as check_apk.sh writes it next to the APK
  printf '%s\n\n' "$1" '- PASS `KEY`: the key of demo-uat' \
    '- PASS `COMMIT`: 0123456ab, nothing uncommitted' '- PASS `CONFIG`: 8 files, as in config commit 89abcdef0' \
    '- PASS `SOURCE`: green, https://github.com/egov/app/actions/runs/123' \
    "- SHA-256: \`${2:-$APK_SHA}\`" '- Checked: 2026-12-27 18:05, as demo-uat 2.2.114 (115)' >"$APK.report.md"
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
GET|api.github.com/repos/egov/hcm-releases/releases/latest|200|latest.json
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
  OUTPUT=$(PATH="$T/bin:$PATH" bash -c 'echo $$ >"$T/pid"; exec bash "$T/repo/tools/github_publish.sh"' 2>&1)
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

# Only the APK that check_apk.sh passed -----------------------------------------

expect_not_checked() { # name message-fragment
  expect_stop "$1" "$2"
  expect_stop "$1: says where to look" "See 'Release' in docs/release/SETUP.md"
  [[ ! -s "$CALLS" ]] && check "  ... before any request and with no build" ok ||
    check "  ... before any request and with no build" bad
}

test_never_builds() {
  local skip
  for skip in "" yes no; do
    setup_case
    export SKIP_BUILD="$skip"
    run
    [[ $STATUS -eq 0 ]] && called PATCH && ! called BUILD && cmp -s "$APK" "$UPLOADED/app-v2.2.114-release.apk" &&
      check "SKIP_BUILD='$skip': publishes the APK that is there" ok ||
      check "SKIP_BUILD='$skip': publishes the APK that is there" bad
  done
  check "says nothing about a draft that may be there" "$(grep -q "may have a draft" <<<"$OUTPUT" && echo bad || echo ok)"
  grep -qxF "  Checked     demo-uat 2.2.114 (115): 8 of 8 checks., 2026-12-27 18:05" <<<"$OUTPUT" &&
    check "the summary shows what the APK was checked as, and when" ok ||
    check "the summary shows what the APK was checked as, and when" bad
}

test_size_against_the_live_apk() { # a new library or picture can make the download much bigger, and nobody sees it
  local live want line ok=ok # the APK of these tests has 14 bytes
  for line in "14000|, 99% smaller than the live one" "28|, 50% smaller than the live one" "14|" \
    "12|, 16% bigger than the live one" "7|, 100% bigger than the live one" "0|" '"many"|' "|"; do
    live="${line%%|*}" want="${line#*|}"
    setup_case
    [[ -z "$live" ]] || sed -i.old "s/\"sha256\": \"old\"/\"size\": $live, &/" "$FIXTURES/live.json"
    run
    [[ $STATUS -eq 0 ]] && grep -qF "(14 bytes$want, sha256 " <<<"$OUTPUT" && ! grep -q "sh: line " <<<"$OUTPUT" || ok="live size '$live': $(grep -F bytes <<<"$OUTPUT")"
  done
  check "the summary compares the size with the live APK" "$ok"
}

test_no_apk() {
  setup_case
  rm "$APK"
  run
  expect_not_checked "no APK" "There is no APK"
}

test_no_report() {
  setup_case
  rm "$APK.report.md"
  export SKIP_BUILD=yes # an old way to call it is no way around the check
  run
  expect_not_checked "an APK without a report" \
    "Nobody checked this APK. Run: bash tools/release/check_apk.sh <state> <name>+<number>."
}

test_report_not_passed() {
  local line
  for line in "**Not passed.** Failed: KEY. Do not publish this APK." "**Not passed yet.** Not run: SOURCE." \
    "Text before **Passed.** x" ""; do
    setup_case
    report "$line"
    run
    expect_not_checked "a report that starts with '$line'" "The check of this APK did not pass"
  done
  setup_case
  : >"$APK.report.md"
  run
  expect_not_checked "an empty report" "The check of this APK did not pass"
}

test_report_of_another_apk() {
  setup_case
  printf 'built again after the check' >"$APK"
  run
  expect_not_checked "an APK that is newer than its report" "is not the one that was checked"
  setup_case
  report "**Passed.** demo-uat 2.2.114 (115): 8 of 8 checks." " "
  run
  expect_not_checked "a report without a SHA-256" "is not the one that was checked"
}

test_apk_changes_while_you_answer() {
  setup_case
  export FAKE_BUILD_NOW="$APK"
  run
  if [[ $STATUS -ne 0 ]] && grep -qF "The APK changed after the check" <<<"$OUTPUT" && ! called "name=" &&
    ! called PATCH && called DELETE; then
    check "the APK changes before the upload: nothing uploaded, draft deleted" ok
  else
    check "the APK changes before the upload: nothing uploaded, draft deleted" bad
  fi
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

test_nothing_can_read_a_zip_file() {
  setup_case
  # Without SYSTEMROOT, the tar.exe of Windows is not found.
  BASH_ENV="$T/no_unzip" SYSTEMROOT= run
  expect_stop "nothing can read a zip file" "Nothing here can read a zip file. Install unzip."
  [[ ! -s "$CALLS" ]] && check "  ... before any request" ok || check "  ... before any request" bad
}

test_tar_of_windows_reads_the_apk() {
  local tar="${SYSTEMROOT:-}/System32/tar.exe" ok=bad
  [[ -x "$tar" ]] || return 0
  setup_case
  mkdir -p "$T/in/assets/flutter_assets"; mv "$FAKE_ENV" "$T/in/assets/flutter_assets/.env"
  "$tar" --format zip -cf "$APK" -C "$T/in" assets/flutter_assets/.env
  report "**Passed.** x" "$(sha256sum <"$APK" | cut -d' ' -f1)"
  BASH_ENV="$T/no_unzip" run
  [[ $STATUS -eq 0 ]] && called PATCH && grep -qF '"tenantId": "ng"' "$UPLOADED/manifest.json" && ok=ok
  check "without unzip, the tar.exe of Windows reads the APK" "$ok"
}

test_functions_without_main() { # a dry run loads the script, and calls its functions one by one
  local ok=bad
  setup_case
  mkdir "$T/work"
  OUTPUT=$(
    exec 2>&1
    source "$SCRIPT"
    cd "$T/repo/apps/health_campaign_field_worker_app"
    PATH="$T/bin:$PATH" WORK_DIR="$T/work" AAPT2="$BUILD_TOOLS/aapt2" APKSIGNER="$BUILD_TOOLS/apksigner"
    read_apk_identity
    echo "repo: $APK_REPO"
  )
  STATUS=$?
  [[ "$OUTPUT" == "repo: egov/hcm-releases" ]] && ok=ok
  check "loaded with source, it reads the APK without main" "$ok"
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

# Required updates -------------------------------------------------------------

# The full pattern: the short "releases/latest" is also in the manifest's URL.
LATEST_API="api.github.com/repos/egov/hcm-releases/releases/latest"

live_requires_below() { # N: adds the key to the live fixture
  { echo '{'; echo "  \"requiredBelowVersionCode\": $1,"; tail -n +2 "$FIXTURES/live.json"; } >"$FIXTURES/live.new" &&
    mv "$FIXTURES/live.new" "$FIXTURES/live.json"
}

run_without_terminal() {
  OUTPUT=$(PATH="$T/bin:$PATH" bash "$T/repo/tools/github_publish.sh" 2>&1 </dev/null)
  STATUS=$?
}

# name expected-N-or-empty expected-summary-text
expect_required() {
  local ok=ok m="$UPLOADED/manifest.json"
  [[ $STATUS -eq 0 ]] || ok="exit $STATUS"
  if [[ -n "$2" ]]; then
    grep -qxF "  \"requiredBelowVersionCode\": $2," "$m" || ok="requiredBelowVersionCode is not $2"
    grep -qxF '  "mandatory": true,' "$m" || ok="mandatory is not true"
    [[ "$(grep -A1 -F '"mandatory"' "$m" | tail -1)" == "  \"requiredBelowVersionCode\": $2," ]] || ok="the key is not directly after mandatory"
  else
    grep -q 'requiredBelowVersionCode' "$m" && ok="requiredBelowVersionCode written"
    grep -qxF '  "mandatory": false,' "$m" || ok="mandatory is not false"
  fi
  [[ "$(tail -2 "$m" | head -1)" == "  \"publishedCertSha256\": \"$CERT\"" ]] || ok="publishedCertSha256 is not the last key"
  grep -qxF "  Required    $3" <<<"$OUTPUT" || ok="summary does not say 'Required    $3'"
  check "$1" "$ok"
}

test_required_yes() {
  setup_case
  export REQUIRED=yes
  run
  expect_required "REQUIRED=yes: required below this APK's version code" 115 "for builds below 115"
  grep -qxF "  Live now    v2.2.113 (versionCode 114)" <<<"$OUTPUT" && grep -qxF "  Newest release  v2.2.113" <<<"$OUTPUT" &&
    check "  ... and the summary shows the live and the newest release" ok ||
    check "  ... and the summary shows the live and the newest release" bad
}

test_required_yes_raises_an_earlier_number() {
  setup_case
  live_requires_below 110
  export REQUIRED=y
  run
  expect_required "REQUIRED=y over a live requirement: the new number wins" 115 "for builds below 115"
}

test_required_no_keeps_a_live_requirement() {
  setup_case
  live_requires_below 110
  run
  expect_required "REQUIRED=no with a live requirement: carried forward" 110 "for builds below 110"
}

test_required_no_without_a_live_requirement() {
  setup_case
  run
  expect_required "REQUIRED=no, nothing live: not required" "" "no"
}

test_required_clear_removes_a_live_requirement() {
  setup_case
  live_requires_below 110
  export REQUIRED=clear
  run
  expect_required "REQUIRED=clear with a live requirement: removed, and said so" "" "no (requirement below 110 removed)"
}

test_required_clear_without_a_live_requirement() {
  setup_case
  export REQUIRED=clear
  run
  expect_required "REQUIRED=clear, nothing live: not required" "" "no"
}

test_required_wrong_value_stops() {
  setup_case
  export REQUIRED=maybe
  run
  expect_stop "REQUIRED=maybe" "REQUIRED must be yes, no or clear"
  [[ ! -s "$CALLS" ]] && check "  ... before any request" ok ||
    check "  ... before any request" "a request was sent first"
}

test_required_no_refuses_a_live_number_it_could_not_have_written() {
  local n
  for n in 0 0126 999; do
    setup_case
    live_requires_below "$n"
    run
    expect_stop "REQUIRED=no with a live requirement of $n (this release is 115)" "which is not a build number up to this release's (115)"
  done
  setup_case
  live_requires_below 115
  run
  expect_required "REQUIRED=no with a live requirement of this release's own number: carried" 115 "for builds below 115"
  setup_case
  live_requires_below 999
  export REQUIRED=clear
  run
  expect_required "REQUIRED=clear removes a live number that cannot be carried" "" "no (requirement below 999 removed)"
}

test_required_not_set_and_no_terminal_is_no() {
  setup_case
  live_requires_below 110
  unset REQUIRED
  run_without_terminal
  expect_required "no REQUIRED and no terminal: as no (an earlier requirement is kept)" 110 "for builds below 110"
  setup_case
  export REQUIRED=""
  run_without_terminal
  expect_required "empty REQUIRED and no terminal: as no" "" "no"
}

test_required_choice() {
  local ok
  ok=$(
    source "$SCRIPT"
    set +e
    r=ok
    for a in y Y yes; do [[ "$(required_choice "$a")" == yes ]] || r="'$a' is not yes"; done
    for a in "" n N no; do [[ "$(required_choice "$a")" == no ]] || r="'$a' is not no"; done
    [[ "$(required_choice clear)" == clear ]] || r="clear"
    for a in YES Clear 1 "y "; do
      (required_choice "$a") >/dev/null 2>&1 && r="'$a' was accepted"
    done
    echo "$r"
  )
  STATUS=0 OUTPUT="$ok" CALLS=/dev/null
  check "required_choice: y/Y/yes, empty/n/N/no, clear; anything else stops" "$ok"
}

test_check_required_written() {
  local f ok
  f=$(mktemp)
  ok=$(
    source "$SCRIPT"
    set +e
    r=ok
    printf '{\n  "mandatory": true,\n  "requiredBelowVersionCode": 115,\n  "x": 1\n}\n' >"$f"
    (check_required_written "$f" 115) >/dev/null 2>&1 || r="the right number was refused"
    (check_required_written "$f" 114) >/dev/null 2>&1 && r="a wrong number passed"
    (check_required_written "$f" "") >/dev/null 2>&1 && r="a number that should not be there passed"
    printf '{\n  "mandatory": false\n}\n' >"$f"
    (check_required_written "$f" "") >/dev/null 2>&1 || r="no key, none expected: refused"
    (check_required_written "$f" 115) >/dev/null 2>&1 && r="a missing key passed"
    echo "$r"
  )
  rm -f "$f"
  STATUS=0 OUTPUT="$ok" CALLS=/dev/null
  check "check_required_written: stops unless the written key is the expected one" "$ok"
}

test_stale_live_manifest_stops() {
  setup_case
  printf '{"tag_name": "v2.2.114"}' >"$FIXTURES/newer-latest.json"
  rule_first "GET|$LATEST_API|200|newer-latest.json"
  run
  expect_stop "the download address is behind GitHub's latest release" "serves v2.2.113 but GitHub's latest release is v2.2.114"
}

test_latest_release_unreadable_stops() {
  setup_case
  rule_first "GET|$LATEST_API|500|-"
  run
  expect_stop "GitHub's latest release cannot be read" "Could not read GitHub's latest release (HTTP 500). Nothing was published."
}

test_first_release_of_a_repo() {
  setup_case
  rule_first "GET|releases/latest/download/manifest.json|404|-"
  rule_first "GET|$LATEST_API|404|-"
  export FIRST_RELEASE=yes REQUIRED=yes
  run
  local ok=ok
  [[ $STATUS -eq 0 ]] && called PATCH || ok="did not publish"
  grep -qxF "  Live now    none" <<<"$OUTPUT" || ok="Live now is not none"
  grep -qxF "  Newest release  none" <<<"$OUTPUT" || ok="Newest release is not none"
  grep -qxF '  "requiredBelowVersionCode": 115,' "$UPLOADED/manifest.json" || ok="a first release cannot be marked required"
  check "first release: the summary says none, and it can be required" "$ok"
}

test_stale_check_compares_the_whole_tag() {
  setup_case
  # Another release whose tag starts with the live version.
  printf '{"tag_name": "v2.2.1130"}' >"$FIXTURES/longer-latest.json"
  rule_first "GET|$LATEST_API|200|longer-latest.json"
  run
  expect_stop "a latest tag that only starts with the live version is another release" "serves v2.2.113 but GitHub's latest release is v2.2.1130"
}

test_latest_release_any_status_but_200_stops() {
  local code
  for code in 403 502; do
    setup_case
    rule_first "GET|$LATEST_API|$code|-"
    run
    expect_stop "GitHub's latest release answers HTTP $code" "Could not read GitHub's latest release (HTTP $code). Nothing was published."
  done
}

# The question is asked only at a terminal. With none (CI, a pipe), text that
# waits on stdin is not an answer: the release is not made required by it.
test_no_terminal_takes_no_answer_from_stdin() {
  setup_case
  unset REQUIRED
  OUTPUT=$(printf 'y\n' | PATH="$T/bin:$PATH" bash "$T/repo/tools/github_publish.sh" 2>&1)
  STATUS=$?
  expect_required "no REQUIRED and no terminal: a 'y' on stdin is not taken as the answer" "" "no"
}

# The phone takes only a whole number above 0 as the requirement: for it
# 110.5, 1e2, "110" and a number too large for 64 bits are "not set". The
# script must not turn such a live value into a number (110.5 was read as
# 110 and carried forward): it stops and asks for yes or clear.
test_required_no_refuses_a_live_value_the_phone_does_not_read() {
  local n
  for n in 110.5 1e2 9223372036854775808 18446744073709551726 '"110"' -110 true null; do
    setup_case
    live_requires_below "$n"
    run
    expect_stop "REQUIRED=no with a live requirement written as $n" "requires builds below '$n', which is not a build number up to this release's (115)"
  done
}

test_required_yes_and_clear_do_not_need_a_readable_live_value() {
  setup_case
  live_requires_below 110.5
  export REQUIRED=yes
  run
  expect_required "REQUIRED=yes over a live requirement written as 110.5" 115 "for builds below 115"
  setup_case
  live_requires_below 110.5
  export REQUIRED=clear
  run
  expect_required "REQUIRED=clear over a live requirement written as 110.5: removed, shown as written" "" "no (requirement below 110.5 removed)"
}

test_json_raw() {
  local f ok
  f=$(mktemp)
  ok=$(
    source "$SCRIPT"
    set +e
    r=ok
    printf '{\n  "a": 1,\n  "requiredBelowVersionCode": 115,\n  "x": 1\n}\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 115 ]] || r="a number before a comma"
    printf '{\n  "requiredBelowVersionCode" : 115\n}\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 115 ]] || r="the last key, no comma"
    printf '{"a":1,"requiredBelowVersionCode":115}' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 115 ]] || r="one line, closed by the brace"
    printf '{\r\n  "requiredBelowVersionCode": 115,\r\n  "x": 1\r\n}\r\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 115 ]] || r="CRLF lines"
    printf '{\r\n  "x": 1,\r\n  "requiredBelowVersionCode": 115\r\n}\r\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 115 ]] || r="the last key of CRLF lines: no CR kept"
    printf '{\n  "requiredBelowVersionCode": 115 ,\n  "x": 1\n}\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 115 ]] || r="a space before the comma"
    printf '{\n  "requiredBelowVersionCode": 110.5,\n  "x": 1\n}\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == 110.5 ]] || r="a decimal is given as written"
    printf '{\n  "requiredBelowVersionCode": "110",\n  "x": 1\n}\n' >"$f"
    [[ "$(json_raw requiredBelowVersionCode "$f")" == '"110"' ]] || r="a string is given with its quotes"
    printf '{\n  "x": 1\n}\n' >"$f"
    [[ -z "$(json_raw requiredBelowVersionCode "$f")" ]] || r="no key is empty"
    echo "$r"
  )
  rm -f "$f"
  STATUS=0 OUTPUT="$ok" CALLS=/dev/null
  check "json_raw: the value as written, up to the comma, the brace or the line end" "$ok"
}

test_check_required_written_reads_the_value_as_written() {
  local f ok
  f=$(mktemp)
  ok=$(
    source "$SCRIPT"
    set +e
    r=ok
    printf '{\n  "requiredBelowVersionCode": 115.5,\n  "x": 1\n}\n' >"$f"
    (check_required_written "$f" 115) >/dev/null 2>&1 && r="115.5 passed as 115"
    printf '{\n  "requiredBelowVersionCode": "115",\n  "x": 1\n}\n' >"$f"
    (check_required_written "$f" "") >/dev/null 2>&1 && r="a string passed as no key"
    echo "$r"
  )
  rm -f "$f"
  STATUS=0 OUTPUT="$ok" CALLS=/dev/null
  check "check_required_written: 115.5 is not 115, and a string is not \"no key\"" "$ok"
}

# The Home lock (design D8) ------------------------------------------------

live_locks_home() { # VALUE as written: adds "lockHome": VALUE to the live fixture
  { echo '{'; echo "  \"lockHome\": $1,"; tail -n +2 "$FIXTURES/live.json"; } >"$FIXTURES/live.new" &&
    mv "$FIXTURES/live.new" "$FIXTURES/live.json"
}

# name yes-or-no expected-summary-text
expect_lock() {
  local ok=ok m="$UPLOADED/manifest.json"
  [[ $STATUS -eq 0 ]] || ok="exit $STATUS"
  if [[ "$2" == yes ]]; then
    [[ "$(grep -A1 -F '"requiredBelowVersionCode"' "$m" | tail -1)" == '  "lockHome": true,' ]] ||
      ok="lockHome is not directly after requiredBelowVersionCode"
  else
    grep -q '"lockHome"' "$m" && ok="lockHome written"
  fi
  grep -qxF "  Lock Home   $3" <<<"$OUTPUT" || ok="summary does not say 'Lock Home   $3'"
  check "$1" "$ok"
}

test_lock_yes_with_a_requirement() {
  setup_case
  export REQUIRED=yes LOCK_HOME=yes
  run
  expect_lock "REQUIRED=yes LOCK_HOME=yes: Home locked below this release" yes \
    "yes (builds below 115 cannot start work from Home until they update)"
}

test_lock_y_with_a_carried_requirement() {
  setup_case
  live_requires_below 110
  export LOCK_HOME=y
  run
  expect_lock "LOCK_HOME=y with a carried requirement: Home locked below it" yes \
    "yes (builds below 110 cannot start work from Home until they update)"
}

test_lock_no() {
  setup_case
  export REQUIRED=yes LOCK_HOME=no
  run
  expect_lock "REQUIRED=yes LOCK_HOME=no: no lock" no "no"
}

test_lock_wrong_value_stops() {
  setup_case
  export LOCK_HOME=maybe
  run
  expect_stop "LOCK_HOME=maybe" "LOCK_HOME must be yes or no"
  [[ ! -s "$CALLS" ]] && check "  ... before any request" ok ||
    check "  ... before any request" "a request was sent first"
}

test_lock_without_a_requirement_stops() {
  setup_case
  export REQUIRED=no LOCK_HOME=yes
  run
  expect_stop "LOCK_HOME=yes on a release that is not required" "can lock Home only when it is required"
}

test_lock_with_clear_stops() {
  setup_case
  live_requires_below 110
  export REQUIRED=clear LOCK_HOME=yes
  run
  expect_stop "REQUIRED=clear with LOCK_HOME=yes" "can lock Home only when it is required"
}

test_lock_is_not_carried() {
  setup_case
  live_requires_below 110
  live_locks_home true
  export LOCK_HOME=no
  run
  expect_lock "a live lock is not carried, and the summary says it is removed" no \
    "no (the live release's lock is removed)"
}

test_lock_no_terminal_no_variable_is_off() {
  setup_case
  export REQUIRED=yes
  unset LOCK_HOME
  run_without_terminal
  expect_lock "no terminal and no LOCK_HOME: no lock" no "no"
}

test_lock_no_terminal_with_a_live_lock_stops() {
  setup_case
  live_requires_below 110
  live_locks_home true
  unset LOCK_HOME
  run_without_terminal
  expect_stop "no terminal, no LOCK_HOME, a live lock" "The live release locks Home"
}

test_lock_quoted_true_in_the_live_manifest_is_no_lock() {
  setup_case
  live_requires_below 110
  live_locks_home '"true"'
  unset LOCK_HOME
  run_without_terminal
  expect_lock 'a live "lockHome": "true" in quotes is no lock (as on the phone)' no "no"
}

test_lock_choice_and_check_lock_written() {
  local f ok
  f=$(mktemp)
  ok=$(
    source "$SCRIPT"
    set +e
    r=ok
    for a in y Y yes; do [[ "$(lock_choice "$a")" == yes ]] || r="'$a' is not yes"; done
    for a in "" n N no; do [[ "$(lock_choice "$a")" == no ]] || r="'$a' is not no"; done
    (lock_choice clear) >/dev/null 2>&1 && r="'clear' accepted"
    printf '{\n  "lockHome": true,\n  "x": 1\n}\n' >"$f"
    (check_lock_written "$f" true) >/dev/null 2>&1 || r="true refused"
    (check_lock_written "$f" "") >/dev/null 2>&1 && r="true passed as no key"
    printf '{\n  "lockHome": "true",\n  "x": 1\n}\n' >"$f"
    (check_lock_written "$f" true) >/dev/null 2>&1 && r='"true" in quotes passed as true'
    echo "$r"
  )
  rm -f "$f"
  STATUS=0 OUTPUT="$ok" CALLS=/dev/null
  check "lock_choice answers, and check_lock_written reads the value as written" "$ok"
}

# apksigner is a Java program. Without Java it fails in the same way as for a bad signature.
test_no_java() {
  setup_case
  export FAKE_SIGNER=no_java
  run
  expect_stop "no Java" "apksigner does not start. It needs Java: set JAVA_HOME to your JDK folder (flutter doctor -v shows it)"
  ! grep -qF "signature" <<<"$OUTPUT" && check "no Java: no word about the signature" ok ||
    check "no Java: no word about the signature" bad
  setup_case
  export FAKE_SIGNER=not_valid
  run
  expect_stop "a bad signature" "apksigner: the APK signature is not valid."
}

# Two people publish at the same time -------------------------------------------

test_somebody_else_published_meanwhile() {
  local first
  for first in no yes; do
    setup_case
    export FAKE_OTHER_RELEASE=v2.2.120
    if [[ "$first" == yes ]]; then
      export FIRST_RELEASE=yes
      rule_first "GET|releases/latest/download/manifest.json|404|-"
      rule_first "GET|api.github.com/repos/egov/hcm-releases/releases/latest|404|-"
    fi
    run
    local ok=ok
    [[ $STATUS -ne 0 ]] || ok="exit 0"
    ! called PATCH || ok="published over the newer release"
    called "DELETE https://api.github.com/repos/egov/hcm-releases/releases/77" || ok="the draft stays"
    grep -qF "v2.2.120 was published in the meantime" <<<"$OUTPUT" || ok="does not say what happened"
    check "somebody else published meanwhile (first release: $first)" "$ok"
  done
}

test_newest_release_is_not_known() { # the last look before it goes public
  setup_case
  export FAKE_OTHER_RELEASE=x FAKE_OTHER_CODE=502
  run
  [[ $STATUS -ne 0 ]] && ! called PATCH && called DELETE && grep -qF "GitHub's latest release (HTTP 502)" <<<"$OUTPUT" &&
    check "no answer to the last look: not published" ok || check "no answer to the last look: not published" bad
  # Without a tag, two looks would both say "none yet".
  setup_case
  export FIRST_RELEASE=yes
  printf '{"message":"odd"}' >"$FIXTURES/odd.json"
  rule_first "GET|releases/latest/download/manifest.json|404|-"
  rule_first "GET|api.github.com/repos/egov/hcm-releases/releases/latest|200|odd.json"
  run
  [[ $STATUS -ne 0 ]] && ! called POST && ! called PATCH && grep -qF "GitHub's latest release has no readable tag" <<<"$OUTPUT" &&
    check "an answer without a tag: not published" ok || check "an answer without a tag: not published" bad
}

# The token --------------------------------------------------------------------

test_token_is_no_argument() { # other programs can read the arguments of a program
  setup_case
  run
  local ok=ok
  [[ $STATUS -eq 0 ]] || ok="exit $STATUS"
  ! grep -qF github_pat "$ARGUMENTS" || ok="the token is an argument of curl"
  ! called "NO TOKEN" || ok="a request without the token"
  [[ $(grep -c . "$ARGUMENTS") -ge 9 ]] || ok="not all requests were seen"
  ! grep -qF github_pat <<<"$OUTPUT" || ok="the token is on the screen"
  check "the token is no argument of curl" "$ok"
}

# A draft that nobody knows of ----------------------------------------------------

test_draft_may_be_there() {
  local how
  for how in 000 502 no_id stopped; do
    setup_case
    case "$how" in
      no_id) printf '{"message":"odd"}' >"$FIXTURES/created.json" ;;
      stopped) export FAKE_STOP_AT="POST https://api.github.com/repos/egov/hcm-releases/releases" ;;
      *) rule_first "POST|api.github.com/repos/egov/hcm-releases/releases|$how|-" ;;
    esac
    run
    [[ $STATUS -ne 0 ]] && ! called PATCH &&
      grep -qF "GitHub may have a draft of v2.2.114. Look at https://github.com/egov/hcm-releases/releases and delete it" <<<"$OUTPUT" &&
      check "create request, $how: says that a draft may be there" ok ||
      check "create request, $how: says that a draft may be there" bad
  done
  setup_case
  rule_first "POST|api.github.com/repos/egov/hcm-releases/releases|422|-"
  run
  [[ $STATUS -ne 0 ]] && ! grep -qF "may have a draft" <<<"$OUTPUT" && check "GitHub refused the draft: there is none" ok ||
    check "GitHub refused the draft: there is none" bad
}

test_no_network_at_cleanup() {
  local code
  for code in 000 403; do
    setup_case
    rule_first "POST|name=app-v2.2.114-release.apk|000|-"
    rule_first "GET|releases/77|$code|-"
    run
    local ok=ok
    grep -qF "Could not ask GitHub about the draft v2.2.114 (HTTP $code)" <<<"$OUTPUT" || ok="does not say what is wrong"
    grep -qF "Phones do not see a draft" <<<"$OUTPUT" || ok="does not say that phones are safe"
    ! grep -qF "is not a draft" <<<"$OUTPUT" || ok="says something that it does not know"
    ! called DELETE || ok="deleted without knowing"
    check "cleanup without an answer ($code)" "$ok"
  done
}

# What was released ----------------------------------------------------------------

test_release_page_says_what_it_is() {
  setup_case
  sed -i.old '/^- PASS `COMMIT`/s/$/. Your folder is at another commit/' "$APK.report.md"
  run
  local ok=ok body
  body="$(grep -F '"draft":true' "$CALLS")"
  for text in "2.2.114 (versionCode 115)" "0123456ab" "config commit 89abcdef0" "https://github.com/egov/app/actions/runs/123"; do
    grep -qF -- "$text" <<<"$body" || ok="no '$text'"
  done
  [[ $(grep -c . <<<"$body") -eq 1 ]] || ok="not one line"
  ! grep -qF "the key of" <<<"$body" || ok="more than the three lines"
  ! grep -qF "Your folder" <<<"$body" || ok="tells about the folder of the developer"
  check "the release page names the commit, the config and the run" "$ok"
  setup_case # a report line can never break out of the JSON text
  sed -i.old 's/^\(- PASS `COMMIT`: \).*/\1a"b\\c	d/' "$APK.report.md"
  run
  body="$(grep -F '"draft":true' "$CALLS")"
  [[ $STATUS -eq 0 ]] && grep -qE '"body":"([^"\\[:cntrl:]]|\\n)*","draft":true' <<<"$body" &&
    check "the text of the release is valid JSON" ok || check "the text of the release is valid JSON" bad
}

# A server that takes the connection and never answers. The real curl talks to it.
test_silent_server() {
  local where port server real ok
  real="$(command -v curl)"
  while IFS='|' read -r where want; do
    setup_case
    perl -MIO::Socket::INET -e '
      $| = 1; my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1") or die;
      print $s->sockport, "\n"; my @c; alarm 60;
      while (my $c = $s->accept) { push @c, $c }' >"$T/port" &
    server=$!
    for _ in $(seq 50); do [[ -s "$T/port" ]] && break; sleep 0.1; done
    port="$(<"$T/port")"
    mv "$T/bin/curl" "$T/bin/fake_curl"
    cat >"$T/bin/curl" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *"$where"* ]]; then
  echo "SILENT" >>"\$CALLS"
  exec "$real" "\${@:1:\$#-1}" "http://127.0.0.1:$port/"
fi
exec "$T/bin/fake_curl" "\$@"
EOF
    chmod +x "$T/bin/curl"
    OUTPUT=$(PATH="$T/bin:$PATH" GITHUB_WAIT_SECONDS=1 timeout 25 bash "$T/repo/tools/github_publish.sh" 2>&1)
    STATUS=$?
    kill "$server" 2>/dev/null; wait "$server" 2>/dev/null
    ok=ok
    [[ $STATUS -eq 1 ]] || ok="exit $STATUS, 124 is a wait without an end"
    called SILENT || ok="this request was never made"
    grep -qF "$want" <<<"$OUTPUT" || ok="no '$want'"
    check "no answer to '$where': stops by itself" "$ok"
  done <<'EOF'
releases/latest/download/manifest.json|Nothing was published
api.github.com/repos/egov/hcm-releases/releases/latest|HTTP 000
git/ref/tags/|HTTP 000
"tag_name"|GitHub may have a draft of v2.2.114
name=app-v2.2.114-release.apk|Deleted draft release v2.2.114
"make_latest"|The publish answer was lost
EOF
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do # ONLY="test_no_apk test_no_report" runs these two
  [[ -z "${ONLY:-}" || " $ONLY " == *" $t "* ]] || continue
  "$t"
done
echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
