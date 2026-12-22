# Advisor review D1: design_draft.md, section 1 (Overview to Open Questions)

* Reviewer: Fable advisor (same as r1-r3), 2026-12-21. Read: design_draft.md, public-s3-variant.md
  (sections 7-8), facts.md, advisor-r3-public-fable.md. No code read today, no probe run.
* UNVERIFIED = AWS behaviour from memory, not probed in eGov's account.

## 1. Verdict

The section frames the right problem and its goals can be checked. It is not ready for DevOps
yet: the one decision that cannot be undone is not stated as a decision, and about half of what
DevOps must decide is missing from the open questions. 2 Blockers, 6 Majors, 5 Minors.

## 2. The single biggest risk the section under-states

**The manifest address is permanent, and it is a global bucket name on `amazonaws.com`.**
Every field APK carries it for life. public-s3-variant.md section 8 ends with "needs a ruling:
accept it, or serve only manifest.json from `<state>-hcm.digit.org`". The draft has no such
ruling. It shows the topic only as a naming question to DevOps (O4), and no goal covers it.
What follows from it:
- If the bucket is ever deleted (clean-up, account change, funder change), anyone can create
  the same name and serve a manifest to every phone that still carries it: lock, unlock or
  freeze a whole state. They cannot install code (hash, certificate and package checks hold).
- Every later move (CloudFront, other account, other region) needs a bridge release that
  every phone must take. Goal 10 shows what that costs, for the GitHub phones.
- Section 7's condition for field phones ("no field APK carries an `amazonaws.com` manifest
  address") is dropped without a word. A reviewer who read round 3 will ask why.

## 3. Findings and wording fixes

| # | Sev | Where | Problem | Proposed wording |
|---|---|---|---|---|
| 1 | Blocker | Open Questions (Amit + lead), new Goal | Permanent address not ruled (section 2 above) | New **O0, for Amit and the team lead:** "Field APKs will carry the bucket address for life. Choose: (a) accept it; the bucket is then never deleted or renamed and any move needs a bridge release; or (b) the app reads only `manifest.json` from `<state>-hcm.digit.org`, which eGov can repoint, and the APK bytes come from the bucket." New **Goal 11:** "The manifest address outlives the oldest installed APK. *Check:* bucket deletion is denied for every role; the bucket is in the 'never delete' register with an owner." |
| 2 | Blocker | Goal 9 x Goal 5 | The cost brake and "freeze on 403" combine badly. If downloads are blocked while a Home lock is live, 4,000-5,000 workers in that state keep a locked Home and cannot get the release that ends it. A campaign day stops. The same happens if an org rule re-closes the bucket (O5). Goal 5 changed "fail open" into "fail locked"; the section does not say so | Add to Goal 9: "The owner must not block downloads in a state whose Home lock is live, unless a retire manifest was published first. The runbook order is: retire manifest, block by address, block everyone." Add to The Problem item 3: "The fix has a price: an unreadable manifest now keeps locked phones locked. O9 covers how long that may last." |
| 3 | Major | Goal 3 | Block Public Access is the guard against a policy mistake that lets anyone WRITE. With it off and no signed manifest (Non-Goal), one wrong policy line lets an outsider lock a state. The goal checks only publisher delete | Add: "Nobody without publisher access can write. *Check:* an anonymous PUT and DELETE on `manifest.json` are refused; an automatic check fails when the bucket policy grants anything except `GetObject` to everyone; plain HTTP reads are refused." |
| 4 | Major | Open Questions, DevOps | Missing decisions (list in section 4 below) | Add O10-O17 as written there |
| 5 | Major | Goals | No goal says the rollout worked. All 10 goals are properties of the system; none measures the fleet. For 4,000-5,000 phones per state the lead needs a number | New **Goal 12:** "We can tell how far a release has reached. *Check:* per state, count of finished APK downloads per day from S3 logs, and count of phones on each version from the backend (source to be named). Target, to be set by the lead: X% of active phones on a required release within N working days." If no source exists, say so as an open question |
| 6 | Major | Goals / Non-Goals | No rollout order. "Staged rollout" is a Non-Goal, but one bucket per state already gives stages for free | Add to Goals: "Rollout order: QA phones, UAT, one field state, then the others. Each step has a go/no-go check (Goal 12 numbers, no alarm in 7 days)." Reword the Non-Goal: "Staging inside one state. Staging by state is used." |
| 7 | Major | Goal 5 | Depends on O2. If the app may not change, goals 5, 6 and 8 cannot be met and the move is unsafe | Add one line under Goals: "Goals 5, 6 and 8 need the app change in O2. Without it, no lock-on release may be published from S3." |
| 8 | Major | Goal 5 check | The delete-marker case is missing. In a versioned bucket a deleted key may answer 404 even without list rights (round 3, UNVERIFIED). Goal 3 asks for versioning, so this is the likely 404 | Add to the check: "Probe in the real bucket: missing key, deleted key with versioning on, wrong folder. Record each status before any lock-on release." |
| 9 | Minor | Status line, body | "section 1 of 5", but the text points to "section 6" four times | Fix the count or the references |
| 10 | Minor | The Problem 4 | Too low for these readers: file names and line numbers in a problem statement for DevOps | Keep one sentence ("the downloader has two defects that make weak networks re-download 67 MB; a 403 from the new host is where they show") and move the code references to the app section |
| 11 | Minor | The Problem 1 | Two problems in one item. For the lead, "eGov's releases sit in one person's personal account" is the stronger one | Split: "1a. Not owned by eGov." "1b. Anyone can list." |
| 12 | Minor | Non-Goals, CloudFront | "Future improvements" without a trigger never happen | Add: "Trigger to revisit: first cost alarm caused by abuse, first need to slow one source, or a security-team no to O5." |
| 13 | Minor | Overview | Readers do not see what is asked of them | Add after the bullet list: "Decisions needed: DevOps O4-O7 and O10-O17; team lead O0, O8, O9; Amit O0-O3." |

## 4. Open questions to add for DevOps (finding 4)

* **O10. Bucket names.** Who picks them, and are they final? Rule we need: no dots in the name
  (the AWS certificate does not match otherwise, UNVERIFIED), no version or date in it, one
  pattern for all states.
* **O11. Lifetime and deletion.** Can bucket deletion be denied for every role (an account or
  organisation rule), and can the buckets be kept out of clean-up scripts and account moves?
  Who owns the "never delete" register?
* **O12. Scope of the Block Public Access exception.** Per bucket only, with the account-level
  setting left as it is? Which of the four settings must change? We need only "public bucket
  policy"; the two ACL settings can stay on (UNVERIFIED).
* **O13. Object ownership.** Can ACLs be switched off (bucket owner enforced), so that no
  publisher can make one object public or private by itself?
* **O14. Encryption.** Is default encryption with a KMS key required by policy? Anonymous
  reads fail on KMS-encrypted objects (UNVERIFIED); we need S3-managed keys (SSE-S3).
* **O15. Versioning and old files.** Versioning on; what does a deleted key answer to an
  anonymous reader (finding 8)? Is there a lifecycle rule, and can it be told never to expire
  the APK that a live manifest names?
* **O16. Logs and metrics.** Server access logs to a separate private bucket, CloudTrail data
  events for writes only (reads are far too many), S3 request metrics on for the bytes and 4xx
  alarms. Who can read them, and how long are they kept?
* **O17. Cost.** Which account and budget pay the data transfer (about 335 GB per state per
  release, about 18 states; price from af-south-1 UNVERIFIED)? Who is the alarm's owner, and
  can that person change the bucket policy at any hour?
* Also change **O5**: add "at bucket level and at account level". Split **O7** into access
  method (SSO role or keys) and rights (upload and list, no delete, write-once on APK files).
* For the **team lead**, add: "Can field SIMs and office networks reach `*.amazonaws.com`?
  Nobody has tested this (facts.md section 1). A test from one field phone per state settles it."

## 5. What is right and should stay

"What this design does not solve, by choice" is honest and at the right altitude. A check for
every goal is the right form. Goals 4, 6, 7 and 10 are good as written. The Non-Goal reasons
(login, second region) are correct.

## 6. Not verified by me

Every AWS statement above (no probe run). Whether the backend can count phones per version
(finding 5). The current code at the lines the draft cites (not re-read today).
