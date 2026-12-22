# Advisor round 1 (Fable): update hosting on S3

Date: 2026-12-19. Input: `facts.md` in this folder, plus code reads listed below.
"UNVERIFIED" marks every claim I did not check in code or in a document.

Code I checked myself (branch smc-mc-base-push-apk-updates):

- `installer_config.dart`: the manifest URL and the releases API URL are the only GitHub-specific URLs; `githubToken` is `''`.
- `app_update_controller.dart:517`: the same `headersBuilder` goes to the manifest fetch and the download.
- `digit_installer.dart:64`: the download task id is `versionCode.sha256`. It does not contain the URL, so the download URL may change between two resumes of one release.
- `digit_downloader.dart:134-160`: `HEAD` first; resume needs the same size and the same `ETag`.
- `chunk_worker.dart:58`: the Dart engine calls `headersBuilder` again for every chunk. `native_background_bridge.dart:59-68`: the Kotlin service gets the headers once, as a fixed map. The URL is fixed in both.
- `digit_installer.dart:576-579`: the APK's signing certificate is compared with the installed app's certificate, not only with the manifest's value.
- `update_decisions.dart:54-57`: only 404 gives `notFound`; every other failure gives `unreachable`.

---

## 1. Reframe: what "private" can and cannot mean

### 1.1 What can never be prevented

1. Every installed phone holds the full APK. Any user can copy it off the phone (file-share apps, `adb pull`, a file manager on some phones). With 4,000-5,000 shared phones per state, the APK is in thousands of hands by design.
2. Everything inside the APK is readable by whoever holds it: the `.env` (server URL, tenant), the update URL, and any token or header secret put there. A secret that the phone uses without a user login is a public value with a delay.
3. The server URLs are not secret anyway. `<state>-hcm.digit.org` follows a pattern, and TLS certificates for these names are in public certificate logs (UNVERIFIED for these names, true in general).
4. Android itself refuses an update signed with another key. So an outsider who can read APKs gains no way to push software to phones.

Conclusion: **confidentiality of the APK against a person who holds a phone is not achievable.** The design must not pay for it.

### 1.2 Adversaries and what each can get

| Adversary | Today (public GitHub repo) | What they could do with it | Can a design stop it? |
|---|---|---|---|
| Anonymous internet user, crawler, search engine | Lists all releases, notes, every APK | Learns the programme's app, server names, release history; downloads at will; can run up traffic | Yes: no listing, no index, no guessable URL |
| Field worker who forwards the APK | Has the APK already | Gives it to anyone | No |
| Former worker with an old phone or APK | Reads the update URL, fetches all later releases | Gets newer APKs. Cannot log in (server decides that) | Only with login-gated downloads (see 3.1), at a high price |
| Someone who unpacks the APK | Reads `.env`, update URL, any embedded secret | Same as the former worker | No, for anything embedded |
| Someone who gets WRITE access to the host (stolen publisher account or key) | Can publish a manifest | Cannot install their own APK (certificate check + Android). CAN set `lockHome`/`requiredBelowVersionCode`, or delete the release (404 ends a lock). That stops or unlocks field work on every phone of a state | Yes: narrow write rights, audit, no long-lived personal credentials |
| Network attacker / captive portal | Sees TLS only | Blocks the update. Cannot change it | Not by hosting; the app already fails safe (`unreachable`) |

### 1.3 What each asset is worth

- **APK bytes:** low secrecy value (see 1.1). High integrity value, already protected by the signing key, not by the host.
- **Server URLs in `.env`:** low. They are discoverable and protected by login.
- **Release history and notes:** medium. This is the one thing a public repo exposes that an installed phone does not: a full, browsable history with notes, for anyone, forever.
- **Manifest flags (`requiredBelowVersionCode`, `lockHome`) and the manifest's existence:** the most valuable asset. Write access to it is a switch that can stop a campaign day. The manifest is not signed; its integrity is TLS plus "who may write to the host".
- **Availability of the host:** high once a required or lock-on release is live. The host becomes a dependency of field work.
- **Ownership of the host:** today the test repo is under a personal account. An organisation-owned place with audited write access is a real gain, separate from secrecy.

### 1.4 The real goal, restated

"Private" should be read as these four goals, in this order:

1. **Controlled write:** only named publishers can change what phones see, and each change is logged.
2. **Not discoverable:** no public listing, no search-engine entry, no browsable history, no guessable URL.
3. **Predictable capacity and cost** under eGov's own account, with no third party able to throttle a required release.
4. **A URL that eGov owns**, so the host can change later without touching phones.

"Only authorised people can read the APK" is NOT on the list, because 1.1 makes it false under every design.

### 1.5 Contradictions the design must resolve

- **C1. Private vs. self-repair.** A reader check based on user login makes the update depend on login. But a required update is the tool for repairing the app, login included. Also: the app is offline-first, sessions expire while a user keeps working, and a phone may hold an old token. If the check answers 401/403, the app maps it to `unreachable` and stays as it is: the phone that most needs the update cannot get it. The update channel must depend on fewer things than the app it repairs.
- **C2. Short-lived signed links vs. long resumable downloads.** A 67 MB download on a weak network can take hours and several restarts. The URL and (in the Kotlin service) the headers are fixed at start. A link that expires gives 403, and the downloader treats 403 as permanent (no auto-retry).
- **C3. S3 presigned GET vs. the `HEAD` request.** A GET-signed S3 link answers 403 to `HEAD` (UNVERIFIED here, standard S3 behaviour). The downloader always starts with `HEAD`.
- **C4. "Missing means 403" vs. "404 ends a lock".** A private bucket answers 403 for a missing key when the caller may not list. The app's rules give 404 and 403 different meanings. The host changes which one phones see, so the lock rules change meaning without any code change.
- **C5. Fresh manifest vs. edge cache.** A CDN gives reach and lower cost, and can serve an old manifest for its cache time.
- **C6. Private APK vs. offline fallback.** In low connectivity the practical fallback for a locked phone is a supervisor passing the APK from phone to phone. That fallback requires the APK to be freely copyable.
- **C7. Device clock.** Any scheme where the phone signs a request or judges an expiry breaks on phones with a wrong clock. All time checks must be on the server side.
- **C8. Rate limiting per IP vs. mobile networks.** Many phones of one operator share few public IPs (carrier NAT; UNVERIFIED for the Nigerian operators in use). A per-IP limit that stops an abuser also stops a ward's phones.

---

## 2. The hard sub-problems

- **P1. Read authorisation.** What, if anything, must a phone present to read the manifest and the APK, given that anything embedded is public and login must not be a dependency?
- **P2. Manifest location and freshness.** Where does a phone find "the newest release for my state and environment", and how stale may the answer be?
- **P3. Atomic publish, immutability and rollback.** How does a publish become visible in one step, how do we stop two publishers or a re-upload from changing bytes under a running download, and what does "rollback" mean when Android cannot downgrade?
- **P4. Resumable download through the chosen access method.** Does `HEAD` + ranged `GET` + `ETag` resume work unchanged, over hours, through the chosen host?
- **P5. Lock and required-update invariants on the new host.** What do 404, 403 and 5xx mean on the new host, and can an operator mistake drop or freeze a Home lock?
- **P6. Availability.** What happens to field work when the host, the region, the DNS name or the operator's route is down while a lock is live?
- **P7. Load, throttling and cost.** What does a burst of 5,000 phones (and several states on one day) do, what limits are needed, and what stops a runaway bill?
- **P8. Layout for many states and environments.** One bucket or many; how are state, environment and package separated so that a publish for one cannot touch another?
- **P9. Migration.** Which phones already point at GitHub, and how do they reach the new host?
- **P10. Publish rights and observability.** Who holds write credentials, where, and how do we see that a release is being taken up or failing?

---

## 3. Candidates, objections, picks

### P1. Read authorisation

| # | Candidate | Strongest objection |
|---|---|---|
| A | **Unlisted link.** Private bucket, read only through a CDN (CloudFront with origin access control). Each channel lives under a long random path segment. No listing. No credential. | Anyone who has one APK or one phone knows the link and can fetch every later release of that channel. It is "not findable", not "access controlled". |
| B | Fixed secret header or token in the APK, checked at the CDN. | Same strength as A (the secret is in the APK). Rotation is impossible in practice: rotating it cuts off exactly the old phones that need the update. Adds a failure mode and no protection. |
| C | Login-gated: the phone sends its DIGIT token to a backend endpoint that returns a short-lived signed link. | Fails C1 (expired login cannot update). Needs a new backend endpoint in 18 environment files, makes the update depend on gateway + auth + that service, and needs downloader work for expiry (C2). Stops only the former worker, who gains nothing they can use. |
| D | Per-device identity (device attestation, per-device keys). | Large build, needs Google services on every phone (UNVERIFIED that they have them), and a rooted phone still leaks the APK. |

**Pick: A for both manifest and APK.** Reasons: it meets goals 1-4 of section 1.4; it is the only candidate with no dependency on login or backend (resolves C1); it has no expiry (resolves C2, C3) and no device-clock use (C7); it needs no downloader change. B is rejected as A with extra risk. C is the only candidate that adds real protection, and it protects the lowest-value asset.

Say this plainly to Amit, because it decides the whole design: **with A, a person who has the APK can download future APKs of that state. If that is not acceptable, the answer is C for the APK only (manifest stays on A), and the price is in section 4.4.**

Verify: (1) Amit's answer to question Q2. (2) Probe: `curl` the CDN root, the channel folder, and a wrong key; none may return a listing.

### P2. Manifest location and freshness

| # | Candidate | Strongest objection |
|---|---|---|
| A | One fixed key per channel: `<channel>/manifest.json`, overwritten on publish. Short cache time at the CDN (60 s). | An overwrite is the only pointer; a bad overwrite is live at once. (Answered in P3 by versioning + checks.) |
| B | Backend API decides the release per phone (state, version, cohort). | New service, new dependency, fails C1. Buys staged rollout, which nobody has asked for. |
| C | Manifest inside MDMS. | Needs login; MDMS is per deployment; a broken MDMS read then also breaks updates. |

**Pick: A.** S3 gives read-after-write consistency for overwrites (UNVERIFIED, documented by AWS since 2020), so the only staleness is the CDN cache. 60 s is harmless: checks run at most every 10 minutes, and the app already ignores an "older" answer while a confirmed card is shown. Resolves C5 by making the APK immutable and cached for a long time, and the manifest small and cached for a short time. Do not use CDN invalidation as part of a normal publish; a short cache time needs no extra step that can fail.

The key decision inside P2: **the app must take a full manifest URL** (`.env` key, for example `UPDATE_MANIFEST_URL`) on a DNS name eGov controls (for example `updates.<egov domain>`), not a GitHub `owner/repo`. The URL in the APK is the only thing in this design that cannot be changed later. A name eGov owns lets the bucket, CDN or cloud change without touching a phone.

Verify: publish script reads the manifest back through the CDN URL until it shows the new version (replaces `check_live_is_newest`); measure the real lag once.

### P3. Atomic publish, immutability, rollback

| # | Candidate | Strongest objection |
|---|---|---|
| A | APK at a key that contains versionCode and sha256 prefix (`<channel>/apk/<versionCode>-<sha8>.apk`), written once. Then one `PUT` of `manifest.json`. Bucket versioning on. Publisher role has no delete right. | "Written once" is a rule in the script unless the bucket enforces it. Two publishers can still race on the manifest. |
| B | A + S3 conditional writes: `If-None-Match: *` for the APK key, `If-Match: <etag>` for the manifest. | UNVERIFIED that both conditions exist in af-south-1 and in the CLI version DevOps uses. |
| C | Staging prefix, then copy to live. | Copy of two objects is not atomic; adds nothing over "APK first, manifest last". |

**Pick: A now, B if the probe passes.** One `PUT` of one object is atomic, so "APK fully uploaded and read back, then manifest" gives the same guarantee the draft-release flow gives today, with fewer steps. The existing script checks (identity from the built APK, compare with live manifest, required/lock questions, stop on a live lock when unattended) are host-neutral and must be kept; only the last 60 or so lines (upload, make public) change.

Rollback: Android cannot install a lower versionCode, and the app ignores "older". So the only true rollback is a new build with a higher versionCode. Restoring the previous manifest version only stops further uptake; phones that have updated stay updated. Write this in the runbook so nobody expects more.

Never delete: old APK keys and old manifest versions stay (a running download keeps its `ETag`; a lock-on release must never disappear).

Verify: probe B with `aws s3api put-object --if-none-match '*'` on an existing key in a test bucket in af-south-1 (expect 412).

### P4. Resumable download

| # | Candidate | Strongest objection |
|---|---|---|
| A | Unlisted link through CloudFront. `HEAD`, `Range`, `ETag`, `Accept-Ranges` pass through; no expiry. | Depends on CloudFront passing these for a 67 MB object as expected (UNVERIFIED until probed). |
| B | S3 presigned GET + downloader change: replace `HEAD` with `GET Range: bytes=0-0`, take size and sha256 from the manifest as the resume key. | Code change in two engines (Dart and Kotlin) and their tests; expiry still kills long downloads; with role credentials the link can die early. |
| C | CloudFront signed URL or cookie from a backend. | Solves `HEAD`, keeps expiry and C1. |

**Pick: A.** It needs zero change in `digit_downloader`. Note for later, whatever the host: the manifest already carries `size` and `sha256`, and the task id is already `versionCode.sha256`, so the `HEAD` request and the `ETag` are not needed for correctness. Removing that dependency would make the downloader work with any host. Do not do it now.

Verify (one probe, before any design is final): put a 67 MB file in a test bucket behind a test distribution; run the real release build's download on a phone; pull the network mid-way twice; confirm resume without restart from zero, in both the Dart engine and the Kotlin service. Also check the `ETag` is the same on every edge response and that no response is compressed or chunk-encoded without `Content-Length`.

### P5. Lock and required-update invariants

Facts: 404 hides the card, ends a Home lock and forgets the saved update; 403 and 5xx keep the current state; 403/404 on a chunk is a permanent download failure.

| # | Candidate | Strongest objection |
|---|---|---|
| A | No list right for the CDN. Missing key = 403 = `unreachable`. A channel is never "missing"; to offer nothing, publish a manifest that requires nothing. | A wrong bucket policy or a mistyped channel path looks the same as "host down": no error anyone sees, and a live lock stays on with no way out except a fixed policy. |
| B | Give the CDN the list right so a missing key is a true 404. | With the list right, a request for the distribution root can return the bucket listing (UNVERIFIED, known S3 behaviour), which breaks goal 2. And a deleted manifest would then silently drop a lock. |
| C | Map 403 to 404 with a CDN custom error response. | Turns every permission mistake into "lock ends, saved update forgotten" on all phones. Worst of the three. |

**Pick: A.** On the new host 404 should never happen, and that is the safer direction: an operator mistake freezes state instead of dropping a lock. Consequences to accept and write down:

1. "End a lock" has one path: publish a manifest without the lock (or a newer release). Deleting is not a path. This matches the existing rule "never delete a lock-on release".
2. The publish script must end with a read through the public URL (manifest 200 + first and last byte range of the APK 206). A publish that cannot be read back is a failed publish.
3. A monitor must alert on a rise of 403 at the CDN, because 403 is now the signature of both "misconfigured" and "expired".
4. `update_decisions.dart:28` comment ("404: also a renamed or private repo") is GitHub wording; the saved-update check `saved.repo == current repo` must become "same manifest URL".

Verify: unit test of the decision table already exists; add one device check that a 403 manifest keeps a live lock and a 200 no-lock manifest ends it.

### P6. Availability

| # | Candidate | Strongest objection |
|---|---|---|
| A | One bucket in af-south-1 + CloudFront. App fails static (keeps state) when unreachable. | A live lock + an outage = phones can only Sync until the host is back. |
| B | A + second bucket in another region with CDN origin failover. | Doubles the publish path (two uploads that must agree) to cover a rare event; a half-replicated publish is a new failure. |
| C | A + keep GitHub as a second URL in the app. | Two hosts to keep equal for ever; the public repo stays; defeats the reason for moving. |

**Pick: A.** S3 and CloudFront outages are rarer than the field's own network outages by a wide margin, and the app's behaviour when the host is down is already correct for everything except a live lock. The lock is the availability risk, so handle it as a process rule, not with a second region: before publishing with `lockHome`, the script must have read the release back through the public URL, and the runbook must name the fallback (a supervisor passes the APK phone to phone; Android accepts it because it is the same key and a higher version; the lock ends on the next start because the app is then up to date - UNVERIFIED on a device, worth one test).

Verify: (1) device test of the hand-passed APK ending a lock. (2) Ask DevOps whether the account already serves anything through CloudFront and which edge locations Nigerian operators reach (a Lagos edge exists, UNVERIFIED).

### P7. Load, throttling, cost

Numbers: one release = 5,000 x 67 MB = 335 GB per state. Manifest checks: 5,000 phones / 10 min = about 8 requests per second per state. Chunk requests are few and long-lived. S3's request limit (thousands per second per prefix, UNVERIFIED) is not near. At roughly 0.11-0.15 USD per GB (UNVERIFIED), one state-wide release costs tens of dollars. **Legitimate load is not a problem. The problems are abuse and the phones' own networks.**

| # | Candidate | Strongest objection |
|---|---|---|
| A | No server throttle. Billing alarm + CDN metrics alarm on bytes and 4xx. Client already limits itself (10-minute tick, 3 restarts, waits for connectivity). | A leaked link can be pulled in a loop by anyone; the alarm tells you after the money is spent. |
| B | A + a generous per-IP rate rule at the CDN firewall (WAF), for example some thousands of requests per 5 minutes. | Carrier NAT (C8): a limit low enough to matter can block a whole operator's phones; a blocked chunk answers 403, which the downloader treats as permanent. A wrong rule is worse than no rule. |
| C | Staged rollout by percentage in the manifest. | New client logic and new manifest field for a load that needs no smoothing. |

**Pick: A at launch; B only in "count" mode first.** Run the WAF rule in count-only mode for one real release, read how many requests the busiest IP makes, then decide whether a block limit can sit safely above it. If a throttle is ever turned on it must answer 429 (the downloader retries 429; it does not retry 403). Rotating a leaked link is possible per channel (publish one bridging release that carries the new URL), which is the real answer to abuse.

Also: the "All releases" screen calls the GitHub API at 60 requests/hour per IP. Behind carrier NAT that limit is shared by many phones. On the new host this screen either goes or reads one static `releases.json` written by the publish script. A browsable history is the thing goal 2 wants to remove, so my pick is to remove the screen unless someone names its user.

Verify: AWS price page for af-south-1 and CloudFront's Africa price class; WAF count-mode numbers from the first real release.

### P8. Layout

| # | Candidate | Strongest objection |
|---|---|---|
| A | One bucket, one CDN, one DNS name. Path = `<random channel id>/manifest.json` and `<random channel id>/apk/...`. One channel per build identity (state + environment + package). Write rights per channel prefix. | One bucket policy mistake touches all states. |
| B | One bucket per state (Amit's "probably"). | 18+ buckets, 18+ distributions or origins, 18+ policies to keep equal; more places for the 403 mistake of P5. Isolation gained is already given by prefix-scoped write rights. |
| C | One bucket per environment class (one for PROD channels, one for UAT/dev). | Two of everything, but it gives the one separation that matters. |

**Pick: C.** Two buckets (prod, non-prod), each with one distribution, prefix per channel. The separation that matters is "a UAT publisher or UAT script can never write a PROD manifest"; a bucket boundary makes that a property of the account, not of a script. State-level separation is done by prefix-scoped IAM. The app already refuses a manifest or APK for another server or tenant, so a cross-channel mistake is refused by the phone as a second line.

The channel id must be random (for example 128 bits, base32), not `kebbi-prod`: with pick P1-A the path IS the secret. Keep the map "channel id -> state/env" in the private config repo, and let the publish script read the channel from the built APK's `.env`, as it reads `UPDATE_RELEASE_REPO` today.

Standalone deployments (`kebbi-azm`, `chad-prod`): the update host does not need to live in the same deployment as the backend. One central update host can serve them. Ask DevOps whether Chad has a data-location rule that forbids it (UNVERIFIED).

### P9. Migration

| # | Candidate | Strongest objection |
|---|---|---|
| A | No migration: decide the host before any field build carries the updater. | Only possible if no field phone has it yet (Q1). |
| B | Bridge release: publish on GitHub one last release whose APK carries the new URL. Keep the GitHub repo and its last release for ever. | Phones that skip that release stay on GitHub for ever; the repo can never be deleted or made private (404 would end locks and hide updates). |
| C | Support both keys in the app for a time (`UPDATE_MANIFEST_URL` wins, `UPDATE_RELEASE_REPO` as fallback). | Two code paths to test. |

**Pick: A if Q1 allows; else B, with C as the code shape.** C costs little: a GitHub repo is only a special case of a manifest URL, so the app can build the URL from either key and everything after that is one path. The saved-update key changes from repo to manifest URL; a phone that changes host forgets its saved update once, which is correct.

Order rule for B: the S3 channel must hold the SAME release (same versionCode, same sha256) as the bridge release before the bridge is published, so a bridged phone asks the new host and gets "up to date".

### P10. Publish rights and observability

| # | Candidate | Strongest objection |
|---|---|---|
| A | Publisher runs the script from a laptop with short-lived credentials (SSO / assumed role), role limited to `PutObject` on one channel prefix, no delete. S3 data events in CloudTrail for the bucket. | The laptop still holds the Android signing key; that key, not the bucket, is the top asset. |
| B | CI publishes (OIDC to an IAM role), a person approves. | The script asks questions (required? lock?) on purpose; unattended runs stop on a live lock. CI needs those answers as reviewed inputs. More to build. |
| C | Long-lived IAM user keys on the laptop. | A copied key file is a silent, lasting right to lock every phone of a state. |

**Pick: A now, B later, never C.** Add a signed manifest only if Q5 shows many publishers or shared machines: a signature with a key whose public half is in the APK would make the host untrusted for integrity, and that is the principled fix for "whoever writes the bucket can lock Home". It is not needed while write access is two or three named people with short-lived roles.

Observability, in order of value: (1) the script's own read-back at publish time; (2) CDN standard logs to a log bucket: requests, bytes, status per channel and per APK key, which gives downloads completed per version; (3) alarms: 403/5xx rate, bytes per day above a ceiling, billing; (4) real uptake = the version phones report to the backend. Whether the app sends its version on sync or login is UNVERIFIED; if it does, that is the true number and the CDN logs are only the early signal.

---

## 4. Build back up

### 4.1 Target architecture

```
publisher (named person, short-lived role, one channel prefix, no delete)
   | tools/publish script: same checks as today, new last step
   v
S3 bucket "updates-prod" (af-south-1, all public access blocked, versioning on)
   <channel id>/apk/<versionCode>-<sha8>.apk     written once, cached long
   <channel id>/manifest.json                    overwritten last, cached 60 s
   ^ read only by the CDN (origin access control, GetObject only, no list)
CloudFront distribution, GET/HEAD only, HTTPS only, logs to a log bucket
   ^ DNS name eGov owns: updates.<domain>
phone: UPDATE_MANIFEST_URL=https://updates.<domain>/<channel id>/manifest.json
       no credential, no login dependency, no device-clock use
       downloader unchanged (HEAD + ranged GET + ETag)
```

A second, identical pair (bucket + distribution) serves UAT and dev channels.

What each contradiction became:

- C1: no login in the read path. An expired-login phone can still take a required update.
- C2, C3: no expiring links, so nothing expires and `HEAD` works.
- C4: 404 never occurs; a mistake freezes state; a lock ends only by a published manifest.
- C5: immutable APK keys, 60 s manifest cache, script waits for read-back.
- C6: accepted. The APK is copyable; hand-passing it is the stated fallback.
- C7: the phone never signs and never judges an expiry.
- C8: no blocking per-IP rule until measured.

### 4.2 App and tool changes (small, all in the host-specific layer)

1. `installer_config.dart`: accept `UPDATE_MANIFEST_URL` (https only, must parse, must end in `manifest.json`); keep `UPDATE_RELEASE_REPO` as a second way to build the same URL if Q1 needs it. Empty or malformed still turns updates off.
2. `update_decisions.dart`: saved update is tied to the manifest URL, not the repo name.
3. `releases_page.dart`: remove, or read `releases.json` from the channel (decision Q8).
4. Publish script: keep every check before the upload; replace the GitHub upload with "put APK (refuse if key exists) -> read APK back through the CDN (size, first/last range) -> put manifest -> read manifest back through the CDN". Its bash tests stay for the unchanged part. The built APK's `.env` gives the channel, as it gives the repo today.
5. `digit_downloader`, `digit_installer`: no change.

### 4.3 Build order (each step is safe to stop after)

1. **Answers first:** Q1 and Q2 below. They decide migration and whether pick P1-A stands. No code before this.
2. **Probe, no app change:** DevOps creates a test bucket + test distribution. Put a 67 MB file and a hand-written manifest there. With `curl`: `HEAD`, a `Range` request, a missing key (expect 403), the root (expect no listing), `ETag` stable. This tests most UNVERIFIED lines of facts.md section 5 in an hour.
3. **Host-neutral URL in the app** (change 1 and 2 above) with unit tests. Point a UAT build at the test distribution. Device run on a release build: check, download, kill network twice, resume, install; then the required and lock cases from `qa_update_verification_cases.tsv`.
4. **Publish script** new last step, with its tests, against the non-prod bucket.
5. **Prod bucket + distribution + DNS name + roles + logs + alarms.** One low-risk state channel first, a release without `required` or `lockHome`.
6. **Migration bridge** only if Q1 says phones are already on GitHub.
7. First `required` release on the new host; first `lockHome` release only after the hand-passed-APK fallback has been tested on a device.
8. WAF in count mode during step 5-7; decide on a limit from the numbers.

### 4.4 If Amit rejects pick P1-A (APK must need a login)

Keep everything above and change one thing: the manifest's `downloadUrl` points at a backend endpoint that checks the DIGIT token and answers with a redirect to a short-lived CDN-signed link. The price, stated in full:

- an expired-login phone cannot download (it can still see the required card, because the manifest stays open); the required-update design must then say what that phone does;
- a new backend endpoint in every deployment, and a CDN signing key to store and rotate;
- downloader work: every chunk request must go to the endpoint again (the Dart engine re-reads headers per chunk; the Kotlin service has a fixed header map and a token that expires mid-download gives 401/403 = permanent failure);
- redirect behaviour of both HTTP stacks with an `Authorization` header must be probed (UNVERIFIED);
- the update now fails when the gateway, auth or that service is down.

My view: this buys protection against one adversary (a former worker) for the lowest-value asset, and spends the property the required update exists for.

### 4.5 What NOT to build

- No token, key or header secret in the APK.
- No presigned S3 links, no signing on the phone.
- No DIGIT filestore path for APKs.
- No second region, no dual host.
- No staged rollout, no per-phone manifest service.
- No CDN invalidation step in the publish.
- No 403-to-404 mapping, no list right for the CDN.
- No blocking rate limit before real numbers exist.
- No bucket per state.
- No signed manifest in v1 (note it as the next step if the publisher group grows).
- No downloader rewrite to drop `HEAD` (useful, not needed).

---

## 5. Questions only Amit or DevOps can answer (ranked by how much the answer changes the design)

1. **(Amit) Has any phone outside the team received a build with `UPDATE_RELEASE_REPO` set? Which states, which repo?** If none: no migration, and the public test repo can be closed. If some: the GitHub repo must stay up and public for the life of those phones, and step 6 is needed.
2. **(Amit, with the programme owner) Is this sentence acceptable: "No one can find or list the APK, but a person who already has the app can download later versions of it"?** Yes -> section 4.1. No -> section 4.4 and its price.
3. **(Amit) Must a phone whose login has expired, or that nobody is logged in to, still take a required update?** Today checks run only after login, but with a token that may be expired. "Yes" confirms that no login may sit in the read path. "No" makes 4.4 cheaper.
4. **(DevOps) Can you create, in the eGov account: two private buckets in af-south-1, two CloudFront distributions with origin access control, a certificate and a DNS name under a domain eGov controls, and an access-log bucket? Who owns them after creation, and is CloudFront already in use in this account?** If CloudFront or the DNS name is not possible, the design falls back to a worse option (S3 public-read on a random prefix needs "block public access" turned off for that bucket, which many organisations forbid).
5. **(Amit + DevOps) Who publishes PROD: how many people, from which machines, and can they get short-lived role credentials (SSO) scoped to one channel prefix?** More than a few people, shared machines or long-lived keys -> add the signed manifest and move to CI earlier.
6. **(Amit) Which mobile operators and any device management or firewall do field phones use, and can one test phone per operator open a URL on the new DNS name?** A blocked domain or a filtering proxy changes the host name choice, not the architecture; it must be known before the first required release.
7. **(DevOps) Is there a data-location or account rule that stops one central update host from serving the standalone deployments (kebbi-azm, chad-prod)?** If yes, those get their own bucket pair.
8. **(Amit) Who uses the "All releases" screen, and is staged rollout wanted?** If nobody and no: remove the screen and build nothing for rollout.

---

## 6. Verdict

**Does S3 help?** Yes, for four things: write access becomes named, narrow and logged; nothing is listed or browsable; capacity and cost are eGov's own and small (tens of dollars per state-wide release, UNVERIFIED price); and with a DNS name eGov owns, the host can change again without touching phones. It does not make the APK secret from anyone who holds a phone, and no host can.

Stated exactly: the gain comes from **"private bucket + CDN + owned DNS name + scoped publisher role"**, not from S3 as storage. S3 alone with presigned links would be worse than GitHub for this app (expiry, `HEAD`, 403 semantics).

**Against (a) public GitHub.** GitHub can carry the load: its documents state no bandwidth limit for releases, and the `/latest/download` path is not the 60/hour API. The real costs of staying are: public listing and history; a personal account as owner; GitHub's right to throttle "excessive" hosting with no notice (a risk only during a required release, which is the worst moment); the ~20 s `/latest` lag; and the API limit on the "All releases" screen behind shared IPs. If the only worry were capacity, staying on a public repo owned by the eGov organisation would be the cheapest correct answer.

**Against (b) private GitHub with a token.** Worst option. The token sits in every APK, so it is not private; that one token reads every release in the repo; 4,000-5,000 phones share one 5,000 requests/hour budget, which a required release can exhaust; the token belongs to a user account, and revoking or losing it cuts off every phone at once with 401/403, which the app treats as "unreachable" for the manifest and permanent for a download. Reject.

**Against (c) DIGIT filestore.** Wrong tool: APK is not in its allowed formats; upload limit default 5 MB against 67 MB; it needs the user's login (fails C1); its links are presigned S3 GETs (fail `HEAD`, expire in 24 h, and may die earlier with pod role credentials, UNVERIFIED); it is per deployment, so 18 environments to change; and it ties the update to the health of the backend the update may need to repair. Reject for APKs.

**When S3 is not worth it:**

- If the threat model is only "do not publish from a personal public repo": a public repo under the eGov organisation gives the same result with no AWS work.
- If the threat model is "a former worker must never get a new version": the S3 design in 4.1 does not deliver it either. Only the login-gated variant (4.4) does, and it costs the self-repair property. In that case the honest answer is that the requirement conflicts with the required-update design and one of the two must give way.
- If no field phone will get a `required` or `lockHome` release in the next months and Q1 says phones are already on GitHub: the move can wait; the URL change (step 3) is still worth doing now, because it is the one part that gets more expensive with every phone shipped.

**Smallest useful action today:** get the answers to Q1 and Q2, and make the app take a full manifest URL on a name eGov owns. Everything else can follow or change.

