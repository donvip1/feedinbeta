import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_update_manifest.dart';

/// Default location of the update manifest, read at runtime. Override with
/// `--dart-define=FEEDIN_UPDATE_MANIFEST_URL=<url>` (e.g. to point a test
/// build at a branch manifest). The file itself lives in the repo at
/// `native/flutter/update-manifest.json` on `main`.
const String kDefaultUpdateManifestUrl =
    'https://raw.githubusercontent.com/donvip1/feedinbeta/main/'
    'native/flutter/update-manifest.json';

/// The installed app's version, read from its own package info — never
/// hardcoded. On Android, [versionCode] is the build number (`+N`).
typedef InstalledVersion = ({String versionName, int versionCode});

/// Fetches the manifest JSON from [url]. Injectable so tests can fake it.
typedef ManifestFetcher = Future<Map<String, dynamic>?> Function(String url);

/// Downloads [url] into [destination], reporting 0–1 progress.
/// Injectable so tests can fake it.
typedef ApkDownloader = Future<void> Function({
  required String url,
  required File destination,
  required void Function(double progress) onProgress,
});

/// Opens [path] with the OS installer. Returns true when the install
/// prompt was launched. Injectable so tests can fake it.
typedef ApkInstaller = Future<bool> Function(String path);

/// Tiny persistence for the update throttle + the pending APK path, so
/// "Later" doesn't nag on every launch and a blocked install can retry
/// without re-downloading.
abstract class AppUpdateStore {
  Future<DateTime?> lastChecked();
  Future<void> setLastChecked(DateTime value);
  Future<DateTime?> lastDismissed();
  Future<void> setLastDismissed(DateTime value);
  Future<String?> pendingApkPath();
  Future<void> setPendingApkPath(String? value);
}

/// SharedPreferences-backed [AppUpdateStore] used on device.
class SharedPreferencesAppUpdateStore implements AppUpdateStore {
  SharedPreferencesAppUpdateStore(this._prefs);

  static Future<SharedPreferencesAppUpdateStore> load() async =>
      SharedPreferencesAppUpdateStore(await SharedPreferences.getInstance());

  static const _lastCheckedKey = 'app-update-last-checked-ms';
  static const _lastDismissedKey = 'app-update-last-dismissed-ms';
  static const _pendingApkKey = 'app-update-pending-apk-path';

  final SharedPreferences _prefs;

  DateTime? _read(String key) {
    final ms = _prefs.getInt(key);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  @override
  Future<DateTime?> lastChecked() async => _read(_lastCheckedKey);

  @override
  Future<void> setLastChecked(DateTime value) async =>
      _prefs.setInt(_lastCheckedKey, value.millisecondsSinceEpoch);

  @override
  Future<DateTime?> lastDismissed() async => _read(_lastDismissedKey);

  @override
  Future<void> setLastDismissed(DateTime value) async =>
      _prefs.setInt(_lastDismissedKey, value.millisecondsSinceEpoch);

  @override
  Future<String?> pendingApkPath() async => _prefs.getString(_pendingApkKey);

  @override
  Future<void> setPendingApkPath(String? value) async {
    if (value == null) {
      await _prefs.remove(_pendingApkKey);
    } else {
      await _prefs.setString(_pendingApkKey, value);
    }
  }
}

/// Result of an update check.
sealed class AppUpdateCheck {
  const AppUpdateCheck();
}

/// A newer release is available.
class AppUpdateAvailable extends AppUpdateCheck {
  const AppUpdateAvailable(this.manifest, this.installed);
  final AppUpdateManifest manifest;
  final InstalledVersion installed;
}

/// Installed build is current (or the check was throttled / failed softly).
class AppUpdateNotAvailable extends AppUpdateCheck {
  const AppUpdateNotAvailable({this.installed, this.reason});
  final InstalledVersion? installed;

  /// Human-readable reason shown in Settings ("You're up to date",
  /// "Couldn't reach the update server", …). Null when the check was
  /// skipped by the once-a-day throttle.
  final String? reason;
}

/// In-app update service: manifest check, APK download with progress, and
/// the Android install prompt. Network failures fail soft (no pop-up, no
/// crash) — the next launch re-checks.
class AppUpdateService {
  AppUpdateService({
    this.manifestUrl = kDefaultUpdateManifestUrl,
    ManifestFetcher? manifestFetcher,
    Future<InstalledVersion> Function()? installedVersion,
    AppUpdateStore? store,
    ApkDownloader? downloader,
    ApkInstaller? installer,
  }) : _manifestFetcher = manifestFetcher ?? _fetchManifest,
       _installedVersion = installedVersion ?? _readInstalledVersion,
       _store = store,
       _downloader = downloader ?? _downloadApk,
       _installer = installer ?? _installApk;

  /// The one clearly-named constant for where the manifest is read from.
  static const String defaultManifestUrl = kDefaultUpdateManifestUrl;

  final String manifestUrl;
  final ManifestFetcher _manifestFetcher;
  final Future<InstalledVersion> Function() _installedVersion;
  final AppUpdateStore? _store;
  final ApkDownloader _downloader;
  final ApkInstaller _installer;

  Future<AppUpdateStore> _storeOrLoad() async =>
      _store ?? SharedPreferencesAppUpdateStore.load();

  /// Pure throttle rule, unit-tested: re-check at most once a day, and
  /// never nag again within a day of the user tapping "Later". A forced
  /// check (Settings → Check for updates) always runs.
  static bool shouldCheck({
    required DateTime? lastChecked,
    required DateTime? lastDismissed,
    required DateTime now,
    required bool force,
  }) {
    if (force) return true;
    if (lastDismissed != null &&
        now.difference(lastDismissed) < const Duration(days: 1)) {
      return false;
    }
    if (lastChecked != null &&
        now.difference(lastChecked) < const Duration(days: 1)) {
      return false;
    }
    return true;
  }

  /// Reads the installed version (package_info_plus) for display / tests.
  Future<InstalledVersion> currentVersion() => _installedVersion();

  /// Checks the manifest. Returns [AppUpdateAvailable] only when the
  /// manifest versionCode is newer than the installed one.
  Future<AppUpdateCheck> checkForUpdate({bool force = false}) async {
    final store = await _storeOrLoad();
    final now = DateTime.now();
    if (!shouldCheck(
      lastChecked: await store.lastChecked(),
      lastDismissed: await store.lastDismissed(),
      now: now,
      force: force,
    )) {
      return const AppUpdateNotAvailable();
    }
    try {
      final installed = await _installedVersion();
      final json = await _manifestFetcher(manifestUrl);
      if (json == null) {
        return AppUpdateNotAvailable(
          installed: installed,
          reason: "Couldn't reach the update server. Try again later.",
        );
      }
      // Only record a successful check once the manifest was actually
      // fetched: an offline / missing-manifest failure must NOT consume
      // the once-a-day slot, so the next launch retries instead of
      // staying silent for a day with no update offered.
      await store.setLastChecked(now);
      final manifest = AppUpdateManifest.fromJson(json);
      if (manifest.apkUrl.isEmpty || !manifest.isNewerThan(installed.versionCode)) {
        return AppUpdateNotAvailable(
          installed: installed,
          reason: "You're on the latest version (${installed.versionName}).",
        );
      }
      return AppUpdateAvailable(manifest, installed);
    } catch (_) {
      return const AppUpdateNotAvailable(
        reason: "Couldn't reach the update server. Try again later.",
      );
    }
  }

  /// Records a "Later" dismissal so the pop-up stays quiet for a day.
  Future<void> recordDismissed() async {
    final store = await _storeOrLoad();
    await store.setLastDismissed(DateTime.now());
  }

  /// Downloads the release APK to a temp file, reporting 0–1 progress.
  /// Reuses a previously downloaded file for the same version when it is
  /// still on disk, so a retry after a blocked install doesn't re-download.
  Future<File> downloadApk(
    AppUpdateManifest manifest, {
    required void Function(double progress) onProgress,
  }) async {
    final store = await _storeOrLoad();
    final pending = await store.pendingApkPath();
    if (pending != null) {
      final existing = File(pending);
      if (await existing.exists() &&
          pending.endsWith('feedin-${manifest.latestVersionName}.apk')) {
        onProgress(1);
        return existing;
      }
    }
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/feedin-${manifest.latestVersionName}.apk',
    );
    await _downloader(
      url: manifest.apkUrl,
      destination: file,
      onProgress: onProgress,
    );
    await store.setPendingApkPath(file.path);
    return file;
  }

  /// Opens the Android install prompt for the downloaded APK. Returns true
  /// when the prompt launched. False means Android blocked it — typically
  /// the one-time "install unknown apps" permission, which the user grants
  /// in Settings → Apps → feedIn → Install unknown apps, then retries.
  Future<bool> installApk(File apk) => _installer(apk.path);

  /// Clears the remembered APK path (call after a successful install, or
  /// when the user dismisses after downloading).
  Future<void> clearPendingApk() async {
    final store = await _storeOrLoad();
    await store.setPendingApkPath(null);
  }

  static Future<InstalledVersion> _readInstalledVersion() async {
    final info = await PackageInfo.fromPlatform();
    return (
      versionName: info.version,
      versionCode: int.tryParse(info.buildNumber) ?? 0,
    );
  }

  static Future<Map<String, dynamic>?> _fetchManifest(String url) async {
    final client = HttpClient();
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 20));
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) return null;
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } finally {
      client.close();
    }
  }

  static Future<void> _downloadApk({
    required String url,
    required File destination,
    required void Function(double progress) onProgress,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Download failed (HTTP ${response.statusCode})',
          uri: Uri.parse(url),
        );
      }
      final total = response.contentLength;
      var received = 0;
      final sink = destination.openWrite();
      await for (final chunk in response) {
        received += chunk.length;
        sink.add(chunk);
        if (total > 0) onProgress(received / total);
      }
      await sink.close();
      onProgress(1);
    } finally {
      client.close();
    }
  }

  static Future<bool> _installApk(String path) async {
    // open_filex fires the ACTION_VIEW install intent for the APK via
    // its FileProvider. On Android 8+ the system shows the one-time
    // "allow install unknown apps for feedIn" prompt itself when needed.
    // (open_file_plus was dropped: its 3.4.1+1 Android code still uses the
    // removed v1 plugin Registrar API and fails the release build.)
    final result = await OpenFilex.open(
      path,
      type: 'application/vnd.android.package-archive',
    );
    return result.type == ResultType.done;
  }
}
