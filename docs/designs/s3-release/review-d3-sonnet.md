# Review D3 (Sonnet, adversarial): Alternatives Considered, Future Improvements, Private vs public

Checked against design_draft.md (all sections), facts.md and the code at 76ca7f635. Verified OK: `digit_installer.dart:127` before `:129-135` (file is `packages/digit_installer/lib/src/digit_installer.dart`; `lib/digit_installer.dart` is a 17-line barrel); the cert pin at `:229-233`; `tools/test/github_publish_test.sh:190`; `releases_page.dart` is imported by nothing and calls GitHub's API; "403 and 404 are permanent" in the downloader (facts.md section 2).

## HIGH

**H1. The CloudFront migration path (Future Improvements item 1, table row "Move to the other option later", Alternative C "brings back") does not work in 2 of its 3 triggers, and never delivers the brakes for old phones.**
- Trigger "security refuses public buckets (O5)": once Block Public Access is back on, the S3 address inside every shipped APK answers 403. Phones cannot read F1, so they never see `movedTo`. The move has to happen BEFORE the closure, which security will not allow after refusing.
- Trigger "operators block `amazonaws.com` (O21)": phones cannot reach F1 at all, so again no `movedTo`. Only a new APK or bridge can help.
- Trigger "abuse needs a softer brake": while the public S3 address stays open, abusers keep using it and the firewall sees nothing. Closing it breaks every phone that has not moved.
- Also: A4's allowed list holds "exact `https://host/folder/`" entries. A CloudFront target must be written the same way, so the host must be fixed before the APK is built.
- Fix: add one sentence to Future Improvements and to the table row: "`movedTo` reaches only phones that can still read the old S3 address. It works for cost/abuse and for planned moves. It does NOT rescue phones if S3 is closed or blocked. If O5 is a real risk, get the answer before the first field APK, or choose CloudFront now." Add "S3 stays directly reachable, so a future firewall protects only phones that moved" to the Brake row.

## MEDIUM

**M1. Alt K: "S3 cannot check a header without CloudFront anyway" is wrong.** A bucket policy can match `aws:Referer` and `aws:UserAgent`, but both are client-set (UNVERIFIED for af-south-1 behaviour; the conditions themselves are standard). Fix: "S3 can match only headers any client can set (Referer, User-Agent); a real key check needs CloudFront with a firewall." Also "gives the same protection against anyone holding an APK" reads as if it protects; say "gives no protection against...". Add: the random folder name is already a link secret, so a header key adds nothing.

**M2. Alt L has two weak claims.**
- "On some phones Android returns no certificate" is a lesson marked unverified (CLAUDE.local.md: Android 9 cert read unverified; the test comment says "Android 9 may not read it"). Fix: "on Android 9, UNVERIFIED".
- "The installed-certificate check (`digit_installer.dart:576-579`) already stops a wrongly signed APK": that check runs only when BOTH certificates are non-null (`:576-578`). On the same phones it is skipped. The real backstop is Android itself refusing an update signed with another key. Fix: say that, and cite lines `:576-580`.

**M3. Alt F and goal 5's P-2b refer to "phones on old builds", which do not exist.** No build reads S3 without A2. A DevOps reader will not know what an "old build" is. Fix: "...would end locks if A2 is not shipped (O2 declined) or on the GitHub rules." Same for the P-2b bullet.

**M4. Table row "Risk if the bucket is deleted: CloudFront = lower risk" is arguable.** A deleted origin bucket whose name is re-registered by someone else is a known dangling-origin takeover for a CloudFront distribution too (UNVERIFIED). eGov can repoint the domain, which is the real gain. Fix: "domain stays eGov's, so repointing is possible; origin-name takeover still needs the same protections".

**M5. Alt D bullet "DIGIT file service has no `.apk` format and a 5 MB limit by default"**: facts.md says the Nigeria override of the 5 MB value was NOT checked. Mark "(UNVERIFIED for Nigeria's deployments)". Also "a new service in every deployment" sits beside a file service that already exists in every deployment; say "a new signing endpoint".

**M6. Unsourced numbers in alternatives.** Alt E "about 1.5 Gbit/s" has no derivation anywhere in the draft; mark "estimate" and show the basis (335 GB in how many minutes). Alt E's second con (a 200 answer to a ranged request corrupts the file) is fixed by E4 for every host, so it is not a reason against the gateway. Drop it or say "E4 fixes it, but the gateway has not been tested". Alt C "edge cache near Nigeria": mark UNVERIFIED (which CloudFront location serves Nigeria). Alt C "firewall can answer 429": mark UNVERIFIED.

**M7. Alt G: "the app allows no plain HTTP ... blocked on the phones"** is not shown. A1 only rejects non-https for `UPDATE_MANIFEST_URL`. Fix: "the updater accepts only https (A1)". Android cleartext policy was not checked.

**M8. Table row "Freshness after a publish: immediate (no cache; max-age=60)" contradicts itself** and goal 13 (next check sees the new manifest). Fix: "up to 60 s behind operator proxies; none inside S3 (UNVERIFIED)".

**M9. Missing alternative: not hosting the APK ourselves** (Play Store or a managed Play track, an MDM, Firebase App Distribution). A team lead will ask. Either add one Alternative with the reason (needs owner input, no evidence in the sources) or list it in Open Questions for Amit. Do not invent a reason.

**M10. Alt B claims are not marked.** "All phones share one 5,000/hour limit" is true for REST calls per facts.md section 3; whether asset downloads via the API redirect count against it is not shown. "The token expires": classic tokens can be non-expiring. Fix: "can expire"; mark the limit claim "per GitHub docs fetched 2026-12-19, asset-download counting UNVERIFIED".

## LOW

*   L1. "Rejected by author" repeated 14 times. For DevOps and the team lead say "Rejected by Amit" (or "Decision D1/D2"). Alt H and I give no reason in the Reason line, only "(D1)". Add one clause each: H "DevOps owns a route for the life of the oldest APK"; I "config may not be loaded when the updater needs it".
*   L2. Alt A: "moved to an eGov organisation" would fix the ownership con. The rejection should rest on listing alone ("a public repository is always listable") so it still holds in that case. The "All releases" screen con is irrelevant (A8 deletes it); drop it.
*   L3. Alt J: "needs a bridge release" reuses a defined term (Glossary: GitHub to S3 only). Say "a new APK for every phone (about 67 MB each)".
*   L4. Alt I cites `app_initialization.dart:52`, which is `_loadOfflineData`; the fetch-on-empty path is the `catch` below it (`:60` onward). Cite both lines. The FormConfig claim ("per campaign, refreshes only at login or after an update") has no citation; add `project_config_refresh.dart` or mark UNVERIFIED.
*   L5. Overview says Block Public Access is "turned off for these buckets only"; the table and section 2 say two of four settings. Make Overview match ("two of four").
*   L6. Table "Time to start: days / longer" is a guess; label "estimate".
*   L7. Signed manifest: also state the cost (key loss or rotation breaks APKs already built) and that a replayed older signed manifest needs a monotonic check.
*   L8. Future Improvements lacks: app reporting its version (O21), CI publishing, smaller updates (67 MB each). Optional.
*   L9. Citation form: write `packages/digit_installer/lib/src/digit_installer.dart` once at first use, because a short `digit_installer.dart` opens the barrel file.

## Consistency with approved plan
No contradiction found with D1, D2, public-bucket decision, goals 5 and 9, A2, A4 or CUJ 8. The only structural conflict is H1: Section 2 and CUJ 9 accept S3 as a single point of failure, but Future Improvements presents `movedTo` as the escape from exactly the S3 failures it cannot reach.
