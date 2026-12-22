# Required update for the in-app updater

* **Author:** amitverma-egov
* **Date:** 2026-12-16
* **Status:** brainstorm, not approved. Nothing is built.

Mode: BRAINSTORM. Seven Goldfish reviewers and three council reviewers (Sonnet, Opus, Fable) read the concept and the code on `smc-mc-base-push-apk-updates` (a449df882). No reviewer ran the app on a phone.

| Reviewer | Status |
| --- | --- |
| `egm-design`, `egm-codebase-details`, `egm-zoom-out`, `egm-comprehension`, `egm-implementation-readiness`, `egm-structural`, `egm-inventive-catalyst` | completed |
| Council: Sonnet (states and failures; manifest and publish) | completed |
| Council: Opus (block page; states and failures) | completed |
| Council: Fable (block page; manifest and publish) | completed |

## Overview

Today every update is optional. The worker taps "Update now", and if records are not synced, a popup offers "Update anyway".

Some releases fix a logic bug, a data-loss bug or a business rule. For those, the owner wants a **required update**. It is not a lock on the app:

1. Before the worker taps "Update now", they work as usual. After Cancel, they work as usual.
2. A required update starts only from Home and only with zero unsynced records. There is no "Update anyway".
3. From the tap until the install starts, the whole app is blocked. Cancel ends the block.
4. Download and install are one tap.
5. Until the phone is updated, the app reminds the worker.
6. Normal updates do not change. Nothing may lose data.

**Verdict of all reviewers: the decisions can be met, but the first design sketch cannot be built as written.** Eight parts of it fail against the code. Each has a fix below. Four points need the owner's ruling.

## Analysis

### What fails in the first sketch

1. **A block page above Home stops the install.** The install starts only when Home is the top screen (`installer_card.dart:51-83`, `routeChainIsCurrent`). A page above Home makes that false for good: the file downloads and nothing installs. Existing code also closes "whatever is on top" in at least 10 places (the "No internet" popup, sync dialogs: `authenticated.dart:124-597`, `home.dart:1537-1930`), so a pushed page would be closed by them. *Fix:* for a required update, the block owns the install trigger; the card's trigger stays as it is for normal updates.
2. **Nothing in the code means "blocked from the tap until the install".** The record that ties the install to the tap is dropped at the start of the install step and on every failure (`app_update_controller.dart:443-448`, `646-649`, `783`). A block that reads it would vanish at the wrong moment. *Fix:* one "required run" flag in the controller, cleared by one function.
3. **The block must start at the tap.** After the tap, the app checks internet, asks the server (up to 15 s), reads the install permission and counts records. If the block comes after those checks, the worker can open a form in the gap, and the install then kills the app with the form half filled. *Fix:* the block shows "Checking" at once and closes with the reason when a check refuses.
4. **"Cancel = stop the download" does not stop the update.** The native cancel only works while bytes are moving. During "Waiting for internet", "Preparing" and "Verifying" it does nothing, and the automatic restart stays armed, so the update can install after the worker cancelled. A cancel on a dead connection can come back as a network failure, which the app restarts. The result can arrive up to 45 s late (`BackgroundDownloadService.kt:403-685`). *Fix:* Cancel first ends the run inside the app (no waiting), then tells the download to stop.
5. **"No Update anyway" has side doors.** "Install now" (saved file), "Try again" after a failed install, and "Resume download" all reach the popup with "Install anyway", and none of them raises the block (`installer_card.dart:116-183`, `676-682`; controller `502-563`). *Fix:* the rule lives in the controller: for a required release the two "anyway" actions do nothing, and every action that can end in an install follows the zero-record rule and raises the block.
6. **Cancel cannot be "always".** Nothing can cancel during the server check, during verify, while the file is copied to Android, or after the worker confirms on Android's screen. *Fix:* the rule becomes "Cancel is available until Android starts installing". If Android reports nothing for some minutes, the page offers "Open install screen" and "Stop waiting".
7. **A wrongly typed manifest value would cut new builds off from every update.** The manifest parser throws on a number written as text (`update_manifest.dart:48-59`), and a parse failure means "no update at all". *Fix:* the new key is read leniently; a bad value means "not required".
8. **The publish script would drop the requirement on the next release.** It writes each manifest from a template and copies nothing from the live one (`github_publish.sh:192-208`). One normal release later, every phone still behind is no longer required. *Fix:* the script reads the live value and carries it forward.

### Found by the Opus council reviewer only

- **The record count is read through the card's screen** (`installer_card.dart:95-96`). A downsync rebuilds Home while the block is up; the read then fails, the count is "unknown", and the install is refused for good. *Fix:* take the count function and the user id at the tap.
- **An install waiting on Android's confirmation screen outlives the app.** Old sessions are dropped only when the next install starts (`InstallSessionManager.kt:102`). After a restart the app is unblocked, and the worker can still confirm the old screen over new unsynced records. *Fix:* drop our own waiting sessions when the updater starts. This is a change in the installer package's Android code.
- **A connection that closes cleanly part-way never shows "waiting".** The native download returns after one fetch (`BackgroundDownloadService.kt:619-633`); the checksum then fails, the file is deleted and the next try starts from zero. This exists today for normal updates too. It is a separate fix in the downloader package, not part of this feature.
- **The "No internet" popup's close call can close the wrong screen** (`authenticated.dart:135-139`): it closes whatever is on top, and its flag can be stale.

### Found by the Fable council reviewer only

- **The "Required" tag shows in one card view only** (`installer_card.dart:649-652`) and reads `mandatory`. It is missing once the file is downloaded or a failure shows. *Fix:* the tag sits in the card header for every state and reads the new rule.
- **Background checks stop while an update is on the card** (`app_update_controller.dart:399-401`), so a release that becomes required later is not noticed in that run of the app.
- **An empty value for the new key makes the manifest invalid for every build**, and the script would still print "Live" because it only looks for the checksum (`github_publish.sh:296-307`). *Fix:* the script checks the number and parses the manifest before upload.
- **The reminder popup may not be needed.** The card with its tag in every state already reminds on Home. Owner question 4.

### Risks that stay even after the fixes

- **A phone with a record that never syncs can never take a required update.** The count includes records the server rejected for good, which is why "Update anyway" exists today (`installer_card.dart:155-156`). A required release is often the fix such a phone needs. Owner question 1.
- **The worker can cancel every time.** A required update is less convenient than a normal one (no work during the download), which is a reason to cancel. Nothing tells anyone which phones are still behind. The owner accepted "no stopping"; this brief records the risk.
- **Builds already in the field cannot be forced.** They ignore the new key and keep "Update anyway". The build that carries this feature arrives as a normal update; the first release that can be enforced is the one after it.
- **A shared phone.** Only the logged-in user's records are counted. Another user's unsynced records are not checked. Owner question 3.
- **Killing the app is a way around the block.** The download finishes in the background service. On reopening, "Install now" follows the zero-record rule and raises the block, so the install is still protected; only the download ran unblocked.
- **Every phone below the number downloads the full APK in the same days**, on mobile data.

### Cannot be decided from the code (needs a phone)

- Whether the system Back key can be stopped under a full-screen layer drawn above the app's screens.
- Whether Android can leave an install with no result for ever.
- Whether killing the app during a background downsync is safe (true today for every update).
- How many phones in the field hold records that never sync.

## Goals vs. Non-Goals

* **In-Scope Goals:**
  * A release can be marked required for every build below a version code.
  * Required: zero unsynced records at the tap and at the install; no "anyway" on any button.
  * Required: the app is blocked from the tap until Android starts installing, with Cancel.
  * A reminder until the phone is updated.
  * The publish script keeps the requirement across later releases.
  * Every existing installer test and publish-script test passes without edits.
* **Out-of-Scope Non-Goals:**
  * Locking the app until the worker updates (owner: "no stopping").
  * A phone notification while the app is closed.
  * Reporting to a server which phones have not updated.
  * Forcing builds that are already in the field.
  * Translating the installer texts (the whole installer is English today).
  * A "Cancel download" button for normal updates.
  * The "All releases" page: no screen opens it, so it is not a way around the rule.

## Alternatives Weighed

**Where the block lives**
- *A layer drawn above every screen from the controller's state* (in `MaterialApp.router(builder:)`). Covers every route, popup and the side menu; existing code cannot close it; it survives logout. Cost: Back needs its own handling (phone test), a popup that opens underneath is hidden, and it has no navigator of its own. Preferred by the Goldfish design, zoom-out and inventive reviewers.
- *A full page pushed on the root navigator*, which removes itself by name. Back is simple and other popups show on top where the worker can close them. Cost: at least 10 existing calls close the top screen blindly and would close it; each must be changed to close its own popup, which touches today's flows. Preferred by the Opus council reviewer and the Goldfish codebase reviewer.
- **Author's call: the layer.** Four reviewers prefer it (Goldfish design, zoom-out, inventive; council Fable) against two for the page. It needs no change to the 10 blind close calls, so today's flows stay untouched. Back is stopped by a `PopScope` on Home while blocked; this needs a phone test on Android 11, 12 and 13+. The layer starts the install itself when the app is in the foreground, because a popup that opens unseen underneath ("No internet", "Sync failed") would stop today's trigger.
- *Greying out each tile and button.* Rejected by author: one change per flow, and any missed flow is a hole.
- *Allow work during the download and block only for the install.* Smallest, and removes several risks. Rejected by author: the owner decided the app is blocked for the whole update.

**How a release is marked required**
- *A yes/no flag per release.* Rejected by author: the app reads only the latest manifest, so a required release followed by a normal one is never seen as required by a phone that skipped it.
- *The publisher types "required below N".* Works; open to typing errors across campaign branches.
- *The script asks "Is this release required?"* Yes sets the number to this APK's version code; no carries the live number forward. **Preferred:** no number to type, and the requirement cannot be dropped by pressing Enter.

**What Cancel does to the download**
- *Delete it* (first sketch). The next try downloads the whole APK again. A blocked worker who must serve a household has only Cancel, so this will happen often.
- *Keep it (pause).* The next tap continues from the same byte; the card already has "Download paused / Resume download". **Preferred.** Owner question 2.

**Failures while blocked**
- *Show each failure on the block page.* Rejected by author: a second copy of 13 failure views and more ways to stay blocked.
- *Any state that does not move on by itself ends the block; Home's card shows today's failure view.* **Preferred** (five reviewers).

**Reminder**
- *Popup on Home*, *a warning banner in the update card*, *once per day*, *after a sync that leaves zero records*. Owner question 4.

## Key Decisions & Staging for Next Steps

**Decided by the owner**
- Required is not a lock; Cancel returns the app to normal use.
- Sync first, no "Update anyway".
- App blocked while a required update runs; one tap for download and install.
- A reminder on the device.

**Calls made by the author of this brief (correct any)**
- New optional manifest key `requiredBelowVersionCode`. `mandatory` is written `true` when the key is set, so old builds show their "Required" tag.
- "Required" is one pure function: the manifest number is above the installed version code. An unreadable value on either side means "not required".
- The block shows only moving states: checking, preparing, downloading, waiting to continue, verifying, waiting for Android. Every failure ends the block.
- Internet lost: the existing "waiting to continue" state with its limit of 3 restarts, then the block ends with "Try again" on the card.
- Unknown record count, logout or a user change: the required update does not start, or ends.
- A newer release found at the end of the download: the block ends with a message; the worker taps again.
- A push-notification tap is ignored while blocked.
- No new update state, action or outcome type where an existing one fits.

**Open questions for the owner**
1. A phone holds a record the server rejected for good. May a required update start when the only unsynced records are ones already marked as failed for good, with the popup naming them?
2. Does Cancel keep the downloaded part or delete it?
3. On a shared phone, are another user's unsynced records ignored, as today?
4. What form does the reminder take, and how often?

**Next steps**
1. Owner answers the four questions.
2. Write the design document; review it with the review loop.
3. Plan, build with tests first, mutation check, per-test comparison against a449df882.
