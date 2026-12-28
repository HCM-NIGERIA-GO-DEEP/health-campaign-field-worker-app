import 'dart:convert';
import 'dart:io';

import 'package:digit_installer/digit_installer.dart';
import 'package:flutter/foundation.dart';

/// Identifies one release: a check that finds the same key found nothing new.
String manifestKey(UpdateManifest manifest) =>
    '${manifest.versionCode}:${manifest.sha256}';

/// What a refusal is saved under when the record names another signing key
/// than the file has. Every other refusal is about the file itself, and is
/// saved under its [manifestKey].
String wrongKeyRefusal(UpdateManifest manifest) =>
    '${manifestKey(manifest)}:${manifest.signingCertSha256}';

/// Whether [refusedKey] is a refusal of [manifest]. A corrected signing key
/// in the record ends a [wrongKeyRefusal].
bool isRefusalOf(UpdateManifest manifest, String? refusedKey) =>
    refusedKey == manifestKey(manifest) ||
    refusedKey == wrongKeyRefusal(manifest);

/// What a fresh server answer says about the release on the card.
enum RecheckDecision {
  /// The release on the card is still the one offered.
  same,

  /// A release with a higher version code is offered (or the card showed none).
  newer,

  /// The same version code with another file: the release was published again.
  replaced,

  /// A lower version code, still above the installed build: a release was
  /// rolled back.
  older,

  /// Nothing newer than the installed build is offered.
  upToDate,

  /// The server names no release for this app (reported as 404). It can also
  /// be a mistake on the server, so it is no proof that a release was
  /// taken back.
  notFound,

  /// No answer (offline, timeout, server error, a captive portal's page).
  /// Says nothing about the release.
  unreachable,

  /// The offered release is not for this app (server or tenant).
  refused,
}

/// [result] of a manifest fetch, compared with the release [shown] on the
/// card (null: none shown).
RecheckDecision recheckDecision(UpdateState result, {UpdateManifest? shown}) =>
    switch (result) {
      UpdateAvailable(:final manifest) => shown == null
          ? RecheckDecision.newer
          : manifestKey(manifest) == manifestKey(shown)
              ? RecheckDecision.same
              : manifest.versionCode > shown.versionCode
                  ? RecheckDecision.newer
                  : manifest.versionCode == shown.versionCode
                      ? RecheckDecision.replaced
                      : RecheckDecision.older,
      UpdateUpToDate() => RecheckDecision.upToDate,
      UpdateFailed(reason: NetworkFailure(statusCode: 404)) =>
        RecheckDecision.notFound,
      UpdateFailed(reason: IdentityMismatch()) => RecheckDecision.refused,
      _ => RecheckDecision.unreachable,
    };

/// What a server answer changes on the phone. Card, Home lock and the saved
/// copy change together.
enum CardChange {
  /// Nothing changes.
  keep,

  /// The release shown is confirmed by the server.
  confirm,

  /// The release shown stays and gets its new content.
  takeOver,

  /// The offered release is shown.
  show,

  /// The card closes and the lock ends.
  close,

  /// No card and no lock; the side menu can name the reason.
  refuse,
}

/// [releaseShown]: a release is on the card or locks Home. [contentChanged]:
/// the answer is not [sameContent] as the release shown.
CardChange cardChangeFor(
  RecheckDecision decision, {
  required bool releaseShown,
  required bool contentChanged,
}) =>
    switch (decision) {
      RecheckDecision.newer ||
      RecheckDecision.replaced ||
      RecheckDecision.older =>
        CardChange.show,
      RecheckDecision.same =>
        contentChanged ? CardChange.takeOver : CardChange.confirm,
      RecheckDecision.upToDate => CardChange.close,
      // Neither is this app's record, so it never takes a release away.
      RecheckDecision.notFound =>
        releaseShown ? CardChange.keep : CardChange.close,
      RecheckDecision.refused =>
        releaseShown ? CardChange.keep : CardChange.refuse,
      RecheckDecision.unreachable => CardChange.keep,
    };

/// Whether two manifests say the same in every field, not only in the key.
bool sameContent(UpdateManifest a, UpdateManifest b) =>
    jsonEncode(a.toJson()) == jsonEncode(b.toJson());

const minCheckInterval = Duration(minutes: 10);
const maxCheckInterval = Duration(minutes: 120);

/// The time between background checks from the release record. Anything but
/// a whole number is the shortest one.
Duration checkIntervalFrom(Object? minutes) => minutes is int
    ? Duration(
        minutes: minutes.clamp(
            minCheckInterval.inMinutes, maxCheckInterval.inMinutes))
    : minCheckInterval;

/// A required update: the manifest's number is above this phone's build.
/// Unknown on either side means not required.
bool isRequired(UpdateManifest manifest, int? installedVersionCode) {
  final below = manifest.requiredBelowVersionCode;
  return below != null &&
      installedVersionCode != null &&
      installedVersionCode < below;
}

/// The update info saved for an offline start: the manifest.
String encodeSavedUpdate({
  required UpdateManifest manifest,
}) =>
    jsonEncode({'manifest': manifest.toJson()});

/// The saved manifest in [raw] when this build may still offer it: newer
/// than the installed build, for this server and tenant, and not the
/// release refused as [refusedKey]. Null for anything else, including
/// unreadable data and a copy that names a `repo`: an earlier updater wrote
/// it, and no answer of today's server would ever take its release away.
UpdateManifest? usableSavedUpdate(
  String? raw, {
  required int currentVersionCode,
  String? expectedBaseUrl,
  String? expectedTenantId,
  String? refusedKey,
}) {
  if (raw == null) return null;
  try {
    final saved = jsonDecode(raw) as Map<String, dynamic>;
    if (saved.containsKey('repo')) return null;
    final manifest =
        UpdateManifest.fromJson(saved['manifest'] as Map<String, dynamic>);
    if (manifest.versionCode <= currentVersionCode) return null;
    if (isRefusalOf(manifest, refusedKey)) return null;
    final mismatch = targetMismatch(
      expectedBaseUrl: expectedBaseUrl,
      expectedTenantId: expectedTenantId,
      baseUrl: manifest.baseUrl,
      tenantId: manifest.tenantId,
    );
    return mismatch == null ? manifest : null;
  } catch (_) {
    return null;
  }
}

/// A release refused as not this app's, saved so a restart does not offer
/// (and download) it again.
String encodeRefusal(String key, IdentityMismatch reason) => jsonEncode({
      'key': key,
      'field': reason.field.name,
      'expected': reason.expected,
      'actual': reason.actual,
    });

/// The refused release key and reason in [raw], or null when unreadable.
(String, IdentityMismatch)? decodeRefusal(String? raw) {
  if (raw == null) return null;
  try {
    final saved = jsonDecode(raw) as Map<String, dynamic>;
    return (
      saved['key'] as String,
      IdentityMismatch(
        field: IdentityField.values.byName(saved['field'] as String),
        expected: saved['expected'] as String,
        actual: saved['actual'] as String,
      ),
    );
  } catch (_) {
    return null;
  }
}

/// A tap on the update card.
enum UpdateAction {
  download,
  retry,
  install,
  installAnyway,

  /// "Update now": one tap that downloads, verifies and then installs. Asks
  /// about records waiting to sync before any byte is downloaded.
  update,

  /// [update] after the user saw the "Records not synced" popup.
  updateAnyway,

  /// The install part of [update], once the file is verified and Home is on
  /// screen. Started by the card, never by a background check.
  continueUpdate,
}

/// Whether a download that stopped with [failure] can continue by itself
/// when the connection is back: no answer came, the server had a passing
/// problem, the link expired (403; a restart asks for a new one), or the
/// transfer ended early. A missing file (404), a bad checksum, a refusal or
/// a full disk does not get better by trying again.
bool resumesByItself(UpdateFailure failure) => switch (failure) {
      NetworkFailure(:final statusCode, :final message) => switch (
            statusCode ?? downloadStatusIn(message)) {
          null => true,
          final code =>
            code >= 500 || code == 403 || code == 408 || code == 429,
        },
      DownloadIncomplete() => true,
      _ => false,
    };

/// The HTTP status a download failure names in its text. The download
/// carries no status code of its own: both download engines (Android's
/// service and the Dart one) report "Unexpected status 404 for ranged
/// request".
int? downloadStatusIn(String message) =>
    int.tryParse(RegExp(r'Unexpected status (\d{3})\b').firstMatch(message)?.group(1) ?? '');

/// Whether the install part of a one-tap update may start without asking
/// again: nothing waits to sync, or the user agreed at the tap to at least
/// as many records as wait now. An unknown count always asks.
bool installWithoutAsking({required int? pendingNow, required int? consented}) {
  if (pendingNow == null) return false;
  if (pendingNow == 0) return true;
  return consented != null && pendingNow <= consented;
}

/// What a required update is doing while it blocks the app. The first three
/// after [checking] follow the download; from [copying] on, Android has the
/// file and the app offers no Cancel.
enum RequiredPhase {
  checking,
  preparing,
  downloading,
  waiting,
  verifying,
  copying,
  confirm,
  installing,
}

/// The phase of a required update, or null when nothing moves (the block
/// ends). The first case that matches wins.
/// [busy]: a tap is being handled. [resumePending]: a restart of the
/// download waits for its delay or for a connection. [runRequested]: a
/// one-tap update is asked for, for the blocked release. [installCalled]:
/// install() was called and has not returned. [confirmed]: the worker
/// confirmed on Android's screen.
RequiredPhase? requiredPhaseOf(
  UpdateState state, {
  required bool busy,
  required bool resumePending,
  required bool runRequested,
  required bool installCalled,
  required bool confirmed,
}) =>
    switch (state) {
      UpdateInitializing() => RequiredPhase.preparing,
      UpdateDownloading() => RequiredPhase.downloading,
      UpdateVerifying() => RequiredPhase.verifying,
      UpdateInstalling(waitingForUser: true) => RequiredPhase.confirm,
      UpdateInstalling() =>
        confirmed ? RequiredPhase.installing : RequiredPhase.copying,
      UpdateInstalled() => RequiredPhase.installing,
      // Between the install() call and its first state the package reads
      // the permission and the file: no Cancel then, whatever the state was.
      _ when installCalled => RequiredPhase.copying,
      UpdateVerified() =>
        runRequested || busy ? RequiredPhase.verifying : null,
      UpdateFailed() when resumePending => RequiredPhase.waiting,
      UpdateAvailable() || UpdatePaused() || UpdateFailed() => busy
          ? RequiredPhase.checking
          // Asked for, and the download has not reported yet.
          : runRequested
              ? RequiredPhase.preparing
              : null,
      UpdateIdle() || UpdateChecking() || UpdateUpToDate() => null,
    };

/// Whether the card may start the install step now. A normal update waits
/// for Home to be on screen. A required one is under the layer, so a popup
/// that opened unseen ("No internet", "Sync failed") must not stop it.
bool mayContinueNow({
  required bool blocked,
  required bool resumed,
  required bool homeOnScreen,
}) =>
    blocked ? resumed : homeOnScreen;

/// Home is locked (design D8): a required release that is not refused,
/// with its lock switch on.
bool isHomeLocked(
  UpdateManifest manifest,
  int? installedVersionCode, {
  required bool refused,
}) =>
    manifest.lockHome && !refused && isRequired(manifest, installedVersionCode);

/// A Home tile is locked while Home is, unless it is on [lockFree].
bool tileLocked({
  required bool homeLocked,
  required String label,
  required Set<String> lockFree,
}) =>
    homeLocked && !lockFree.contains(label);

/// Whether a tap on Sync may sync now. A production build waits for the
/// background service's permission ([lastEnablesManualSync]); while Home
/// is locked, only a background sync running now stops the tap.
bool manualSyncAllowed({
  required bool prodBuild,
  required bool homeLocked,
  required bool? lastEnablesManualSync,
}) =>
    !prodBuild ||
    (homeLocked
        ? lastEnablesManualSync != false
        : lastEnablesManualSync == true);

/// A tap on a locked Home tile.
const lockedTileMessage =
    'Update required. Sync your records, then use the update card at the top of Home.';

/// The card while Home is locked.
const lockedCardMessage =
    'Work on this phone is paused until it is updated. Sync your records, then use this card to update. '
    'To look for a newer release, open the menu and tap Check for updates.';

/// Before the tap on a required update, on the card and in the reminder.
const requiredBeforeTapMessage =
    'Once you start, the app stays on the update screen until the update installs. '
    'If the connection drops, you can go back to Home.';

/// "Sync now" on the card while a background sync runs.
const syncRunningMessage = 'A sync is already running. Try again in a moment.';

/// The "Sync first" popup of a required update. [pending] null: the count
/// is unknown.
String requiredRecordsMessage(int? pending) =>
    '${pending == null ? "Couldn't check for records waiting to sync." : '$pending ${pending == 1 ? 'record is' : 'records are'} waiting to sync.'} '
    'This update is required. It installs only when every record is synced. '
    'Sync your records, then start the update again. If a record cannot be '
    'synced, tell your supervisor.';

/// What a check or a tap ended in.
enum UpdateOutcome {
  /// The action ran, or the release on the card is confirmed.
  done,

  /// Nothing to do (updates are off, or nothing on the card).
  skipped,

  /// A download, install or another tap is already running.
  busy,

  /// The phone has no internet connection.
  noInternet,
  newer,
  replaced,
  older,
  upToDate,
  notFound,
  unreachable,
  refused,

  /// Records wait to sync: nothing was installed (nor downloaded, for
  /// [UpdateAction.update]).
  recordsWaiting,

  /// "Install unknown apps" is off for this app: nothing was downloaded.
  permissionNeeded,

  /// The release was tapped as a normal update and is required by now (the
  /// copy saved on the phone had no number, the server's copy has one):
  /// nothing was installed. The next tap starts the required update.
  becameRequired,
}

UpdateOutcome outcomeOf(RecheckDecision decision) => switch (decision) {
      RecheckDecision.same => UpdateOutcome.done,
      RecheckDecision.newer => UpdateOutcome.newer,
      RecheckDecision.replaced => UpdateOutcome.replaced,
      RecheckDecision.older => UpdateOutcome.older,
      RecheckDecision.upToDate => UpdateOutcome.upToDate,
      RecheckDecision.notFound => UpdateOutcome.notFound,
      RecheckDecision.unreachable => UpdateOutcome.unreachable,
      RecheckDecision.refused => UpdateOutcome.refused,
    };

/// No record, while a release is on the card.
const _notConfirmedMessage =
    "Couldn't confirm this update. Try again in a few minutes.";

/// A record for another server or tenant.
const _notForThisAppMessage =
    'The update offered now is not for this app. Tell the team that '
    'publishes updates.';

/// The toast after a tap on the card, or null when the card itself shows
/// the result. [version] is the version on the card after the tap.
String? actionMessage(UpdateOutcome outcome, {String? version}) =>
    switch (outcome) {
      UpdateOutcome.done ||
      UpdateOutcome.skipped ||
      UpdateOutcome.recordsWaiting ||
      // The card shows "Permission needed" with Open settings.
      UpdateOutcome.permissionNeeded =>
        null,
      UpdateOutcome.busy => 'The update is busy. Wait for it to finish.',
      UpdateOutcome.noInternet =>
        'Internet needed. Connect to the internet and try again.',
      UpdateOutcome.newer =>
        'A newer version ($version) is available. Tap Update now to continue.',
      UpdateOutcome.replaced =>
        'Version $version was published again. Tap Update now to continue.',
      UpdateOutcome.older =>
        'Version $version is offered now. Tap Update now to continue.',
      UpdateOutcome.upToDate => 'This update is no longer offered.',
      UpdateOutcome.notFound => _notConfirmedMessage,
      UpdateOutcome.unreachable =>
        "Couldn't reach the update server. Try again later.",
      UpdateOutcome.refused => _notForThisAppMessage,
      // The card can say "Update now" or "Install now": no button is named.
      UpdateOutcome.becameRequired =>
        'Version $version is now required. Tap the update card again to continue.',
    };

/// The toast after "Check for updates" in the side menu. [cardShown]: the
/// home card shows an update; [version] is its version.
String menuMessage(
  UpdateOutcome outcome, {
  required bool cardShown,
  String? version,
  required String currentVersion,
}) =>
    switch (outcome) {
      UpdateOutcome.noInternet => cardShown
          ? 'Internet needed to check for updates. Version $version, found '
              'earlier, is shown on Home.'
          : 'Internet needed to check for updates. Connect to the internet '
              'and try again.',
      UpdateOutcome.busy => 'An update is in progress. See Home.',
      UpdateOutcome.upToDate =>
        "You're on the latest version ($currentVersion)",
      UpdateOutcome.notFound =>
        cardShown ? _notConfirmedMessage : 'No update is offered now.',
      UpdateOutcome.refused => _notForThisAppMessage,
      // The card is from an earlier check: say that this one failed.
      UpdateOutcome.unreachable when cardShown =>
        "Couldn't reach the update server. Version $version, found earlier, "
            'is shown on Home. Try again later.',
      UpdateOutcome.unreachable ||
      UpdateOutcome.skipped ||
      UpdateOutcome.recordsWaiting ||
      UpdateOutcome.permissionNeeded =>
        cardShown
            ? 'Version $version is available. Open Home to update.'
            : "Couldn't reach the update server. Try again later.",
      UpdateOutcome.done ||
      UpdateOutcome.newer ||
      UpdateOutcome.replaced ||
      UpdateOutcome.older ||
      // Only a tap on the card ends this way; listed for the compiler.
      UpdateOutcome.becameRequired =>
        'Version $version is available. Open Home to update.',
    };

/// Deletes [staleUpdateFiles] in [dir]; one file that cannot be deleted
/// does not stop the others.
Future<void> deleteStaleUpdateFiles(
  Directory dir, {
  String? keepTaskId,
  required DateTime now,
}) async {
  if (!await dir.exists()) return;
  final entries = <DownloadEntry>[];
  await for (final entity in dir.list(followLinks: false)) {
    final stat = await entity.stat();
    entries.add((
      name: entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
      isFile: stat.type == FileSystemEntityType.file,
      modified: stat.modified,
    ));
  }
  for (final name
      in staleUpdateFiles(entries, keepTaskId: keepTaskId, now: now)) {
    try {
      await File('${dir.path}${Platform.pathSeparator}$name').delete();
    } catch (_) {
      // Best effort: the next start tries again.
    }
  }
}

/// Deletes the folder in which Android's download service of earlier builds
/// kept its files. Only that folder: `app_flutter` can hold other data.
Future<void> deleteOldDownloadFolder(Directory support) async {
  final old = Directory(
      [support.path, 'app_flutter', 'digit_downloader'].join(Platform.pathSeparator));
  try {
    if (await old.exists()) await old.delete(recursive: true);
  } catch (e) {
    debugPrint('Could not delete the old download folder: $e');
  }
}

/// One entry of the update download folder.
typedef DownloadEntry = ({String name, bool isFile, DateTime modified});

/// Update files in [entries] to delete at start: every file this updater
/// downloaded except [keepTaskId]'s. A file changed within [recent] of [now]
/// is kept: the native download service outlives the app, so a download
/// started before a restart may still be writing it. The next start takes it.
List<String> staleUpdateFiles(
  Iterable<DownloadEntry> entries, {
  String? keepTaskId,
  required DateTime now,
  Duration recent = const Duration(minutes: 2),
}) =>
    [
      for (final entry in entries)
        if (entry.isFile &&
            entry.name.startsWith(DigitInstaller.taskIdPrefix) &&
            entry.name != keepTaskId &&
            // A time after now (clock set back) counts as recent too.
            now.difference(entry.modified) >= recent)
          entry.name,
    ];
