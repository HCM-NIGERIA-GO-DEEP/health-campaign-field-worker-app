# Advisor review D2 (Fable): CUJs and Technical Plan

Target: `design_draft.md`, "Critical User Journeys" and "Technical Plan". Code read at 76ca7f635.
Verdict: coherent end to end and fail-closed for the lock. Not yet production-ready: 4 blockers (B), 7 high (H), 6 medium (M), 5 cuts (C).
S3 capacity is not the risk (30 GET/s and 20,000 connections are small for S3). The risks are: a permanent public address, the `movedTo` copy going stale, and a cost brake that also freezes locks.

## Blockers

- **B1. D1 makes each bucket public for the life of the oldest APK. O5 must gate the first field APK, not run beside it.**
  "The old address is never deleted" also means "never made private". If security or an automatic rule closes the bucket later, `movedTo` cannot be served and only hand-passed APKs recover the state.
  Fix: no field APK with an S3 address before a written O5 answer (exception approved, no auto-remediation, account-level BPA known). Say "public for good" in goal 11.
- **B2. The allowed list cannot name the places a real move needs.**
  It is fixed at build time and is "exact host + folder path". A leaked folder needs a new random folder (unknown at build time). A security refusal needs CloudFront or an eGov domain (unknown at build time). As written, `movedTo` reaches only places we already have.
  Fix: entries are (a) the state's own bucket host with path `/` (any folder; identity check still applies), and (b) one reserved eGov-owned host, for example `updates.<egov domain>/hcm/`, which need not resolve today. Ask DevOps for (b) in O4. Without (b), cut `movedTo` and accept "new APK by hand".
- **B3. The F1 "moved" copy goes stale after the next publish.**
  Phones that do not follow (older allowed list) read F1's copy for ever. After N+2, a retire, or a lock lift in F2, they keep N+1, or stay locked. CUJ 6 "nothing changes for it" is true only on the day of the move.
  Fix: the script keeps a `moves` record per folder; publish and retire write F2 first, then every predecessor (copy + `movedTo`), and read all back. The probe alarms when F1 differs from F2 + `movedTo`.
- **B4. "Block everyone" is the only real brake and it freezes locks. A softer one exists without CloudFront.**
  Fix: runbook step 2 becomes "deny GetObject on `<folder>/apk/*` only". `manifest.json` (about 1 KB) stays readable, so retire and lock-lift still reach phones; manifest abuse costs little (about 0.4 USD per million GETs, UNVERIFIED). "Block everyone" becomes step 3. Order: retire first when a lock is live, then block `apk/*`.

## High

- **H1. Do not save the moved address (cut half of A4 and most of A5).**
  Always start from the `.env` address and follow one hop inside `fetchLatest`. Cost: 2 small GETs per check. F1 is a permanent dependency anyway (Clear storage, fresh install).
  Gains: no installer rebuild (`_start` builds it once, `app_update_controller.dart:514`), no "saved address dead, phone frozen for good", and a move is undone by editing F1.
  A5 then is one line: drop `saved['repo'] != repo` (`update_decisions.dart:92`); `usableSavedUpdate` already checks server and tenant, and `targetMismatch` already refuses a missing field (`digit_installer.dart:548`).
- **H2. Specify "allowed target, but it fails".** If the target is unreachable, unparseable or of another identity, the result is "unreachable" (nothing changes). Never fall back to F1's copy: with B3 it can contradict F2 and flap the lock.
- **H3. Allowed-list match must be on a parsed URI, not "starts with".** A string prefix passes `...amazonaws.com.evil.com`, `...amazonaws.com@evil.com`, `/<folder>-x/`, `..` and `%2e%2e`.
  Fix: https, no user-info, default port, host equal (lower case), normalised path with no dot segments, prefix ends with `/`. Apply the same rule to `downloadUrl`? No: the APK checks cover it. Also turn off redirect following for the manifest GET on the new source (package:http follows by default; S3 needs none, a captive portal sends 302).
- **H4. The certificate rename is not a bug fix; it reverses a tested choice.** `tools/test/github_publish_test.sh:190` asserts the manifest must NOT carry `signingCertSha256` ("Android 9 may not read it"), and `digit_installer.dart:231` fails when `actual == null`.
  Fix (see C4): keep `publishedCertSha256` as script-only data. The phone already compares APK cert with installed cert (`:576-580`) and Android enforces it.
- **H5. Ranged requests accept 200 in both engines** (`chunk_worker.dart:65`, `BackgroundDownloadService.kt:657`). A proxy or portal that ignores `Range` writes the whole body at the chunk offset. Add to E-series: a request with start > 0, or any chunk of a multi-part plan, accepts 206 only, and checks `Content-Range` start. Confirmed E3: `run()` never advances `position` after a failed `_fetchFrom` (`chunk_worker.dart:42-55`).
- **H6. The cost alarm as written is too slow.** AWS billing data lags hours. Section 2 does not enable S3 request metrics.
  Fix: enable request metrics per release folder; alarm on `BytesDownloaded` per hour (threshold = 2 × the expected release peak) and on `4xxErrors`. Billing alarm stays as the backstop.
- **H7. Rollout gates are missing.** Add to section 12:
  1. `movedTo` + allowed list + A2/A3 are in the FIRST field APK that carries an S3 address (a field APK without them can never be moved).
  2. The first field release on S3 is not required and has no lock.
  3. Before the first lock-on release: retire drill, move drill and hand-pass drill (CUJ 9) pass on UAT with a release build.

## Medium

- **M1. Publish is not safe to re-run.** Step 4 writes the register before step 5. If step 5 fails, the re-run is refused as "not above the register". Fix: a register entry with the same version code and sha256 is "continue", anything else is "stop".
- **M2. A2 must name which "refused".** Manifest-level refusal (other server or tenant) = nothing changes. APK-level refusal after download still ends the lock on that phone (`isHomeLocked(refused:)`), or a phone with an uninstallable file stays locked for good. State this in the section 8 table.
- **M3. The publisher role can overwrite an APK.** `If-None-Match` is the client's choice. Fix: bucket policy denies PutObject on `apk/*` and `releases/*` without the condition key `s3:if-none-match` (UNVERIFIED, add to P-5). Otherwise versioning + the probe's size check is the control.
- **M4. The probe has no owner, host or content.** Define: where it runs (outside AWS af-south-1), and per folder: manifest 200 + parses + identity equals the mapping file + ETag equals the last published one (catches hand writes) + APK HEAD 200 with `Content-Length` = `size` + B3 check.
- **M5. Uptake without backend work.** Send `User-Agent: hcm-updater/<versionCode>` on the manifest GET; S3 access logs record it. Requests per version per day answer O21's first half (UNVERIFIED, add to P-1). Not a count of phones (shared NAT addresses).
- **M6. Script must check the APK's allowed list** against the mapping file, as it checks the address. A typo in either ships inside a signed APK and cannot be fixed remotely.

## Cut (over-built)

- **C1. Dual source (A1 second key, A2 "source-aware", split tests).** A bridge APK carries the S3 address, so no new-code build needs GitHub rules. Keep one source; 404 is always "unreachable". Keep the GitHub key only if O1 shows a state that must ship new code before its bucket exists.
- **C2. A7 random 0-60 s wait before checks.** S3 does not need it at 30 GET/s; it delays a lock lift and adds timer tests. Keep only: retry backoff with random spread, and no retry on 4xx except 408/429. `Retry-After`: honour if present, no separate work item.
- **C3. `Cache-Control: max-age=60` reasoning, P-4 and the CUJ 5 note.** Operator proxies cannot cache HTTPS and the app's client has no cache. Keep the header, drop the probe and the claim.
- **C4. Manifest certificate pin** (see H4).
- **C5. P-2b** matters only to builds older than A2, and those do not read S3. Fold into P-2.

## movedTo: sound or not

Sound in principle: one hop, identity checked at the target, old place kept, full manifest in the old place. Unsound as drafted on three points: B2 (list cannot name real targets), B3 (stale copy), H3 (prefix match). With H1 it also loses its only irreversible state. If B2(b) cannot be had, drop the feature: it then costs more than it returns.

## Order of work and first milestone

- **M0 (gate, no app code):** O5, O4, O8 answered; probes P-1, P-2, P-5, P-6 on a test bucket.
- **M1 (smallest safe milestone, QA + UAT only):** A1 (single key), A2 (404 = unreachable), A3, E2, E3, H5, A8; `s3_publish.sh` publish + retire with register and read-back; probe + bytes alarm on the UAT folder. No `movedTo`, no A6. Exit: QA rows pass on a release build; P-3 passes; retire drill passes.
- **M2 (before any field APK):** `movedTo` per B2/B3/H1-H3, M6, A6, runbooks, the three drills in H7.
- **M3:** one state, normal release, no lock. Watch one full release, then lock-on releases, then other states.
- **Rollback at each step:** M1-M2 touch no field phone. M3: retire manifest, then a fixed higher build; the GitHub repo stays readable until O1 is closed.

## Not checked

AWS behaviour (all UNVERIFIED items stand). No test was run. Kotlin HEAD handling read only at `:415-443`. Cost figures not re-derived.
