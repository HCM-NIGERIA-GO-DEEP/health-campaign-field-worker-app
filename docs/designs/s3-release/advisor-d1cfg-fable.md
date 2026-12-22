# Advisor: D1 "can we pass the URL through configs?" (Fable, 2026-12-21)

Read: d1-config-option.md, design_draft.md, public-s3-variant.md. Code checked today:
`app_initialization.dart:52, :214-231` (cache first, network only when the cache is empty),
`searchAppConfig` callers (only `app_initialization.dart:82` and `project.dart:865`),
`installer_config.dart` (address built from `.env` `UPDATE_RELEASE_REPO`),
`app_update_controller.dart:361, :1099` (404 and "up to date" end the lock today).
UNVERIFIED: who holds MDMS write rights per state, whether MDMS writes are audited, whether
the MDMS read needs a session, all AWS behaviour.

## 1. First question back to the owner

"Configs" can mean three things, and only the third is a new option:
1. `.env` - the draft already does this (option A: the address is a `.env` value, per state).
2. The bundled flow config JSON - it is inside the APK, so it is the same as `.env`.
3. Server config (MDMS) - option D below.

## 2. The bootstrapping problem, from first principles

- The updater is the only repair channel for a broken app. Its pointer must depend on LESS
  code and FEWER services than the thing it repairs. Config loading is part of the app.
- So a config value can never be the only pointer. D must keep the `.env` default for life:
  fresh installs, phones after "Clear storage" (wipes the saved value), phones that never
  fetched. D does not remove the permanent address; it adds a second pointer beside it.
- Consequence: the default bucket can never be deleted or renamed under D either, and the
  "someone re-creates the deleted bucket name" risk stays for every straggler.
- What D really saves: one release cycle when the bucket moves. Under A a move is one normal
  release published at the OLD address with the new address inside. Under D it is one config
  edit. Both must keep the old address alive as long as the oldest phone.
- The fleet stops having one address. Each phone reads `.env`, or a saved value, or a fresh
  value, depending on when it last fetched. The outside probe (goal 9) watches a folder, not
  what phones read. Nobody can answer "which manifest does this phone see?" without the phone.

## 3. Who gains power to move a state's phones

| Option | Who can change what a state's phones read |
|---|---|
| A | Named bucket publishers (CloudTrail, chat post) |
| B | The same, plus whoever edits the state's ingress rule (DevOps) |
| D | The same, plus everyone who can write that MDMS master in that tenant (UNVERIFIED who) |

- The allowlist does not limit this. With public buckets, `*.amazonaws.com` contains every
  bucket on AWS, including a stranger's. A stranger's manifest can carry the right server and
  tenant (the address is in every APK), so the identity check passes.
- With it, an MDMS writer (or a stolen admin login) can: retire (ends every lock, stops
  updates) or publish "required + lock Home" with an APK that fails its checks (Home stays
  locked, nothing installs). They cannot install code: sha256, certificate, package hold.
- An allowlist of exact bucket hosts is safe, but then a move needs a new APK again, which
  removes D's gain. An allowlist of exact hosts DevOps pre-creates is the only middle.

## 4. Home lock and retire manifest under D

- Value missing or invalid: keep last good (the draft says so; correct). Result: freeze.
- Value points at an empty or wrong folder (403/404/other state): after goal 5 nothing
  changes on the phone. Locked phones stay locked; unlocked phones silently stop updating.
- Value points at a folder with an OLDER valid manifest (a move done before the copy):
  "up to date" ends the lock. So a config edit can unlock a state. Goal 5 ("no single
  operator mistake unlocks a state") then needs a rule for config edits too.
- "Last good" must mean "this address gave a valid manifest for my server and tenant", saved
  only then. If it means "last value fetched", one bad edit persists on every phone.
- Retire stops being one write: phones read two or three addresses during any move, so the
  retire manifest must go to every address still in use. Goal 6's check must cover that.
- Refresh: app-level MDMS is fetched once per install today (code, above). D needs a new
  fetch on each update check. If that read needs a session, a phone with an expired session
  keeps the old address: the case the design refused a login for.

## 5. The three options (not ranked)

**A. Plain S3 address in `.env`.**
- Mechanism: the APK carries `https://<bucket>.s3.<region>.amazonaws.com/<folder>/manifest.json`.
- Gains: no new code path, no dependency beyond S3, one address for the whole state, the
  probe sees exactly what phones see.
- Fails when: the bucket must move (one bridge release, old bucket kept for life); the bucket
  name is ever released; a field network blocks `amazonaws.com` (untested).

**B. Manifest on `<state>-hcm.digit.org`, APK bytes from the bucket.**
- Mechanism: the APK reads the manifest from its own `BASE_URL` host (static route or 302 on
  the existing ingress). `downloadUrl` in the manifest is absolute, so bytes come from S3.
- Gains: the indirection D wants, but outside the app: no app state, no precedence, one
  address per state, on a name eGov owns and every APK already depends on. The bucket can
  move with one manifest publish. No `amazonaws.com` name is permanent.
- Fails when: the ingress has no matching rule (404: the 404 app change must ship first);
  the route sits behind login or a per-IP limit (carrier NAT); the cluster is down (no update
  checks; required updates sync first, so they are already blocked then); DevOps will not own
  the rule; the state's domain itself is retired.

**D. `.env` default + allowlisted MDMS override + saved last good.**
- Mechanism: section 2-4. The address in `.env` stays; a per-tenant config value replaces it
  on phones that fetched it and saw it work.
- Gains: a move or re-point without a release; per environment for free; no ingress work.
- Fails when: section 3 (more hands, allowlist is either open or useless); section 4 (config
  edit unlocks or silently stalls; retire needs several writes; expired session); the MDMS
  `data` envelope trap; the fleet is split across addresses and the probe cannot see it.
- Cost: fetch, validate, save, precedence of three sources, probe change, runbook change,
  and tests for each lock state times each source. It is the largest app change of the three.

## 6. Is the hybrid worth its code? Conditions, not a verdict

- D pays only if all hold: a bucket move is expected within the fleet's life; B is refused by
  DevOps; MDMS write rights for the new master can be limited to the named publishers and
  are logged; the allowlist is a fixed list of pre-created eGov hosts.
- If B is available, B gives D's gain (repoint without a release) with zero phone state.
- If no move is expected, A plus the "never delete" rule costs nothing more.

## 7. Questions for the owner

1. Which "configs" did you mean (section 1)?
2. What event do you want to survive without a release: a bucket move, a wrong address in a
   shipped APK, or re-pointing a state on purpose? Each points at a different option.
3. Who can edit MDMS masters for a state tenant today, and is every edit logged with a name?
4. Will DevOps own one static route per state on the DIGIT ingress, outside login?
5. May a config edit ever end a Home lock? If no, D needs the same guard as goal 5.
