import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class UpdateReleaseInfo {
  const UpdateReleaseInfo({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.downloadUrl,
    required this.assetName,
    required this.assetSize,
    required this.htmlUrl,
  });

  final String tagName;
  final String version;
  final String name;
  final String body;
  final String downloadUrl;
  final String assetName;
  final int assetSize;
  final String htmlUrl;
}

/// Pure GitHub Releases auto-updater (check -> download APK -> overwrite install).
class AppUpdater {
  static const repoOwner = 'Kiruen';
  static const repoName = 'vibe-hub';
  static const _channel = MethodChannel('vibe/updater');

  static const _kAutoCheck = 'updater_auto_check_v1';
  static const _kCheckIntervalMinutes = 'updater_check_interval_min_v1';
  static const _kLastCheckAt = 'updater_last_check_ms_v1';
  static const _kIgnoredVersion = 'updater_ignored_version_v1';
  static const int defaultCheckIntervalMinutes = 120;

  static String normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    final dash = s.indexOf('-');
    if (dash >= 0) s = s.substring(0, dash);
    return s.trim();
  }

  /// Returns > 0 if [a] > [b], < 0 if [a] < [b], 0 if equal.
  static int compareVersions(String a, String b) {
    final pa = normalizeVersion(a)
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final pb = normalizeVersion(b)
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (int i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  static Future<bool> isAutoCheckEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kAutoCheck) ?? true;
  }

  static Future<void> setAutoCheckEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoCheck, enabled);
  }

  static Future<int> getCheckIntervalMinutes() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getInt(_kCheckIntervalMinutes) ?? defaultCheckIntervalMinutes;
    return v.clamp(1, 10080);
  }

  static Future<void> setCheckIntervalMinutes(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kCheckIntervalMinutes, minutes.clamp(1, 10080));
  }

  static Future<void> ignoreVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kIgnoredVersion, normalizeVersion(version));
  }

  static Future<String> currentVersionLabel() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return '未知';
    }
  }

  /// Checks GitHub Releases API for a newer APK release.
  /// Returns `null` when up-to-date, ignored (unless [manual]), or no APK asset exists.
  static String _sanitizeVersionForFile(String version) {
    final cleaned = normalizeVersion(version).replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '');
    if (cleaned.isEmpty || cleaned.contains('..')) return 'unknown';
    return cleaned;
  }

  static Future<void> _pruneOldApks(Directory updatesDir, String keepPath) async {
    try {
      await for (final entity in updatesDir.list()) {
        if (entity is File && entity.path != keepPath && entity.path.endsWith('.apk')) {
          await entity.delete().catchError((_) => entity);
        }
      }
    } catch (_) {}
  }

  static Future<UpdateReleaseInfo?> checkForUpdate({bool manual = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!manual) {
      if (!(prefs.getBool(_kAutoCheck) ?? true)) return null;
      final lastMs = prefs.getInt(_kLastCheckAt) ?? 0;
      final intervalMin = (prefs.getInt(_kCheckIntervalMinutes) ?? defaultCheckIntervalMinutes).clamp(1, 10080);
      if (nowMs >= lastMs &&
          nowMs - lastMs < Duration(minutes: intervalMin).inMilliseconds) {
        return null;
      }
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final pkg = await PackageInfo.fromPlatform();
      final current = pkg.version;

      final uri = Uri.parse(
        'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
      );
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'VibeHub/$current');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        await resp.drain<void>().catchError((_) {});
        return null;
      }
      final raw = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 12));
      await prefs.setInt(_kLastCheckAt, nowMs);
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final data = Map<String, dynamic>.from(decoded);

      final tag = (data['tag_name'] ?? '').toString().trim();
      final latestVer = normalizeVersion(tag);
      if (latestVer.isEmpty || compareVersions(latestVer, current) <= 0) {
        return null;
      }

      if (!manual) {
        final ignored = prefs.getString(_kIgnoredVersion) ?? '';
        if (ignored.isNotEmpty && compareVersions(latestVer, ignored) == 0) {
          return null;
        }
      }

      final assets = data['assets'];
      if (assets is! List) return null;
      Map<String, dynamic>? apkAsset;
      Map<String, dynamic>? arm64Asset;
      for (final a in assets) {
        if (a is! Map) continue;
        final name = (a['name'] ?? '').toString().toLowerCase();
        if (!name.endsWith('.apk')) continue;
        final url = (a['browser_download_url'] ?? '').toString().trim();
        final parsed = Uri.tryParse(url);
        if (parsed == null || parsed.scheme != 'https') continue;
        final copy = Map<String, dynamic>.from(a);
        if (name.contains('arm64')) {
          arm64Asset ??= copy;
        }
        apkAsset ??= copy;
      }
      final chosen = arm64Asset ?? apkAsset;
      if (chosen == null) return null;

      return UpdateReleaseInfo(
        tagName: tag,
        version: latestVer,
        name: (data['name'] ?? tag).toString(),
        body: (data['body'] ?? '').toString().trim(),
        downloadUrl: (chosen['browser_download_url'] ?? '').toString(),
        assetName: (chosen['name'] ?? 'vibe-hub-update.apk').toString(),
        assetSize: (chosen['size'] is num && (chosen['size'] as num).isFinite)
            ? (chosen['size'] as num).toInt()
            : 0,
        htmlUrl: (data['html_url'] ??
                'https://github.com/$repoOwner/$repoName/releases/latest')
            .toString(),
      );
    } catch (e) {
      if (manual) rethrow;
      debugPrint('AppUpdater check skipped: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static final Map<String, Future<File>> _inFlightDownloads = {};

  static Future<File?> getCachedApk(UpdateReleaseInfo info) async {
    try {
      final cacheDir = await getTemporaryDirectory();
      final safeVer = _sanitizeVersionForFile(info.version);
      final target = File('${cacheDir.path}/updates/vibe-hub-$safeVer.apk');
      if (!await target.exists()) return null;
      final len = await target.length();
      if (len <= 0) return null;
      if (info.assetSize > 0 && len != info.assetSize) return null;
      return target;
    } catch (_) {
      return null;
    }
  }

  /// Downloads APK asset into app cache/updates/ and reports progress `[0.0, 1.0]`.
  /// Reuses an already-downloaded file when version and byte size match.
  static Future<File> downloadApk(
    UpdateReleaseInfo info, {
    required void Function(double progress, int received, int total) onProgress,
  }) async {
    final safeVer = _sanitizeVersionForFile(info.version);
    final existing = _inFlightDownloads[safeVer];
    if (existing != null) return existing;
    final future = _downloadApkInternal(info, safeVer, onProgress);
    _inFlightDownloads[safeVer] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightDownloads[safeVer], future)) {
        _inFlightDownloads.remove(safeVer);
      }
    }
  }

  static Future<File> _downloadApkInternal(
    UpdateReleaseInfo info,
    String safeVer,
    void Function(double progress, int received, int total) onProgress,
  ) async {
    final parsedUri = Uri.tryParse(info.downloadUrl);
    if (parsedUri == null || parsedUri.scheme != 'https') {
      throw const HttpException('下载地址无效（仅支持 HTTPS）');
    }
    final cached = await getCachedApk(info);
    if (cached != null) {
      final len = await cached.length();
      onProgress(1.0, len, len);
      return cached;
    }
    final cacheDir = await getTemporaryDirectory();
    final updatesDir = Directory('${cacheDir.path}/updates');
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    final target = File('${updatesDir.path}/vibe-hub-$safeVer.apk');
    final tmp = File('${target.path}.part');
    if (await tmp.exists()) await tmp.delete();

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(parsedUri);
      req.headers.set(HttpHeaders.userAgentHeader, 'VibeHub-Updater');
      req.followRedirects = true;
      req.maxRedirects = 6;
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        await resp.drain<void>().catchError((_) {});
        throw HttpException('下载失败 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength > 0 ? resp.contentLength : info.assetSize;
      int received = 0;
      final sink = tmp.openWrite();
      var closed = false;
      try {
        await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
          sink.add(chunk);
          received += chunk.length;
          final p = total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;
          onProgress(p, received, total);
        }
        await sink.flush();
        await sink.close();
        closed = true;
      } finally {
        if (!closed) {
          await sink.close().catchError((_) {});
        }
      }
      if (received <= 0 || (info.assetSize > 0 && received != info.assetSize)) {
        throw HttpException(
          '安装包大小校验失败（已下载 $received / 预期 ${info.assetSize} 字节）',
        );
      }
      if (await target.exists()) await target.delete();
      final saved = await tmp.rename(target.path);
      unawaited(_pruneOldApks(updatesDir, saved.path));
      return saved;
    } catch (_) {
      if (await tmp.exists()) {
        await tmp.delete().catchError((_) => tmp);
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  static Future<bool> canInstallPackages() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('openInstallPermissionSettings');
    } catch (_) {}
  }

  static Future<bool> installApk(String path) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('installApk', path) ?? false;
    } catch (_) {
      return false;
    }
  }
}
