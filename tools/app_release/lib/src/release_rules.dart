import 'settings.dart';

/// The run stops here: exit code 1. [text] is written in this tool, for the person who publishes. It ends with what to do.
class Stop implements Exception {
  const Stop(this.text);
  final String text;

  @override
  String toString() => text;
}

/// What the APK says about itself.
class ApkFacts {
  const ApkFacts({
    required this.packageName,
    required this.version,
    required this.versionCode,
    required this.certSha256,
    required this.baseUrl,
    required this.tenantId,
    required this.mdmsPath,
    required this.sha256,
    required this.size,
  });

  /// [lines] is the output of `tools/release/read_apk.sh`: `KEY=value`, and a value can have more `=`.
  factory ApkFacts.parse(String lines) {
    const what = 'Run tools/release/read_apk.sh with this APK and look at its lines.';
    final values = <String, List<String>>{};
    for (final line in lines.split('\n')) {
      final i = line.indexOf('=');
      if (i < 0) continue;
      final end = line.endsWith('\r') ? line.length - 1 : line.length;
      (values[line.substring(0, i)] ??= []).add(line.substring(i + 1, end));
    }
    String take(String key, String pattern) {
      final found = values[key] ?? const [];
      if (found.length > 1) throw Stop('The APK reader gave $key twice. $what');
      if (found.isEmpty || !RegExp('^(?:$pattern)\$').hasMatch(found.single)) {
        throw Stop('The APK reader gave no usable $key. $what');
      }
      return found.single;
    }

    final path = take('MDMS_API_PATH', '[A-Za-z0-9_./-]*');
    final facts = ApkFacts(
      packageName: take('PACKAGE', '[A-Za-z0-9_.]+'),
      version: take('VERSION', '[0-9A-Za-z.-]+'),
      versionCode: int.parse(take('VERSION_CODE', '[1-9][0-9]{0,9}')),
      certSha256: take('CERT_SHA256', '[0-9a-f]{64}'),
      baseUrl: take('BASE_URL', '.+'),
      tenantId: take('TENANT_ID', '[A-Za-z0-9_.-]+'),
      mdmsPath: path.isEmpty ? Settings.defaultPhoneRecordPath : path, // as in the app
      sha256: take('SHA256', '[0-9a-f]{64}'),
      size: int.parse(take('SIZE', '[1-9][0-9]{0,11}')),
    );
    // The password goes to this address.
    if (!isServerAddress(facts.baseUrl)) {
      throw const Stop(
          'BASE_URL in the APK is not an https address. Correct it in the .env of the app and build again.');
    }
    return facts;
  }

  final String packageName, version, certSha256, baseUrl, tenantId, mdmsPath, sha256;
  final int versionCode, size;
}

/// As the phone compares a server or a tenant.
String _normalized(String text) => text.trim().replaceFirst(RegExp(r'/+$'), '').toLowerCase();

/// Text from the record can come from anybody who may change it. In a terminal, control characters could hide a line of
/// the summary or add one.
String plain(Object? text) => '$text'.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ');

int? _larger(int? a, int? b) => a == null || (b != null && b > a) ? b : a;

/// The data of a release record, as strict as a phone: `115.0` and `"115"` are no version code.
class ReleaseRecord {
  const ReleaseRecord(this.data);
  final Map<String, dynamic> data;

  /// Null: not there, blank, or no text.
  String? text(String key) => switch (data[key]) { final String s when s.trim().isNotEmpty => s, _ => null };

  /// Null: not there, or no whole number above 0.
  int? number(String key) => switch (data[key]) { final int n when n > 0 => n, _ => null };

  /// 0 after a retire.
  int? get versionCode => switch (data['versionCode']) { final int n when n >= 0 => n, _ => null };
  int? get highest => number('highestVersionCode');
  int? get requiredBelow => number('requiredBelowVersionCode');
  bool get lockHome => data['lockHome'] == true;
  bool get isRetired => versionCode == 0;

  /// The fields that make the whole record unreadable for a phone: it then ignores the record, and with it an unlock and
  /// a retire. Exactly what `UpdateManifest.fromJson` refuses; a test compares the two.
  List<String> get unparsableForPhones => [
        if (data['version'] is! String) 'version',
        if (data['versionCode'] is! int) 'versionCode',
        if (switch (data['downloadUrl']) { final String s => Uri.tryParse(s) == null, _ => true }) 'downloadUrl',
        if (switch (data['sha256']) { final String s => !RegExp(r'^[A-Za-z0-9-]+$').hasMatch(s), _ => true }) 'sha256',
      ];

  /// The fields with which a phone cannot install the release, also when it can read the record. [_phoneOnly] is here
  /// because phones obey it, this tool never writes it, and any other value than that of the APK stops the update.
  List<String> get unreadableForPhones => [
        for (final key in const ['packageName', 'version', 'downloadUrl', 'baseUrl', 'tenantId'])
          if (text(key) == null || (key == 'downloadUrl' && Uri.tryParse(text(key)!) == null)) key,
        if (!_isChecksum('sha256')) 'sha256',
        if (data[_phoneOnly] != null && !_isKeyOfApk(data[_phoneOnly])) _phoneOnly,
        if (versionCode == null) 'versionCode',
      ];

  /// These, and the two fields that only this tool needs.
  List<String> get unreadableForPublish => [
        ...unreadableForPhones,
        if (!_isChecksum('publishedCertSha256')) 'publishedCertSha256',
        if (highest == null || highest! < (versionCode ?? 0)) 'highestVersionCode',
      ];

  /// Phones compare without colons, spaces and capitals.
  bool _isKeyOfApk(Object? key) =>
      key is String && key.replaceAll(RegExp(r'[:\s]'), '').toLowerCase() == text('publishedCertSha256')?.toLowerCase();

  bool _isChecksum(String key) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(text(key) ?? '');

  bool belongsTo({required String baseUrl, required String tenantId, required String packageName}) =>
      _normalized(text('baseUrl') ?? '') == _normalized(baseUrl) &&
      _normalized(text('tenantId') ?? '') == _normalized(tenantId) &&
      text('packageName') == packageName;
}

/// What the live record means for a new APK.
class Comparison {
  const Comparison({this.live, this.carry, required this.sameApk, this.repaired = const []});

  /// [live] is for the summary. The values of [carry] may go into the next record: null without a record, and when the
  /// live one is of another server, tenant or package.
  final ReleaseRecord? live, carry;

  /// The live APK, or the last one before a retire.
  final bool sameApk;

  /// The fields for which `REPAIR=yes` was needed.
  final List<String> repaired;
}

/// Stops when [apk] may not follow [live].
Comparison compareWithLive(ApkFacts apk, ReleaseRecord? live, {bool firstRelease = false, bool repair = false}) {
  if (live == null) {
    if (firstRelease) return const Comparison(sameApk: false);
    throw Stop('There is no release record for ${apk.packageName} on this server. '
        'If this is its first release, run again with FIRST_RELEASE=yes.');
  }
  final broken = live.unreadableForPublish;
  bool differs(String key, String ofApk, [String Function(String) form = _normalized]) =>
      !broken.contains(key) && form(live.text(key)!) != form(ofApk);
  final otherKey = differs('publishedCertSha256', apk.certSha256);
  final foreign = [
    if (differs('packageName', apk.packageName, (text) => text)) 'packageName',
    if (differs('baseUrl', apk.baseUrl)) 'baseUrl',
    if (differs('tenantId', apk.tenantId)) 'tenantId',
  ];
  if (foreign.isEmpty && otherKey) {
    throw const Stop('The live release is signed with another key, so phones could not install this APK over it. '
        'REPAIR does not help here. Build with the key of the live release. '
        'If somebody changed publishedCertSha256 by mistake, correct it in MDMS and run again.');
  }
  final other = [...foreign, if (otherKey) 'publishedCertSha256'];
  if (!repair && (broken.isNotEmpty || other.isNotEmpty)) {
    throw Stop([
      if (broken.isNotEmpty) 'The live record is broken: ${broken.join(', ')}.',
      if (other.isNotEmpty) 'The live record is of another app, server, tenant or signing key: ${other.join(', ')}.',
      'If somebody changed it by mistake, run again with REPAIR=yes.',
    ].join(' '));
  }
  // The numbers of a foreign record say nothing about our releases.
  if (foreign.isNotEmpty) return Comparison(live: live, sameApk: false, repaired: [...broken, ...other]);

  final highest = _larger(live.highest, live.versionCode);
  final isHighest = apk.versionCode == highest;
  final sameApk = isHighest && live.text('sha256')?.toLowerCase() == apk.sha256;
  // Without the live checksum nobody can say whether it is the same APK, and it must be possible to publish that again.
  final perhapsSame = isHighest && broken.contains('sha256');
  if (highest != null && apk.versionCode <= highest && !sameApk && !perhapsSame) {
    throw Stop('versionCode ${apk.versionCode} is not above $highest, the highest that was published here. '
        'Raise the version and build again.');
  }
  return Comparison(live: live, carry: live, sameApk: sameApk, repaired: broken);
}

enum RequiredAnswer { yes, no, clear }

RequiredAnswer requiredAnswer(String text) => switch (text) {
      'y' || 'Y' || 'yes' => RequiredAnswer.yes,
      '' || 'n' || 'N' || 'no' => RequiredAnswer.no,
      'clear' => RequiredAnswer.clear,
      _ => throw Stop("REQUIRED must be yes, no or clear, not '$text'."),
    };

bool lockAnswer(String text) => switch (text) {
      'y' || 'Y' || 'yes' => true,
      '' || 'n' || 'N' || 'no' => false,
      _ => throw Stop("LOCK_HOME must be yes or no, not '$text'."),
    };

/// Minutes between two background checks of a phone.
int checkInterval(String text) {
  final minutes = RegExp(r'^[0-9]{2,3}$').hasMatch(text) ? int.parse(text) : 0;
  if (minutes >= 10 && minutes <= 120) return minutes;
  throw const Stop('CHECK_INTERVAL must be a whole number from 10 to 120, in minutes.');
}

/// Builds below this number must update. Null: not required. "No" keeps an earlier requirement.
int? requiredBelowFor(RequiredAnswer answer, {required int versionCode, required ReleaseRecord? carry}) {
  const key = 'requiredBelowVersionCode';
  if (answer == RequiredAnswer.yes) return versionCode;
  if (answer == RequiredAnswer.clear || carry == null || !carry.data.containsKey(key)) return null;
  final below = carry.requiredBelow;
  if (below != null && below <= versionCode) return below;
  // Phones read it as "not set", and with a later release it could get another meaning.
  throw Stop(
      "The live release requires builds below '${plain(carry.data[key])}', which is not a build number up to this "
      "release's ($versionCode). Run again with REQUIRED=yes or REQUIRED=clear.");
}

/// The fields that this tool knows. `mandatory` was for builds that read GitHub, and is never written.
const _known = {
  'packageName', 'version', 'versionCode', 'highestVersionCode', 'downloadUrl', 'sha256', 'size', 'baseUrl', //
  'tenantId', 'publishedCertSha256', 'releaseNotes', 'requiredBelowVersionCode', 'lockHome', 'checkIntervalMinutes',
  'mandatory', _phoneOnly,
};

/// Phones compare it with the key of the APK that they downloaded. A wrong one would stop each update.
const _phoneOnly = 'signingCertSha256';

/// [checkInterval] null: the live one stays. [releaseNotes] null: the same APK keeps the live ones; blank: none.
Map<String, dynamic> recordForPublish({
  required ApkFacts apk,
  required Comparison live,
  required String downloadUrl,
  required int? requiredBelow,
  required bool lockHome,
  required String? releaseNotes,
  int? checkInterval,
}) {
  if (lockHome && requiredBelow == null) {
    throw const Stop('A release can lock Home only when it is required. '
        'Run again with REQUIRED=yes, or without LOCK_HOME.');
  }
  final carry = live.carry;
  final interval = checkInterval ?? carry?.data['checkIntervalMinutes'];
  final notes = releaseNotes ?? (live.sameApk ? carry?.text('releaseNotes') : null);
  return {
    for (final MapEntry(:key, :value) in (carry?.data ?? const <String, dynamic>{}).entries)
      if (!_known.contains(key) && value != null) key: value,
    'packageName': apk.packageName,
    'version': apk.version,
    'versionCode': apk.versionCode,
    'highestVersionCode': _larger(carry?.highest, apk.versionCode),
    'downloadUrl': downloadUrl,
    'sha256': apk.sha256,
    'size': apk.size,
    'baseUrl': apk.baseUrl,
    'tenantId': apk.tenantId,
    'publishedCertSha256': apk.certSha256,
    if (notes != null && notes.trim().isNotEmpty) 'releaseNotes': notes,
    if (requiredBelow != null) 'requiredBelowVersionCode': requiredBelow,
    if (lockHome) 'lockHome': true,
    if (interval is int) 'checkIntervalMinutes': interval,
  };
}

Map<String, dynamic> recordForUnlock(ReleaseRecord live) => {...live.data}
  ..remove('lockHome')
  ..remove(_phoneOnly);

/// Keeps the highest number: the 0 takes the place of the only other one.
Map<String, dynamic> recordForRetire(ReleaseRecord live) => {
      ...live.data,
      'version': 'retired',
      'versionCode': 0,
      if (_larger(live.highest, live.number('versionCode')) case final int highest) 'highestVersionCode': highest,
    }
      ..remove('lockHome')
      ..remove(_phoneOnly);

/// The names of the fields that differ. Empty: exactly the same for a phone.
List<String> differences(Map<String, dynamic> a, Map<String, dynamic> b) => [
      for (final key in {...a.keys, ...b.keys})
        if (!sameJson(a[key], b[key])) key
    ]..sort();

/// The order of keys does not count, and null is the same as "not there".
bool sameJson(Object? a, Object? b) => switch ((a, b)) {
      (final Map x, final Map y) => {...x.keys, ...y.keys}.every((key) => sameJson(x[key], y[key])),
      (final List x, final List y) =>
        x.length == y.length && Iterable<int>.generate(x.length).every((i) => sameJson(x[i], y[i])),
      // 115 == 115.0 in Dart, but a phone cannot read 115.0 as a version code.
      (final num x, final num y) => (x is int) == (y is int) && x == y,
      _ => a == b,
    };

String releaseName(ReleaseRecord r) => r.isRetired
    ? 'retired (highest published: ${r.highest ?? 'not known'})'
    : '${plain(r.text('version') ?? '?')} (${r.versionCode ?? '?'})';

/// A new library or picture can make the download much bigger. Empty: less than 1 %, or nothing to compare with.
String sizeChange(int size, ReleaseRecord? live) {
  final old = live == null || live.isRetired ? null : live.number('size');
  final percent = old == null ? 0 : (size - old) * 100 ~/ old;
  return percent == 0 ? '' : ', ${percent.abs()}% ${percent > 0 ? 'bigger' : 'smaller'} than the live one';
}

/// What the person reads before the change. [file] is the APK, only for `publish`.
String summary({
  required String mode,
  required String serverName,
  required String tenantId,
  required ReleaseRecord next,
  ReleaseRecord? live,
  bool liveIsActive = true,
  List<String> repaired = const [],
  String? file,
  String? recordPath,
  String? uploadServer,
}) {
  final oldBelow = live?.data['requiredBelowVersionCode'];
  final interval = next.data['checkIntervalMinutes'];
  return [
    'Mode         $mode',
    'Server       $serverName',
    'Tenant       $tenantId',
    'Package      ${next.text('packageName')}',
    'Live now     ${live == null ? 'none' : '${releaseName(live)}${liveIsActive ? '' : ', switched off by hand'}'}',
    'After this   ${releaseName(next)}',
    if (next.requiredBelow != null)
      'Required     for builds below ${next.requiredBelow}'
    else
      'Required     no${oldBelow == null ? '' : ' (requirement below ${plain(oldBelow)} removed)'}',
    if (next.lockHome)
      'Lock Home    yes (builds below ${next.requiredBelow} cannot start work from Home until they update)'
    else
      "Lock Home    no${live?.lockHome == true ? " (the live release's lock is removed)" : ''}",
    if (file != null) ...[
      'APK          $file',
      if (uploadServer != null) 'Upload to    $uploadServer (it also gets the login)',
      if (recordPath != null) 'Phones read  $recordPath, the path in this APK',
      'Signing key  ${plain(next.text('publishedCertSha256'))}',
      'Checks       every ${interval == null ? '10 minutes, the default' : '${plain(interval)} minutes'}',
      'Notes        ${next.text('releaseNotes')?.split('\n').map(plain).join('\n             ') ?? 'none'}',
    ],
    if (repaired.isNotEmpty) 'Repairs      ${repaired.map(plain).join(', ')}',
  ].join('\n');
}
