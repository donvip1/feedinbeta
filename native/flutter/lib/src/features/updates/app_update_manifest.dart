/// In-app update: the version manifest the app checks on launch.
///
/// The manifest lives in the repo at `native/flutter/update-manifest.json`
/// and is read from its raw GitHub URL (see
/// [AppUpdateService.defaultManifestUrl]). Every release must BOTH raise
/// `version` in `pubspec.yaml` (e.g. `1.0.1+2` — the `+N` part is the
/// Android versionCode) AND raise `latestVersionCode` here to the same N,
/// or the check will never fire: the client only offers an update when
/// `latestVersionCode > installed versionCode`.
///
/// Hosting: the APK is downloaded from a public GitHub Release asset
/// ([apkUrl]), NOT from a GitHub Actions artifact — artifacts expire after
/// 30 days and need a GitHub sign-in, so they can never be an in-app
/// download source. A release must actually be published (with the APK
/// attached under the exact tag/asset name in the URL) before any user can
/// download from it; until then the manifest points at a URL pattern with
/// no file behind it yet.
///
/// RELEASE STEPS — after each batch APK build, before users can update:
///   1. Bump `version:` in `pubspec.yaml` (e.g. `1.0.1+2` — the `+N`
///      part is the Android versionCode; it must be higher than the last).
///   2. Build the release APK from that version.
///   3. Publish a GitHub Release tagged the new version (e.g. `v1.0.1`)
///      with the APK attached under the EXACT asset name this manifest
///      names (e.g. `feedin-v1.0.1.apk`).
///   4. Update `native/flutter/update-manifest.json` to match: set
///      `latestVersionCode` to the new N, `latestVersionName` to the new
///      version, `apkUrl` to the new release asset URL, and `changelog`
///      to the what's-new lines. Until all four steps are done, no
///      update pop-up can fire — the check only offers an update when
///      `latestVersionCode > installed versionCode`, and the download
///      only works when the release asset really exists.
library;

/// One release entry from the update manifest.
class AppUpdateManifest {
  const AppUpdateManifest({
    required this.latestVersionCode,
    required this.latestVersionName,
    required this.apkUrl,
    required this.changelog,
  });

  factory AppUpdateManifest.fromJson(Map<String, dynamic> json) {
    final rawChangelog = json['changelog'];
    final changelog = rawChangelog is List
        ? rawChangelog.map((entry) => entry.toString()).toList()
        : <String>[];
    return AppUpdateManifest(
      latestVersionCode: _asInt(json['latestVersionCode']),
      latestVersionName: (json['latestVersionName'] ?? '').toString(),
      apkUrl: (json['apkUrl'] ?? '').toString(),
      changelog: changelog,
    );
  }

  /// The Android versionCode of the newest release (`+N` in pubspec).
  final int latestVersionCode;

  /// Human-readable version name, e.g. `1.0.1`.
  final String latestVersionName;

  /// Direct download URL of the release APK (GitHub Release asset).
  final String apkUrl;

  /// Short what's-new lines shown in the update pop-up.
  final List<String> changelog;

  /// True when this release is newer than the installed build.
  bool isNewerThan(int installedVersionCode) =>
      latestVersionCode > installedVersionCode;

  static int _asInt(Object? value) {
    if (value is int) return value;
    return int.tryParse(value.toString()) ?? 0;
  }
}
