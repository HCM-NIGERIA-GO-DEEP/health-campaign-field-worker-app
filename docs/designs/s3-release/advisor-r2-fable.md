# Advisor review, round 2: the merged brief (concepts_brief.md)

* Reviewer: Fable advisor (same as advisor-r1-fable.md), 2026-12-19.
* Read: concepts_brief.md, facts.md; skimmed the three council files and the Goldfish file.
* Code read for this review (branch `smc-mc-base-push-apk-updates`):
  `lib/installer/update_decisions.dart`, `lib/installer/app_update_controller.dart`
  (lines 240-760, 940-1175), `lib/installer/installer_config.dart`,
  `packages/digit_installer/lib/src/digit_installer.dart` (50-200),
  `packages/digit_installer/lib/src/models/update_manifest.dart`,
  `tools/github_publish.sh` (152-206), two tests in `test/installer/app_update_controller_test.dart`.
* "code" = I read it today. "UNVERIFIED" = AWS or Android knowledge nobody has probed for
  this account or phone. No test was run; nothing was built.

## 1. Is the architecture coherent end to end?

The spine is coherent: private bucket, CloudFront, a web address eGov owns, no login and no
expiry on the read path, write-once APKs, manifest written last, state frozen on 403/5xx.
I would sign that spine. Seven places contradict each other or are left half-joined.

### C1. The APK key header contradicts three other picks (the largest problem)

1. **Against the migration bridge (P9).** The bridge release is an APK on the public GitHub
   repo, and it "carries the S3 URL". An old phone has no key, so the bridge APK must be
   downloadable from GitHub with no key. That public APK contains the channel path and the
   key. If Q1 says "phones are on GitHub", the key is public from day one and stays public
   "for as long as such phones exist". The threat table's first row ("a found link alone does
   not download the APK") is then false.
2. **Against "required updates must reach every phone".** The threat table says a copied APK
   leads to later releases "until the key is rotated". Rotation cannot remove the old key:
   a phone that is three releases behind still sends the old key, gets 403 on the APK, and
   403 is permanent for a download (code: `update_decisions.dart:159-164`). So either the
   old key is accepted for ever (then rotation protects nothing), or lagging phones are cut
   off from the one release they are required to take. The brief names rotation as the
   remedy and never says which of the two it accepts.
3. **Against the build order.** Step 3 adds the key header. Step 4 fixes E2 (HEAD status
   never checked). With the key in place and E2 open, one wrong edge rule gives 403 on HEAD,
   a wrong size, and a deleted partial file on every phone. The key raises the cost of E2.
   E2 must land before, or with, the key.

Smaller points on the same pick:
- The diagram says "manifest: plain URL". The code sends the same `headersBuilder` headers
  on the manifest fetch too (code: `digit_installer.dart:111`) and to whatever host
  `downloadUrl` names (code: `digit_installer.dart:159`). A bridge manifest on GitHub would
  make new builds send the key to GitHub. If the key stays, send it only when the download
  address has the same host as the manifest address.
- The Kotlin service passes the headers through an Android intent as JSON
  (code: `BackgroundDownloadService.kt:325, 339`). Whether they are also written to the
  resume snapshot or printed is UNVERIFIED.
- The reason given for the key is "logcat prints URLs in release builds". The manifest URL
  is printed the same way and has no key. The cheaper fix is to stop printing the URL in a
  release build.

**My position is unchanged from round 1: no key in v1.** The random channel path already
stops the public. The key adds a permanent-403 failure mode, a rotation problem with no good
answer, and it is void the day a bridge APK is public. If Amit still wants it, the brief must
state: one key per channel, never removed, sent to the same host only, E2 fixed first, and
"the key does not survive a bridge release".

### C2. The 404 rule and the bridge

- Old builds on GitHub keep "404 ends the lock" for ever. The brief says so, but only as
  "keep the repo public". It should say plainly: **a lock-on release must never be published
  to a channel that still has GitHub phones** unless someone owns that repo for years.
- "404 counts as unreachable for a manifest URL that is not GitHub" makes the app sniff the
  host name. Tie the rule to which `.env` key gave the address instead:
  `UPDATE_MANIFEST_URL` = strict rule, `UPDATE_RELEASE_REPO` = today's rule. One line, easy
  to test, no host list.
- Today `_start` returns when the GitHub repo is not set (code: `app_update_controller.dart:508`)
  and `usableSavedUpdate` returns null for an empty repo (code: `update_decisions.dart:89`).
  Step 3 must change both; the brief only names `encodeSavedUpdate`.

### C3. "No listing right" breaks the publish script's own first read

The script reads the live manifest and treats 404 as "first release, run with
FIRST_RELEASE=yes" and anything else as "stop" (code: `github_publish.sh:160-166`). On the
new host a missing manifest is 403 for anyone without the list right (UNVERIFIED). The
publisher role therefore needs the list right **for its own channel folder only**, and the
script must read S3 directly for this step, not CloudFront. The brief gives the publisher
"write only". Not stated anywhere.

### C4. A new channel with no release looks like "host down"

With 404/403 = "unreachable", a state whose channel has no manifest yet shows "Couldn't
reach the update server" in the side menu (code: `update_decisions.dart:396-403`) and trips
the 403 alarm for ever. Rule to add: **creating a channel includes publishing the retire
manifest**. Then "no release" is always a 200.

### C5. Write-once is only a script habit, not a control

"The upload refuses to overwrite (`If-None-Match: *`)" is the client being polite. A
publisher role with PutObject on `apk/` can overwrite an APK with a plain PUT. Versioning
keeps the old bytes, but phones get the new ones. Put the rule in the bucket: a policy that
denies a PUT on `apk/*` without the condition, or Object Lock on `apk/` (both UNVERIFIED for
af-south-1; add to probe P-5).

### C6. "Changing a flag means publishing a new release" is stronger than it reads

Because a release is `versionCode:sha256` (code: `update_decisions.dart:7-8`), "a new
release" means **a new build with a higher version code**. The same APK cannot be published
again with other flags: running phones see "same" and keep the old flags
(code: `app_update_controller.dart:1081-1083`). So the only fast way to lift a wrong lock is
the retire manifest, and it must stay live until a new build exists. During that time
updates are off for the whole state. The brief should say this in one sentence in P3 and in
Q7, because the programme owner will assume "untick the lock".

### C7. Availability argument vs the lock

P6 says one region is enough because the backend is in the same region. That holds for
"phones cannot sync anyway". It does not hold for a wrong policy, an expired certificate or
a DNS mistake, where the backend is fine and only the update host is dark. Those are the
likely outages, and they are operator-made. The answer is the outside probe in section 2,
not a second region.

Good news on the same point: the hand-passed APK fallback is stronger than the brief says.
After the install the app restarts, the saved manifest is at or below the installed version,
so it is dropped (code: `update_decisions.dart:95`) and no lock is restored. The lock ends
at restart, with no check and no host needed. Still UNVERIFIED on a phone.

## 2. Production readiness: what a senior SRE would still ask for

The brief is a good concept brief. It is not yet a system design someone can run at 07:00
on a campaign day. Missing pieces, in order of weight. Every number below is my proposal,
not a measured value; treat all of them as UNVERIFIED until a probe or the first release.

### 2.1 Failure-mode table (missing; proposed)

| Failure | What phones do (code-checked unless marked) | How we see it | First action |
|---|---|---|---|
| Host or CloudFront down, 5xx, timeout | Keep state. No new card. A live lock stays. Running downloads restart 3 times, then "Try again" | Outside probe fails; 5xx alarm | Wait. If a lock is live for more than the agreed time: hand-pass the APK |
| Wrong bucket or CloudFront policy (403 everywhere) | Manifest: keep state. APK: download stops for good, card shows failure | Outside probe fails; 4xx share alarm | Roll the policy back from version control; publish nothing until the probe is green |
| Certificate expired, DNS record wrong or removed | TLS or lookup error = "unreachable". Keep state | Outside probe; certificate-days-left alarm | Fix DNS or certificate. Never point the name at another distribution in a hurry |
| DNS name left pointing at a deleted distribution | Someone else can claim the name and serve a manifest: lock or unlock a state. Cannot install an APK (signing key) | Nothing, unless watched | Rule: remove the DNS record before the distribution, never after |
| Bad release published (crash, wrong server) | Phones with no card take it at the next check; a required one runs at the next tap | QA, field reports; download count per version | Retire manifest (section 4), then a fixed build with a higher version code |
| Wrong flags published (lock by mistake) | Whole state locked within about 11 minutes | Field reports | Retire manifest. The same APK cannot be republished without the lock (C6) |
| Manifest points at a missing APK | Card shown, download fails 403 for good | Read-back in the script stops this before the manifest is written | Publish order already prevents it; keep the read-back mandatory |
| Publisher credentials stolen | Can lock or unlock a state, or retire. Cannot install code | Log of every write (CloudTrail data events, UNVERIFIED that they are on); manifest-changed alarm | Cut the role, restore the previous manifest version, review the write log |
| Key or channel path leaked | Anyone can download the APK; costs money only | Bytes-per-day alarm | Level 1 accepts this. Turn the WAF rule from count to block (429) if cost matters |
| Cost runaway (download loop) | Nothing | Bytes alarm within minutes; billing alarm lags by hours | WAF rate rule to block with 429. Proposed worst case: 1 Gbit/s for a day is about 10 TB, roughly 1,000 USD (UNVERIFIED price) |
| Edge serves the old manifest after a publish or a retire | New, then old, can be seen for up to the cache time; longer if S3 errors and CloudFront serves the stale copy (UNVERIFIED) | Script poll sees only the publisher's edge | Add an invalidation of `manifest.json` to publish and retire. Two council reviewers asked for it; the merge dropped it |
| Two people publish at once | Second conditional write fails | Script error | Run again; nothing reached phones |
| Publisher laptop clock, phone clock wrong | No effect: nothing on the read path is time-signed | n/a | n/a (this is a strength; keep it) |

### 2.2 Guarantees, stated precisely (missing)

- **Consistency.** A phone never sees a manifest whose APK is not readable through
  CloudFront, because the manifest is written last after a read-back. After a publish every
  edge serves the new manifest within the cache time (60 s proposed) or at once after an
  invalidation; a phone acts on it at its next check (at most 10 minutes later while the app
  is open and a user is logged in) or at its next tap. Within the cache time two edges can
  disagree, so a phone can see new then old. For a normal publish that is harmless ("older"
  is ignored on a shown card). For a retire it is not: see section 4, R4.
- **Availability.** The design is "fail frozen": when the host cannot answer, no phone
  changes state. The only user-visible cost of an outage is that a live lock cannot be
  lifted and a required update cannot start. That is the sentence the programme owner
  needs, and it gives the real requirement: **time to lift a lock**, not uptime.
- **Durability.** Versioned bucket, APKs never deleted. Fine. State who may delete object
  versions (nobody in normal work) and that the bucket itself has deletion protection.

### 2.3 SLOs and alarms with thresholds (missing; proposed starting values)

| Signal | Threshold | Why |
|---|---|---|
| Outside probe, every 5 min, from outside AWS: GET manifest, parse JSON, HEAD the APK it names, check size | 2 failures in a row = page | Catches wrong policy, certificate, DNS, bad publish. The single most valuable alarm; the brief has none |
| Manifest 4xx share per channel | above 5% for 10 min | Wrong policy or path |
| 5xx share | above 1% for 10 min | Origin trouble |
| Manifest requests in working hours | zero for 30 min on a channel with active phones | Phones cannot reach us at all (DNS, operator block). From the Fable council file; dropped in the merge |
| Bytes out per channel per day | above 3 x (phones x APK size) | Download loop or retry storm |
| Billing | 50%, 80%, 100% of a monthly budget someone owns | Backstop only; lags by hours |
| Certificate days left | below 30 | Renewal broke |
| Any write to `manifest.json` | notify the release channel, always | The manifest is unsigned; every change must be seen by a second person |

Proposed SLO: the manifest answers 200 for 99.9% of probe runs per month (about 43 minutes
dark). Proposed operational target: a wrong lock is lifted within 30 minutes of the first
report in working hours. Amit and DevOps must own these numbers; who is paged is not in the
brief at all (see Q-new-A in section 5).

### 2.4 Runbooks (missing; the Fable council listed them, the merge dropped the list)

Needed before the first PROD release, one page each: publish; retire and roll forward; lift
a wrong lock; "phones get 403"; host dark while a lock is live (hand-pass APK); leaked
publisher credentials; add a state channel; remove a state channel (DNS and distribution
order); bridge release.

### 2.5 Rate limiting and throttling

The count-first approach is right, and "429, never 403" is the key insight. Missing:
- The numbers the count phase must produce before any block: busiest IP's requests per
  5 minutes on a release morning, per operator.
- The client behaviour under 429 is bounded today: 3 restarts without progress, then "Try
  again" (code: `app_update_controller.dart:952-960`, `update_decisions.dart:159-164`). A
  sustained block therefore ends required runs on the "waiting" screen with "Back to Home".
  State that this is accepted.
- WAF and CloudFront request prices at fleet scale. My rough count: 90,000 phones x about
  50 checks a working day is about 130 million requests a month if all 18 states are live.
  That is small money for CloudFront but it is also the WAF's per-request bill
  (UNVERIFIED prices). Put it in P-8.

### 2.6 Capacity numbers (partly there)

Per state is done. Missing: the fleet total (18 states x 5,000 phones x 67 MB is about 6 TB
for one all-states release) and the peak (5,000 phones x up to 4 parallel chunks is about
20,000 open connections for one state; CloudFront does not care, a carrier NAT might).

### 2.7 Security details to pin down (all UNVERIFIED for eGov's account)

- CloudFront certificates and CloudFront-scope WAF live in us-east-1. af-south-1 is an
  opt-in region. An org rule that limits regions would block the design. Ask DevOps (Q9).
- CloudFront's standard logs may not deliver to a bucket in an opt-in region. The log bucket
  may have to sit elsewhere. Logs hold phone IP addresses: set a retention time (90 days
  proposed) and ask whether a data-location rule applies.
- TLS: HTTPS only, modern policy. Do not turn on the installer's `certificatePins` for this
  host (the app does not set it today, code: `app_update_controller.dart:513-527`); an AWS
  certificate renews every year and a pin would stop every update.
- `UPDATE_MANIFEST_URL` parsing: https only, a host, no user-info; anything else turns
  updates off, as an unreadable repo name does today (code: `installer_config.dart:9-18`).
- IAM: publisher = put on its channel + list on its channel prefix, no delete, no
  delete-version, no policy rights. A separate, rarely used admin role for everything else.
- Data events (who wrote which object) must be on for the bucket; they are off by default.
- The mapping "random channel name to state" in a private repo is itself a secret of the
  same strength as the path. Say who can read it.

## 3. Regression and loophole hunt against existing behaviour

| Existing behaviour | Verdict | Detail |
|---|---|---|
| Required update, sync-first, no Cancel | Kept | No read-path change touches the run. One side effect: the hand-passed APK fallback installs with no sync-first check. Android keeps the app's data on an update with the same key, so unsynced records survive (UNVERIFIED on a phone). Say so in the fallback runbook |
| Home lock | Changed on purpose (Q4) | The test "a 404 or an 'up to date' answer ends the lock (ruling P4)" (`app_update_controller_test.dart:2734`) pins today's rule and will flip for the new key. Keep it green for the GitHub key |
| Home lock, lifting it | Ambiguous | See C6: no way to lift a lock on the same APK except retire. Not stated |
| "Check for updates" menu text | Loophole, small | After a retire the menu says "You're on the latest version (x)" to a phone on an old build (code: `update_decisions.dart:393-394`). True enough for "nothing is offered", but QA will report it. Decide: accept, or no text change in v1 |
| Refusal memory | Kept | A retire answer is "up to date" before the identity check runs (code: `digit_installer.dart:127`), so it can never be stored as a refusal. The stored refusal is not cleared by a retire and does no harm |
| Saved offline update | Kept, with one gap | Key moves from repo to URL. "Forgets once when switching host" is almost empty in practice: the switch happens by installing a newer build, and a saved release at or below the installed build is dropped anyway. The gap: a phone that had a *lock-on release above the bridge build* saved, installs the bridge build and starts offline, comes up unlocked until its next check. Rare; name it |
| Offline card | Kept | A tap still needs internet and asks the server again (code: `app_update_controller.dart:717-729`) |
| Free-space rule | Kept | No dependence on the host. `size` stays optional |
| One-tap update | Kept | The second server check before install still runs; it is also what makes retire work |
| Identity checks (sha256, certificate, package, APK `.env`) | Kept | The known field-name gap (`publishedCertSha256` written, `signingCertSha256` read) stays open; the brief lists it |
| UAT and PROD share a package | Kept, one thing to state | Two buckets mean two web addresses. Say so: a UAT build must carry the non-PROD address, and the manifest's `baseUrl`/`tenantId` check stays the real guard. If a key is kept, UAT and PROD keys must differ |
| "Older is ignored while a card is shown" | Kept, new reason | It was added for GitHub's lag. On the new host it covers the edge-cache window. Update the code comment, keep the rule |
| Script guard "version must be above the live one" | **Broken by retire** | See section 4, R1 |
| Script guard "same package, key, server, tenant as live" | **Weakened by retire** | See section 4, R2 |
| Script "first release" path | Broken by the no-list rule | See C3 |
| Script "live is newest" check (`check_live_is_newest`) | GitHub-only | Replace by the conditional write; delete the check for the S3 transport, keep it for GitHub while the bridge exists |
| "All releases" screen | Ambiguous (Q8) | It only lists; it has no install button (code: `releases_page.dart`, no tap handlers). So it cannot bypass a retire. If it reads `releases.json`, that file is one more thing the publisher writes and nobody checks |
| Checks run only after login (facts.md section 2) | Affects Q3 | Today a phone with nobody logged in never checks, and a required run needs a user id (code: `app_update_controller.dart:676-678`). So "must a phone with nobody logged in still update" is already "no" in today's design. The real question is narrower: see Q3 rewording |

Net: no existing phone behaviour is broken by the read path. Three publish-script guards are
broken or weakened, and all three come from the retire manifest and the no-list rule, which
the brief presents as free.

## 4. Is the retire manifest (`versionCode: 0`) truly safe?

**On the phone: yes, for every state I traced. In the publish script: no, not as written.**

### Phone side (code-traced, no test run)

| Phone state when the retire answer arrives | What happens | Source |
|---|---|---|
| No card | "Up to date". Nothing shown | `digit_installer.dart:127` |
| Card shown, nothing running | Card hidden, saved update forgotten, lock ends | `_apply`, `app_update_controller.dart:1099-1103`; lock getter `:362-367` |
| Home locked, no run | A background check always asks while locked, so it arrives at the next check | `_check`, `:621-627` |
| Required run, downloading or verifying | Ignored while it runs: checks answer "busy", `_apply` returns at once. The download finishes. The install step then asks the server again, gets "up to date", and stops; the run has no phase, so the cover ends by itself | `:617`, `:1076`, `:717-729`, `notifyListeners` `:467-476` |
| Required run, waiting for a connection | No check runs under the cover. The download restarts by itself without asking the server. Then as the row above: stopped before install | `:621-627`, `_autoResume` `:1004-1023` |
| Downloaded file waiting ("Install now") | Tap asks the server first; "up to date" ends it with "This update is no longer offered". The file stays on disk until the next app start cleans it | `:727-729`, `update_decisions.dart:366-368` |
| Android's confirm screen already open | Cannot be stopped. The worker can still confirm | brief says so; correct |
| Offline with a saved update | Card and lock stay; a tap answers "Internet needed". Nothing installs offline. At the next online check the saved update is forgotten | `:626`, `:717-720` |
| Captive portal instead of the manifest | Parse failure = "unreachable": state kept. A portal can never fake a retire | `digit_installer.dart:119-124`, `update_decisions.dart:57` |
| Refusal memory | Untouched; a retire is never an identity mismatch | `digit_installer.dart:127` runs before `:129` |

An existing test already covers the tap case under a required run ("the release is no
longer offered": `blocked` false, card hidden, `app_update_controller_test.dart:1744-1749`).
So the controller test the brief asks for partly exists. What is missing is a test for the
**continue step after a finished download** and for the **waiting phase**. Per the
2026-12-19 lesson: test "not while X" in a state where nothing earlier gives the same answer.

### Problems (R1-R5)

- **R1. Retire erases the script's version memory.** The script refuses a build whose
  version code is not above the live manifest's (code: `github_publish.sh:176-178`). After
  a retire the live code is 0, so every build passes: a lower version than phones already
  run, or the retired version code again with other bytes. The second case splits the
  fleet: phones that installed the bad build see "up to date" for ever, the rest get the
  new bytes, and both report the same version. **Fix:** the script compares with the highest
  `releases/<versionCode>.json`, never with the live manifest alone, and a retire manifest
  carries `retiredVersionCode` for the same check.
- **R2. Retire must carry the identity fields.** The script compares package, certificate,
  server and tenant with the live manifest and, when all four are empty, falls back to
  "trust FIRST_RELEASE=yes" (code: `github_publish.sh:185-189`). A retire manifest of
  "placeholder strings" would switch that guard off for the next publish. **Fix:** the
  retire manifest keeps `packageName`, the certificate field, `baseUrl` and `tenantId`.
  The phone ignores them at version 0.
- **R3. Retire also ends every lock and every requirement.** If release 120 was locked for
  a real reason and release 121 is the bad one, retiring unlocks every phone still below
  120 until the fixed build is out. There is no "halt 121 but keep 120's lock". Publishing
  120 again is not that tool: phones showing 121's card stay locked, every tap answers
  "Couldn't confirm this update", and they cannot take 120 until the app restarts
  (code: `:1092-1094`, `:727-729`; restart heals through the saved-copy path). The brief's
  sentence "publishing the previous release does not halt" is half right: it does stop the
  install, it does not clear the card. Put the trade in Q7 in plain words.
- **R4. Edge cache during a retire.** For up to the cache time a phone can read the retire
  from one edge and the old release from another, show the card again, and a tap in that
  window can confirm against the stale copy and install. Small window, real. **Fix:**
  invalidate `manifest.json` in the retire and publish steps and poll until it holds.
- **R5. Retire is also the cheapest attack.** Anyone with publisher rights can end a lock in
  one write. That is already true on GitHub (delete the release). It is one more reason for
  the "every manifest write notifies a second person" alarm.

Also name the manifest clearly: `version: "retired"`, a `downloadUrl` on the eGov host that
answers 403, and a `sha256` of 64 zeros. The parser needs `version`, `versionCode`,
`downloadUrl` and `sha256` as real values (code: `update_manifest.dart:59-63`); a missing
one is a parse failure, which phones read as "unreachable", and then the retire does nothing.
The script must refuse to write a retire manifest that it cannot parse back.

**Verdict on retire:** safe on phones, and it is the right tool. It needs R1 and R2 fixed in
the script design, R3 said out loud, and R4's invalidation, before anyone relies on it.

## 5. The open questions: right ones, right order, right words?

Mostly the right ones. Three changes of order, two questions missing, and most need plain
wording before a programme owner can answer.

### Order

1. Q1 first: correct. It decides whether a migration exists, and (C1) whether a key means
   anything.
2. **Q3 must come before Q2.** Q2 (Level 1 or 2) cannot be answered without it. And Q3 as
   written is partly answered by today's code: a phone with nobody logged in never checks.
3. Q4 and Q7 belong together: both are "how does a lock end".
4. Q7b ("may the app change before the move") is a gate for the whole plan, not a
   sub-question. Move it to second place and give it its own number.
5. Q5 (who publishes) is asked to the wrong person in part. Amit knows the people; DevOps
   knows SSO.

### Proposed wording

- **Q1 (Amit).** "Has any phone outside our own team ever had a build that updates itself
  from GitHub? If yes: which states, roughly how many phones, and which GitHub repo?"
- **Q2, was 7b (Amit).** "May we change the app before the move (about a week of app work
  and tests), or must the first step touch only the hosting?"
- **Q3 (Amit + programme owner).** "A worker's phone opens the app and they can work
  offline, but their server session has run out, so sync fails until they log in again
  online. Must that phone still be able to download a required update? (Today: yes.)"
- **Q4, was Q2 (programme owner).** "After the move nobody can find or list our app on the
  internet. But someone who has the app on a phone, including a worker who has left, can
  still fetch later versions, because the phone itself knows where to look. To stop that,
  every download would need a fresh login, and phones with an expired login could not
  update. Is the first level enough?" And separately for Amit: "Key on the APK path, yes or
  no? The advisor says no (section 1, C1)."
- **Q5, was Q4 + Q7 (Amit).** "Today a lock ends if the release disappears from the host.
  On the new host a missing file would freeze things instead, so that an operator's mistake
  cannot unlock a whole state. A lock would then end only when we publish something: a new
  build, or a 'no release' notice. The 'no release' notice also unlocks every phone and
  turns updates off until a new build is out, and it cannot stop a download that has already
  started. Is that acceptable as the emergency stop?"
- **Q6 (Amit, then DevOps).** "Who will publish PROD releases: names, how many, from whose
  laptops? May a release go out with one person, or must a second person see it?" DevOps
  part: "Can those people get short-lived AWS roles through SSO?"
- **Q7, was Q6 (Amit).** "Should a new release go to every phone at once, or first to a
  small share of phones?" Fine as it is.
- **Q8.** Fine. Add: "It lists only; it has no install button."
- **Q9 (DevOps).** Add four lines: "May we create resources in us-east-1 (CloudFront
  certificates and firewall rules live there)? Is af-south-1 enabled in the account that
  would hold the bucket? Where may access logs with phone IP addresses be stored, and for
  how long? Who owns the DNS zone for the web address, and who renews it?"
- **Q10.** Fine.

### Missing questions

- **Q-new-A (Amit + DevOps), rank near the top.** "When the update host breaks at 07:00 on
  a campaign day, who gets the alarm, and who is allowed to act? Is there a person on call,
  or is it best effort in office hours?" Without an owner the alarms in section 2 go nowhere.
- **Q-new-B (programme owner).** "If Home is locked on a whole state and we cannot lift it
  from our side, how long is acceptable before supervisors pass the new app from phone to
  phone: one hour, half a day, a day?" This sets the real availability target.
- **Q-new-C (Amit / finance).** "Who pays the AWS bill for this and what monthly amount
  should raise an alarm?" The estimate is about 35-55 USD per state per release, UNVERIFIED.

### Drop or fold

- Old Q5's signed-manifest part is not a question for Amit now. Keep it as a recorded
  deferral with its trigger ("more than N publishers, or CI publishing").

## 6. Verdict

**Not yet ready for /egm:egm-draft, but close: it needs Amit's answers and six edits to the
brief, none of which needs new research.** The probes can run in parallel.

Must change in the brief first:

1. **Decide the key (C1).** Either drop the APK key header from v1 (my advice), or keep it
   with its four conditions written down and the sentence "it is void after a bridge
   release". Do not carry "Pick" and "Dissent" into the design doc unresolved.
2. **Repair the retire design (section 4).** Version memory from `releases/`, identity
   fields kept, the lock-ends trade stated, invalidation in publish and retire, and two
   controller tests named (continue-after-download, waiting phase).
3. **Add the operations section (section 2).** The failure-mode table, the outside probe,
   alarm thresholds, runbook list, the guarantees in precise words, and an owner for alarms.
   Proposed values are enough for the draft; they must exist.
4. **Fix the 404 rule's wiring (C2-C4).** Rule tied to the `.env` key, not the host name;
   publisher gets the list right on its own folder; a new channel starts with a retire
   manifest; no lock-on release on a channel that still has GitHub phones.
5. **Make write-once a bucket rule (C5)** and add it to probe P-5.
6. **Reorder and reword the questions (section 5),** add Q-new-A to C, and swap build steps
   3 and 4 if the key stays (E2 before the key).

Dropped in the merge and worth restoring: the invalidation step (Opus and Sonnet council),
the runbook list and the "zero manifest requests" alarm (Fable council), and write logging
by data events (Sonnet council).

What I would not change: the spine (private bucket, CloudFront, eGov address, no login, no
expiry), the full-URL `.env` key as the one irreversible choice, one region, count-only WAF
first, the rejected options, and the order "answers, probes, app, downloader, script,
device, PROD".

What I did not verify: every AWS statement (all marked UNVERIFIED); the hand-passed APK
path on a phone; whether the Kotlin service stores or prints request headers; whether the
app reports its version to the backend. I ran no test and no probe.
