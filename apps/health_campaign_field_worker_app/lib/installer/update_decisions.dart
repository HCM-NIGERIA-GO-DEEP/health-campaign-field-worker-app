import 'dart:convert';
import 'dart:io';

import 'package:digit_installer/digit_installer.dart';

/// Identifies one release: a check that finds the same key found nothing new.
String manifestKey(UpdateManifest manifest) =>
    '${manifest.versionCode}:${manifest.sha256}';

/// What a fresh server answer says about the release on the card.
enum RecheckDecision {
  /// The release on the card is still the one offered.
  same,

  /// A release with a higher version code is offered (or the card showed none).
  newer,

  /// The same version code with another file: the release was published again.
  replaced,

  /// A lower version code, still above the installed build: GitHub's
  /// "latest" can lag a publish, or a release was rolled back.
  older,

  /// Nothing newer than the installed build is offered.
  upToDate,

  /// No release found (404). Also a renamed or private repo, so this hides
  /// the card but is not proof enough to delete a downloaded file.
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

/// The update info saved for an offline start: the release repo it came
/// from and the manifest.
String encodeSavedUpdate({
  required String repo,
  required UpdateManifest manifest,
}) =>
    jsonEncode({'repo': repo, 'manifest': manifest.toJson()});

/// The saved manifest in [raw] when this build may still offer it: saved
/// from the same release repo, newer than the installed build, for this
/// server and tenant, and not the release refused as [refusedKey]. Null
/// for anything else, including unreadable data.
UpdateManifest? usableSavedUpdate(
  String? raw, {
  required String repo,
  required int currentVersionCode,
  String? expectedBaseUrl,
  String? expectedTenantId,
  String? refusedKey,
}) {
  if (raw == null || repo.isEmpty) return null;
  try {
    final saved = jsonDecode(raw) as Map<String, dynamic>;
    if (saved['repo'] != repo) return null;
    final manifest =
        UpdateManifest.fromJson(saved['manifest'] as Map<String, dynamic>);
    if (manifest.versionCode <= currentVersionCode) return null;
    if (manifestKey(manifest) == refusedKey) return null;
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
/// problem, or the transfer ended early. A missing file (404/403), a bad
/// checksum, a refusal or a full disk does not get better by trying again.
bool resumesByItself(UpdateFailure failure) => switch (failure) {
      NetworkFailure(:final statusCode, :final message) => switch (
            statusCode ?? downloadStatusIn(message)) {
          null => true,
          final code => code >= 500 || code == 408 || code == 429,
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
        "Couldn't confirm this update. Try again in a few minutes.",
      UpdateOutcome.upToDate ||
      UpdateOutcome.notFound =>
        'This update is no longer offered.',
      UpdateOutcome.unreachable =>
        "Couldn't reach the update server. Try again later.",
      UpdateOutcome.refused =>
        'The update offered now is not for this app. Tell the team that '
            'publishes updates.',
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
      UpdateOutcome.notFound => 'No update is offered now.',
      UpdateOutcome.unreachable ||
      UpdateOutcome.refused ||
      UpdateOutcome.skipped ||
      UpdateOutcome.recordsWaiting ||
      UpdateOutcome.permissionNeeded =>
        cardShown
            ? 'Version $version is available. Open Home to update.'
            : "Couldn't reach the update server. Try again later.",
      UpdateOutcome.done ||
      UpdateOutcome.newer ||
      UpdateOutcome.replaced ||
      UpdateOutcome.older =>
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
