# Advisor D4 (Fable): Detailed Implementation Plan, To-Do List, whole-document coherence

Scope: `design_draft.md` lines 739-1005, read against sections 5, 6, 7, 11, 13 and the goals. Code spot-checks at 76ca7f635: `digit_installer.dart:64,92,111-112`, `installer_config.dart:43-47`, `app_update_controller.dart:515-516`, `update_decisions.dart:72-92`, `BackgroundDownloadService.kt:409,655,682`, `android/build.gradle.kts:47-76`.
Verdict: the file list is accurate and a developer can find every edit. It is not yet a plan a team lead can schedule: there is no commit order, no effort, no dependency map, and the milestone contents contradict each other in four places. The field gates cover "can we build the APK" but not "may we go to the next rollout step". Fix C1-C4 and H1-H5 before sharing. Effort figures below are my estimates, not measured.

## Critical

**C1. M1 cannot pass its own script check.** Section 5 publish check "Allowed list: the APK's built-in list must contain every spare folder" runs on every publish, but `UPDATE_MOVE_TARGETS` (A4) arrives in M2. Every M1 APK is refused, or the developer silently drops the check.
*Fix:* file 18 and section 13: the allowed-list check ships with move mode in M2, and is mandatory for PROD folders only. Also name where the script reads "every spare folder of this state" from (the O20 mapping file: path, format, not in git). That file is missing from the file list.

**C2. M1 QA tests a change that is in M2.** QA M1 runs CUJ 4, whose "Open install screen asks again first" is A6 (M2). File 8 lists that test with no milestone. A7 is the same problem in reverse: files 3, 15 and 16 put A7 in the same functions as E3/E4 (M1), so the Kotlin and Dart retry loops are opened twice.
*Fix:* move A6 and A7 into M1 (about 2 days together). M2 is then only A4 + move mode + field readiness, which is the clean "nothing irreversible before this line" split.

**C3. There is no commit sequence.** The plan is ordered by folder, not by risk. Add a numbered table (commit, files, depends on, ships alone?). Proposed order:
1. E2+E3+E4 Dart, 2. E2+E3+E4 Kotlin. These are host-independent bug fixes (Problem 5). Release them to QA **on today's GitHub source first**, so an engine fault is never confused with a host fault.
3. A3 + `packageName` (package only). 4. A8 delete. 5. `release_common.sh` extraction with `github_publish_test.sh` unchanged and green (pure move).
6. A1 source + menu item. 7. A5 identity key. 8. A2 source-aware rules. 9. A6. 10. A7. 11. A9.
12. `s3_publish.sh` publish. 13. retire. Then M2: 14. `manifestUrlProvider`. 15. follow + save. 16. fallback. 17. move mode + allowed-list check.
Commits 1-5 need no DevOps answer and can start now (see H1).

**C4. Go/no-go gates stop at "first field APK"; the M3 steps have none.** "Approve each rollout step" has no criteria, and the updater is the only remote way to repair a faulty updater on 4,000-5,000 phones. Section 13 and the team lead's to-do also list different gates (the to-do adds "D3 hostname reserved"; neither lists runbooks, drills, O3, O17-O19, O22, O24).
*Fix:* one gate table, four rows, in section 13 only; the to-do refers to it.
- **Build first field APK (irreversible values):** `UPDATE_MANIFEST_URL`, `UPDATE_MOVE_TARGETS`, K and the O25 decision read back from the built APK by a second person; O5 exception in writing; P-7; D3 host reserved; spare folders exist.
- **Step 1, normal release:** an update from a build with the new code to the next build passes on UAT on a device matrix (lowest Android version in the field, lowest-RAM model, moto e13; both download engines forced); retire, move, hand-passed APK and cost-brake drills passed; alarms have named owners; runbooks 1-9 reviewed.
- **Step 1 to 2 and 2 to 3:** numeric exit, for example: at least 90% of phones seen in access logs (A9) on the new version within 7 days, download-failure share under 1%, no full re-download after a resume, probe at target, one retire rehearsed on that state's spare folder. Team lead sets the numbers.
- **Other states:** same checks per state (P-7 is per operator and state).

## High

**H1. "No code before M0" over-blocks, and M0 is defined twice.** Section 13 M0 = O4, O5, O7, O8 + four probes. The to-do M0 = every open question (O1-O26). Under the second reading, code waits for the S3 price (O16) and for a security approval (O5) that can take weeks.
*Fix:* tag each O with the milestone it blocks. Suggested: start now = C3 commits 1-5. Blocks M1 coding = O2, O4 (format only), O6, O7, P-1, P-2, P-5. Blocks M1 QA = UAT bucket + roles. Blocks M2 = O3, O24, O25, spare-folder names, D3 host. Blocks field = O5, P-7, O17-O20, O22. State that if O5 is refused, the app and downloader work is reused unchanged behind CloudFront, so starting is safe. O2 is asked of the author: record it as decided or it blocks everything.

**H2. No effort, no critical path.** O2 says "about a week plus tests"; the plan is 24 files, two engines, a new script and its tests. My estimate for one developer: M1 12-15 working days (downloader 4, app 5, script 4, QA support 2); M2 10-12 (A4 + fallback 5, move mode 3, runbooks 2, drills 2); M3 is calendar time, at least one week of soak per step. Long poles are outside the team: O5 approval, PROD buckets, P-7. Add a table: milestone, effort, owner, blocked by, blocks.

**H3. The first field APK has no delivery path or date.** M3 starts with "a normal release", but phones must already run an APK that carries the S3 address. The plan does not say whether that APK arrives by the bridge (O1 = yes) or by the usual hand install at a campaign start (O1 = no). The bridge to-do has no milestone, and file 20 has none.
*Fix:* add "M3 step 0: the base APK with the address reaches phones via <bridge | campaign install>, target campaign and date". Put O1 in M0 as a blocker for this. Reword file 20: a bridge **release**, not an APK, carries `lockHome`.

**H4. O25 at the M2 gate is too late, and "yes" has no work item.** A public key without verification code in the same APK protects nothing, so "yes" means dormant verification code, a key, and key custody in M2 (my estimate 3-4 days plus a custody decision). *Fix:* decide O25 in M0. If yes, add A10 and a file entry. If no, state in Non-Goals that the first field APKs can never check a signature.

**H5. Goal 12 promises a random wait on automatic checks; no A-item or file delivers it.** A7 covers chunk retries only. *Fix:* add it to A7 and file 4 (jitter on the sync-tick check, not on user taps or locked phones), or remove the sentence from goal 12 and section 9.

**H6. Goal 9's outside probe and goal 14's release report have no builder.** DevOps "alarms: outside probe" is one word. *Fix:* a to-do line each with owner, where it runs, and how it gets the secret folder addresses (O20).

## Medium (each is a decision a developer would otherwise make alone)

- **M-1 Register key for a retire.** `_register/<folder>/<versionCode>.json` with `If-None-Match` and `versionCode: 0` collides on the second retire. *Fix:* `retire-<retiredVersionCode>-<UTC>.json`; "highest entry" ignores retire entries.
- **M-2 Kotlin tests.** The job opens `URL(spec.url).openConnection()` directly (`:409`, `:682`). *Fix:* state the method: JDK `com.sun.net.httpserver` on localhost, no new dependency. Whether the job class builds without an Android `Context` is UNVERIFIED; if not, add "extract the job class" as its own commit before E2.
- **M-3 A5 details.** Give the key format, the behaviour when server or tenant is unset, the source of `expectedPackageName` (runtime package info, not `.env`), and whether a `GitHubSource` build also moves to the identity key.
- **M-4 A4 details.** Storage key and place of the saved address; "online" = which signal; a timeout counts toward K or not (it is harmless if F1 is alive: say so). `isAllowedMoveTarget` should accept exactly `<entry>manifest.json`, default port, no query; "segments start with" also allows `<folder>/x/y`.
- **M-5 K on a device.** 30 failed checks cannot be run by hand. *Fix:* K from `.env` (`UPDATE_MOVE_FALLBACK_CHECKS`, default 30); QA builds use 3. This also closes O24 per APK.
- **M-6 Chat post.** Step 8 "post unless the S3 event does" needs a webhook secret, but file 18 says no secrets. *Fix:* S3 event only (O13 becomes an M1 blocker), or name the secret's place.
- **M-7 Publisher role per state** lets a UAT publisher write the PROD manifest. *Fix:* one role per state **and environment**, whatever O6 answers.
- **M-8 Probes P-3, P-4, P-8** have no owner or milestone. P-7 is given to QA, who are not in the state: the team lead must name a field person.
- **M-9 Verification plan.** "Only tests in files 7-9 may change" omits files 13, 17 and 21. The mutation list omits A1 precedence, A6, A7 and the script's register, address and read-back checks. The device list names one phone (see C4).

## Coherence, low

- Header status still reads "Section 1 approved; CUJs and Technical Plan revised"; the sources omit the d2 and d3 reviews.
- "At most three publishers (O7)": O7 does not say three; the number comes from Non-Goals.
- Goal 13 "the next check sees the new manifest" against `max-age=60` and P-4 "within about a minute": use the second wording.
- File 1 adds `UPDATE_MOVE_TARGETS` in an M1 file: mark it M2.
- No contradiction found between "Private vs public", Future Improvements and goal 11 after the D3 edits.

## Scope verdict for M1

Right size once C1 and C2 are applied (A6 and A7 in, allowed-list check out). Nothing else should move. The smallest safe first delivery is C3 commits 1-2 on the existing GitHub QA channel.
