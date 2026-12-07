// Self-hosted OTA App Updater (designed for private Tailscale / LAN / custom
// HTTPS JSON feeds — zero personal IPs or secrets hardcoded in public repo).
// Fetches `latest.json`, verifies versionCode + SHA-256, streams APK download
// with cancellation & progress reporting, and invokes Android's FileProvider
// package installer so all local solo saves, custom BGM, and settings survive.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const int kFallbackAppVersionCode = 3700;
const String kFallbackAppVersionName = '2.7.0';

class AppVersionInfo {
  final int versionCode;
  final String versionName;

  const AppVersionInfo({
    required this.versionCode,
    required this.versionName,
  });

  String get displayLabel => 'v$versionName';
}

class UpdateManifest {
  final int versionCode;
  final String versionName;
  final Uri apkUri;
  final String sha256;
  final int sizeBytes;
  final String publishedAt;
  final List<String> notes;

  const UpdateManifest({
    required this.versionCode,
    required this.versionName,
    required this.apkUri,
    required this.sha256,
    required this.sizeBytes,
    required this.publishedAt,
    required this.notes,
  });

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

  factory UpdateManifest.fromJson(
    Map<String, dynamic> json, {
    required Uri feedUri,
  }) {
    final codeRaw = json['versionCode'];
    final versionCode = codeRaw is num ? codeRaw.toInt() : 0;
    final versionName = (json['versionName'] as String? ?? '').trim();
    final apkRef = ((json['apkUrl'] as String?) ??
            (json['apkFile'] as String?) ??
            '')
        .trim();
    final sha256 = (json['sha256'] as String? ?? '').trim().toLowerCase();
    final sizeRaw = json['sizeBytes'];
    final sizeBytes = sizeRaw is num ? sizeRaw.toInt() : 0;
    final publishedAt = (json['publishedAt'] as String? ?? '').trim();
    final notesRaw = json['notes'];
    final notes = notesRaw is List
        ? notesRaw
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    if (versionCode <= 0) {
      throw const FormatException('更新清单缺少有效的 versionCode');
    }
    if (versionName.isEmpty) {
      throw const FormatException('更新清单缺少有效的 versionName');
    }
    if (apkRef.isEmpty) {
      throw const FormatException('更新清单缺少 APK 下载路径');
    }
    if (!_sha256Pattern.hasMatch(sha256)) {
      throw const FormatException('更新清单缺少有效的 64 位 SHA-256 校验值');
    }

    final resolved = feedUri.resolve(apkRef);
    if (resolved.scheme != 'http' && resolved.scheme != 'https') {
      throw const FormatException('仅支持 http/https 协议的 APK 下载地址');
    }

    return UpdateManifest(
      versionCode: versionCode,
      versionName: versionName,
      apkUri: resolved,
      sha256: sha256,
      sizeBytes: sizeBytes < 0 ? 0 : sizeBytes,
      publishedAt: publishedAt,
      notes: notes,
    );
  }
}

class UpdateCheckResult {
  final AppVersionInfo currentVersion;
  final UpdateManifest manifest;

  const UpdateCheckResult({
    required this.currentVersion,
    required this.manifest,
  });

  bool get hasUpdate => manifest.versionCode > currentVersion.versionCode;
}

class UpdateCancelToken {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }

  void _attach(void Function()? cb) {
    _onCancel = cb;
    if (_cancelled) {
      cb?.call();
    }
  }
}

class UpdateCancelledException implements Exception {
  const UpdateCancelledException();

  @override
  String toString() => '已取消下载';
}

class InstallPermissionRequiredException implements Exception {
  final String message;

  const InstallPermissionRequiredException([
    this.message = '请先在系统设置中开启“允许安装未知应用”权限',
  ]);

  @override
  String toString() => message;
}

abstract class AppUpdaterPlatform {
  Future<AppVersionInfo> getVersionInfo();
  Future<bool> canRequestPackageInstalls();
  Future<void> openInstallPermissionSettings();
  Future<void> installApk(String filePath, {required String sha256});
}

class MethodChannelAppUpdaterPlatform implements AppUpdaterPlatform {
  static const MethodChannel _channel =
      MethodChannel('com.leonjoe.splendor_pokemon/app_updater');

  const MethodChannelAppUpdaterPlatform();

  @override
  Future<AppVersionInfo> getVersionInfo() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getVersionInfo');
      if (raw != null) {
        final code = (raw['versionCode'] as num?)?.toInt();
        final name = (raw['versionName'] as String?)?.trim();
        if (code != null && code > 0 && name != null && name.isNotEmpty) {
          return AppVersionInfo(versionCode: code, versionName: name);
        }
      }
    } on MissingPluginException {
      // Non-Android / widget tests fall back to build metadata.
    } catch (_) {
      // Fall back gracefully.
    }
    return const AppVersionInfo(
      versionCode: kFallbackAppVersionCode,
      versionName: kFallbackAppVersionName,
    );
  }

  @override
  Future<bool> canRequestPackageInstalls() async {
    try {
      final allowed =
          await _channel.invokeMethod<bool>('canRequestPackageInstalls');
      return allowed ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> openInstallPermissionSettings() async {
    try {
      await _channel.invokeMethod<void>('openInstallPermissionSettings');
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> installApk(String filePath, {required String sha256}) async {
    try {
      await _channel.invokeMethod<void>('installApk', {
        'path': filePath,
        'sha256': sha256,
      });
    } on PlatformException catch (e) {
      if (e.code == 'INSTALL_PERMISSION_REQUIRED') {
        throw InstallPermissionRequiredException(
          e.message ?? '请先在系统设置中开启“允许安装未知应用”权限',
        );
      }
      throw Exception(e.message ?? '拉起系统安装器失败 (${e.code})');
    } on MissingPluginException {
      throw Exception('当前设备不支持 Android APK 自动安装');
    }
  }
}

class AppUpdater {
  static const int maxApkBytes = 300 * 1024 * 1024; // 300 MB safety ceiling

  final AppUpdaterPlatform platform;
  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _cacheDirProvider;

  AppUpdater({
    this.platform = const MethodChannelAppUpdaterPlatform(),
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? cacheDirProvider,
  })  : _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _cacheDirProvider = cacheDirProvider ?? getTemporaryDirectory;

  Future<AppVersionInfo> getCurrentVersion() => platform.getVersionInfo();

  Future<bool> canRequestPackageInstalls() =>
      platform.canRequestPackageInstalls();

  Future<void> openInstallPermissionSettings() =>
      platform.openInstallPermissionSettings();

  /// Fetches and validates `latest.json` from [feedUrl] and compares against
  /// the installed app's `versionCode`.
  Future<UpdateCheckResult> checkForUpdate(
    String feedUrl, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final trimmed = feedUrl.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('尚未配置升级源地址，请在「偏好设置」中填写 latest.json 链接');
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      throw const FormatException('升级源地址格式无效，请填写完整的 http:// 或 https:// 链接');
    }

    final current = await getCurrentVersion();
    final client = _httpClientFactory()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final res = await req.close().timeout(timeout);
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>().timeout(const Duration(seconds: 3));
        throw HttpException('更新服务器返回 HTTP ${res.statusCode}', uri: uri);
      }
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('更新清单不是有效的 JSON 对象');
      }
      final manifest = UpdateManifest.fromJson(decoded, feedUri: uri);
      return UpdateCheckResult(currentVersion: current, manifest: manifest);
    } finally {
      client.close(force: true);
    }
  }

  /// Streams the APK into `<cacheDir>/updates/` (matching Android FileProvider
  /// `cache-path`), pruning older APKs first and verifying size bounds.
  Future<File> downloadApk(
    UpdateManifest manifest, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    UpdateCancelToken? cancelToken,
    Duration connectTimeout = const Duration(seconds: 8),
    Duration chunkTimeout = const Duration(seconds: 20),
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw const UpdateCancelledException();
    }

    final cacheRoot = await _cacheDirProvider();
    final updatesDir = Directory('${cacheRoot.path}/updates');
    if (!updatesDir.existsSync()) {
      await updatesDir.create(recursive: true);
    }

    // Remove older APKs / leftover temp files so 100MB installers never pile up.
    for (final ent in updatesDir.listSync()) {
      if (ent is File) {
        try {
          await ent.delete();
        } catch (_) {}
      }
    }

    final finalFile =
        File('${updatesDir.path}/splendor_update_${manifest.versionCode}.apk');
    final tmpFile = File('${finalFile.path}.tmp');

    final client = _httpClientFactory()..connectionTimeout = connectTimeout;
    cancelToken?._attach(() => client.close(force: true));

    IOSink? sink;
    try {
      final req = await client.getUrl(manifest.apkUri).timeout(connectTimeout);
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>().timeout(const Duration(seconds: 3));
        throw HttpException(
          '下载安装包失败（HTTP ${res.statusCode}）',
          uri: manifest.apkUri,
        );
      }

      final totalBytes = res.contentLength > 0
          ? res.contentLength
          : manifest.sizeBytes;
      if (totalBytes > maxApkBytes) {
        throw Exception('安装包体积超出安全上限');
      }

      sink = tmpFile.openWrite();
      var received = 0;
      onProgress(0, totalBytes);

      await for (final chunk in res.timeout(chunkTimeout)) {
        if (cancelToken?.isCancelled ?? false) {
          throw const UpdateCancelledException();
        }
        received += chunk.length;
        if (received > maxApkBytes) {
          throw Exception('安装包体积超出安全上限');
        }
        sink.add(chunk);
        onProgress(received, totalBytes);
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (cancelToken?.isCancelled ?? false) {
        throw const UpdateCancelledException();
      }
      if (received <= 0) {
        throw Exception('下载的安装包为空');
      }

      await tmpFile.rename(finalFile.path);
      return finalFile;
    } catch (e) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (tmpFile.existsSync()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      if (cancelToken?.isCancelled ?? false) {
        throw const UpdateCancelledException();
      }
      rethrow;
    } finally {
      cancelToken?._attach(null);
      client.close(force: true);
    }
  }

  /// Verifies SHA-256 natively and launches Android's system package installer.
  Future<void> installDownloadedApk(
    File apkFile, {
    required String expectedSha256,
  }) =>
      platform.installApk(apkFile.path, sha256: expectedSha256);
}
