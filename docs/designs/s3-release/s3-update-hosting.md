# In-app update hosting on a public-read S3 bucket per state

*   **Author:** amitverma-egov
*   **Status:** Replaced on 2026-12-23 by [updates through the file service](../app-updates.md). Nothing of it was built.
*   **Date:** 2026-12-21
*   **Readers:** DevOps, team lead. For review before planning and implementation.
*   **Decisions needed:**
    - Amit: O1-O3, O22, O24, O25 (D1, D2 and D3 decided).
    - DevOps: O4-O16, O23, O26.
    - Team lead / programme owner: O17-O21.
*   **Sources:**
    - [concepts_brief.md](concepts_brief.md): brainstorm and council rounds 1-2.
    - [public-s3-variant.md](public-s3-variant.md): council round 3, and Amit's answers of 2026-12-21.
    - [facts.md](facts.md).
    - Section reviews: `review-d1..d4-{opus,sonnet}.md`, `advisor-d1..d4-fable.md`, `review-d1cfg-*.md`.
*   **Conventions:**
    - Code references are to branch `smc-mc-base-push-apk-updates` at 76ca7f635.
    - "UNVERIFIED" marks AWS behaviour that no probe has checked yet for eGov's account. Probes are listed in the Technical Plan.

--------------------------------------------------------------------------------

## Glossary

*   **Manifest:** a small JSON file, `manifest.json`, that tells phones which release is the newest. It holds the version, the APK's download address, its sha256, and two flags:
    *   **required:** builds below a given version must update.
    *   **lock Home:** until the phone updates, only Sync, the update card and the side menu work.
*   **Release folder:** one folder per state and environment (for example Kebbi PROD) inside that state's bucket. Its name is random, so it cannot be guessed. Phones of that state and environment read only this folder.
*   **Retire manifest:** a manifest with version 0. Every phone treats it as "nothing newer". Its effects:
    *   the update card closes;
    *   any Home lock ends;
    *   nothing installs.
    It is the emergency stop for a bad release.
*   **Bridge release:** one last release on GitHub whose APK carries the new S3 address. It moves phones that still read GitHub.
*   **Release chat group:** the team's chat group where every manifest change is announced.

## Overview

The field worker app can update itself:
1. After a user logs in, it reads the manifest.
2. It downloads the APK (about 67 MB) in resumable parts.
3. It checks the APK's:
   - sha256;
   - signing certificate;
   - package name;
   - the server and tenant written inside the APK.
4. It installs.

Today both files sit on a GitHub Release in a personal, public test repository.

This design moves them into **one S3 bucket per state in eGov's AWS account** (Amit, 2026-12-21). DevOps creates the buckets and gives us their addresses.

"Public" here means exactly this, in AWS terms (all UNVERIFIED until probed):
- "Block Public Access" is turned off for these buckets only.
- The bucket policy lets anyone **read** (GetObject) files inside the release folders when they have the exact address.
- Nobody anonymous can **list** the bucket or a folder.
- Nobody anonymous can **write or delete**.
- Only HTTPS requests are allowed.
- Files are encrypted with S3-managed keys (SSE-S3). The KMS option would block anonymous reads.
- Object ACLs are off (bucket owner enforced).

A publish script run by a named person uploads each release. The app reads the full address of its manifest from its `.env` file instead of a GitHub repository name.

Rollout order: QA phones, then UAT phones, then field phones of one state, then the other states.

The safety rules that already protect field phones carry over:
- identity checks;
- required updates;
- the Home lock;
- sync before install;
- the saved offline update.

Goal 5 lists where the new host forces a change to them.

## The Problem

1. **The releases are not eGov's.** They sit in a personal GitHub account. Write access, history and continuity depend on one person.
2. **Anyone can browse and download every release.** The repository is public, so anyone can:
   - list every release;
   - download every APK;
   - read each manifest (server address, tenant);
   - see the full release history.
3. **The host can be throttled when we need it most.** GitHub's Acceptable Use Policy (section 9) allows throttling of file hosting it considers "significantly excessive". About 4,000-5,000 phones per state downloading 67 MB each (about 335 GB per state per release) could reach that. The worst moment would be a required release.
4. **The host decides how a Home lock can end, and some paths are unsafe.** Today a lock ends when:
   - **(a)** the phone reads a release without the lock (intended);
   - **(b)** the manifest answers 404;
   - **(c)** a manifest with a lower version arrives. The phone calls it "up to date" before it checks server and tenant (`digit_installer.dart:127` before `:129-135`), so another state's or UAT's manifest also ends the lock;
   - **(d)** the manifest is "refused" for another server or tenant.
   Paths b-d mean a mistyped path, a deleted file or a hand-uploaded wrong manifest can unlock a whole state. Moving hosts without fixing this turns an operator mistake into a field incident.
5. **The downloader wastes data on weak networks.** This happens today on GitHub too. It does not check the answer to its first request, and after a retry it can count the same bytes twice. A later resume then fails the checksum and the whole 67 MB downloads again. The new host's 403 answers are where this shows. (Code references are in the Technical Plan.)

**What this design does not solve, by choice.**
- "Readable by exact link" stops the public from finding or listing releases.
- It does not stop someone who holds a field phone, or a copied APK, from reading the address inside it and downloading later releases of that state.
- No host can stop that without a login for every download, and a login would stop phones with an expired session from taking a required update.
- The section "Private vs public" at the end compares the two.

## Goals

Each goal has a check. Goals 5, 6, 8 and 12 need app changes, which depend on O2.

1. **No listing.** An anonymous request for a bucket root or any folder returns no list of files. *Check:* `curl` on the root and on a release folder answers 403 with no file names.
2. **Exact-link access only.** Each state and environment has its own release folder with a random name. *Check:* the name carries at least 128 random bits. It appears only in that state's APKs and in a private mapping file whose readers are named (O20).
3. **eGov-owned, named, narrow write access.**
   - Buckets are in eGov's AWS account.
   - Only named publishers can upload, with upload and list rights on their own folder only, and never delete.
   - Anonymous write and delete are refused.
   - Only HTTPS is accepted.
   - Every write is logged, and every change to `manifest.json` is posted to the release chat group.
   *Checks:*
   - a delete with publisher access is refused;
   - an anonymous PUT and DELETE are refused;
   - an `http://` request is refused;
   - a test publish produces a log entry and a post.
4. **Phones never see a half-published release.** The manifest is written last. Before that, the APK is read back from its public address and its sha256 must match. *Check:* the script refuses to write the manifest when the read-back fails.
5. **No single operator mistake unlocks a state.** On the new host:
   - a missing, deleted or unreadable manifest (403, 404, 5xx, bad JSON) changes nothing on the phone;
   - a manifest for another state, server or environment is refused, whatever its version;
   - a Home lock ends only when someone publishes a manifest: a newer release without the lock, or a retire manifest.

   This needs two app changes: the 404 rule for the new host, and the identity check moved before the version check. It also needs the publish script's check that the APK's own address and identity match the release folder.

   *Checks:*
   - device tests while a lock is live, with a 403, a 404 and another state's lower-version manifest: the lock stays;
   - a script test with another state's APK: refused;
   - probe P-2: a missing or deleted manifest answers 403. A2 also makes 404 change nothing.
6. **An emergency stop exists.** Publishing a retire manifest stops a bad release from installing at each phone's next tap or check. *Check:* controller tests for each phone state (no card, card shown, downloading, downloaded and waiting, Home locked, required run waiting). Known limit: an install whose Android confirm screen is already open cannot be stopped.
7. **Existing behaviour is kept.**
   - The identity checks, required updates, Home lock, sync before install, saved offline update, refusal memory and free-space rule behave as today, except for goal 5.
   - The unused "All releases" screen, which calls GitHub's API, is deleted.
   *Checks:*
   - the existing installer tests pass, except those covering the changed lock rules, which are rewritten;
   - a device run of the QA rows in `qa_update_verification_cases.tsv` on a release build.
8. **Downloads resume on weak networks.** The downloader checks the first request's answer, counts each byte once, waits a random extra time between retries and honours `Retry-After`. *Check:* new tests that fail on today's code and pass after the fix; a device run with airplane mode at 50% resumes from the same byte.
9. **Problems are seen, and someone can act.**
   - An outside probe reads every release folder's manifest and its APK's headers every 5 minutes.
   - A bytes alarm on per-minute S3 request metrics has a named owner (O17) and an agreed amount (O18).
   - For a cost spike, the runbook (CUJ 8) blocks the abusing IP addresses first, then downloads of `apk/*` for everyone. **`manifest.json` stays readable**, so a retire or a lock lift still reaches phones.
   - Running downloads fail, and required updates cannot download until the block is lifted (Amit accepted on 2026-12-21).

   *Check:* every alarm fires in a drill on UAT.
10. **No phone is left on GitHub.** If phones already update from GitHub (O1), they are moved by one bridge release, and the GitHub repository stays readable for as long as those phones exist. *Check:* after the bridge, GitHub download counts of the bridge APK match the expected phone count.
11. **The manifest address outlives the oldest APK, and phones can be moved without a new APK.** Decision D1 (Amit, 2026-12-21): the S3 address goes in the APK, plus a "moved to" field in the manifest; the phone saves the moved address (Amit, 2026-12-21, option 1).
    - Each APK's `.env` holds its release folder's plain S3 manifest address.
    - **Moving.** To move phones, publishers leave in the old folder a copy of the new folder's manifest plus `movedTo: <new address>`.
      - The phone follows it only if the target is on an **exact list of spare folders built into the APK**. DevOps creates those folders before the APK is built.
      - The phone follows at most one hop per check.
      - It saves the target, and reads it from then on.
    - **No rebuild.** The installer reads its address through a function, so following a move never interrupts a running download, a required run or an install screen.
    - **Saved data keyed by identity.** The saved update and the saved address are keyed by package + server + tenant, not by the address, so a move never drops a saved required update or its Home lock. (Today the key is the repository name, `update_decisions.dart:92`.)
    - **Fallback.** If the saved address gives no valid manifest for K checks in a row while online (K proposed 30, counted in checks because phone clocks are unreliable), the phone drops it and starts again from the `.env` address.
    - **The old address is never deleted.** "Clear storage", fresh installs from old APKs and phones offline during a move all start from it. The script rewrites the old folder's copy on every later publish or retire, so no phone is left on a stale release.

    *Checks:*
    - the three bucket-keeping protections of Technical Plan section 2 are in place;
    - tests: an allowed `movedTo` is followed and saved; any other is ignored; no loop; a saved required update survives a move; after "Clear storage" the phone reaches the new folder through the old one; the fallback fires after K online failures and not on offline ones.
12. **Load is handled without a host-side limit.**
    - Measured per state: about 8-30 manifest reads per second and about 335 GB per release. S3 allows about 5,500 reads per second per folder (UNVERIFIED).
    - There is no firewall in front of S3, so the app limits itself: a random wait added to sync-tick checks and to retries, and `Retry-After` honoured (A7).
    *Check:* load figures from S3 request metrics after the first UAT release.
13. **Availability and freshness are stated.**
    - Target: the manifest answers 200 on 99.9% of probe runs per month.
    - A phone sees a new manifest within about a minute of a publish. S3 serves the newest copy (UNVERIFIED), and the manifest is uploaded with `Cache-Control: max-age=60`, so a mobile-operator proxy holds it at most that long.
    - A wrongly locked state is unlocked within the time agreed in O19.
14. **Uptake is visible.** Downloads per version per day come from the S3 request logs. *Check:* a release report after each publish. Real installs per version need the app to report its version; that is UNVERIFIED (O21).

## Non-Goals

*   **Hiding the APK from people who hold a phone or a copied APK.** Not possible with any host.
*   **A login for downloads.** It would block required updates for phones with an expired session.
*   **CloudFront, a firewall in front of the bucket, or an eGov domain on the bucket, now.** The switch triggers and their limits are in Future Improvements.
*   **A second region or backup host.** Accepted risk: if S3 in af-south-1 is down while Home is locked, phones stay locked until it is back. The fallback is passing the new APK from phone to phone, which ends the lock at the next app start (UNVERIFIED on a device; test before the first lock-on release).
*   **Staged rollout by percentage.** The manual rollout order (QA, UAT, one state, the rest) limits the damage of a bad release instead.
*   **A signed manifest.** Revisit when more than three people publish, or when CI publishes. Until then, anyone with publisher rights can lock, unlock or retire one state; goal 3 limits who that is and makes every change visible.
*   **Updates from the login screen.** The app checks only after login, today and after this change.
*   **Changes to DIGIT backend services**, including the DIGIT file service.

## Open Questions

Grouped by who answers. Answered questions are removed.

**Decided:**
*   **D1 (Amit, 2026-12-21).** Field APKs find the manifest at the plain S3 address in `.env`. The manifest can carry a "moved to" field so that publishers can move phones without a new APK (goal 11).
    - Rejected options: the manifest on `<state>-hcm.digit.org` through a DevOps ingress route, and a server-config (MDMS) override.
    - Reasons: see Alternatives Considered, and the council files `review-d1cfg-*.md` and `advisor-d1cfg-fable.md`.
*   **D2 (Amit, 2026-12-21).** The phone saves a moved address. This comes with: an installer that reads its address through a function, spare folders named in the APK before it is built, and a fallback to the `.env` address after K online failures (goal 11).
    - Rejected options: "follow from the `.env` address on every check, never save", and "no `movedTo` for now".
*   **D3 (Amit, 2026-12-21).** Reserve one eGov hostname per state now (for example `updates-<state>.<eGov domain>`).
    - DevOps creates the DNS name and keeps it reserved for the life of the oldest APK. Nothing sits behind it until needed.
    - `https://<host>/<spare-folder>/` goes on the allowed `movedTo` list (`UPDATE_MOVE_TARGETS`) of the first field APK, next to the state's spare S3 folders.
    - Before M2 ends, test that the app and the script accept a manifest, `downloadUrl` and read-back on a non-S3 host (UNVERIFIED).
    - Rejected options: an unused `cloudfront.net` distribution, and reserving nothing (switch by a normal release only).


**For Amit:**
*   **O1.** Has any phone outside the team installed a build that updates from GitHub? Which states, roughly how many phones, which repository? The updater code is on `origin/smc-mc-develop`. This decides goal 10.
*   **O2.** May the app change before the move? This covers the address key, the lock rules, the downloader fixes and the client wait, about a week plus tests. Goals 5, 6, 8 and 12 depend on it.
*   **O3.** Is the retire manifest acceptable as the emergency stop? Its limits: it ends every lock and every required update in that state until a fixed build is out, and it cannot stop an install whose Android confirm screen is already open. (Programme owner to confirm.)

**For DevOps:**
*   **O4.** Please confirm the address format, and the reserved eGov hostname per state (D3): `https://<bucket>.s3.af-south-1.amazonaws.com/<folder>/manifest.json`. Field APKs carry it for life (decision D1), so the bucket name is final and the bucket is never deleted. How many spare folders should each state get now? They go on the APK's fixed list of allowed "moved to" targets (A4) and cannot be added later to APKs already built.
*   **O5.** Does eGov's security policy allow "Block Public Access" to be turned off for these buckets? Who approves it? Is it set at account level too? Is there an automatic rule that re-closes public buckets? That would freeze every phone and fail running downloads. If public buckets are refused, the fallback is a private bucket behind CloudFront (see Alternatives).
*   **O6.** One bucket per state with separate UAT and PROD folders, or separate UAT and PROD buckets? Do UAT and PROD builds share a signing key?
*   **O7.** How do publishers upload: a short-lived SSO role or permanent access keys? Can access be upload and list on one folder only, with no delete?
*   **O8.** Bucket names: final and without dots? (A name with dots breaks HTTPS on the S3 address, UNVERIFIED.) Who owns each bucket, and is deletion protection possible?
*   **O9.** Can versioning be turned on, with no expiry rule on APK files? Is there a lifecycle rule for old manifest versions?
*   **O10.** Default encryption: SSE-S3 (works with anonymous reads), not KMS?
*   **O11.** Object ownership set to "bucket owner enforced" (ACLs off)?
*   **O12.** Logging: S3 server access logs or CloudTrail data events, where, and kept how long? The logs hold phone IP addresses.
*   **O13.** Can each write to `manifest.json` raise an event that posts to the release chat group?
*   **O14.** Will the buckets be defined in the Nigeria-DevOps repository, or created by hand?
*   **O15.** Are `kebbi-azm` and `chad-prod` in the same AWS account as the central deployment? Do any data-location rules apply?
*   **O16.** The price per GB of data out of S3 af-south-1, and which account pays.

**For the team lead / programme owner:**
*   **O17.** Who receives the probe and cost alarms, and who may act: on call, or office hours only?
*   **O18.** At what monthly amount should the cost alarm fire?
*   **O19.** If a whole state's Home is locked and we cannot lift it from our side, how long before supervisors pass the new APK from phone to phone?
*   **O20.** Who may read the private file that maps random folder names to states?
*   **O21.** Do field phones' operators, or any device management, block `*.amazonaws.com`? Does the app report its version to the backend anywhere today?
*   **O22 (Amit).** During a long S3 outage, may a required update whose file is already downloaded and verified install offline? Today every update action needs internet (ruling of 2026-12-10).
*   **O23 (DevOps / team lead).** Do two programmes (for example SMC and ITN apps) ever share one state's server and tenant? If yes, the package check (A3) is what keeps their releases apart.
*   **O24 (Amit).** The fallback count K for a dead saved address: 30 online checks in a row (a few days of normal use)?
*   **O25 (Amit).** Ship a manifest-signing public key in the first field APK now, even if signing starts later? Otherwise older APKs can never verify signed manifests.
*   **O26 (DevOps).** If the AWS account or bucket ownership ever moves (for example a programme handover), what keeps the bucket names alive? Field APKs need them for life.

--------------------------------------------------------------------------------

## Critical User Journeys (CUJs)

### CUJ 1: QA and UAT test a release
*   **Given**: a QA or UAT build whose `.env` holds that state's UAT manifest address; the UAT folder holds release N.
*   **When**: the publisher publishes N+1 to the UAT folder, and a tester opens Home.
*   **Then**: the card offers N+1; download, checks and install work as today; the release chat group shows the manifest change.

### CUJ 2: A field worker takes a normal update
*   **Given**: a field phone on release N, logged in, online.
*   **When**: N+1 is published to that state's PROD folder.
*   **Then**: the phone offers N+1 on its next check: Home open, the 10-minute sync tick, or "Check for updates". The download resumes across network drops; the APK is verified and installed.

### CUJ 3: A required release with Home locked
*   **Given**: N+1 is published with `requiredBelowVersionCode` N+1 and `lockHome: true`.
*   **When**: a phone on N checks.
*   **Then**: as today:
    - Home is locked except Sync, the card and the side menu;
    - the user's records sync first;
    - the update installs in one tap;
    - the lock ends when the phone runs N+1.

### CUJ 4: A bad release is halted
*   **Given**: N+1 is broken, and phones are taking it.
*   **When**: the publisher publishes a retire manifest.
*   **Then**: the effect depends on the phone's state:
    - **No card:** the phone sees nothing new.
    - **Card shown:** a tap answers "no longer offered".
    - **Download running:** it finishes; the install step asks again and stops (online only, because every update action needs internet today).
    - **Locked phone:** unlocked at its next check.
    - **"Open install screen":** asks again first (A6).
    - **Android confirm screen already open:** cannot be stopped.

    A fixed N+2 follows. Its version must be above the highest ever published in this state.

### CUJ 5: A wrong lock is lifted
*   **Given**: a release was published with `lockHome` by mistake.
*   **When**: the publisher publishes a retire manifest, or a newer release without the lock.
*   **Then**: locked phones unlock at their next check (locked phones always check).

### CUJ 6: Phones are moved to a new folder
*   **Given**:
    - phones read folder F1;
    - F2 was created by DevOps before the APK was built, and is on the APK's allowed list (A4).
*   **When**: the publisher runs the script's move mode:
    1. Publish the **same** APK and manifest into F2. The bytes and sha256 are unchanged, so phones download nothing again.
    2. Replace F1's manifest with a copy of F2's manifest plus `movedTo: <F2 address>`.
*   **Then**:
    - At its next check, each phone reads F1, sees the same release, follows `movedTo` once, checks F2's manifest (identity must match), saves F2 and reads only F2 from then on.
    - A phone that refuses the move still sees the same release.
    - On every later publish or retire in F2, the script also rewrites F1's copy, so refusing phones are never left on a stale or retired release.

### CUJ 7: "Clear storage" or a fresh install after a move
*   **Given**: phones were moved from F1 to F2.
*   **When**: a user clears storage, or installs an old APK that still points at F1.
*   **Then**: the phone reads F1, follows `movedTo` to F2, and saves it again.

### CUJ 8: Cost spike
*   **Given**: the bytes alarm fires (someone downloads in a loop).
*   **When**: the alarm owner follows the runbook.
*   **Then**: the runbook steps are, in order:
    1. Block the abusing IP addresses in the bucket policy. Many phones can share one carrier IP, so check the access logs first.
    2. If the spike continues, deny downloads of `apk/*` for everyone.
       - `manifest.json` stays readable, so a retire or a lock lift still reaches every phone.
       - Running downloads fail, and new required updates cannot download until the block is lifted (accepted, Amit 2026-12-21).
    3. Never block `manifest.json`.
    4. Lift the block, then post in the release chat group.

### CUJ 9: S3 is down while Home is locked
*   **Given**: Home is locked on a state, and S3 in af-south-1 is unreachable.
*   **When**: field work must continue.
*   **Then**:
    - Phones freeze, and the lock stays.
    - After the time agreed in O19, supervisors pass the new APK from phone to phone. Android accepts it because it has the same key and a higher version, and the lock ends at the next app start (UNVERIFIED on a device; drill before the first lock-on release).

### CUJ 10: A wrong manifest is uploaded by hand
*   **Given**: someone writes another state's, another programme's or UAT's manifest into a PROD folder, outside the script.
*   **When**: phones check.
*   **Then**:
    - Phones refuse it whatever its version: package, server and tenant are checked before the version (A3).
    - A refusal changes nothing on the new source, and a lock stays (A2).
    - The release chat group shows the write, and a person restores the right manifest from its previous version.

--------------------------------------------------------------------------------

## Technical Plan (Architecture)

### 1. Overview diagram

```text
publisher (named person, short-lived role: put + list in own state's folders, no delete)
   |  tools/s3_publish.sh  (modes: publish | retire | move)
   v
S3 bucket per state (af-south-1, opt-in region), e.g. Kebbi:
   <uat-folder>/  <prod-folder>/  <spare-folder-1>/ ...   (random names; or UAT/PROD buckets, O6)
      manifest.json                      public read; overwritten on publish / retire / move
      apk/<versionCode>-<sha256>.apk     public read; written once, never changed or deleted
   _register/<folder>/<versionCode>.json NOT public: one entry per release, written once
   policy: anonymous GET only on <folder>/manifest.json and <folder>/apk/*, HTTPS only;
           no anonymous list / write / delete; DeleteBucket denied
      ^
      | HTTPS GET (no login, no key); User-Agent carries app version (A9)
phone: .env UPDATE_MANIFEST_URL = https://<bucket>.s3.af-south-1.amazonaws.com/<folder>/manifest.json
       saved address (after a movedTo to an allowed target) is used instead, until it fails
       K times in a row while online; then back to the .env address
outside probe every 5 min ---> alarms (S3 request metrics) ---> owner (O17)
every manifest.json write ---> release chat group (O13)
```

### 2. Bucket setup (DevOps)

All UNVERIFIED until probe P-6.

*   **Region:** af-south-1. It is an opt-in region; confirm it is enabled for the account.
*   **Block Public Access.** Of the four settings, only "block public bucket policies" and "restrict public buckets" are off. The two ACL settings stay on.
*   **Bucket policy:**
    - **Allow** `s3:GetObject` to everyone only on `<folder>/manifest.json` and `<folder>/apk/*` of each release folder.
    - **Deny** any request without HTTPS (`aws:SecureTransport` false).
    - **Deny** `s3:DeleteBucket` and `s3:PutBucketPolicy` to everyone except a named break-glass admin role.
    - **Never grant** `s3:ListBucket` to anyone anonymous, so a missing file answers 403.
    - **If S3 supports it:** require conditional writes on `apk/*` and `_register/*` (condition key `s3:if-none-match`), so "written once" does not depend on the script (UNVERIFIED, P-5).
*   **Keeping the bucket alive.** S3 has no "deletion protection" switch, so we combine three things:
    - the Deny on `DeleteBucket`;
    - an AWS Organizations rule (SCP) denying `DeleteBucket` on these buckets, if eGov uses Organizations;
    - Object Lock on one small "keep" object, which stops the bucket being emptied and deleted.
    All three are UNVERIFIED. The name must never be released, because anyone could create it again.
*   **Publisher role (one per state):**
    - `s3:PutObject`, `s3:GetObject` and `s3:GetObjectVersion` on its state's folders and `_register/`;
    - `s3:ListBucket` limited to those prefixes;
    - an explicit Deny on `s3:DeleteObject`, `s3:DeleteObjectVersion`, `s3:PutBucketPolicy`, `s3:PutBucketVersioning` and `s3:PutLifecycleConfiguration`.
    - Short-lived (SSO or assumed role), never permanent keys (O7).
*   **Versioning** on. No expiry on `apk/` or `_register/`; old manifest versions may expire after 90 days.
*   **Encryption:** SSE-S3. Not KMS, which refuses anonymous reads.
*   **Object ownership:** bucket owner enforced.
*   **Monitoring:**
    - S3 request metrics (CloudWatch, per minute) on each folder: requests, 4xx, 5xx, bytes downloaded. Alarms use these; billing data lags by hours.
    - Server access logs, kept 90 days (O12). They hold phone IP addresses and are used to find abusing IPs.
    - An event on each `manifest.json` write posts to the release chat group (O13).
*   **Naming:**
    - bucket name final, no dots (O8);
    - folder names random, 26+ base32 characters;
    - **spare folders** created now and named in the APK's allowed list (A4);
    - the folder-to-state mapping in a private file (O20).
*   **Infrastructure as code:** the Nigeria-DevOps repository, if DevOps agrees (O14).

### 3. Files

| File | Public | Written | Headers |
|---|---|---|---|
| `<folder>/manifest.json` | read | publish, retire, move; `If-Match: <live ETag>` so two publishers cannot overwrite each other (UNVERIFIED, P-5) | `Content-Type: application/json; charset=utf-8`, `Cache-Control: max-age=60` |
| `<folder>/apk/<versionCode>-<sha256>.apk` | read | once, `If-None-Match: *` | `Content-Type: application/vnd.android.package-archive`, `Cache-Control: max-age=31536000, immutable` |
| `_register/<folder>/<versionCode>.json` | no | once per release or retire, `If-None-Match: *` | copy of the manifest, publisher, time |

### 4. Manifest format changes

Existing fields stay. The certificate field is **not** renamed (see Alternatives). The phone's pin stays off, because on some phones Android returns no certificate and the pin would refuse the update (`digit_installer.dart:229-233`; `tools/test/github_publish_test.sh:190`).

*   **`movedTo` (new, optional):**
    - The https address of another folder's manifest.
    - Followed only to an address on the APK's allowed list (A4).
    - A moved manifest is a full copy of the target's current manifest plus `movedTo`, so a phone that refuses the move sees the same release.
*   **`retiredVersionCode` (new, optional):** in retire manifests, for the register.
*   **Identity fields in every manifest:** package, certificate, `baseUrl` and `tenantId`, including retire and moved manifests. The phone now checks package, server and tenant (A3).
*   **Retire manifest content:**
    - `version: "retired"`, `versionCode: 0`;
    - a `downloadUrl` that answers 403;
    - `sha256` of 64 zeros;
    - the identity fields and `retiredVersionCode`.
    The script parses it back before writing.

### 5. Publish script: `tools/s3_publish.sh`

The script keeps every check of `tools/github_publish.sh` that comes before the upload:
- identity read from the built APK;
- comparison with the live manifest;
- the "required?" and "lock Home?" questions;
- the stop on a live lock when unattended;
- dry-run;
- the bash test suite.

It needs a recent AWS CLI using `s3api` for conditional writes (P-5).

**Publish to folder F:**
1. **Checks.**
   - Today's checks.
   - **Register:** the version code must be above the highest entry in `_register/` for F **and every folder that moved into F**.
   - **Address:** the APK's own manifest address must be F, or a folder whose manifest says `movedTo: F`. The live manifest must parse with matching identity.
   - **Allowed list (from M2, PROD folders):** the APK's built-in list must contain every spare folder of this state and the D3 hostname.
2. **Upload the APK** with `If-None-Match: *`. If the same key already holds the same sha256 (a re-run), skip.
3. **Read the APK back** through its public address:
   - HEAD gives 200 with the right length;
   - the first and last byte ranges give 206;
   - the full sha256 matches.
4. **Write the register entry.** If an identical one exists (a re-run), skip.
5. **Write `manifest.json`** with `If-Match` on the live ETag.
6. **Rewrite the copy in every folder that moved into F**, with the same content plus its `movedTo`.
7. **Read every written manifest back** through its public address until it shows the new version (maximum 5 minutes).
8. **Post** to the release chat group (unless the S3 event does).

**Re-running** after a failure in steps 5-8 is safe: steps 2 and 4 skip what exists, and step 5 uses the ETag it reads now.

**Retire F:** checks, then steps 4-8 with the retire manifest (identity fields from the live manifest).

**Move F1 to F2:**
1. Checks: F2 is empty, and F2 is on the allowed list of every APK version still in use (from the register).
2. Publish the current F1 release into F2: same APK bytes, same manifest.
3. Write F1's manifest as the moved copy.
4. Read both back.
5. **Refuse** if F2's manifest already has `movedTo`. That prevents loops.

**Undo a move:** remove `movedTo` from F1. Phones that already saved F2 keep it, so undo also needs F2 moved back with a fresh spare folder, never by pointing two folders at each other.

**Never:** delete, edit a live manifest by hand, or publish below the register.

### 6. App changes (`apps/health_campaign_field_worker_app/lib/installer/`, `lib/utils/environment_config.dart`)

*   **A1. Manifest address key.**
    - New `.env` key `UPDATE_MANIFEST_URL` in `environment_config.dart`: https only, a host, no user-info. Anything else means updates are off.
    - If it is set, it wins. `UPDATE_RELEASE_REPO` is used only when it is empty: a GitHub bridge build carries both keys, because `github_publish.sh:130-134` needs the repo key.
    - Three places that only know GitHub accept either key: `_start` (`app_update_controller.dart:508`), the side-menu item (`authenticated.dart:653`) and `usableSavedUpdate`.
*   **A2. Source-aware lock rules.** When the source is `UPDATE_MANIFEST_URL`:
    - 404, 403, 5xx, parse failure and "refused" (manifest or downloaded APK) all change nothing;
    - no lock ends;
    - the saved update is not forgotten (no `_forgetSaved` on `notFound` or `refused`).
    For a GitHub source, today's rules stay. The tests "404 ends the lock" (`app_update_controller_test.dart:2734`) and "refused ends the lock" (`:2746`) are split per source.
*   **A3. Identity before version.** `fetchLatest` checks package, server and tenant before it compares versions (today the version comes first: `digit_installer.dart:127` before `:129-135`). The manifest's package field becomes part of `UpdateManifest`. A manifest of another state or programme is then "refused", never "up to date".
*   **A4. Follow `movedTo`.**
    - **Allowed list:** a `.env` key `UPDATE_MOVE_TARGETS` holding exact `https://host/folder/` entries: the state's spare S3 folders and the reserved eGov hostname's spare folder (D3), from DevOps (O4). Matching uses the parsed host and whole path segments, not a text prefix.
    - The phone follows at most one hop per check, and never follows a `movedTo` found at the target in the same check.
    - It saves the target only after the target's manifest parses with matching identity.
    - **The installer reads its manifest address through a function** (a change to `DigitInstallerConfig` in `packages/digit_installer`), not a fixed field. That way following a move never rebuilds the installer, never orphans a running download, a required run or an open confirm screen, and keeps `_lastFilePath` and `_lastManifest`.
    - **Fallback:** if the saved address gives no valid manifest for K checks in a row **while online** (K proposed 30, a few days of normal use; counted in checks, not days, because phone clocks are unreliable), the phone drops it and starts again from the `.env` address.
*   **A5. Saved data keyed by identity.** The saved update and saved address are keyed by package + server + tenant, not by repository name (`update_decisions.dart:75-92`), so a move keeps a saved required update. The first start on the new build forgets a GitHub-era saved update once.
*   **A6. Re-check at "Open install screen".** `openInstallConfirmation` (`app_update_controller.dart:751-754`) asks the server before reopening Android's screen, and stops if the release is no longer offered. The re-check goes in that path itself, because `_apply` returns early while a run is active. Subject to O3.
*   **A7. Client pacing.** Chunk retries wait a random time (2-3× growing); `Retry-After` is honoured, capped at 10 minutes; no chunk retry on 4xx other than 408 and 429.
*   **A8. Delete** `releases_page.dart`. Nothing imports it, and it calls GitHub's API.
*   **A9. Version in `User-Agent`.** Manifest and APK requests carry `HCM/<versionName> (<versionCode>)`, so the access logs show which versions phones run (goal 14).

### 7. Downloader changes (`packages/digit_downloader`, Dart and Kotlin)

*   **E2. Check the HEAD answer.** A non-2xx answer ends the download with that status and keeps the partial file. Today:
    - the Dart engine reopens the file and cuts it to the error page's size (`digit_downloader.dart:135-138`);
    - the Kotlin engine reads the wrong size and can delete the partial file (`BackgroundDownloadService.kt:415-443`).
*   **E3. Count each byte once on retry.** A retry starts from the last byte written and counts only new bytes, in both engines (`BackgroundDownloadService.kt:619-631`, `chunk_worker.dart:40-79`).
*   **E4. A ranged request must get 206.** Both engines accept 200 for a ranged request (`chunk_worker.dart:63-65`, `BackgroundDownloadService.kt:655-657`). A 200 means "whole file", which would be written at the chunk's position and corrupt the file. A 200 now restarts as a single stream from byte 0.

### 8. Lock safety on the new source

| What the phone reads | Today (GitHub) | New source |
|---|---|---|
| Newer release without lock | lock ends | lock ends (intended) |
| Retire manifest (right identity) | lock ends | lock ends (intended) |
| Lower version, other state / programme / UAT | lock ends ("up to date") | refused, nothing changes (A3 + A2) |
| Other identity, higher version | refused, lock ends | refused, nothing changes (A2) |
| Right manifest, but downloaded APK refused (other key or identity) | lock ends (`isHomeLocked(refused:)`) | nothing changes; card shows the refusal (A2) |
| 404 | lock ends | nothing changes (A2) |
| 403, 5xx, timeout, bad JSON | nothing changes | nothing changes |
| `movedTo` to an allowed address | n/a | follows; the new place decides |
| `movedTo` to any other address | n/a | ignored; same release as before |
| Newer APK passed by hand and installed | lock ends at next start | same |

### 9. Consistency, availability, load, cost

*   **Consistency.**
    - The manifest is written last, after a read-back, so a phone never sees a manifest whose APK is missing.
    - S3 serves the newest manifest right after a write (UNVERIFIED, documented read-after-write).
    - APK files never change, so a resumed download never mixes two files.
    - Moved copies are rewritten in the same run as their target.
*   **Availability.**
    - When S3 cannot answer, phones freeze. The cost is that a lock cannot be lifted and a required update cannot start.
    - Target: the manifest answers 200 on 99.9% of probe runs per month.
    - The real limit is the time to lift a wrong lock (O19).
*   **Load per state.**
    - Up to about 30 manifest reads per second at peak: Home opens and locked phones are not limited to once per 10 minutes. S3's limit is about 5,500 GET/s per prefix (UNVERIFIED).
    - About 335 GB per release; peak about 20,000 open connections.
*   **Throttling.**
    - There is no firewall on S3. Pacing is client-side (A7).
    - The server brakes are bucket-policy denies (CUJ 8). They answer 403, which the downloader treats as final.
*   **Cost.**
    - At about 0.15 USD/GB out of af-south-1 (UNVERIFIED, O16): about 50 USD per state per release, about 900 USD for all 18 states.
    - A download loop at 1 Gbit/s for a day is about 10 TB, about 1,500 USD. The bytes alarm (per-minute metrics) and its owner exist for this (O17, O18).

### 10. Failure modes

| Failure | What phones do | How we see it | First action |
|---|---|---|---|
| S3 down, 5xx, timeout | freeze; lock stays; downloads restart 3 times, then "Try again" | probe | wait; past O19, pass the APK by hand |
| Wrong policy (403 everywhere) | manifest: freeze; APK: download fails for good | probe, 4xx metric | restore the policy from version control |
| Org rule re-closes the public bucket | same, on every phone | probe | security exception (O5) |
| Bucket deleted and name taken by someone else | could serve manifests to old APKs: lock, unlock, retire (not install: signing key) | probe | prevented by the three protections in section 2 |
| Saved address dies after a move | freeze; after K online failures, back to the `.env` address | probe on all folders | fix the folder; F1 copy is current (script step 6) |
| Bad release | phones take it at the next check | QA, downloads per version | retire, then a fixed higher build |
| Lock published by mistake | state locked within minutes | field reports | retire, or a newer release without the lock |
| Wrong manifest uploaded by hand | refused, freeze | chat group post | restore the previous manifest version |
| Manifest names a missing APK | card shown; download fails for good | prevented by read-back | keep the read-back mandatory |
| Publisher access stolen | can lock, unlock, retire or move this state; cannot install code | chat group post, logs | cut the role, restore the manifest |
| Folder address leaked | anyone can download; costs money | bytes alarm | CUJ 8 |
| Two publishers at once | second manifest write fails | script error | run again |
| Wrong clock on phone or laptop | no effect: nothing is time-signed; fallback counts checks, not days | — | — |

### 11. Probes before building (each under an hour, on a test bucket in af-south-1)

*   **P-1.** HEAD and ranged GET on a public object: status, `Content-Length`, `ETag` (stable), `Accept-Ranges`, 206 for a range.
*   **P-2.** Missing key: 403, not 404. Bucket root, folder and `_register/`: no listing, no read.
*   **P-3.** A release build on the moto e13, pointed at a test folder:
    - full download;
    - airplane mode at 50%;
    - app killed mid-download;
    - resume from the same byte.
*   **P-4.** A new manifest is seen by a phone on mobile data within about a minute.
*   **P-5.** Conditional writes (`If-None-Match: *`, `If-Match`) and the policy condition keys, in af-south-1, with the publisher's CLI.
*   **P-6.** Block Public Access with only the two policy settings off: anonymous PUT and DELETE are refused; `http://` is refused; `DeleteBucket` is refused for the publisher.
*   **P-7.** Fetch from a field SIM in one state: is `amazonaws.com` reachable?
*   **P-8.** The price per GB out of af-south-1 (O16, O18).

### 12. Runbooks needed before the first field release (one page each)

1. Publish.
2. Retire and roll forward.
3. Lift a wrong lock.
4. Move phones, and undo a move.
5. Phones get 403.
6. S3 down while locked (pass the APK by hand).
7. Cost spike (CUJ 8).
8. Publisher access stolen.
9. Add a state, folder or spare folder.
10. Bridge release from GitHub (only if O1).

### 13. Milestones and go/no-go gates

The commit order, effort and blockers are in the Detailed Implementation Plan.

*   **Start now:**
    - downloader fixes E2-E4;
    - failure fields;
    - A3;
    - deleting the dead screen;
    - extracting the shared script functions.
    QA checks the downloader fixes on today's GitHub source.
*   **M1, QA/UAT:**
    - A1, A2, A5, A6, A7, A9;
    - the script's publish and retire.
    The allowed-list check is not part of M1.
*   **M2, before any field APK:**
    - A4 (`movedTo`, provider, fallback);
    - the script's move mode and the allowed-list check (PROD folders);
    - A10 if O25 = yes;
    - runbooks and drills.
*   **M3, field:**
    0. the first APK with the S3 address reaches phones, by bridge release (if O1) or the campaign-start install;
    1. a normal release;
    2. a required release;
    3. a lock-on release;
    4. the other states.

| Gate | Must be true |
|---|---|
| **Build the first field APK** (its values are permanent) | `UPDATE_MANIFEST_URL`, `UPDATE_MOVE_TARGETS`, K and the O25 decision read back from the built APK by a second person; O5 exception in writing, with a policy-change alarm; P-7 passed in that state; D3 hostname reserved; spare folders exist; PROD bucket protections in place |
| **M3 step 1, normal release** | an update from a build with the new code to the next build passes on UAT on the device matrix; retire, move, hand-passed APK and cost-brake drills passed; alarms have named owners; runbooks reviewed |
| **Step 1 to 2, and 2 to 3** | numbers set by the team lead, for example: at least 90% of active phones on the new version within 7 days (access logs, A9); download failures under 1%; no full re-download after a resume; probe at target; one retire rehearsed on a spare folder |
| **Each further state** | the same checks for that state; P-7 is per state and operator |

--------------------------------------------------------------------------------

## Alternatives Considered

### Alternative A: Stay on a public GitHub repository (personal, or moved to an eGov organisation)
*   **Pros:**
    - works today, and the publish script exists;
    - GitHub states no bandwidth limit for release files;
    - nothing to set up in AWS.
*   **Cons:**
    - anyone can list and download every release;
    - GitHub may throttle "significantly excessive" use (Acceptable Use Policy, section 9);
    - its "latest" can lag a publish by about 20 s.
*   **Reason for rejection:** Rejected by author: releases must not be listable by the public. An eGov-owned repository would fix ownership, but not listing.

### Alternative B: Private GitHub repository with a token in the APK
*   **Pros:** the repository is not listable.
*   **Cons:**
    - the token is readable from any APK and reads every release;
    - all phones share one 5,000 requests per hour limit;
    - the token belongs to a person's account, and some token types expire.
*   **Reason for rejection:** Rejected by author: not private in practice, and it fails at 4,000-5,000 phones per state.

### Alternative C: Private bucket behind CloudFront, with an eGov domain and a firewall
This was the council's round-2 pick.
*   **Pros:**
    - the bucket stays fully private (Block Public Access on);
    - an eGov web address that can outlive any bucket;
    - an edge cache;
    - firewall rules that can answer 429, which the downloader retries;
    - geo-restriction is possible;
    - CloudFront logs and metrics.
*   **Cons:**
    - more to set up: a distribution, origin access control, a certificate in us-east-1, DNS and the firewall;
    - firewall fees;
    - per-IP rate rules also slow real phones that share a carrier IP.
    - A 60-second cache needs no invalidation step, so cache freshness is not a real con.
*   **Reason for rejection:** Rejected by author for now: "simpler and faster" (Amit, 2026-12-21). Note that the field APK address decides whether a later switch is possible at all (see "Private vs public").

### Alternative C-lite: Private bucket behind CloudFront on its default `*.cloudfront.net` name
*   **Pros:** the bucket stays private, and there is no certificate, DNS or firewall work. It is close to the public bucket in setup effort.
*   **Cons:**
    - the `cloudfront.net` name is AWS's, and permanent in APKs like a bucket name (whether a deleted distribution's name can be reused is UNVERIFIED);
    - it adds one AWS service to run.
*   **Reason for rejection:** Rejected by author for now with Alternative C. It is the cheapest exit if O5 is refused.

### Alternative D: Short-lived signed links from a backend, or the DIGIT file service
*   **Pros:** downloads could require a login. The file service already exists, and its bucket is private.
*   **Cons:**
    - a link signed for GET is likely refused for the downloader's first HEAD request (UNVERIFIED);
    - links expire during long downloads (1 hour for file-service links on central PROD), and the downloader treats 403 as final;
    - with a login, phones with an expired session could not take a required update;
    - the file service has no fixed address for a manifest;
    - its direct download endpoint copies the whole file to a pod per request.
*   **Reason for rejection:** Rejected by author: it breaks the downloader and the required-update design. The full file-service analysis is in "Could the DIGIT file service (filestore) host the updates?" below.

### Alternative E: Stream downloads through the DIGIT gateway
*   **Pros:** reuses existing login and routing.
*   **Cons:**
    - about 1.5 Gbit/s on a release morning through the same path as sync (derived: 335 GB over about 30 minutes for one state; UNVERIFIED as a peak);
    - new gateway timeouts and limits to tune.
*   **Reason for rejection:** Rejected by author: it puts sync at risk on release day.

### Alternative F: Public bucket with listing allowed
*   **Pros:** the simplest policy.
*   **Cons:** anyone can list every APK, the same exposure as GitHub.
*   **Reason for rejection:** Rejected by author: read by exact link only (Amit, 2026-12-21).

### Alternative G: S3 static website endpoint
*   **Pros:** it can use a custom name.
*   **Cons:** HTTP only, and the app allows no plain HTTP; anyone on the network path could change the manifest.
*   **Reason for rejection:** Rejected by author: plain HTTP is unsafe and blocked on the phones.

### Alternative H: Serve `manifest.json` from `<state>-hcm.digit.org` through an ingress route (D1 option)
*   **Pros:** every APK already carries this domain, and DevOps could move phones at once.
*   **Cons:**
    - DevOps must own the route for the life of the oldest APK;
    - an ingress with no matching route answers 404;
    - updates depend on the cluster.
*   **Reason for rejection:** Rejected by author (D1).

### Alternative I: Take the manifest address from server config (MDMS) (D1 option)
*   **Pros:** phones can be re-pointed with the config tools the team already uses.
*   **Cons:**
    - app-level config is fetched only when the app's local cache is empty (`_loadOfflineData`, `app_initialization.dart:214-231`);
    - flow config (FormConfig) is per campaign and refreshes only at login or after an update;
    - anyone who can edit that config could move a state's phones;
    - the updater would depend on the config loading it may need to repair.
*   **Reason for rejection:** Rejected by author (D1).

### Alternative J: Other `movedTo` designs (D2 options)
*   **"Follow from the `.env` address on every check, never save."** No saved state, but the old folder decides on every check.
*   **"No `movedTo` for now."** Least code, but any move needs a new APK, and a 67 MB download per phone.
*   **Reason for rejection:** Rejected by author (D2): save the moved address, with the fixes in goal 11.

### Alternative K: A key in the APK, checked by the bucket policy or CloudFront
*   **Pros:** a link seen on its own (screenshot, chat) would not download. A bucket policy can check a request header such as `User-Agent` or `Referer`.
*   **Cons:**
    - the key is readable from any APK;
    - it can only ever be added, never removed, because old builds keep their key for life;
    - it leaks through a public bridge APK.
*   **Reason for rejection:** Rejected by author: no real protection against anyone holding an APK, and a permanent maintenance cost.

### Alternative L: Rename the manifest certificate field so the phone's pin runs
*   **Pros:** a certificate check before download.
*   **Cons:**
    - when Android returns no certificate for the downloaded APK, the pin refuses the update (`packages/digit_installer/lib/src/digit_installer.dart:229-233`; this happens on some Android versions, UNVERIFIED which);
    - the current choice is tested (`tools/test/github_publish_test.sh:190`);
    - the installed-certificate check (`:576-579`) is also skipped when either certificate is missing, so Android's own signature check is the final guard.
*   **Reason for rejection:** Rejected by author: it would block updates on those phones.

### Alternative M: Keep "404 ends the lock" on the new host, or give list rights so that a missing file answers 404
*   **Pros:** same rules as GitHub builds today.
*   **Cons:** a deleted file, a mistyped path or a wrong upload would unlock a whole state.
*   **Reason for rejection:** Rejected by author: on the new host a lock ends only through a published manifest (goal 5, A2).

### Alternative N: Two buckets (PROD and non-PROD) with a folder per state
*   **Pros:** fewer buckets, and a hard line between PROD and non-PROD.
*   **Cons:** one policy mistake touches every state.
*   **Reason for rejection:** Rejected by author: one bucket per state (Amit, 2026-12-21). UAT vs PROD inside a state is open (O6).

### Alternative O: Google Play (managed), a device-management tool, or Firebase App Distribution
*   **Pros:** an existing update channel with its own hosting.
*   **Cons:**
    - field phones are shared, and may have no Google account or Play access (UNVERIFIED);
    - no MDM is known on field phones (O21);
    - Firebase App Distribution needs a named tester per person and is meant for testing;
    - none of them gives the app's required update, Home lock or sync-before-install.
*   **Reason for rejection:** Rejected by author: it would not keep the app's own update rules.

### Alternative P: Other storage features
*   **Cloudflare R2 mirror:** lower data-out cost, but another vendor outside eGov's account, and a second address in APKs. Rejected: not in eGov infra.
*   **S3 Access Points:** separate public and publisher access paths. Possible later; no gain for one public read path now.
*   **Requester Pays:** every request must be signed by a paying AWS account; phones have none. Rejected.
*   **Transfer Acceleration:** speeds long-distance uploads; it does not help phones in the same region. Rejected.
*   **S3 Object Lambda:** needs signed requests. Rejected.

--------------------------------------------------------------------------------

### Future Improvements

*   **CloudFront in front of the bucket** (Alternative C or C-lite).
    - **What it can and cannot do once field APKs exist:** field APKs read the old S3 address for life (goal 11). The old bucket therefore stays publicly readable (at least each folder's `manifest.json` and `apk/*`) for as long as such APKs exist. CloudFront then protects only phones that moved to it.
    - **When `movedTo` can carry phones to it:** only if the phones can still read the old address. That holds for a cost or abuse reason. It does **not** hold if security closes the public bucket, or if operators block `amazonaws.com`. Those two are therefore go/no-go checks **before the first field APK** (O5, probe P-7; milestone M2), not later triggers.
    - **Switch triggers after M2:**
      - more than 2 cost or abuse incidents in a quarter;
      - data-out cost above the O18 amount for 2 months in a row;
      - a need for geo-restriction.
    - The CloudFront address is the reserved eGov hostname on the APKs' allowed list (D3): DevOps puts CloudFront behind it, then publishers leave `movedTo` in the old folders.
*   **Signed manifest:** a manifest signed with a key whose public half ships in the APK, so that whoever can write the bucket can no longer lock or unlock a state. Like the allowed list, the key must ship before APKs reach the field, or older APKs stay unprotected for life (O25). Do it when more than three people publish, or when CI publishes.
*   **Staged rollout:** a share of phones first, by a stable per-device hash. Required releases would ignore it.
*   **Downloads that need a login:** only if a former worker getting later versions becomes a real problem. It conflicts with required updates for phones with an expired session.
*   **A second region:** only if the DIGIT backend itself moves to two regions.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Rules for every commit:
- Tests are written to fail first.
- Each commit gets a mutation check: one-line changes to the new logic must turn a test red.
- Each commit gets a per-test comparison against the parent commit, for the app **and** the two packages, showing no other result changed.
- No commit without Amit's go-ahead.

Paths are relative to the repository root. Line numbers are at 76ca7f635.

### Commit order

Ordered by risk: host-independent fixes first, nothing irreversible before M2.

| # | Commit | Milestone | Depends on | Ships alone |
|---|---|---|---|---|
| 1 | Downloader E2 + E3 + E4, Dart engine | start now | — | yes |
| 2 | Downloader E2 + E3 + E4, Kotlin engine (pure job class extracted first if it needs an Android `Context`, UNVERIFIED) | start now | — | yes |
| 3 | Status code and `Retry-After` carried through the failure layers (downloader, bridge, installer) | start now | 1, 2 | yes |
| 4 | A3 identity before version, with `packageName` | start now | — | yes |
| 5 | A8 delete `releases_page.dart` and `githubReleasesApiUrl` | start now | — | yes |
| 6 | Extract `tools/lib/release_common.sh` (pure move; `github_publish_test.sh` unchanged and green) | start now | — | yes |
| — | **QA run of commits 1-4 on today's GitHub source**, so an engine fault is never confused with a host fault | start now | 1-4 | — |
| 7 | A1 update source (`UPDATE_MANIFEST_URL`) + side-menu item | M1 | 4 | yes |
| 8 | A5 saved data keyed by identity | M1 | 7 | yes |
| 9 | A2 source-aware lock and refusal rules | M1 | 7, 8 | yes |
| 10 | A6 re-check at "Open install screen" | M1 | — | yes |
| 11 | A7 pacing (chunk retries + automatic check wait) | M1 | 3 | yes |
| 12 | A9 `User-Agent` with version | M1 | — | yes |
| 13 | `tools/s3_publish.sh` publish (register, address check, read-back, conditional writes) | M1 | 6 | yes |
| 14 | `tools/s3_publish.sh` retire | M1 | 13 | yes |
| 15 | A4a manifest address through a provider (package) + up-to-date result carries `movedTo` | M2 | 4 | yes |
| 16 | A4b follow and save `movedTo`, allowed list, fallback after K | M2 | 8, 9, 15 | yes |
| 17 | `tools/s3_publish.sh` move mode + allowed-list check (PROD folders) | M2 | 13 | yes |
| 18 | A10 manifest signature check, only if O25 = yes | M2 | 15 | yes |

Commits 1-6 need no DevOps answer and can start now. If O5 is later refused, all app and downloader work is reused unchanged behind CloudFront (Alternative C-lite), so starting is safe.

### Effort and blockers

Estimates are the advisor's, for one developer; not measured.

| Milestone | Effort | Owner | Blocked by | Blocks |
|---|---|---|---|---|
| Start now (commits 1-6) | 5-6 days | app team | — | M1 |
| M1 (7-14) + QA | 10-12 days | app team, QA | O2, O4 (format), O6, O7, O13; probes P-1, P-2, P-5; UAT buckets and roles | M2 |
| M2 (15-18) + drills | 10-12 days (+3-4 if O25 = yes) | app team, DevOps | O3, O24, O25, spare-folder names, D3 hostname | field gate |
| Field gate | calendar time | DevOps, security, team lead | O5 (may take weeks), P-7, PROD buckets, O17-O20, O22 | M3 |
| M3 | at least 1 week of soak per step | team lead | gate table | — |

O1 is needed by M2. It decides how the first field APK reaches phones (M3 step 0).

### Target Files to Create/Modify

#### App: `apps/health_campaign_field_worker_app/`

##### 1. `lib/utils/environment_config.dart` (Modify)
*   **Type / Scope:** build-time configuration (`.env` keys).
*   **Proposed Changes:**
    - Add `UPDATE_MANIFEST_URL` (commit 7).
    - Add `UPDATE_MOVE_TARGETS` (comma-separated `https://host/folder/` entries) and `UPDATE_MOVE_FALLBACK_CHECKS` (default 30; QA builds use 3 so a tester can trigger the fallback) (commit 16).
    - Keep `UPDATE_RELEASE_REPO`.
    - Empty or malformed values mean "not set".

##### 2. `lib/installer/installer_config.dart` (Modify)
*   **Type / Scope:** update source selection (commits 5, 7, 16).
*   **Proposed Changes:**
    - Delete `githubReleasesApiUrl` (commit 5).
    - `updateSourceFrom(manifestUrl, releaseRepo) -> UpdateSource?`:
      - `S3Source(url)` when `UPDATE_MANIFEST_URL` is https with a host, no user-info, no query, and ends in `manifest.json`;
      - else `GitHubSource(repo)` from `releaseRepoFrom`;
      - else null (updates off).
    - `moveTargetsFrom(value)`.
    - `isAllowedMoveTarget(target, allowed)`: same scheme, same host, default port, no query, and the target equals `<entry>manifest.json` exactly. Any other path, including `<folder>/x/manifest.json`, is refused.

##### 3. `lib/installer/update_decisions.dart` (Modify)
*   **Type / Scope:** pure decision rules (commits 8, 9, 11, 16).
*   **Proposed Changes:**
    - **Identity key (A5):** `identityKey(packageName, baseUrl, tenantId)` = `<package>|<normalised baseUrl>|<tenantId>`, with empty parts kept as empty. The package comes from the running app's package info, not `.env`. `encodeSavedUpdate` / `usableSavedUpdate` use it for every source, GitHub included (`:75-92`). An old saved entry without it is dropped once.
    - **A2, for an `S3Source`:**
      - `recheckDecision` maps `notFound` and `refused` to `unreachable`;
      - `usableSavedUpdate` keeps a refused release's saved update while a lock is live (`:96`).
    - **A7:** `resumesByItself` also returns the wait to use, from `Retry-After` (capped at 10 minutes) or a random growing delay. The `Random` and the clock are injected for tests.
    - **A4:**
      - `followMove(manifestOrMovedTo, allowed) -> Uri?`;
      - `savedAddressStillUsable(failures, k)`. A failure counts only when the saved address answered with an HTTP status other than a valid 200 manifest (403, 404, 5xx, other identity). Timeouts, DNS errors and parse failures (captive portals) do not count. At most one failure counts per hour, so K = 30 is about 30 active hours, several working days.

##### 4. `lib/installer/app_update_controller.dart` (Modify)
*   **Type / Scope:** controller (commits 7-12, 16).
*   **Proposed Changes:**
    - **A1:** `_start` (`:508`) builds the source with `updateSourceFrom`; `isGithubReleaseHostConfigured` checks are replaced by "a source is set".
    - **A2, for an `S3Source`:**
      - `_apply` never calls `_forgetSaved` on `notFound` or `refused`;
      - `_saveRefusal` (`:1168`) keeps the saved update while a lock is live;
      - `isHomeLocked(refused:)` does not unlock;
      - `requiredNow` (`:334`) and the skip rule in `_check` (`:622`) do not treat "refused" as "no longer required".
      - A locked phone whose update is refused stays locked and the card shows the refusal, until a new release or a retire is published (goal 5).
    - **A6:** `openInstallConfirmation` (around `:751`) asks the server before reopening Android's screen and stops if the release is no longer offered. Offline, it shows "Internet needed", as every other update action does.
    - **A7:** automatic checks from the sync tick wait a random 0-60 s. Taps, "Check for updates" and locked-phone checks do not wait.
    - **A9:** requests carry `User-Agent: HCM/<versionName> (<versionCode>)`.
    - **A4:**
      - the `DigitInstaller` gets an address provider returning the saved moved address, else the `.env` address;
      - after any fetch whose result carries `movedTo` (an up-to-date result included, commit 15), an allowed target is fetched once and saved if its manifest parses with matching identity;
      - the saved address and its failure count live in SharedPreferences next to `app_update_saved`, keyed by the identity key;
      - the test constructor `AppUpdateController.test(...)` (`:91`) gains `source:` and `savedAddress:`, replacing `repo:`, and existing tests are updated mechanically.

##### 5. `lib/pages/authenticated.dart` (Modify)
*   **Type / Scope:** side menu (commit 7).
*   **Proposed Changes:** "Check for updates" (`:653`) shows when any update source is set.

##### 6. `lib/installer/releases_page.dart` (Delete)
*   **Type / Scope:** unused screen (commit 5). Nothing imports it, and it calls GitHub's API.

##### 7. `test/installer/update_decisions_test.dart` (Modify)
*   **Type / Scope:** unit tests.
*   **Proposed Changes:**
    - each status × each source;
    - the identity key with empty parts;
    - a saved update survives an address change;
    - `followMove`: allowed; disallowed host; `folderX` vs `folder`; extra path segment; query; second hop;
    - the failure counter: one per hour; timeouts do not count;
    - the `Retry-After` wait.

##### 8. `test/installer/app_update_controller_test.dart` (Modify)
*   **Type / Scope:** controller tests.
*   **Proposed Changes:**
    - Split "404 ends the lock" (`:2734`) and "refused ends the lock" (`:2746`) per source.
    - Retire in each phone state: no card, card shown, downloading, downloaded and waiting, locked, required run waiting, "Open install screen".
    - Another state's lower-version manifest leaves the lock.
    - A refused APK on a locked phone keeps the lock after a restart.
    - An up-to-date phone follows `movedTo`.
    - A saved required update survives a move.
    - The fallback fires after K counted failures, and not on timeouts.
    - No installer rebuild during a running download.
    - The sync-tick check waits; a tap does not.

##### 9. `test/installer/installer_config_test.dart` (Create)
*   **Type / Scope:** unit tests: source precedence (both keys, one key, malformed), `moveTargetsFrom`, `isAllowedMoveTarget`.

##### 10. `lib/installer/installer_card.dart` (Modify)
*   **Type / Scope:** card text (commit 9).
*   **Proposed Changes:** a locked phone with a refused update shows the refusal and "Your supervisor will publish a fix", with no "Try again" that cannot succeed.

#### Package: `packages/digit_installer/`

##### 11. `lib/src/models/installer_config.dart` (Modify)
*   **Type / Scope:** public config (commits 4, 15).
*   **Proposed Changes:**
    - optional `Uri Function()? manifestUrlProvider`, used when set, else `manifestUrl`, so existing callers keep working;
    - optional `expectedPackageName`.

##### 12. `lib/src/models/update_manifest.dart` (Modify)
*   **Type / Scope:** manifest model (commits 4, 15).
*   **Proposed Changes:**
    - Optional `packageName`, `movedTo` and `retiredVersionCode`, all in `fromJson` **and** `toJson`, so a saved manifest keeps them. A wrong type is "not set".
    - `publishedCertSha256` is not renamed (Alternative L).

##### 13. `lib/src/state/update_state.dart` (Modify)
*   **Type / Scope:** result types (commit 15).
*   **Proposed Changes:** `UpdateUpToDate` gains an optional `movedTo` (today it carries only the version, `:26-29`). Phones that already run the newest release can then see a move: in a move the new folder holds the release they already have.

##### 14. `lib/src/digit_installer.dart` (Modify)
*   **Type / Scope:** fetch and checks (commits 3, 4, 12, 15).
*   **Proposed Changes:**
    - `fetchLatest`:
      - checks identity first: package (when both sides have one), server and tenant; then compares versions (A3; today `:127` before `:129-135`);
      - reads the address from the provider on each fetch;
      - puts `movedTo` into `UpdateUpToDate`.
    - `_mapDownloadFailure` (`:480`) keeps the HTTP status and `Retry-After` (commit 3).
    - `User-Agent` goes through `headersBuilder`.

##### 15. `lib/src/state/update_failure.dart` (Modify)
*   **Type / Scope:** failure model (commit 3).
*   **Proposed Changes:** `NetworkFailure` carries `retryAfter`; download failures carry their status code, not only text.

##### 16. `test/digit_installer_test.dart`, `test/digit_installer_facade_test.dart`, `test/models/update_manifest_test.dart` (Modify)
*   **Type / Scope:** package tests.
*   **Proposed Changes:**
    - identity before version;
    - `digit_installer_facade_test.dart:443` pins today's version-first order and is changed on purpose;
    - provider address per fetch;
    - new fields survive `toJson` / `fromJson`;
    - `UpdateUpToDate.movedTo`.

#### Package: `packages/digit_downloader/`

##### 17. `lib/src/digit_downloader.dart` (Modify)
*   **Type / Scope:** Dart engine (commit 1).
*   **Proposed Changes:** E2: a non-2xx HEAD fails with that status before the file is opened or cut. Today the file is reopened and cut to the error page's size (around `:135-160`).

##### 18. `lib/src/engine/chunk_worker.dart` (Modify)
*   **Type / Scope:** Dart chunk download (commits 1, 11).
*   **Proposed Changes:**
    - **E3:** keep the position after a failed fetch, and count only new bytes (`:40-79`).
    - **E4:** a 200 answer to a ranged request is an error that restarts as one stream (`:63-65`).
    - **A7:** injected delay and `Random`; `Retry-After`; no retry on 4xx other than 408 and 429.

##### 19. `lib/src/state/download_failure.dart`, `lib/src/engine/native_background_bridge.dart` (Modify)
*   **Type / Scope:** failure model and Android bridge (commit 3).
*   **Proposed Changes:**
    - the status code and `Retry-After` travel as fields, not only as text;
    - the text keeps the form `Unexpected status NNN`, so older code that parses it still treats a 403 as final.

##### 20. `android/src/main/kotlin/com/egov/digit_downloader/BackgroundDownloadService.kt` and `DownloadModels.kt` (Modify)
*   **Type / Scope:** Android engine (commits 2, 3, 11).
*   **Proposed Changes:**
    - **E2:** check the HEAD status (`:415-443`) before reading the size or deleting anything.
    - **E3:** advance the position after a partial fetch (`:619-631`).
    - **E4:** accept only 206 for a ranged request (`:655-657`).
    - Status and `Retry-After` go into the failure event.
    - **A7:** the same retry rules.
    - If the download job needs an Android `Context`, extract a pure job class first, in its own commit.

##### 21. `test/digit_downloader_test.dart`, `test/engine/chunk_worker_test.dart` (Create), `android/src/test/kotlin/com/egov/digit_downloader/DownloadJobTest.kt` (Create)
*   **Type / Scope:** engine tests, written to fail on today's code.
*   **Proposed Changes:**
    - Kotlin tests use the JDK's built-in HTTP server on localhost (no new dependency).
    - Cases:
      - a HEAD answering 403 keeps the partial file;
      - a fetch cut mid-stream then retried counts the bytes once, and the file matches the sha256;
      - a 200 answer to a range is not written at the chunk offset;
      - `Retry-After` is honoured;
      - a 404 chunk is not retried.

#### Tools and build

##### 22. `tools/lib/release_common.sh` (Create) and `tools/github_publish.sh` (Modify)
*   **Type / Scope:** shared bash functions (commit 6).
*   **Proposed Changes:**
    - Move `env_value`, `json_*`, `normalized`, the required and lock questions, and `confirm` into the shared file, unchanged.
    - `read_apk_identity` is changed so that it accepts an APK with either update key. Today it stops without `UPDATE_RELEASE_REPO` (`:130-134`).
    - `github_publish.sh` sources the shared file.
    - The GitHub script stays only for a bridge **release**, which must not carry `lockHome`, and whose APK must carry `UPDATE_MANIFEST_URL`.

##### 23. `tools/s3_publish.sh` (Create)
*   **Type / Scope:** publish script (commits 13, 14, 17), as in Technical Plan section 5, plus:
    - **State data:** read from a private file per state, `tools/release_channels/<state>.env`. It holds the bucket, the UAT and PROD folders, the spare folders, the folders that moved in, and the D3 hostname. It is gitignored: it is the O20 mapping.
    - **Register keys:**
      - releases: `_register/<folder>/<versionCode>.json`, which also stores the APK's `UPDATE_MOVE_TARGETS`;
      - retires: `_register/<folder>/retire-<retiredVersionCode>-<UTC time>.json`;
      - "highest entry" ignores retire entries.
    - **Chat post:** comes only from the S3 event (O13), so the script holds no webhook secret.
    - **Release notes:** come from an input file, not from the fixed text hard-coded in `github_publish.sh` around `:326`.
    - **AWS CLI:** needs a version with `--if-none-match` / `--if-match` on `put-object`. The 2.14.5 installed on Amit's machine is too old (UNVERIFIED which version is first; P-5).
    - **Credentials:** the publisher's short-lived profile, never keys in `tools/secrets.env`.

##### 24. `tools/test/s3_publish_test.sh` (Create) and `tools/test/github_publish_test.sh` (Modify)
*   **Type / Scope:** bash tests with a fake `aws` command (commits 6, 13, 14, 17).
*   **Proposed Changes:**
    - `github_publish_test.sh` copies `tools/lib/` too (today it copies only the script, around `:81`).
    - New cases: refused lower-than-register, wrong folder address, missing allowed list (PROD only), manifest before read-back, retire without identity, move into a folder that has `movedTo`, APK overwrite; re-run after a failed manifest write; same-APK move; a second retire does not collide.
    - Tests run on LF copies.

##### 25. `.gitattributes` (Create or Modify, repository root)
*   **Update 2026-12-22:** done with `*.sh text eol=lf` (CI plan, block B0). Nothing left to do here.
*   **Type / Scope:** line endings.
*   **Proposed Changes:** `tools/**/*.sh text eol=lf`. This checkout uses `core.autocrlf=true`, and a CRLF `release_common.sh` would fail when sourced.

##### 26. `.github/workflows/build-apk.yml`, `.github/workflows/flutter-build-apk.yml` (Modify)
*   **Update 2026-12-22:** both files were removed from this branch (CI plan, block B0). They printed server values, and `flutter-build-apk.yml` also uploaded `.env`. Block B8 makes a new build workflow; it must write these keys.
*   **Type / Scope:** CI `.env` writing (commit 7).
*   **Proposed Changes:** write `UPDATE_MANIFEST_URL`, `UPDATE_MOVE_TARGETS` and `UPDATE_MOVE_FALLBACK_CHECKS` from per-state CI variables (around `build-apk.yml:99` and `flutter-build-apk.yml:38-48`). Today they write no update keys.

#### Documentation

##### 27. `docs/designs/s3-release/runbooks/` (Create)
*   **Type / Scope:** the 10 runbooks of Technical Plan section 12.

##### 28. `docs/designs/s3-release/bucket-policy.example.json` (Create)
*   **Type / Scope:** example bucket and publisher policies (Technical Plan section 2), with no real names or account ids.

##### 29. `qa_update_verification_cases.tsv` (Modify, repository root, untracked)
*   **Type / Scope:** QA rows for CUJs 1-10 and the gate table's device matrix.

##### 30. If O25 = yes: `packages/digit_installer/lib/src/manifest_signature.dart` (Create) + tests
*   **Type / Scope:** commit 18. Verify a detached signature over the manifest with a public key from `.env` (`UPDATE_MANIFEST_PUBLIC_KEY`), dormant until signed manifests are published. Key custody is decided in M0 with O25. If O25 = no, Non-Goals records that the first field APKs can never check a signature.

### Verification Plan

*   **Static analysis:** `flutter analyze` from `apps/health_campaign_field_worker_app`, and in each package with its `pubspec_overrides.yaml`. Clean.
*   **Unit tests:**
    - `flutter test test/installer` in the app;
    - `flutter test` in `packages/digit_installer` and `packages/digit_downloader`;
    - Kotlin: `gradlew :digit_downloader:testDebugUnitTest`, run from `apps/health_campaign_field_worker_app/android`;
    - `bash tools/test/s3_publish_test.sh` and `bash tools/test/github_publish_test.sh` (the latter takes over 2 minutes).
    - Flutter is used from the repository's usual install (no fvm on PATH here).
*   **No regression:** the app suite and both package suites on the commit and on its parent, in two worktrees, compared per test. Only the tests named in files 7-9, 16, 21 and 24 may change result.
*   **Mutation check:** one-line mutations of each of these must be caught:
    - A1 precedence, A2, A3, A4 (allowed list, one hop, counter), A5, A6, A7;
    - E2, E3, E4;
    - the script's register, address and read-back checks.
*   **Probes P-1 to P-8** (Technical Plan section 11), with owners in the to-do list.
*   **Device matrix (release builds):**
    - the lowest Android version in the field;
    - the lowest-RAM field model;
    - the moto e13;
    - each download engine forced once.
    Run the CUJs, the drills and the QA rows on each.

--------------------------------------------------------------------------------

## To-Do List by Owner

Milestones and gates are in Technical Plan section 13.

**DevOps**
- [ ] Before M1: answer O4 (format), O6, O7, O13. Create a test bucket in af-south-1 and run probes P-1, P-2, P-5, P-6 with Amit.
- [ ] M1: UAT buckets per state (O6), with:
  - random UAT folder and spare folders;
  - the section 2 policy;
  - SSE-S3, versioning, ACLs off;
  - request metrics, access logs;
  - the S3 event that posts each manifest write to the release chat group.
- [ ] M1: publisher roles, **one per state and environment** (a UAT publisher cannot write PROD), short-lived, no delete.
- [ ] M2: answer O8-O12, O14-O16, O23, O26. Reserve one eGov hostname per state (D3) and name who keeps it reserved.
- [ ] Field gate: PROD buckets per state with everything listed for UAT, plus:
  - the three bucket-keeping protections;
  - the written, standing exception for public buckets (O5);
  - an alarm on any bucket-policy change.
- [ ] Field gate: the outside probe. It runs outside AWS every 5 minutes, reads each folder's manifest and its APK's HEAD, and gets the folder list from the O20 file. Plus alarms on 4xx/5xx, bytes downloaded and billing, to the O17 owners.

**Amit / app team**
- [ ] Now: answer O1, O2, O3, O24 and O25 (O25 decides whether commit 18 and A10 exist).
- [ ] Now: commits 1-6, then a QA run of commits 1-4 on today's GitHub source.
- [ ] M1: commits 7-14, with tests first, a mutation check and the no-regression comparison. The per-state files `tools/release_channels/<state>.env`. QA rows on UAT.
- [ ] M2: commits 15-17 (18 if O25 = yes); the non-S3-host test for D3; runbooks; the example policy; the drills (retire, move, hand-passed APK, cost brake).
- [ ] M2: probe P-3 (moto e13) and P-4 (phone on mobile data). P-8 prices with DevOps.
- [ ] Field gate: hand the per-state `.env` values (`UPDATE_MANIFEST_URL`, `UPDATE_MOVE_TARGETS`, K) to whoever builds the APK. A second person reads them back **from the built APK** before release.
- [ ] Release report after each publish: downloads per version from the access logs (goal 14).

**Team lead / programme owner**
- [ ] Now: answer O17-O21, confirm O3, and set the numeric exit criteria for M3 steps.
- [ ] M2: name the alarm owners, the publishers (at most three, Non-Goals) and the field person for probe P-7 in each state; agree O19.
- [ ] M2: decide how the first field APK reaches phones (M3 step 0): bridge release (if O1 = yes) or the campaign-start install, with a target campaign and date.
- [ ] Field gate and each M3 step: sign off against the gate table.

**QA**
- [ ] Now: run the existing QA rows on commits 1-4 on today's GitHub source.
- [ ] M1: CUJs 1-5 and 10 on UAT, on the device matrix.
- [ ] M2: CUJs 6-9 and the drills on the device matrix.

--------------------------------------------------------------------------------

## Could the DIGIT file service (filestore) host the updates? Analysis

Added 2026-12-22 at Amit's request. Reviewed by a three-model council (Opus, Sonnet, Fable as advisor).

Evidence:
- **Code:** the upstream filestore source (DIGIT-Dev-master, `core-services/egov-filestore`).
- **Config:** the Nigeria-DevOps repository at commit 7e191a995.
- **Caveat:** Nigeria runs the image `egov-filestore:master-filestore-fix-5e0acbc`, which may differ from the upstream source (UNVERIFIED).

### Short answer

**No. The file service is not a good host for app updates.** It would remove one approval step, but it adds more app work and puts release-day load on the backend that sync depends on. The approved design (one public-read S3 bucket per state) stays.

### What the file service would remove

*   **The security exception for public S3 buckets (O5).** The file service already exists and its bucket is private.
*   **The permanent `amazonaws.com` address in APKs.** Downloads would go through `<state>-hcm.digit.org/filestore/...`, an eGov address every APK already carries. The bucket-keeping protections and most of the `movedTo` / spare-folder work would go with it.
*   **AWS publisher roles.** Uploads would use DIGIT logins.

### Why it does not work as the main host

1. **There is no fixed address for "the latest release".**
   - Every upload gets a new random `fileStoreId`. Nothing can be overwritten or deleted.
   - Phones need one address that never changes to find the manifest. So the manifest cannot live in the file service.
   - The S3 bucket (with its permanent name, policy and `movedTo`) is still needed for the manifest.
   - The file service's tag lookup (`/filestore/v1/files/tag`) returns every file with a tag, in no fixed order, so it cannot act as "latest" either.
2. **The direct download endpoint cannot carry the APK to thousands of phones.**
   - `GET /filestore/v1/files/id` copies the **whole** object from S3 onto the file-service pod's disk on every request, then serves it (`StorageController.java:55-70`, `MinioRepository.java:195-220`).
   - The app's downloader sends one HEAD and 4 parallel parts per phone. That is about 5 full 67 MB copies per phone per attempt: about 1.7 TB copied inside the cluster to deliver 335 GB to one state.
   - Central PROD runs the file service on 2 pods, at most 5, each limited to 0.5 CPU and 1 GiB (`bauchi-central-prd.yaml:228-249`).
   - Every byte also passes through the same gateway as sync and photo uploads. A release morning in one state could slow or break sync for every state on the central deployment.
   - This is the same problem as Alternative E.
3. **The signed-link endpoint is possible for the APK, but it adds work instead of removing it.**
   - `GET /filestore/v1/files/url` returns a signed S3 link. On central PROD these links expire after **1 hour** (`filestore-url-validity: 3600`, `bauchi-central-prd.yaml:243`). So the app must fetch a fresh link before every download and every resume, and treat an expired link as "ask again", not as final.
   - A link signed for GET is likely refused for the downloader's first HEAD request (UNVERIFIED). The downloader would have to probe with `GET Range: bytes=0-0` instead.
   - `.apk` is not in the format allowlist (`bauchi-central-prd.yaml:241`), so every deployment needs a config change. (`.zip` is allowed, so an APK uploaded as `.zip` might pass. UNVERIFIED, and not a practice to rely on.)
   - All central states share one file-service bucket, which loses the one-bucket-per-state rule (Amit, 2026-12-21).
4. **The update path would depend on today's gateway access rules for file-service endpoints.** Phones read without a login only because of how those endpoints are opened in the gateway today. Security may tighten them. If they do, every phone stops updating, including phones whose Home is locked.

The file size is not a problem: Nigeria allows 150 MB per file (`SPRING_SERVLET_MULTIPART_MAX_FILE_SIZE`), and the APK is about 67 MB.

### Options compared

| Option | What it removes | What it adds or breaks | Verdict |
|---|---|---|---|
| **Approved design:** public-read S3 bucket per state | — | Security exception (O5); permanent bucket name; `movedTo` | **Keep** |
| **File service for everything** | O5; permanent S3 address | No fixed manifest address (does not work); release-day load on backend pods and gateway | No |
| **APK via `/files/id`** | O5 for the APK | About 5 full copies per phone through 2-5 small pods and the shared gateway | No |
| **Hybrid:** manifest in S3 as designed, APK via signed link from `/files/url` | Public APKs (the bucket then holds only small JSON) | Downloader change (no HEAD); 1-hour links; fetch-a-fresh-link logic; `.apk` allowlist in every deployment; depends on today's gateway rules | Only if security refuses public APKs but accepts public JSON |
| **Private bucket + CloudFront default name (Alternative C-lite)** | O5 (the bucket stays private) | One CloudFront distribution per state or shared | Preferred fallback if O5 is refused |

### Recommendation

*   Keep the approved design.
*   If security refuses public buckets (O5), move to Alternative C-lite (CloudFront on its default name) rather than to the file service.
*   Consider the hybrid only if security accepts a public manifest but not public APKs.

### Checks DevOps can run to confirm (each under an hour)

*   **P-FS1.** On a UAT deployment, upload a 67 MB `.zip`. Then run `curl -I` and two ranged GETs on `/filestore/v1/files/id`. Record the status (206 or 200), `Content-Length`, `ETag` and `Accept-Ranges`, and the pod's disk use while it runs.
*   **P-FS2.** Five parallel ranged GETs on the same `fileStoreId`. Compare the sha256 of the assembled file with the original (checks the shared on-disk copy).
*   **P-FS3.** `curl -I` and a ranged GET on a link from `/filestore/v1/files/url`. Note the expiry in the link.
*   **P-FS4.** Confirm whether the deployed image `master-filestore-fix-5e0acbc` still copies the whole object to disk per request.
*   **Question to DevOps:** are the file-service endpoints' gateway access rules expected to stay as they are? Security findings about these endpoints are being shared with DevOps separately.

--------------------------------------------------------------------------------

## Private vs public: why this design uses a public-read bucket

**Decision:** a public-read bucket per state (Amit, 2026-12-21: "simpler and faster"). It is **conditional on O5** (security allows it) and on probe **P-7** (field SIMs reach `amazonaws.com`), both before the first field APK. "Public" means: read by exact link only, no listing, no anonymous write.

**The point most often misunderstood.** Neither option makes the APK secret from someone who has the app on a phone. In both, the phone downloads with no login and no key, so anyone with the address can download. The differences are in setup, safety nets, brakes and how permanent the address is.

| Topic | Public-read bucket (this design) | Private bucket + CloudFront (Alternative C) |
|---|---|---|
| Who can download | anyone with the exact address | anyone with the exact address |
| Listing | none (no anonymous `ListBucket`) | none |
| Block Public Access | two of four settings off; a standing security exception (O5) | all on; the bucket is never public |
| Address in the APK, for life | `<bucket>.s3.af-south-1.amazonaws.com`: the bucket must never be deleted, and the name never released | an eGov domain (C) or a `cloudfront.net` name (C-lite) |
| Extra AWS pieces | none | distribution, origin access control; for C also certificate (us-east-1), DNS, firewall |
| Work the option forces on us | 18+ public buckets; bucket-keeping protections; spare folders; script keeps moved copies current; policy-change alarm | one distribution per state or shared; certificate renewal; firewall rules |
| Freshness after a publish | about 60 s (`max-age=60` for operator proxies) | about 60 s (same header; no invalidation needed) |
| Brake on abuse | bucket-policy denies, which answer 403 (final for phones); we deny `apk/*` and keep the manifest readable | firewall rate and geo rules (429 is retried; carrier-shared IPs are also slowed) |
| Monitoring | S3 request metrics, access logs | CloudFront metrics and logs, firewall counts |
| Security scanners | will flag 18+ public buckets; needs an exception record | nothing public to flag |
| Cost per GB out | S3 af-south-1 price (UNVERIFIED) | CloudFront Africa price plus firewall fees (UNVERIFIED) |
| If an org rule re-closes public buckets | every phone freezes and downloads fail; `movedTo` cannot help | not affected |
| If operators block the domain | `amazonaws.com` blocked: no update path | eGov domain: less likely to be blocked |
| If the bucket is deleted | name could be taken by others: prevented only by the protections in Technical Plan section 2 (UNVERIFIED) | origin can be replaced behind the same address |
| Later switch to the other option | `movedTo` to the reserved eGov hostname (D3), only while the old bucket is readable; the old bucket stays public anyway; or a normal release carrying a new `.env` address | not needed |

**When to switch:** see Future Improvements. The two cases `movedTo` cannot handle (O5 refused, P-7 failed) must be settled before the first field APK. After that, a switch is possible only to an address already on the APK's allowed list.

--------------------------------------------------------------------------------

<!-- Provenance: Indicates initial structural drafting via EGM. -->

*Drafted with EGM*
