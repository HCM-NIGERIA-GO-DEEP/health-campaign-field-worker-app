# Advisor D3 (Fable): Alternatives, Future Improvements, Private vs public

Scope: `design_draft.md` lines 574-725, read against goals 9/11, O4/O5/O21, sections 2, 5, 6 (A4), 10, 13.
Verdict: the "why public" is clear and the table is mostly honest. The "how and when to switch" is not: as written, the switch does not work for two of its three triggers, and it never gives back what the text says it gives back. Fix C1-C3 before this goes to DevOps and the team lead.

## Critical

**C1. `movedTo` cannot carry out the switch for triggers 1 and 3.** `movedTo` is read from the old public S3 address. If security or an org rule closes the bucket (O5), or operators block `amazonaws.com` (O21), the phone gets 403 or no answer, A2 says "change nothing", and it never sees `movedTo`. It also cannot download a bridge APK from that host. Only trigger 2 (softer brake) is reachable by `movedTo`.
*Fix:* in Future Improvements and in the last table row, state per trigger how phones move: trigger 2 = `movedTo`; triggers 1 and 3 = APK passed by hand (runbook 6), per phone, per state. Then move both out of "future": O5 and P-7 are go/no-go gates before the first field APK (M2 exit), not triggers after it.

**C2. "It brings back Block Public Access" is false for any state that has shipped a field APK.** Goal 11 says the old address is never deleted, and "Clear storage", fresh installs of old APKs and the K-failure fallback all start from the `.env` S3 address. So after a switch the old bucket must stay public-read (at least `manifest.json`) for the life of the oldest APK, with the script writing both copies on every publish. The security exception is permanent, not a bridge.
*Fix:* say so in Future Improvements and add a table row "After a switch": public = old bucket stays public for `manifest.json` for the life of the oldest APK, `apk/*` can go private behind CloudFront; private-first = nothing left behind. Offer the alternative honestly: close the bucket and accept that cleared/fresh/fallen-back phones freeze until an APK is passed by hand.

**C3. The allowed list as specified cannot hold a CloudFront target, and nothing asks for one.** A4 and section 2 define `UPDATE_MOVE_TARGETS` as "the state's spare folders" (same bucket host), exact `https://host/folder/`. O4 asks only "how many spare folders". The text "ask DevOps whether to reserve it now (O4)" points at a question that does not exist. A `dxxxx.cloudfront.net` name exists only after the distribution is made, so the only thing that can be reserved today is an eGov hostname plus a folder name.
*Fix:* (a) add to O4: "Name one eGov hostname per state (or one for all) that we may put in every field APK as a move target, even if nothing serves it yet; who owns that DNS record?" (b) A4: one list entry is `https://<reserved eGov host>/<spare folder>/`. The folder must be a spare, not F1: move mode needs an empty target, and F1's manifest carries `movedTo`. (c) M2 exit criterion: "reserved host is in `UPDATE_MOVE_TARGETS` of the first field APK". (d) Note the limit: a reserved DNS name with no target must stay unresolved or eGov-pointed, never a dangling CNAME. (e) Check that the app accepts a `downloadUrl` on a different host from the manifest, and that `s3_publish.sh` read-back and address checks accept a non-S3 host. UNVERIFIED; I did not read that code.

## High

**H1. The decision does not say when switching is cheap.** Before the first field APK (M3) a switch is one `.env` line. After it, C1-C3 apply forever. A team lead will ask "then why not decide at M2?".
*Fix:* add one sentence under Decision: "Public-read is final only when the first field APK is built. QA/UAT (M1) runs on public S3 either way. Re-decide at M2 exit with O5, O16 and P-7 answered. Owner: <name>."

**H2. Trigger 2 is not measurable.** "Abuse or cost needs a softer brake" lets nobody call it.
*Fix:* numbers, for example: the `apk/*` deny is used once during a required or lock-on release; or twice in any 30 days; or monthly data-out passes N × the O18 amount. Name who decides.

**H3. "Simpler and faster" is not costed against what public forces us to build.** The permanent address is the reason for part of goal 11: the three bucket-keeping protections, spare folders created before each build, the both-copies rewrite forever. With an eGov domain, a host or bucket change is a DNS/origin change. (`movedTo` still earns its keep for a leaked folder in both options. Say that too.)
*Fix:* add a table row "Work this option adds on our side" and replace "days / longer" with DevOps's estimate for both (ask in O4/O5). Count pieces honestly: 18 public buckets and 18 exceptions vs 18 private buckets and one distribution.

**H4. Org auto-remediation has a failure row but no plan.** Section 10's first action is "security exception (O5)", which takes days while every phone in the state is frozen and locked phones stay locked. Account-level Block Public Access overrides the bucket setting; the table does not say so.
*Fix:* in the table row add: "needs a written, standing exception at account and organisation level before M3, an alarm on `PutPublicAccessBlock` / `PutBucketPolicy` / `DeleteBucketPolicy` events, and a named person who can re-open within the O19 time." Make it an M2 exit item.

**H5. "Prevented by section 2's three protections" overclaims.** All three are marked UNVERIFIED, and none covers the account itself: account closure, a move to another payer or organisation, or handing the deployment to the state or NMEP. A bucket cannot change account and keep its name without a delete-and-recreate window, in which the name can be taken (lock, unlock, retire a state; not install).
*Fix:* change to "reduced, UNVERIFIED until P-6". Add an open question: "Will these deployments ever move to another AWS account or owner? If yes, public S3 addresses in APKs make that move a per-phone job." Add it as trigger 4. Link the signed manifest to this risk: it is the only item that removes takeover harm, so its trigger should also be "before any account move".

## Medium

**M1. Missing alternative a DevOps reviewer will raise first: "C-lite".** Private bucket + one CloudFront distribution on its default `*.cloudfront.net` name with origin access control. No certificate, no DNS, no firewall. It keeps Block Public Access on and removes most of Alternative C's "more to set up". Its cost: the distribution's name is as permanent as a bucket name, and no eGov domain. Add it with an honest rejection or adopt it; without it, the comparison is public vs the most expensive private option.

**M2. Alternative C's cons are overstated.** "Cache invalidation on each publish" is not needed: APK keys are immutable and the manifest can have a 60 s TTL, which equals the `max-age=60` the public design already sets. The table's "plus an invalidation step" has the same fault. *Fix:* "manifest TTL 60 s, no invalidation". Add the real cons instead: one more component that can fail, firewall monthly cost, a wrong firewall rule can 403 a whole state.

**M3. Both price cells are UNVERIFIED, so the cost row decides nothing.** *Fix:* P-8 prices both S3 af-south-1 data-out and CloudFront's South Africa class, and the row shows USD per state per release for each (335 GB; about 6 TB for 18 states).

**M4. After a switch to CloudFront, the brake only works if the direct S3 path is closed.** Old APKs know the S3 address. *Fix:* one line: "after the move, `apk/*` on S3 is readable only by CloudFront; only `manifest.json` stays public."

**M5. Other alternatives a reviewer will ask about and find no line for:** Play Store / managed Google Play, device management push, Firebase App Distribution. One rejection line each is enough (or a pointer if `concepts_brief.md` already covers them).

## Low

**L1.** Decision line should read "conditional on O5" until O5 is answered; today it reads as settled.
**L2.** "Future Improvements" is an `###` under "Alternatives Considered"; make it `##` so it shows in the outline.
**L3.** Non-Goals lists a third trigger ("D1 needs an eGov address...") that Future Improvements drops, and Future Improvements has O21 that Non-Goals lacks. Keep one list and point to it.
**L4.** Alternative N's rejection reason ("one policy mistake touches every state") also applies to one shared distribution; say so when C comes back.

## What is good and should stay
- "The point most often misunderstood" paragraph: correct and the most useful lines for a non-AWS reader.
- Rows for 403 brake, permanent bucket name and org re-close are stated plainly, not hidden.
- Alternatives D, E, G, K, L, M: rejections are specific and tied to app behaviour.
