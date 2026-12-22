# Update hosting on a private S3 bucket instead of a public GitHub Release

* **Author:** amitverma-egov
* **Date:** 2026-12-19
* **Status:** brainstorm brief **v2** (after council round 2). Not approved. Nothing built.
  Waiting for Amit's answers (end of this file) before `/egm:egm-draft`.
* **Inputs:**
  - [facts.md](facts.md)
  - Fable advisor: [round 1](advisor-r1-fable.md), [round 2](advisor-r2-fable.md)
  - Council round 1: [Opus](council-r1-opus.md), [Sonnet](council-r1-sonnet.md), [Fable](council-r1-fable.md)
  - Council round 2: [Opus](council-r2-opus.md), [Sonnet](council-r2-sonnet.md), [Fable](council-r2-fable.md)
  - [Goldfish brainstorm, 7 lenses](goldfish-brainstorm-r1.md)
* **Marks:** "code" = read in this repo (branch `smc-mc-base-push-apk-updates`, 76ca7f635).
  "UNVERIFIED" = general AWS knowledge not yet checked for eGov's account; section 10 lists
  the probes. All thresholds are proposals until someone owns them.

## Overview

Today phones find updates at
`https://github.com/<owner/repo>/releases/latest/download/manifest.json`. The test repo is
public, so anyone can list every release, download every APK and read its manifest.

**Proposal:**
- Move the manifest and the APKs into a private S3 bucket in eGov's AWS account (af-south-1).
- Phones read them through CloudFront (AWS's CDN) at a web address eGov owns.
- Phones need no login and nothing expires.
- The phone's own checks on the APK do not change: sha256, signing certificate, package and server/tenant.

**Does it help?** Yes, but only in one shape:
**private bucket + CloudFront + an eGov-owned address + a narrow publisher role + a release register.**
S3 with signed links would work worse than GitHub here: links expire, and both download
engines send a HEAD request whose status they never check (code).

**What no host can do:** keep the APK secret from someone who holds a phone.
- About 4,000-5,000 shared phones per state each hold the APK.
- Anything inside it, such as the update address, can be read by whoever copies it.
- So "private" can mean "nobody in the public can find, list or download it".
- It cannot mean "only today's workers can download it" unless every download needs a fresh login, and that conflicts with required updates (P1).

## Analysis

### 1. Threat model: what "private" can mean

| Who | Today (public repo) | After this design |
|---|---|---|
| Anyone on the internet, search engines | Full release list, notes, every APK | Nothing: no listing, no index, no guessable address |
| Field worker who forwards the APK | Has it | Same; no design stops this |
| Someone who copies an APK (former worker, friend) | Repo name → every later release | Channel address → later releases of that state (Level 1 accepts this) |
| Someone with publisher rights (stolen or misused) | Can publish, delete (404 ends every lock) | Can publish or retire one channel. No delete. Every write is logged and announced to a second person |

What each thing is worth:
- **APK bytes:** low secrecy value. Their integrity comes from the signing key.
- **Server addresses:** low. They follow a public pattern and need a login.
- **Release history and notes:** medium. This is what a public repo shows that a phone does not.
- **Write access to the manifest:** highest. The manifest is unsigned, so whoever writes it can lock or unlock Home for a whole state.
- **The host being up:** high while a lock or required release is live.

### 2. The hard problems

| # | Problem | The contradiction inside it |
|---|---|---|
| P1 | Who may read | "Private" vs "an expired-login phone must still take a required update" |
| P2 | Where the newest release is, how fresh the answer is | Fresh manifest vs CDN cache |
| P3 | Publish in one step, halt, roll back | Android cannot downgrade; a shown card ignores "older"; flags are tied to the APK |
| P4 | Resumable 67 MB download for hours | Expiring signed links and HEAD vs today's downloader |
| P5 | Lock and required rules stay safe | "End the lock when the release is gone" (fails open) vs "freeze when in doubt" (fails closed) |
| P6 | Host down while a lock is on | One region is cheap; a lock makes the host part of field work |
| P7 | Load, throttling, cost | A per-IP limit that stops abuse also stops a whole operator behind carrier NAT |
| P8 | Layout for 18+ environments | Isolation vs number of things to keep equal |
| P9 | Phones already on GitHub | Deleting or hiding the repo gives a 404, which ends their locks and stops their updates |
| P10 | Publisher rights, audit, alarms | Interactive safety questions in the script vs automation |

### 3. Solutions per problem, critique, pick

#### P1. Read access

| Option | Strongest objection | Verdict |
|---|---|---|
| A1 Public bucket, random path | Bucket counts as public; eGov rules may forbid it (UNVERIFIED) | Fallback only if CloudFront is refused |
| **A5 Private bucket + CloudFront (origin access control) + random channel path, no key** | A copied APK leads to later releases of that state (Level 1 accepts this) | **Pick for v1** |
| A5+key: same plus a key header checked at the edge | See the box below | Only if Amit asks, with the conditions below |
| B Presigned S3 links from a DIGIT endpoint | HEAD is likely refused (UNVERIFIED), and the HEAD status is never checked (code) → wrong size, bad checksum. Expires mid-download, and 403 is permanent. Needs login. New service in 18 environments | Reject |
| C CloudFront signed links from a backend (APK only) | Login dependency, expiry; 401 handling in both engines | Only if Level 2 is ruled |
| D DIGIT filestore | No `.apk` allowed, 5 MB default limit, login, presigned GET, one shared bucket | Reject |
| E Proxy through the DIGIT gateway | ~1.5 Gbit/s through the sync path on release day; a 200 answer to a ranged request corrupts the file (code `chunk_worker.dart:63-100`) | Reject |
| F Private GitHub + token in the APK | Token reads every release; 5,000 phones share 5,000 requests/hour; token belongs to a person | Reject |

> **Why no key in v1 (changed from v1 of this brief, after round 2, all four reviewers):**
> 1. A key can only ever be added, never removed. Old builds keep their key for life, and removing it gives them a permanent 403 (code `update_decisions.dart:159-164`), which also keeps a locked Home locked.
> 2. If phones are on GitHub today (Q1), the bridge APK sits on public GitHub with the key inside, so the key is public from day one.
> 3. The key would go on every manifest request too, and to whatever host `downloadUrl` names (code `digit_installer.dart:111,159`). The Kotlin engine fixes it for the whole download.
> 4. It must wait for the HEAD-status fix (E2), or a key mistake shows as "bad checksum".
>
> It adds one thing: a link seen on its own (screenshot, chat) does not download.
> If Amit wants it, the conditions are: an add-only key set at the edge, E2 fixed first, a same-host rule for the header, a name other than `Authorization`, and never on a bridge APK.

**Privacy levels, Amit picks (Q4):**
- **Level 1, "no open door"** = A5. No login. An expired-login phone still updates.
- **Level 2, "a copied APK must not lead to later releases"** = the manifest stays on A5, and only the APK goes through C. Price: an expired-login phone cannot update, a new service is needed in every deployment, and both engines need 401 handling.

#### P2. Manifest location and freshness

- **One fixed key per channel:** `<channel>/manifest.json`.
- **Explicit cache headers** (Sonnet: with no header, CloudFront keeps it for 24 h, UNVERIFIED):
  - manifest: `Cache-Control: max-age=60`;
  - APK: `max-age=31536000, immutable`.
- **Every publish and every retire invalidates `manifest.json`** and polls until the new answer is served. Reading back through one edge proves nothing about the others.
- **Error caching on the manifest path:** a few seconds at most. **No custom error pages.**
- **The one irreversible choice:** the APK carries a **full manifest URL** (`UPDATE_MANIFEST_URL`, https only, a host, no user-info, else updates are off) on an eGov-owned address, never a raw `*.cloudfront.net` name. The channel path and the domain are baked in for life, so moving them later needs a bridge release.

#### P3. Publish, register, halt, rollback

**Write-once APKs.** Key `<channel>/apk/<versionCode>-<sha256>.apk`.
- Enforced by the bucket, not by the script: the publisher has no delete right, versioning is on, and `apk/` has no expiry rule. Optionally, an `If-None-Match: *` conditional write (UNVERIFIED in af-south-1).
- A key that never changes means a running download never gets mixed bytes, and resume keeps working.

**Release register.** Each release writes `<channel>/releases/<versionCode>.json`, once.
- The script compares a new build with the **highest version ever published**, not only with the live manifest.
- Reason (round 2, all four): after a retire the live version is 0, so "higher than live" would accept a reused or lower version code. The result would be a split fleet: phones holding the bad build would never take the fix.

**Publish order:**
1. All of today's checks, unchanged:
   - identity read from the built APK;
   - comparison with the live manifest and with the register;
   - the "required?" and "lock?" questions;
   - stop on a live lock when unattended.
2. **New check: the APK's own `.env` manifest URL must be this channel's URL and must answer** with a valid manifest. A typo there would strand every phone with no error, and a wrong channel would move phones (Opus, Sonnet).
3. Upload the APK.
4. Read it back through CloudFront: HEAD, the first and last byte ranges, and a full sha256.
5. Write the register entry.
6. Write `manifest.json` with a conditional `If-Match: <live ETag>` (UNVERIFIED in af-south-1). Two publishers cannot overwrite each other.
7. Invalidate the manifest, then poll until it is served.
8. Post every manifest write to the release channel, so a second person sees it.
9. A publish that cannot be read back through CloudFront has failed.

**Halt a bad release = "retire" manifest** (`versionCode: 0`), with no app change.

Content of the retire manifest:
- `version: "retired"`;
- a `downloadUrl` on the eGov host that answers 403;
- a `sha256` of 64 zeros;
- **all identity fields kept** (package, certificate, `baseUrl`, `tenantId`), or the next publish falls back to "trust FIRST_RELEASE";
- `retiredVersionCode`.

The script must parse the manifest back before writing it. A missing field would be a parse failure, which phones read as "unreachable", and then the retire would do nothing.

What a retire does on the phone (code-traced by the advisor and 3 council members; no test run yet):

| Phone state | Effect of a retire |
|---|---|
| No card | Nothing to do ("up to date") |
| Card shown, nothing running | Card ends at the next tap or menu check: a background check skips a shown card. A tap asks the server first, so nothing installs |
| Home locked, no run | Lock ends at the next check: locked phones always ask |
| Required run, downloading | Download finishes, then the install step asks the server, gets "up to date" and stops |
| Required run, waiting for connection | Download restarts by itself without asking, then the same as above: nothing installs |
| File downloaded, "Install now" | Tap asks first → "no longer offered". The file is removed at next start |
| **Android's confirm screen open** | **Cannot be stopped:** "Open install screen" is local (code `app_update_controller.dart:754`). Candidate app fix: re-check there (Q9) |
| Offline with a saved update | Card stays; nothing installs offline; forgotten at the next online check |
| Captive portal | Parse failure = "unreachable": a portal can never fake a retire |

What a retire costs, stated plainly:
- It ends **every** lock and **every** requirement in the state, and updates stay off until a fixed build is published.
- It cannot "halt release 121 but keep release 120's lock".
- Publishing 120 again does stop installs of 121, but phones showing 121's card stay stuck until the app restarts (code `:1092-1094`).

**Rollback = roll forward.** The first release after a retire must have a version code above the highest ever published (register check).

**Flags belong to a release.** The app identifies a release by `versionCode:sha256` (code `update_decisions.dart:7-8`). Changing `requiredBelowVersionCode` or `lockHome` for the same APK is ignored by running apps.
- So "announce now, lock next week" needs a second APK and a second 67 MB download per phone (about 335 GB per state).
- The alternative is an app change that lets a "same" answer **raise, never lower** the flags (Q10).

#### P4. Resumable download

With A5 (no expiry, no key), HEAD, `Range`, `ETag` and `Accept-Ranges` pass through CloudFront, so the host move itself needs **no downloader change**. The task id is `versionCode.sha256`, not the URL (code `digit_installer.dart:64`).

Defects in today's downloader. They are host-independent, also hurt GitHub, and should be fixed with tests written RED first:
- **E2: HEAD status never checked** (code `digit_downloader.dart:135-138`, `BackgroundDownloadService.kt:415-421`).
  - A 403 or a captive-portal page gives a wrong size, then a "bad checksum".
  - Or the partial file is deleted (`.kt:443`).
  - Or Android falls back to one stream with no resume and no free-space check.
- **E3: a chunk retry counts the same bytes twice**, in Kotlin (`.kt:619-631`, checked by me) and in Dart (`chunk_worker.dart:40-79`, checked by the synthesizer).
  - The inflated count is saved, a later resume skips bytes, the checksum fails, and all 67 MB download again.
- **Retry behaviour:**
  - chunk retries have no jitter and retry on 4xx (`chunk_worker.dart:49-53`);
  - `Retry-After` is ignored;
  - one phone can send about 64 chunk requests in a minute against a 429 (Fable round 2).
- **E1: a fresh manifest of the same release is not adopted** (code `app_update_controller.dart:1081-1083`). Harmless while URLs never change; it matters only for Level 2.

#### P5. Lock and required-update safety on the new host

All the ways a Home lock can end today (round 2, code):

| Path | When it is right | When it is wrong (fail-open) |
|---|---|---|
| A newer release without the lock | Normal release | Publisher mistake |
| "Up to date" (version at or below installed) | Retire; phone already updated | **A manifest from another channel with a lower version**: `fetchLatest` answers "up to date" before checking server/tenant (code `digit_installer.dart:127` vs `:129-135`) |
| "Refused" (identity mismatch) | — | **Another state's or UAT's manifest in this channel** ends the lock (Opus round 2) |
| 404 | GitHub: release deleted | A typo, a deleted file, or DNS pointing at a server that 404s |
| Hand-passed newer APK | Emergency fallback | — (ends at next start, no check needed) |

Picks:
1. **404 means nothing on the new host.** It is treated like 403/5xx ("unreachable", freeze).
   - This needs a per-source flag in `recheckDecision`: tie it to which `.env` key the build used, not to the host name.
   - It splits the existing "404 ends the lock" test (`app_update_controller_test.dart:2734`).
   - It reverses ruling P4 for the new host only, so Amit must rule (Q5).
2. **Check identity before the version** in `fetchLatest`, so a wrong-channel manifest is "refused", never "up to date". Then Amit rules whether "refused" may still end a lock on the new host (Q5). The safe answer is "no, freeze".
3. **No list right for CloudFront.** A missing file answers 403, never 404.
4. **The script's channel and URL check (P3 step 2) is the first line of defence.** The phone's identity check is the second.
5. **A lock now fails closed, so a break-glass path is required** before the first lock-on release:
   - a named break-glass person or role;
   - a hand-passed-APK drill on a UAT phone (UNVERIFIED on device);
   - the outside probe (P10);
   - a time target for lifting a wrong lock (Q-B).
6. **A new channel starts with a retire manifest**, so the first publish has something to compare with and phones never see 403 as "host down". The publisher role needs list rights on its own folder for the script's first-release read (`github_publish.sh:160-166`).

#### P6. Availability

**One region (af-south-1) + CloudFront.** The DIGIT backend is in the same region, so a second region buys little. Origin failover stays a documented option, not built.

Guarantee, stated precisely: **fail frozen.**
- When the host cannot answer, no phone changes state.
- The only user-visible cost of an outage is that a live lock cannot be lifted and a required update cannot start.
- So the real target is **time to lift a wrong lock** (Q-B), not uptime.

Durability:
- versioned bucket;
- no deletes in normal work;
- deletion protection on the bucket itself;
- DNS record removed **before** its distribution, never after. A DNS name left pointing at a deleted distribution can be claimed by someone else, who could then serve a manifest and lock or unlock a state.

#### P7. Load, rate limiting, throttling, cost

**Load (proposals, UNVERIFIED prices):**
- **Checks are not all throttled** (code): only the sync tick is limited to once per 10 min. Home opens, the menu check and a locked phone ask every time.
  - Per state: 5,000 phones, maybe 10-20 Home opens an hour → up to ~30 requests/s.
  - Served from the CloudFront cache with `max-age=60`; trivial for CloudFront.
- **Fleet:** 18 states × 5,000 phones × ~50 checks a working day ≈ 130 million requests a month. That matters for WAF per-request billing.
- **Downloads:** 335 GB per state per release, about 6 TB for an all-states release, at about 35-55 USD per state per release.
- **Peak:** about 20,000 open connections for one state (4 chunks per phone). CloudFront handles that; a carrier NAT might not.
- **CloudFront price class:** must include African edges. Sonnet says `PriceClass_100` does not (UNVERIFIED).

**Throttling:**
- Server: a WAF rate rule in **count-only** mode for one real release. Measure the busiest IP per 5 minutes, per operator, then decide.
- Any block must answer **429**, never 403. The downloader retries 429; it gives up after 3 restarts without progress, then "Try again". So a long block ends a required run on "Back to Home". State that this is accepted.

**Client changes:**
- jitter on the check and on chunk retries;
- honour `Retry-After`;
- no chunk retry on 4xx other than 408/429;
- a cap on chunk requests per minute.

**Staged rollout:** not in v1 unless Q7 says yes. If yes: `rolloutPercent` plus a stable per-device hash, ignored by required releases. Its real value is limiting a bad release, not reducing load.

#### P8. Layout

**Two buckets (PROD and non-PROD), one distribution each.**
- One **random** channel folder per build identity (state + environment + package), e.g. 128 bits. The channel→state map lives in a private repo, and access to that repo must be named.
- The publisher role may put into its own channel folder and list it. It may not delete objects or object versions, or change policies. A separate admin role does everything else.
- A bucket per state was rejected: more things to keep equal, no gain over folder-scoped rights.

Open for DevOps:
- Are kebbi-azm and chad-prod in another AWS account, or do they have data-location rules?
- Do UAT and PROD builds share a signing key? (Opus round 2; if yes, the phone's certificate check cannot tell them apart.)

#### P9. Migration from GitHub

**Fact (code):** the updater is on `origin/smc-mc-develop`, `origin/smc-mc-app-installer` and `origin/smc-mc-base-push-apk-updates` (first commit 3cc51af84, 2026-10-07), with no tags. Whether any field phone has `UPDATE_RELEASE_REPO` set is unknown (Q1).

**If none:** switch before any field build, delete the dead "All releases" screen, and close the test repo.

**If some:**
1. **The app accepts both keys:** `UPDATE_MANIFEST_URL` wins, and `UPDATE_RELEASE_REPO` builds the GitHub URL. Remove the three GitHub-only gates:
   - `_start` (`app_update_controller.dart:508`);
   - the menu item (`authenticated.dart:653`);
   - `usableSavedUpdate`.
   Each would otherwise silently switch off the updater on a URL-only build.
2. **The saved update stores the manifest URL, not `repo`** (`update_decisions.dart:75-92`). A phone that switches host forgets its saved update once.
3. Publish the same release on S3 first.
4. Then publish one **bridge** release on GitHub whose APK carries the S3 URL. The bridge never carries `lockHome`.
5. The GitHub repo then keeps its last release, public and undeleted, for as long as such phones exist. It should first move from the personal account to an eGov org (Q1).
6. During the bridge period the two hosts give 404 different meanings. Test each row of the decision table per source.

**At the login screen** no host helps: checks run only after login (code).

#### P10. Publisher rights, audit, observability

**Credentials:**
- Short-lived SSO or assumed-role credentials scoped to one channel. Never keys in `tools/secrets.env`.
- CI with OIDC can come later.
- A signed manifest (public key in the APK) is deferred. Trigger to build it: more than a few publishers, shared machines, or CI publishing.

**Fix while rewriting the script:** it writes `publishedCertSha256`, while the phone reads `signingCertSha256`, so the manifest certificate pin never runs (code `tools/github_publish.sh:332`).
- Turning it on must not fail when Android returns no certificate (Sonnet round 2).
- The installed-certificate comparison (`digit_installer.dart:576-579`) already protects updates.

**Alarms** (proposed, owner needed, Q-A):

| Signal | Threshold | Catches |
|---|---|---|
| **Outside probe** every 5 min from outside AWS: GET manifest, parse, HEAD its APK, check size | 2 failures in a row → page | Policy, certificate, DNS, bad publish. The single most valuable alarm |
| Manifest 4xx share per channel | > 5% for 10 min | Wrong policy or path |
| 5xx share | > 1% for 10 min | Origin trouble |
| Manifest requests in working hours | 0 for 30 min on an active channel | Operator block, DNS |
| Bytes per channel per day | > 3 × phones × APK size | Download loop, retry storm |
| Billing | 50/80/100% of a named monthly budget | Backstop (lags hours) |
| Certificate days left | < 30 | Renewal broken |
| Any write to `manifest.json` | Always post to the release channel | Unsigned manifest: a second person sees every change |

**Proposed SLO:** the manifest answers 200 on 99.9% of probe runs per month (about 43 min dark).
**Operational target:** a wrong lock is lifted within 30 min of the first report in working hours (Q-B).

**Logs:**
- CloudFront access logs hold phone IP addresses: set retention (90 days proposed) and ask about data location. The log bucket may have to sit outside the opt-in region (UNVERIFIED).
- CloudTrail data events for the bucket must be turned on; they are off by default.

**Security notes (UNVERIFIED for eGov's account):**
- CloudFront certificates and CloudFront-scope WAF live in us-east-1, and af-south-1 is opt-in. Region restrictions would block this design.
- HTTPS only, modern TLS.
- **No certificate pinning on this host:** the AWS certificate renews yearly, and a pin would stop every update.

**Uptake:** the CloudFront logs give downloads per version. Whether the app reports its version to the backend is UNVERIFIED.

**Runbooks needed before the first PROD release, one page each:**
- publish;
- retire and roll forward;
- lift a wrong lock;
- "phones get 403";
- host dark while a lock is live (hand-pass the APK);
- leaked publisher credentials;
- add a channel;
- remove a channel (DNS first, then distribution);
- bridge release.

### 4. Failure-mode table

| Failure | What phones do (code unless marked) | How we see it | First action |
|---|---|---|---|
| Host or CloudFront down, 5xx, timeout | Keep state; a lock stays; downloads restart 3× then "Try again" | Probe, 5xx alarm | Wait; past the Q-B time limit, hand-pass the APK |
| Wrong policy (403 everywhere) | Manifest: freeze. APK: download fails for good | Probe, 4xx alarm | Roll the policy back from version control |
| Certificate expired, DNS wrong | "Unreachable", freeze | Probe, certificate alarm | Fix; never repoint the name in a hurry |
| Dangling DNS to a deleted distribution | Someone else could serve a manifest: lock or unlock. Cannot install code | Nothing unless watched | Rule: DNS removed first |
| Bad release published | Phones without a card take it at the next check; required runs at the next tap | QA, downloads per version | Retire, then a fixed higher build |
| Lock published by mistake | Whole state locked within minutes | Field reports | Retire (also clears every other lock) |
| Wrong channel or UAT manifest in a PROD channel | Lower version → "up to date" ends locks; else "refused" | Script check should stop it; manifest-write post | Republish the right manifest; app fix P5 pick 2 |
| Manifest points at a missing APK | Card, then a permanent download failure | Script read-back prevents it | Keep the read-back mandatory |
| Publisher credentials stolen | Lock, unlock or retire one channel; cannot install code | Manifest-write post, CloudTrail | Cut the role, restore the manifest version |
| Channel path leaked | Anyone downloads; costs money | Bytes alarm | Accepted at Level 1; WAF block with 429 if cost matters |
| Download loop or cost runaway | Nothing | Bytes alarm | WAF rate block with 429 |
| Stale edge after publish or retire | New-then-old visible for one cache period | — | Invalidate and poll (P3) |
| Two publishers at once | The second conditional write fails | Script error | Run again |
| Device or laptop clock wrong | No effect: nothing is time-signed | — | Keep it that way |

### 5. Target architecture

```
publisher (named, short-lived SSO role: put + list on one channel, no delete)
   | publish script: today's checks + register + channel/URL check + read-back
   v
S3 "updates-prod" (af-south-1, Block Public Access, versioning, deletion protection)
   <channel>/apk/<versionCode>-<sha256>.apk   write-once, max-age 1 year, immutable
   <channel>/releases/<versionCode>.json      register (highest-ever check, audit)
   <channel>/manifest.json                    conditional write, max-age 60, invalidated
   ^ CloudFront reads only (origin access control, GetObject, NO list)
CloudFront (GET/HEAD, HTTPS only, price class with African edges, short error cache,
            no custom error pages, logs, WAF count-only)
   ^ https://updates.<eGov domain>/            outside probe every 5 min
phone: UPDATE_MANIFEST_URL in .env; no login, no key, no clock; downloader unchanged
```

A second identical pair serves UAT and dev.

### 6. What stays exactly as it is

- `UpdateManifest` fields.
- The sha256, certificate, package and APK-`.env` identity checks.
- Required updates, sync-first, no Cancel, Home lock.
- Refusal memory, the free-space rule, the 15 s check timeout and the 10-minute tick.
- Every publish-script check before upload.

Deliberate changes:
- The 404 rule (and possibly the "refused" rule), Q5.
- The order of the identity and version checks (P5 pick 2).
- The saved-update key.
- Deleting the dead "All releases" screen (nothing references it, code).

## Goals vs. Non-Goals

**In-scope goals:**
- Level 1 privacy.
- Named, narrow, logged write access.
- A host-neutral manifest URL on an eGov address.
- Write-once APKs and a release register.
- Atomic publish with read-back and invalidation.
- A retire/halt switch.
- Lock-safe status handling with a break-glass path.
- Alarms, an outside probe, runbooks.
- Migration if Q1 needs it.
- Downloader fixes E2 and E3 plus client backoff.

**Non-goals:**
- Hiding the APK from anyone who holds a phone (impossible).
- Level 2, unless ruled.
- A key in v1.
- A second region.
- A per-phone manifest service.
- DIGIT filestore.
- Signed links.
- A signed manifest in v1.
- Staged rollout in v1, unless Q7 says yes.
- Updates from the login screen.

## Alternatives Weighed

- **Stay on public GitHub:** rejected by author. Public list and APKs. GitHub can carry the load (no stated release bandwidth limit), but may throttle "excessive" use at its discretion. A public repo under an eGov org is the cheapest answer if capacity were the only worry.
- **Private GitHub + token in APK:** rejected. The token is readable from any APK and reads every release; there is one 5,000/hour limit for all phones; the token is a person's.
- **DIGIT filestore:** rejected. No `.apk`, 5 MB default limit, login, expiring presigned GET links, one shared bucket.
- **Presigned S3 links:** rejected. HEAD, expiry (403 is permanent), login, and new services.
- **Gateway proxy:** rejected. Release-day bandwidth through the sync path, and ranged requests are unsafe.
- **Key header in v1:** deferred (P1 box). It can only be added, never removed, and it leaks via the bridge.
- **List right for CloudFront (true 404):** rejected. A deleted or misrouted manifest would unlock a state.
- **Bucket per state:** rejected. More to keep equal, no gain over folder-scoped rights.
- **Halt by republishing the previous release:** rejected as the halt tool. Shown cards stay stuck until restart.

## Key Decisions & Staging for Next Steps

### Questions, ranked (plain wording for the programme owner where needed)

1. **Q1 (Amit).** Has any phone outside our own team ever had a build that updates itself from GitHub? If yes: which states, roughly how many phones, which repo? (The updater is on `smc-mc-develop`.)
2. **Q2 (Amit).** May we change the app before the move (new URL key, lock rules, downloader fixes: about a week plus tests), or must step one touch only the hosting?
3. **Q3 (Amit + programme owner).** A worker's session has run out, so sync fails until they log in again online. Must that phone still be able to download a required update? (Today: yes, once someone is logged in. A phone at the login screen never checks.)
4. **Q4 (programme owner).** After the move nobody can find or list our app online. But someone who has the app on a phone, including a worker who has left, can still fetch later versions. Stopping that needs a fresh login for every download, and then phones with an expired login cannot update. Is the first level enough?
5. **Q5 (Amit).** On the new host a missing or wrong file would **freeze** things, so an operator mistake can never unlock a whole state.
   - A lock would end only when we publish something: a new build, or a "no release" notice.
   - The notice also unlocks every phone and stops updates until a fixed build is out. It cannot stop a download that already started.
   - Acceptable as the emergency stop?
   - And should a "refused" (wrong state/server) answer also freeze instead of unlocking?
6. **Q-A (Amit + DevOps).** When the update host breaks at 07:00 on a campaign day, who gets the alarm and who may act? On call, or office hours only?
7. **Q-B (programme owner).** If Home is locked on a whole state and we cannot lift it from our side, how long before supervisors pass the new app phone to phone: one hour, half a day, a day?
8. **Q6 (Amit, then DevOps).** Who publishes PROD (names, how many, whose laptops)? Must a second person see each release? Can they get short-lived SSO roles?
9. **Q9 (Amit).** Fix now that Android's install screen, once open, still installs a halted release?
10. **Q10 (Amit).** May a "same release" answer raise (never lower) the required/lock flags, so a lock can be added without a second 67 MB download?
11. **Q7 (Amit).** Every phone at once, or a small share first?
12. **Q-C (Amit / finance).** Who pays the AWS bill, and at what monthly amount should an alarm go off? (Estimate ~35-55 USD per state per release, UNVERIFIED.)
13. **Q11 (DevOps).**
    - Can you create two private buckets, two distributions with origin access control, a log bucket, alarms, and a certificate + DNS name under an eGov domain?
    - May we use us-east-1 (certificates, WAF)? Is af-south-1 enabled for that account?
    - Where may logs with phone IPs live, and for how long?
    - Who owns the DNS zone?
    - Are kebbi-azm and chad-prod in the same account? Do UAT and PROD share a signing key?
14. **Q12 (DevOps / field ops).** Do field SIMs or an MDM restrict hosts? Which operators are used?
15. **Q8 resolved:** the "All releases" screen is dead code (nothing imports it), so delete it.

### Probes before any build (each under an hour, throwaway bucket + distribution)

- **P-1:** HEAD and ranged GET through CloudFront: status, `Content-Length`, `ETag` (stable across edges and on HEAD vs GET), `Accept-Ranges`.
- **P-2:** a missing key without the list right → 403? Root path → no listing?
- **P-2b:** a manifest that was deleted in a VERSIONED bucket (delete marker), without the list right: 403 or 404? A 404 here would end every lock in a state (Opus, round 3). Must be answered before any lock-on release.
- **P-3:** the real app, release build, on the moto e13, pointed at a test channel: full download, airplane mode at 50%, process kill, resume from the same byte.
- **P-4:** cache: `max-age=60` vs no header; time to see a new manifest with and without invalidation; error caching.
- **P-5:** conditional writes (`If-None-Match: *`, `If-Match`) in af-south-1 with the publisher's CLI.
- **P-6:** presigned GET with HEAD → 403, and what each engine does. This closes B and D with evidence.
- **P-7:** fetch from a field SIM in one state; note the shared public IP.
- **P-8:** price lines: af-south-1 egress, CloudFront Africa price class, WAF per request.
- **Repo:** RED tests for E2, E3, the retire states (continue step after a finished download, waiting phase), and the per-source 404 rule.

### Build order (each step is safe to stop after; each commit needs Amit's own go-ahead)

1. Answers to Q1-Q5, Q-A, Q-B. No code before them.
2. Probes P-1 to P-8.
3. Downloader fixes E2, E3 and client backoff, RED tests first. They also help GitHub today.
4. App:
   - `UPDATE_MANIFEST_URL` with the GitHub key still accepted;
   - the three gates removed;
   - saved update keyed by URL;
   - per-source 404 rule and identity-before-version, per Q5;
   - confirm-screen re-check, per Q9;
   - dead screen deleted.
   Unit tests plus a mutation check.
5. Publish script S3 transport, keeping every existing check and its bash tests; add the register, the channel/URL check, read-back, invalidation, retire mode and the cert field fix. Run against the non-PROD bucket.
6. Device run on a release build:
   - the QA rows in `qa_update_verification_cases.tsv`;
   - 403 manifest with a live lock (stays locked);
   - retire in each phone state above;
   - hand-passed APK ending a lock.
7. PROD bucket, distribution, domain, roles, logs, alarms, probe, runbooks. First a low-risk channel with a release that is neither required nor locked. WAF in count mode.
8. Bridge release, only if Q1 says so.
9. First required release on the new host. First lock-on release only after the break-glass drill.

### Found on the way (separate from this design)

- `lib/utils/download_image.dart:12` fetches `filestore/v1/files/id` with no login token (code). Either that endpoint is open without login, or the signature download fails. Check privately with DevOps/security; do not discuss it in public channels.
- The manifest certificate pin never runs (field-name mismatch, P10).
- The required-update and Home-lock commits are already pushed (`origin/smc-mc-base-push-apk-updates` at 76ca7f635, 2026-12-19 00:18).
- Required-update doc section 13 "Marked for later" is still open for review (standing reminder).
