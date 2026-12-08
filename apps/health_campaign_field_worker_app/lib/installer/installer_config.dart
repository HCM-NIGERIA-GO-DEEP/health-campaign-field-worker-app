import '../utils/environment_config.dart';

/// GitHub `owner/repo` this build updates from: `UPDATE_RELEASE_REPO` in
/// .env. Empty when the key is missing or not of that form, which turns
/// in-app updates off.
String get githubReleaseHost =>
    releaseRepoFrom(envConfig.variables.updateReleaseRepo);

final _ownerRepo = RegExp(r'^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$');

/// [value] trimmed when it is a GitHub `owner/repo`, else ''.
String releaseRepoFrom(String value) {
  final repo = value.trim();
  if (!_ownerRepo.hasMatch(repo)) return '';
  // '.' and '..' would point the URL at another GitHub path.
  final name = repo.split('/').last;
  return name == '.' || name == '..' ? '' : repo;
}

/// Optional bearer token, only needed for a private repo's releases.
const String githubToken = '';

bool get isGithubReleaseHostConfigured => githubReleaseHost.isNotEmpty;

/// Stable URL that always resolves to the manifest asset on the most
/// recent non-draft, non-prerelease GitHub Release.
Uri get githubManifestUrl => Uri.parse(
    'https://github.com/$githubReleaseHost/releases/latest/download/manifest.json');

/// Lists every release (not just the latest) via the GitHub REST API —
/// used by the "All releases" screen. No auth needed for a public repo.
Uri get githubReleasesApiUrl =>
    Uri.parse('https://api.github.com/repos/$githubReleaseHost/releases');
