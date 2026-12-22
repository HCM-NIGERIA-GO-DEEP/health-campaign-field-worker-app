# Review D1 (Sonnet, adversarial): design_draft.md, section 1

Checked against: public-s3-variant.md (7-8), concepts_brief.md, facts.md, and code at 76ca7f635.
Severity: Blocker = the section misleads a decision; Major = fix before DevOps/team lead read it; Minor = polish.

## 1. Factual errors or unbacked claims

- **F1 (Minor) Code references are correct.** Checked: 404 -> notFound at `update_decisions.dart:54-55`; HEAD status never read (`digit_downloader.dart:135`, `BackgroundDownloadService.kt:415`); retry restarts at the old `position` while `receivedAtomics` keeps counting (`BackgroundDownloadService.kt:619-631, 670`; `chunk_worker.dart:40-79`). The "fails the checksum on a later resume" step is inferred, not shown by a test. Fix: say "inferred from code; goal 8 tests will prove it".
- **F2 (Major) "The DIGIT backend runs in the same region (af-south-1), so phones cannot sync without it anyway"** (Non-Goals). facts.md section 4 gives af-south-1 for the central deployment; `kebbi-azm` and `chad-prod` are standalone and their region is not stated. Also only a REQUIRED update waits for sync; an optional one does not. S3 and the backend can fail independently. Fix: "the central deployment is in af-south-1 (facts.md section 4); standalone deployments unchecked (question for DevOps)".
- **F3 (Minor) "4,000-5,000 phones per state"** (Problem 2). facts.md gives "4,000-5,000 field workers" without "per state"; the per-state figure is the brief's fleet assumption. Fix: label it an assumption and name the source.
- **F4 (Minor) Problem 2 quotes only the GitHub clause that helps the case.** facts.md section 3: GitHub documents "no limit on ... bandwidth usage" for releases; the risk is the AUP clause. Fix: state both; say no throttling has been observed.
- **F5 (Minor) "Today both files sit on a GitHub Release ... personal, public test repository"** reads as if field phones use it. That is open question O1. Fix: "in a test repository; O1 asks whether any field phone uses it".
- **F6 (Minor) Header promises "UNVERIFIED" marks, body has none.** Goal 1 (403 on root and folder), goal 4 (read-back) and goal 5 (missing key answers 403) all rest on AWS behaviour never probed (variant 7: delete marker may answer 404; P-2, P-2b). Fix: mark each such check UNVERIFIED and list the probes (brief P-2, P-2b) as a pre-condition.

## 2. Contradictions with the owner's rulings, or with the sources

- **C1 (Major) Section numbering.** Header says "section 1 of 5"; text points to "Section 6" (three times). Fix: number the sections, or write "the Private vs Public section".
- **C2 (Major) Rulings 3 and 4 not stated.** Overview never says: QA/UAT first, then field users; one bucket per state; DevOps shares the URL. Goal 2 says "each state's files sit under a random folder", but the brief (P8) needs one random folder per build identity (state + environment + package). If UAT and PROD share a bucket, one folder per state lets a UAT publish overwrite PROD's manifest. Fix: Overview lists the rulings; goal 2 says "per state AND environment".
- **C3 (Major) Variant section 8 leaves one ruling open and the draft hides it.** Section 7 rule: no field APK carries an `amazonaws.com` manifest address. Section 8 says field phones will, so Amit must choose: accept (bucket never deleted or renamed; moving needs a bridge release) or serve only `manifest.json` from `<state>-hcm.digit.org`. The draft turns this into O4 for DevOps. It is Amit's decision. Fix: add it as the first question for Amit; keep O4 for DevOps only as "what address can you give".
- **C4 (Minor) "The safety rules ... carry over unchanged"** (Overview) contradicts goals 5 and 7 (404 rule changes) and ignores that the saved offline update is keyed on `repo` (`update_decisions.dart:92`, 120-ish: `saved['repo'] != repo`), so it needs a new key. Fix: "carry over, except the 404 rule and the saved-update key".
- **C5 (Major) Ruling 6 half-explained.** The owner accepted "freezes updates". Variant 7: an IP/policy block answers 403, which the downloader treats as permanent, so running downloads fail for good and a required run ends on "Back to Home" (brief P7). The owner may not know that. Fix: say it in goal 9, and say what is blocked (APK folder only, so the manifest and a retire stay reachable).

## 3. Goals: not measurable, or missing

- **G1 (Major) Missing: availability.** Nothing says what "up" means. Fix: "manifest probe succeeds >= 99.9% per month, measured by the 5-minute probe" (S3's own SLA UNVERIFIED), plus the longest time a state may stay Home-locked with no way to lift it (feeds O9).
- **G2 (Major) Missing: consistency.** Nothing says how soon every phone sees a new or retired manifest. Fix: "a published or retired manifest is served to all phones on the next check (<= 10 min, `tickCheckInterval`); S3 read-after-write assumed, UNVERIFIED, probe". Also: APK keys never overwritten (an ETag change restarts a resume from zero).
- **G3 (Major) Missing: rate limiting / throttling / capacity.** Public S3 has no per-IP limit and no 429 (variant sections 1, 7). Non-goal only mentions a firewall. Fix: a goal with numbers: 5,000 phones, 335 GB per state per release, ~20,000 connections at peak (brief P7); client jitter, `Retry-After`, no chunk retry on 4xx other than 408/429. Non-goal: "no per-IP limit; the only brake is a bucket deny rule, and a leaked manifest URL has no brake".
- **G4 (Major) Missing: cost.** Goal 9 has an alarm with no threshold, no figure, no owner. Fix: "alarm at X USD/day per state; expected 335 GB x S3 af-south-1 egress price (UNVERIFIED, ask DevOps)".
- **G5 (Minor) Goal 9 not testable as written.** "Alarms fire in a drill" has no trigger (how many missed probes? what spend?) and no probe location (a probe inside AWS does not see Nigerian carriers or blocked `*.amazonaws.com`). Fix: give both.
- **G6 (Minor) Goal 2 "appears only in that state's APKs and a private mapping file" is false by design:** the goal 3 post to the release channel, publish logs, S3 access logs and the QA sheet all carry it. Fix: "never posted in clear; logs restricted"; say why a random folder exists at all (bucket names are guessable; the folder is the only secret).
- **G7 (Minor) Goal 3 "a second person sees it"** is a notice, not a control. Fix: say whether approval is required; name the mechanism (event -> chat).
- **G8 (Minor) Goal 6 overpromises** "stops ... at each phone's next tap or check": phones offline or not logged in are not reached, and the script today refuses a lower version (`github_publish.sh`, facts section 2). Fix: "within one check interval for online, logged-in phones; script has a retire mode".
- **G9 (Minor) Goal 10 "No phone is left on GitHub"** cannot be measured (phones that never update); its check is "depends on O1". Fix: "if O1 = none, not applicable; else N phones moved in N weeks, list kept".
- **G10 (Major) Missing: the "All releases" screen.** `releases_page.dart` / `installer_config.dart:28` call `api.github.com/.../releases`. With no listing (goal 1) this screen cannot work. Fix: add a goal or non-goal: "removed, or reads a list published in `manifest.json`".

## 4. Non-goals that hide a real need

- **N1 (Major) "A signed manifest" deferred.** Whoever can write `manifest.json` can send `lockHome: true` or a retire to every phone of a state (the APK cert check stops a bad APK, not a lock). Fix: state this as the residual risk beside goal 3.
- **N2 (Major) "No backup host / second region"** (see F2): the real case is S3 down while the backend is up and a lock live. Fix: say it, point to O9, and give the manual path (phone-to-phone).
- **N3 (Minor) "No staged rollout"** hides that a bad required release reaches every phone of a state at once; only retire stops it. Fix: add one sentence to the non-goal.
- **N4 (Minor) "Updates from the login screen"** hides that a phone that cannot log in cannot update (facts section 1: unanswered). Fix: name it; ask the team lead.
- **N5 (Major) Missing non-goal / risk: bucket deletion.** A deleted bucket NAME can be re-created by anyone, who could then serve a manifest to old APKs (variant 7). Not in the draft. Fix: goal "bucket and name never deleted" (deny rule) plus a DevOps question.

## 5. Open questions: missing, mis-addressed, unclear

- **Q1 (Major) O4 mis-addressed** (see C3). **O6 mis-framed:** "one per state" is ruled; the real question is whether UAT and PROD of one state share the bucket (publisher mix-up risk) and, if yes, separate folders and roles.
- **Q2 (Major) O5 has no fallback.** If DevOps says no, say who decides and that the alternative is private bucket + CloudFront (brief A5).
- **Q3 (Major) Missing for DevOps:** are `kebbi-azm` and `chad-prod` in another account (brief P8)? deletion protection for buckets; versioning delete-marker answer (P-2b: must be probed before any lock-on release); S3 af-south-1 egress price; log destination and retention; infrastructure as code so a policy mistake is reverted; do field carriers block `*.amazonaws.com`.
- **Q4 (Minor) O1 and O3 are phrased "For Amit"** but who handed out builds is the team lead's knowledge. Fix: "Amit / team lead".
- **Q5 (Minor) O2 "about a week plus tests"** has no source. Fix: label as an estimate; ask team lead for the release slot. The 404 change must ship before any lock-on release.
- **Q6 (Minor) O8/O9 unclear.** O9 is a number the team lead must set: "longest time a state may be locked with no lift". Add: who are the named publishers and the second person; is a logged-out phone owed a required update; staged rollout wanted (brief Q7).

## 6. Wording a DevOps engineer or team lead would misread

- **W1 (Major) "Public"** is never turned into AWS terms. Fix: "Block Public Access OFF for this bucket; bucket policy allows anonymous `s3:GetObject` on the random folders only; no anonymous `s3:ListBucket`".
- **W2 (Major) "channel"** means a folder (goals 1, 2) and a chat room (goal 3). Fix: "release folder" and "release chat".
- **W3 (Minor) App terms undefined:** "Home lock", "retire manifest", "bridge release", "refusal memory", "freezes phones in their current state" (sounds like phones stop working). Fix: a 6-line glossary.
- **W4 (Minor) "Nobody can list"** is wrong for DevOps and publishers. Fix: "nobody anonymous".
- **W5 (Minor) "may block downloads for everyone"** does not say how. Fix: "adds a deny rule on the APK folder; removing it restores".
