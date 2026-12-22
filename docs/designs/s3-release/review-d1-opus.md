# Review of design_draft.md section 1 (adversarial, Opus)

Scope: Overview, Problem, Goals, Non-Goals, Open Questions. Code read at HEAD of `smc-mc-base-push-apk-updates`.
Severity: B = Blocker, M = Major, m = Minor. Each finding ends with a fix.

## 1. Factual errors and unbacked claims

- **B1. Goal 5 is false on the phone side.** "A manifest for another state or server is refused" holds only in the script. The phone checks the version BEFORE server/tenant (`digit_installer.dart:127` returns `UpdateUpToDate`, identity check at `:129-135`). `upToDate` ends the lock exactly like 404 (`app_update_controller.dart:1099-1103`). So another state's manifest with a lower versionCode, uploaded by hand (console, `aws s3 cp`, DevOps admin), unlocks the whole state. Fix: add an app change "check server/tenant before the version" to goal 5 and to O2, or state that goal 5 covers script writes only.
- **M2. "Missing manifest freezes" relies on unproven S3 behaviour.** It needs (a) 403 for a missing key without `s3:ListBucket` and (b) 403, not 404, for a delete marker in a versioned bucket. (b) is open probe P-2b (public-s3-variant.md section 7). Neither is marked UNVERIFIED in the draft. Fix: mark both UNVERIFIED in goal 5 and add "P-2b passes" to its check before any lock-on release.
- **M3. Wrong section numbers.** The header says "section 1 of 5", but the text points to "section 6" three times (Problem, Non-Goals x2). Fix: renumber, or name the target section.
- **m4. Problem 2 is one-sided.** GitHub's documentation also says "There is no limit on ... bandwidth usage" (facts.md section 3). A team lead will ask why the move is needed. Fix: quote both lines. Lead with Amit's real reason (a public repo in a personal account), and keep throttling as a risk, not a certainty.
- **m5. "A Home lock ends only when someone publishes a manifest"** leaves out that a lock also ends when the phone installs the update (upToDate). Fix: "ends only through a published manifest or the phone's own update".
- Checked and correct: `update_decisions.dart:54` (404 → notFound), HEAD status unchecked (`BackgroundDownloadService.kt:415-421`), the double count on chunk retry (`.kt:619-631`, `chunk_worker.dart:40-79`), and the updater on `origin/smc-mc-develop`.

## 2. Contradictions with the owner's rulings (public-s3-variant.md sections 7-8)

- **B6. The irreversible ruling is missing.** Section 8 says: field APKs will carry the manifest address, so "never an `amazonaws.com` manifest address in a field APK" needs a ruling. Option 1: accept it, and the bucket is never deleted or renamed. Option 2: serve only `manifest.json` from `<state>-hcm.digit.org`. The draft gives this choice to DevOps as O4, framed as "what address will you give us". Fix: add a question for Amit and the team lead with both options and their costs (bridge release, ingress rule owner, 404 change first). Keep O4 for DevOps only as "is option 2 possible on the existing ingress?".
- **M7. O4 offers an option the design excludes.** "A name under an eGov domain" cannot serve HTTPS from S3 alone. The website endpoint is HTTP only, and the app allows no plain HTTP (section 7). The S3 certificate does not cover a custom name. Non-Goals also exclude CloudFront and a custom domain. Fix: remove that option from O4, or link it to the option 2 route above.
- m8. Amit's ruling 3 (QA/UAT first, then field users) is not shown as a phase. Fix: add a goal or a rollout note: QA/UAT channels go live first, field channels only after goals 5 and 8 pass on device.

## 3. Goals that cannot be measured or are missing

- **M9. No goal for rate limiting or throttling.** The user asked for it. Fix: state that S3 has no per-IP limit and no 429. The only brake is a bucket-policy Deny, which answers 403, and 403 is permanent for running downloads. Also add a client-side goal: today only the sync tick is limited (10 min, `app_update_controller.dart:124`), while Home opens, the menu check and a locked phone ask every time. Set a cap per phone per hour and test it.
- **M10. Availability has no target.** Fix: carry over the proposed SLO from the brief ("manifest 200 on 99.9% of probe runs per month") and give the probe a threshold ("2 failures in a row → page").
- **M11. Cost has no number.** "A cost alarm" with no amount cannot be tested. Fix: give the threshold per state per release (the brief estimates about 35-55 USD, UNVERIFIED) and say who pays (Q-C in the brief, missing here).
- **M12. Goal 9's "block downloads for everyone" has no stated scope.** Blocking `manifest.json` freezes locks (accepted). Blocking APKs kills every running download for good (403), so each user must tap "Try again" after the block. Fix: say the Deny covers the APK keys only, never the manifest. State the user impact after unblocking, and add the unblock step to the drill.
- **M13. Security goals are missing.** With Block Public Access off, nothing stops a policy mistake that lets anyone WRITE `manifest.json` (section 7). Fix: add a goal with the check "anonymous PUT and anonymous DELETE are refused". Also add: deny non-TLS requests (`aws:SecureTransport`), and the bucket is never deleted (its name could be claimed by someone else; section 7).
- m14. Consistency is implicit. Fix: state S3 read-after-write (UNVERIFIED for af-south-1). Set `Cache-Control: no-cache` on `manifest.json` so that a later CloudFront or ingress layer does not silently cache it.
- m15. Some checks are not testable. Goal 2's "appears only in that state's APKs and a private mapping file" is false: the path also appears in every manifest's `downloadUrl`, in logs and in channel posts. Goal 8's "resumes from the same byte" does not fit parallel chunks. Fix: goal 2: "the folder name is random and is not used in any public place we control". Goal 8: "total bytes received ≤ APK size + one chunk per restart".

## 4. Non-goals that hide a real need

- **M16. "No firewall in front of the bucket"** also removes the only clean throttle (429). Fix: state this cost next to the non-goal and point to M9.
- m17. "A second region": the reason "the backend is in af-south-1" is not shown for `kebbi-azm` and `chad-prod`, which are separate deployments (facts.md section 4). The bucket region is also not fixed. Fix: ask DevOps which region each bucket uses.
- m18. "No changes to DIGIT backend services" will be read as also ruling out an ingress rule, which is option 2 in B6. Fix: name the ingress as an exception if option 2 is chosen.

## 5. Open questions: missing, wrong owner or unclear

- **M19. Questions missing for DevOps:**
  - Is Block Public Access also on at the account level, not only per bucket?
  - Bucket names without dots (a dotted name breaks HTTPS with the S3 certificate, UNVERIFIED).
  - Versioning, plus deletion protection or a deny on `s3:DeleteBucket`.
  - Event notification on every `manifest.json` write, for goal 3's channel post.
  - Log retention for request logs that hold phone IP addresses.
  - Who pays, and the alarm amount.
- M20. Questions missing for the team lead or field operations:
  - Do field networks or MDM block `*.amazonaws.com`? (Open in facts.md section 1.)
  - Who creates the 128-bit folder name and holds the mapping file: DevOps (who "shares the URL") or us?
- m21. Wrong owner: O3 (retire as emergency stop) also needs the team lead or programme owner, because it lifts every lock in a state.

## 6. Wording a DevOps engineer or team lead would misread

- m22. "Public-read" in the title, next to "Nobody can list". Fix: say in one line that the bucket policy grants `s3:GetObject` only, with no `s3:ListBucket`, so missing keys answer 403.
- m23. "Its state's manifest.json". A build belongs to a state AND an environment (UAT and PROD share a package name, facts.md section 2). Fix: "its build's (state + environment) manifest".
- m24. "Saved offline update ... as today". Today the saved update is keyed by the repo name (`update_decisions.dart:92`). With the new key, a phone moving from GitHub to S3 forgets its saved update. Fix: state this in goal 7 or goal 10.
