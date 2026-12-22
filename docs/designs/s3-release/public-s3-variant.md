# Variant: a PUBLIC S3 bucket instead of a private bucket + CloudFront

Date: 2026-12-21. Question from Amit: "assume we keep S3 as public, what changes, and will
that help in any scenario?" This is a draft by the main session, to be checked by the
council. Base design: [concepts_brief.md](concepts_brief.md) v2 (A5: private bucket +
CloudFront, no key, random channel path). Marks: "code" = read in this repo; UNVERIFIED =
general AWS knowledge not yet probed.

## 0. Key observation

The v2 pick is ALREADY "readable by anyone who has the URL": phones send no login and no key.
"Private" in v2 means: the bucket itself is closed, nobody can list it, and the only
door is CloudFront at an eGov-owned address. So "public S3" vs v2 is not "open vs closed".
The differences are listing, the address baked into APKs, caching, throttling, logs and
org security rules.

"Public S3" can mean three different things:

| Variant | Who can read an object | Who can list the bucket | Missing key answers (UNVERIFIED) |
|---|---|---|---|
| P-a Public read + public list | anyone | anyone | 404 |
| P-b Public read, NO list | anyone with the exact URL | nobody | 403 |
| P-c Static website endpoint | anyone | (website has no listing UI; listing depends on policy) | 404 (website endpoint, HTTP only) |

## 1. What changes compared with v2

| Topic | v2 (private + CloudFront) | Public S3 (P-b unless noted) |
|---|---|---|
| Discovery | No listing; random path | P-a: full listing of every APK and manifest = same exposure as the public GitHub repo. P-b: no listing; random path still needed |
| Address in the APK (irreversible) | `https://updates.<eGov domain>/...` | `https://<bucket>.s3.af-south-1.amazonaws.com/...` - an AWS address baked into every APK. HTTPS on an eGov name is not possible with S3 alone (website endpoint is HTTP only, UNVERIFIED). Moving later needs a bridge release |
| Org security rules | Bucket stays private (Block Public Access on) | Block Public Access must be turned off for the bucket (maybe account); security scanners flag it; eGov may forbid it (UNVERIFIED, Q for DevOps) |
| Consistency | 60 s CDN cache, invalidation step, two edges can disagree | Simpler: S3 read-after-write, every phone sees the new manifest at once; no invalidation step (UNVERIFIED that S3 adds no caching) |
| Lock safety (403/404) | 403 for missing key, freeze | P-b: same 403 freeze. P-a/P-c: 404 again, so a deleted or mistyped manifest unlocks a whole state (the v2 brief's main fail-open risk returns) |
| Throttling / abuse | WAF on CloudFront (count first, 429) | No WAF on S3 directly. No per-IP limit, no 429. Only brake for a download loop: remove public access, which gives EVERY phone 403 (freeze) |
| Cost | CloudFront Africa price class | S3 af-south-1 egress for every byte (price UNVERIFIED, likely higher than CDN); a leaked URL in a loop is billed with no brake |
| Latency / reach | Edge near Nigeria (Lagos edge UNVERIFIED) | Every request goes to Cape Town; fine for 67 MB downloads, slower first byte |
| Logs | CloudFront standard logs | S3 server access logs (best effort, delayed, UNVERIFIED) + CloudTrail data events |
| Downloader | Unchanged (HEAD, Range, ETag) | Unchanged: S3 supports HEAD, Range, ETag, Accept-Ranges without signing (UNVERIFIED, standard) |
| us-east-1 dependency | Yes (certificate, WAF) | None |
| Publish script | Upload, read-back, register, conditional write, invalidate | Same minus invalidation |
| Retire manifest, register, channel check, break-glass, alarms | Needed | Needed, unchanged |
| Setup effort | Bucket + distribution + OAC + certificate + DNS + WAF + logs | Bucket + bucket policy + logs |

## 2. Scenarios where public S3 helps

1. **Interim / pilot when DevOps cannot give CloudFront + a DNS name quickly.** It moves
   releases off the personal public GitHub repo into eGov's account in a day: eGov-owned,
   no GitHub throttling clause, CloudTrail audit, scoped write roles, conditional writes,
   no `/latest` lag. With P-b (no list) it is less exposed than GitHub today.
2. **UAT / dev / QA channels**, where secrecy does not matter and simplicity does.
3. **Simplest consistency story**: no CDN cache, so a retire or a fix is visible to the next
   check immediately.

## 3. Scenarios where it does not help or is worse

1. P-a (public list) gives the same exposure as the public GitHub repo, plus 404 semantics.
2. The AWS address is baked into every APK for life (the one irreversible choice in v2).
3. No throttle: a leaked URL can run up the bill, and the only stop breaks every phone.
4. Org rules may simply forbid public buckets.

## 4. A middle path to examine

Phones already download from GitHub, which answers `releases/latest/download/...` with a
redirect to another host; QA phones downloaded through it (2.2.117 -> 2.2.120), so both
engines follow at least that redirect (inferred, not tested on purpose). So the APK could
carry an eGov-owned address that REDIRECTS to the public bucket (e.g. a small rule on the
existing DIGIT ingress). That keeps the address changeable later. Objection: the update
then depends on the DIGIT cluster's ingress; HEAD + Range across a redirect in both engines
is UNVERIFIED; and once CloudFront exists the redirect is a second moving part.

## 5. Draft recommendation

- Public S3 is acceptable only as P-b (read by exact URL, no list), with a random channel
  path, and only as an interim or for non-PROD, if DevOps cannot give CloudFront soon.
- Do not use P-a or P-c.
- Even for the interim, the APK should carry an address eGov can repoint (Q).
- PROD target stays v2.

## 6. Questions for Amit

1. By "public" do you mean (a) anyone can list and download everything, like GitHub today,
   or (b) anyone with the exact link can download, but nobody can list?
2. Why consider public: to avoid CloudFront setup and cost, because DevOps said no, or for
   speed?
3. Is this for PROD, or for UAT/QA only, or as a temporary step?
4. Is an `amazonaws.com` address in every APK acceptable, knowing it can only be changed by
   a bridge release?

## 7. Council round 3 verdict (Opus, Sonnet, Fable advisor) - supersedes sections 1-6 where they differ

Files: council-r3-public-opus.md, council-r3-public-sonnet.md, advisor-r3-public-fable.md.

Corrections to the draft:
- P-c (website endpoint) is dropped for a simpler reason: it is HTTP only, and the app's
  Android manifest allows no plain HTTP (all three). Its "404" claim was also wrong (Fable).
- "Only brake = remove public access" is FALSE: a bucket-policy Deny by source IP is a first,
  blunt brake; every such block answers 403, which the downloader treats as permanent (Opus,
  Fable). A leaked APK URL has a clean brake (new key + republish manifest); a leaked
  manifest URL has none without a bridge release (Opus).
- "Irreversible" is narrower than written: only the MANIFEST address is baked into the APK;
  `downloadUrl` is absolute and comes per release from the manifest (code:
  update_manifest.dart:61, digit_installer.dart:157). The manifest address must live as long
  as the oldest phone (all three).
- Redirects: both engines follow them (no code turns them off). QA's GitHub updates ran on
  the Kotlin engine (default `systemManaged`) through GitHub's cross-host redirect, so Kotlin
  HEAD + Range across a redirect is proven in practice; the Dart engine is code-read only
  (Opus).

New risks found (apply to every S3 variant, some to v2 too):
- **Delete marker may answer 404 even without list rights** in a versioned bucket
  (UNVERIFIED). That would end every lock in a state - also in v2. Probe before any lock-on
  release (Opus).
- A deleted bucket NAME can be re-created by anyone, who could then serve a manifest to old
  APKs carrying that address (Sonnet, Fable, Opus).
- An org rule that auto-closes public buckets freezes every phone and permanently fails
  running downloads (Sonnet).
- Block Public Access is also the seat belt against a policy mistake that lets anyone WRITE
  `manifest.json` (Fable).
- Field networks may block `*.amazonaws.com` (Opus).
- If UAT runs on public S3 and PROD on CloudFront, UAT never tests PROD's host behaviour (Opus).

Converged middle path (Opus and Fable independently):
- Serve ONLY the manifest from an address eGov already owns and that every APK already
  carries for life: the state's `BASE_URL` host (`<state>-hcm.digit.org`), e.g. a 302 or a
  small static route on the existing ingress. No new DNS name, certificate or us-east-1.
- The APK bytes come straight from the bucket via the absolute `downloadUrl`: no redirect in
  the download path, and the bucket can move later by publishing a new manifest.
- Conditions: the app's "404 means nothing on the new host" change ships first (an ingress
  with no matching rule answers 404, which today ends every lock); the route is outside
  login and outside per-IP limits (carrier NAT); someone owns the rule; the outside probe
  covers it; write down now what triggers the move to full v2, or it never happens.

Converged recommendation:
- Public S3 only as P-b (read by exact URL, no list), random channel path.
- Good for QA/dev, acceptable for UAT.
- Field phones (pilot or PROD) only if the manifest address is one eGov can repoint (the
  state-domain path above, or v2's CloudFront address). Rule: no field APK ever carries an
  `amazonaws.com` manifest address.
- It does not meet Amit's own goal on its own ("nobody in public can download") any better
  than v2; the two have the same secrecy. PROD stays v2 because of security rules (Block
  Public Access) and the 429 brake, not because of cost.

## 8. Amit's answers (2026-12-21)

1. "Public" = anyone with the exact link can download; nobody can list (variant P-b).
2. Reason: simpler and faster (not a DevOps refusal, not cost).
3. Use: QA/UAT while testing, then field users.
4. One bucket per state. DevOps creates the buckets and shares the URL we use for APKs.
5. Asked what "world-readable bucket" means (explained in chat: anyone on the internet who
   has the exact address can download without logging in; needs AWS "Block Public Access"
   turned off for that bucket).
6. Yes: whoever is told about a cost spike may block downloads for everyone for some hours,
   knowing that freezes all phones' updates.

Consequence: field phones will carry the manifest address, so the "never an `amazonaws.com`
manifest address in a field APK" rule from section 7 needs a ruling: accept it (bucket must
never be deleted or renamed; moving needs a bridge release), or serve only manifest.json
from `<state>-hcm.digit.org`. Open questions in chat.
