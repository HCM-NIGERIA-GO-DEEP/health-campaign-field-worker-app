# D1 option D: the manifest address comes from server config (Amit, 2026-12-21)

Amit asked: "can we not pass the url through configs?" Draft analysis by the main session,
for council check. Code facts are from branch smc-mc-base-push-apk-updates (76ca7f635
plus Amit's uncommitted TEST-ONLY edits, noted where they matter).

## Code facts (checked)

1. App-level MDMS config (module `HCM`: appConfig, firebaseConfig, backgroundServiceConfig,
   ... ; `common-masters`; `module-version`) is fetched by `AppInitializationBloc` at app
   start, for the state-level tenant in `.env` (`app_initialization.dart:82-135`).
2. It is offline-first: `_loadOfflineData` reads the Isar cache first; the network fetch
   runs only when that read throws, i.e. when the cache is empty
   (`app_initialization.dart:52`, `:214-231`). So today app-level MDMS is fetched on a fresh
   install or after "Clear storage", and NOT refreshed on later starts or app updates
   (Isar survives an APK update). Nothing else calls `searchAppConfig` for the `HCM` module:
   `project.dart:865` fetches only `module-version` and `HCM-PROJECT-TYPES`.
3. Campaign flow configs (HCM-ADMIN-CONSOLE FormConfig) are fetched per campaign at project
   selection, and `ProjectConfigRefresher` (`lib/utils/project_config_refresh.dart`)
   re-fetches FormConfig + project types after a build change, in the background, with
   retries. (In Amit's working tree the login-time fetch at `project.dart:848` is commented
   out as a TEST-ONLY edit.)
4. The update check runs only after login (`app_update_controller.dart:613-615`).
5. MDMS FormConfig answers wrap the config in a `data` envelope; mismatches have broken
   names and flags silently before (memory, 2026 incidents).

## Option D, as it would have to work

- The APK's `.env` keeps a default manifest address (like option A), so a phone that never
  received config still updates.
- A server config value (one new MDMS master per state tenant, e.g. `HCM.APP_UPDATE`
  `{ manifestUrl }`, or a field in the campaign FormConfig) can override it.
- The app accepts an override only if it is https and its host is on an allowlist built
  into the APK (e.g. the eGov S3 bucket hosts and `*.digit.org`). Anything else is ignored.
- The last good override is saved on the phone; a missing, empty or invalid value keeps the
  last good one (never "updates off" because a config row went missing - that would freeze
  a locked state with no way out).
- Because app-level MDMS is not refreshed today (fact 2), the app must fetch this one value
  again: on each update check, at login, or with `ProjectConfigRefresher`'s timing.

## Gains

- The bucket can move, or a state can be re-pointed, without a new APK or bridge release.
- No new permanent address beyond what every APK already depends on (BASE_URL / MDMS).
- Per state and per environment comes for free: each environment's MDMS holds its own value.

## Costs and failure conditions

- The update path now also depends on MDMS and the backend being reachable (and on login,
  if the fetch needs a session). A release that breaks config loading cannot be repaired
  through the updater unless the saved or `.env` address still works.
- More people can move phones: anyone who can edit that MDMS master (implementation team,
  admin console) can point a state's phones at another manifest, which can lock, unlock or
  retire that state. The allowlist limits WHERE, not WHO.
- A change reaches a phone only after its next successful config fetch; phones offline or
  with an expired session keep the old address.
- A wrong state's address in MDMS: the identity check refuses it (after goal 5's app change,
  "refused" freezes instead of unlocking).
- New code paths: fetch, validate, save, precedence (.env vs config vs saved), and tests for
  each; the MDMS `data` envelope trap.
- Still needs the "never delete the default bucket" rule for phones that never got config.

## Questions for the council

1. Are the code facts right?
2. Is option D sound, and what is its worst failure?
3. Where should the value live: a new app-level MDMS master, the campaign FormConfig, or the
   project's additionalDetails? Which one is refreshed when?
4. Compared with A (plain S3 address only) and B (manifest on `<state>-hcm.digit.org`), what
   does D add or lose?
