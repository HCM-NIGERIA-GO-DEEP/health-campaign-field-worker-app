# Council review (Sonnet, adversarial): d1-config-option.md

Checked against branch smc-mc-base-push-apk-updates in the working tree. Severity: HIGH = change the design, MED = fix the text or add a rule, LOW = wording.

## Q1. Are the code facts right?

| # | Doc claim | Verdict |
|---|---|---|
| 1 | AppInitializationBloc fetches app-level MDMS at start | TRUE. Started by `app.dart:127`; network branch `app_initialization.dart:62-211`. Doc says ":52" for the cache read: it is `:53` (`_loadOfflineData`), `:214-231` is right. LOW |
| 2 | Cache first, network only when it is empty, never refreshed | TRUE. `catch (error)` at `:62` runs only when `_loadOfflineData` throws (empty `serviceRegistryList` or `configs`, `:226-231`). The only other caller of `searchAppConfig` is `project.dart:865` (`module-version` only). A master added to `HCM` later never reaches an installed phone. |
| 3 | FormConfig re-fetched "after a build change, in the background, with retries" | PARTLY. `ProjectConfigRefresher` runs once per build change (`main.dart:52` sets `configRefreshPending`), only while logged in with a project selected and set up (`project_config_refresh.dart:181-185`), on `serviceRunning` ticks (`project.dart:175-177`), 15 min wait after a failure (1 min after a network drop), and stops when it succeeds (`:241`). It is NOT periodic. The "login-time fetch at project.dart:848" is in `_handleProjectSelection` (project pick), not login; its commented block is the TEST-ONLY edit. MED |
| 4 | Update check runs only after login, `app_update_controller.dart:613-615` | Line numbers wrong (`:614` is `_check`). Check triggers are `installer_card.dart:56` (Home card) and the sync tick (`:595-603`, every 10 min). "After login" is consistent with that, but I did not trace that the sync tick cannot fire before login. LOW / unverified |
| 5 | MDMS data envelope trap | TRUE for FormConfig (`schemas[name] = {'data': config}`, `project_config_refresh.dart:109`). Irrelevant for an app-level master read via `searchMDMS`, which returns raw `MdmsRes` (`mdms.dart:129-145`). |

Missing fact (HIGH): today the manifest source is ONLY `UPDATE_RELEASE_REPO` in `.env`, and it must match the GitHub `owner/repo` regex (`installer_config.dart:6-28`). Even option A (plain S3 address) needs a new `.env` key, a new URL builder and a new validation. D adds a second layer on top of that, not a first.

## Does MDMS `_search` need a login token?

No, not for the existing HCM masters. `AuthTokenInterceptor` (`api_interceptors.dart:19-41`) puts `authToken` (null before login) into RequestInfo and never blocks. App-level MDMS is fetched at first start, before any login, so `mdms-v2/v1/_search` for `HCM` and `common-masters` works without a session. Unverified: whether a NEW master or a new schema needs gateway or role whitelisting (server side, not in this repo). FormConfig and project types are fetched with a session (project selection, refresher), so a value kept there is only reachable after login.

## Q2. Is option D sound, and what is its worst failure?

Sound in outline (default in `.env`, override validated by https + allowlist, last good kept). Worst failures, in order:

1. HIGH, a changed address drops the saved required update. `usableSavedUpdate` returns null when `saved['repo'] != repo` (`update_decisions.dart:92`), and `_restoreSaved` then deletes the saved update (`app_update_controller.dart:558-561`). `_repo` is the key. If the override changes while a required update is saved or downloading, the Home lock and the saved file are lost on the next start. Option D must define "repo" as a stable identity (state id), not the URL, or migrate the saved entry.
2. HIGH, the installer is built once. `start()` is single-shot (`_starting ??=`, `:504`) and `DigitInstallerConfig(manifestUrl: ...)` is fixed in `_start()` (`:514-516`). An override fetched later (login, update check) does not reach the installer without rebuilding it or reading the saved override before `_start()`. `_start()` also returns early when `.env` has no repo (`:508`), so the "default in .env" rule is mandatory, not optional.
3. HIGH, wrong value pushed to a whole state. Anyone who can edit the master can move every phone of a state to another manifest in one write. The allowlist limits WHERE only. The identity check (baseUrl + tenantId, `:526-527`) stops a foreign-state APK but not a lower or equal build or a "retire" manifest. Needs: allowlist per state (bucket prefix), and a rule that an override can never make `requiredBelowVersionCode` lock a build the saved/`.env` address would not.
4. MED, stale override after a bad push. "Keep last good" has no expiry, so a typo that points to a still-live but wrong bucket stays forever; the only repair is another push, which needs the phone to fetch it (point 3 of the next question).
5. MED, a release that breaks MDMS loading cannot be repaired through D's own channel unless the saved or `.env` address still works. The doc says this; it is real, and it is the same single point of failure as login.

## Q3. Where should the value live, and when is it refreshed?

- New app-level master (`HCM.APP_UPDATE`): reachable before login, but NOT refreshed today (fact 2). Existing phones would never learn it unless a new fetch is added. Needs its own fetch on each update check (one small `searchMDMS` call, not the full `AppInitializationBloc` path, because that path replaces the whole cache and has no "refresh" mode). Also needs the mdms-v2 schema created in every environment (devops step). Best of the three for "reachable early", worst for new code.
- Campaign FormConfig: per campaign, enriched with enums, fetched at project selection and once after a build change. Wrong scope (a manifest address is per state, not per campaign) and `project=='<campaignId>' && isSelected` means different campaigns could carry different addresses. Rejected.
- Project `additionalDetails`: refreshed only when the project list loads at login; per project, not per state. Rejected.
- Verdict: a new app-level master, read through its own small fetch (before login, with a short timeout, on the same 10-minute tick or at Home open), cached in SharedPreferences. Do not put it in `appConfig` (parsed by `AppConfigPrimaryWrapperModel`, a model change per field).

## Q4. D versus A and B

- D adds: move a state's bucket without an APK; per-environment value for free; no second permanent name.
- D loses: the update path no longer works with only the S3 address; it now depends on MDMS, a schema, an editor population, a new fetch path, and a precedence rule (.env vs saved vs MDMS). More states means more rows to keep right.
- Against B (`<state>-hcm.digit.org`): B moves the control to DNS/ingress devops already run, with no new code in the app. D moves it to MDMS editors. B survives MDMS outage; D does not.
- Against A: A is one line in `.env` and the least code, but is irreversible (bridge release to move). D is the only one that makes A reversible without a bridge, and then only for phones that got one successful config fetch after the D build.
- Suggested ruling: ship A (or B) as the floor, add D only as a validated override with the stable-identity fix in Q2.1, and make the "never delete the default bucket" rule survive in all cases.

## Questions for Amit / devops

1. Can an app-level `HCM.APP_UPDATE` schema be created in every MDMS environment, and who may edit it?
2. Does the gateway let an unauthenticated `_search` read a new master (server side, unverified)?
3. Is a state's `.env` default allowed to be an `amazonaws.com` address, or is B required first?
