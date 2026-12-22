# Council review (Opus, adversarial): D1 option D, the address from server config

Branch smc-mc-base-push-apk-updates, read 2026-12-21. Severity: BLOCKER / HIGH / MED / LOW.

## Q1. Are the code facts right? Mostly. Four corrections.

- Fact 1: right. `app.dart:127` adds `AppInitializationSetupEvent` once; the `HCM` / `common-masters` /
  `module-version` query is at `app_initialization.dart:82-135`, tenant `envConfig.variables.tenantId`.
- Fact 2: right. The network branch (`:61`) runs only when `_loadOfflineData` (`:214-231`) throws, that is
  when the Isar `serviceRegistrys` OR `appConfigurations` table is empty. The only Isar writer of app config is
  `mdms.dart:493` (through `writeToAppConfigDB`). `project.dart:865` asks only for `module-version`.
- Fact 3: right, with a gap (HIGH for placement). `ProjectConfigRefresher` runs only while
  `configRefreshPending` is set, and `main.dart:51-57` sets that flag only when the build changes (never on the
  first launch). Login clears it (`project.dart:1000`). It also needs a selected project with setup complete
  (`project_config_refresh.dart:181-184`). Triggers: offline `_handleProjectInit` (`project.dart:230`) and every
  background-sync tick (`:177`). So a changed FormConfig reaches a phone only after a new login or an APK
  update. The `project.dart:848` comment-out is in Amit's working tree only (`git diff`), as the draft says.
- Fact 4: the conclusion is right, the citation is wrong (LOW). Lines 613-615 only define `checkForUpdate`.
  The evidence is that `InstallerCard` is mounted on Home (`home.dart:1741`) and calls `checkForUpdate`
  (`installer_card.dart:56`), plus the sync tick (`app_update_controller.dart:534`, at most once per 10 min, `:124`).
- Missing fact (MED): `start()` runs once per process (`app_update_controller.dart:504`, `_starting ??=`). It
  bakes `manifestUrl` into a `DigitInstallerConfig` whose field is `final` (`installer_config.dart:43`), and
  `digit_installer.dart:112` reads that field on every fetch. Option D therefore needs either a URL getter in
  the config or a rebuilt installer, which means re-running `_attach` and its saved-update streams. That is
  new controller work, not only "fetch, validate, save".
- Does MDMS `_search` need a login token? No, by inference (MED confidence). `AuthTokenInterceptor`
  (`api_interceptors.dart:24-38`) sends `authToken: null` before login, and the first-launch app-init fetch
  runs before login and works on fresh installs. This is not probed for each state's gateway. A pre-login
  fetch is possible, but the update check itself still runs only after login.
- `MDMS_API_PATH` is `mdms-v2/v1/_search` (`.env:2`). The `data`-envelope trap (fact 5) is FormConfig-specific.
  What a new v2 master returns through the v1 endpoint is UNVERIFIED.

## Q2. Is D sound? Its worst failure

- **HIGH, worst failure: a valid but wrong folder of the same state.** The identity check compares only
  BASE_URL and tenant. It cannot tell this state's PROD field folder from a PROD pilot or QA folder with the
  same identity, or from an old abandoned folder. One MDMS edit could then:
  - push a pilot or required build to every field phone; or
  - point phones at an older manifest, which today reads as "up to date" and ends a Home lock
    (`digit_installer.dart:127`).
  Goal 5 must say explicitly that a lower version with the SAME identity never ends a lock. The allowlist
  does not help: it limits the host, not the folder.
- **HIGH: a stale override that never expires.** "Keep the last good one" plus goal 5's "404 changes nothing"
  means that an override pointing at a folder later emptied or deleted freezes that state's updates on every
  phone that saved it, with no error. The draft needs a rule for when phones leave a dead override and go
  back to the `.env` default. That rule cannot be "try both, take the higher version", because two live
  manifests bring back the rollback and unlock risk above.
- **HIGH: the allowlist as written is too wide.**
  - `*.digit.org` covers every team's subdomain.
  - "S3 bucket hosts" must be exact bucket hostnames. `*.s3.amazonaws.com` would allow anyone's bucket.
  - Pin exact hosts and a path prefix for each state.
- **MED: the writers widen.** MDMS-v2 `_create`/`_update` holders (console, implementation team) are a larger
  and less audited group than the bucket publishers in goal 3. Goal 3's "every manifest change posted to
  the release group" does not cover an MDMS edit that re-points a state. Option D needs the same audit.
- **MED: circularity.** The repair channel now depends on the config plane, so a release or backend outage that
  breaks MDMS also blocks re-pointing. This is acceptable only because fail-static keeps the saved or `.env`
  address. State that dependency as a rule, and test it.
- **LOW: load.** An MDMS call on each check adds about 4-5k phones × 1 call per 10 min to each state backend,
  which is small. Give it a short timeout, and never let it delay or block the manifest fetch.

## Q3. Where the value should live

- **Recommended: a new state-tenant master (for example `HCM.APP_UPDATE`) that the update controller reads
  itself just before each check.** It must not be added to `AppInitializationBloc`'s list, because fact 2
  says that cache is never refreshed: an edit would reach a phone only after "Clear storage".
- **FormConfig: no (HIGH).**
  - It is scoped by campaign id (`project_config_refresh.dart:264-273`), and one state runs several campaigns
    (SMC, ORS, RI ids in `.env`), so the copies can disagree.
  - The console copies the template once, at campaign creation (lesson 2026-12-18), so the value goes stale
    in each copy.
  - It is refreshed only at login or after an APK update. A re-point therefore needs the update it was meant
    to deliver.
- **Project additionalDetails: no.** It is loaded only on an online login while setup is incomplete
  (`project.dart:221-227`). It is per project, not per state, and the project APIs have still more writers.

## Q4. D compared with A and B

- **D is A plus a mutable override.** It does not remove goal 11: the `.env` default must still live forever,
  for phones that never fetched the override and for phones that cleared storage.
- **D gains over A:** a state can be re-pointed without a bridge APK, but only on phones that log in and
  reach MDMS.
- **D loses against A:**
  - simplicity;
  - a second, wider writer class;
  - two new HIGH failure modes (the wrong folder and the stale override).
- **D compared with B:**
  - B re-points EVERY phone at once, including phones that never logged in.
  - Only DevOps can change B (the ingress rule), a narrow writer group.
  - B depends on the DIGIT ingress on every check. D depends on MDMS only for the override, and fails static.
- **Cheaper alternative the council should weigh (MED): a "moved to" field in the manifest.**
  - The current manifest names its successor address, allowlisted. The phone follows it once and saves it.
  - The writers are the bucket publishers we already trust, there is no MDMS dependency, and it reaches
    every phone that can still read the old bucket, which goal 11 keeps alive anyway.
  - It gives D's main gain with A's trust model.
- **Verdict:**
  - Ship A, plus the "moved to" field, OR D only if it adds all of these:
    - exact host and path allowlists;
    - an audit post on each MDMS edit;
    - a rule that a lower version with the same identity never unlocks;
    - an expiry rule for dead overrides.
  - Choose B only if DevOps will own the ingress rule for the life of the oldest APK.
