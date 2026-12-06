// In-app one-tap OTA update dialog: checks latest.json over private Tailscale/
// LAN/custom HTTP(S), streams APK with live MB progress & cancellation, guides
// first-time Android "Install Unknown Apps" toggle, and verifies SHA-256 before
// invoking Android's native FileProvider package installer.
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../state/app_updater.dart';
import '../theme.dart';

Future<void> showAppUpdateDialog({
  required BuildContext context,
  required AppUpdater updater,
  required String feedUrl,
  UpdateCheckResult? initialResult,
  VoidCallback? onOpenSettings,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _AppUpdateDialog(
      updater: updater,
      feedUrl: feedUrl,
      initialResult: initialResult,
      onOpenSettings: onOpenSettings,
    ),
  );
}

enum _UpdateStage {
  checking,
  upToDate,
  available,
  needPermission,
  downloading,
  verifying,
  error,
}

class _AppUpdateDialog extends StatefulWidget {
  final AppUpdater updater;
  final String feedUrl;
  final UpdateCheckResult? initialResult;
  final VoidCallback? onOpenSettings;

  const _AppUpdateDialog({
    required this.updater,
    required this.feedUrl,
    this.initialResult,
    this.onOpenSettings,
  });

  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog>
    with WidgetsBindingObserver {
  _UpdateStage _stage = _UpdateStage.checking;
  UpdateCheckResult? _result;
  String? _errorMsg;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  File? _downloadedFile;
  UpdateCancelToken? _cancelToken;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initialResult != null) {
      _result = widget.initialResult;
      _stage = widget.initialResult!.hasUpdate
          ? _UpdateStage.available
          : _UpdateStage.upToDate;
    } else {
      unawaited(_runCheck());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelToken?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _stage == _UpdateStage.needPermission) {
      unawaited(_recheckPermissionAfterResume());
    }
  }

  Future<void> _recheckPermissionAfterResume() async {
    final allowed = await widget.updater.canRequestPackageInstalls();
    if (!mounted || !allowed) return;
    if (_downloadedFile != null && _downloadedFile!.existsSync()) {
      await _launchInstall(_downloadedFile!);
    } else {
      setState(() => _stage = _UpdateStage.available);
    }
  }

  Future<void> _runCheck() async {
    setState(() {
      _stage = _UpdateStage.checking;
      _errorMsg = null;
    });
    try {
      final res = await widget.updater.checkForUpdate(widget.feedUrl);
      if (!mounted) return;
      setState(() {
        _result = res;
        _stage = res.hasUpdate ? _UpdateStage.available : _UpdateStage.upToDate;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _UpdateStage.error;
        _errorMsg = _friendlyError(e);
      });
    }
  }

  Future<void> _startDownloadAndInstall() async {
    final manifest = _result?.manifest;
    if (manifest == null) return;

    // Check unknown-app install permission up front so the user knows immediately.
    final allowed = await widget.updater.canRequestPackageInstalls();
    if (!mounted) return;
    if (!allowed) {
      setState(() => _stage = _UpdateStage.needPermission);
      return;
    }

    // Reuse already-downloaded APK if user just came back from permission settings.
    if (_downloadedFile != null && _downloadedFile!.existsSync()) {
      await _launchInstall(_downloadedFile!);
      return;
    }

    final token = UpdateCancelToken();
    _cancelToken = token;
    setState(() {
      _stage = _UpdateStage.downloading;
      _receivedBytes = 0;
      _totalBytes = manifest.sizeBytes;
      _errorMsg = null;
    });

    try {
      var lastTick = 0;
      final file = await widget.updater.downloadApk(
        manifest,
        cancelToken: token,
        onProgress: (rx, total) {
          final now = DateTime.now().millisecondsSinceEpoch;
          if (!mounted) return;
          if (rx == 0 || rx >= total || now - lastTick >= 80) {
            lastTick = now;
            setState(() {
              _receivedBytes = rx;
              _totalBytes = total;
            });
          }
        },
      );
      if (!mounted) return;
      _downloadedFile = file;
      await _launchInstall(file);
    } on UpdateCancelledException {
      if (!mounted) return;
      setState(() {
        _stage = _UpdateStage.available;
        _receivedBytes = 0;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _UpdateStage.error;
        _errorMsg = _friendlyError(e);
      });
    } finally {
      if (identical(_cancelToken, token)) {
        _cancelToken = null;
      }
    }
  }

  Future<void> _launchInstall(File file) async {
    final manifest = _result?.manifest;
    if (manifest == null) return;
    setState(() => _stage = _UpdateStage.verifying);
    try {
      await widget.updater.installDownloadedApk(
        file,
        expectedSha256: manifest.sha256,
      );
      if (!mounted) return;
      setState(() => _stage = _UpdateStage.available);
    } on InstallPermissionRequiredException {
      if (!mounted) return;
      setState(() => _stage = _UpdateStage.needPermission);
    } catch (e) {
      if (!mounted) return;
      _downloadedFile = null;
      setState(() {
        _stage = _UpdateStage.error;
        _errorMsg = _friendlyError(e);
      });
    }
  }

  String _friendlyError(Object e) {
    if (e is FormatException) return e.message;
    if (e is SocketException) {
      return '无法连接到更新源，请确认本机已开启 Tailscale 并可访问更新服务器';
    }
    if (e is TimeoutException) {
      return '连接更新源超时，请确认 Tailscale 已连上后重试';
    }
    return e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
  }

  static String _formatMb(int bytes) {
    if (bytes <= 0) return '0.0 MB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final manifest = result?.manifest;
    final progress = (_totalBytes > 0)
        ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0)
        : null;

    return AlertDialog(
      backgroundColor: AppPalette.bgMid,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: const BorderSide(color: AppPalette.cyanEvo, width: 1.5),
      ),
      title: Row(
        children: [
          const Icon(
            Icons.system_update_rounded,
            color: AppPalette.cyanEvo,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              switch (_stage) {
                _UpdateStage.checking => '正在检查更新…',
                _UpdateStage.upToDate => '已是最新版本',
                _UpdateStage.available => '发现新版本 v${manifest!.versionName}',
                _UpdateStage.needPermission => '需要安装应用权限',
                _UpdateStage.downloading => '正在下载 v${manifest!.versionName}',
                _UpdateStage.verifying => '校验安装包并拉起安装…',
                _UpdateStage.error => '检查/升级失败',
              },
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: switch (_stage) {
          _UpdateStage.checking => const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '正在通过 Tailscale / 更新源查询最新版本…',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          _UpdateStage.upToDate => Text(
              '当前版本：v${result!.currentVersion.versionName} (${result.currentVersion.versionCode})\n'
              '服务端最新：v${manifest!.versionName} (${manifest.versionCode})\n\n'
              '无需更新，安心开局吧！',
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          _UpdateStage.available => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前 v${result!.currentVersion.versionName} → 最新 v${manifest!.versionName}'
                  '${manifest.sizeBytes > 0 ? '（约 ${_formatMb(manifest.sizeBytes)}）' : ''}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: AppPalette.gold,
                  ),
                ),
                const SizedBox(height: 8),
                if (manifest.notes.isNotEmpty) ...[
                  const Text(
                    '更新内容：',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppPalette.textSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final line in manifest.notes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(
                        '• $line',
                        style: const TextStyle(fontSize: 12.5, height: 1.35),
                      ),
                    ),
                ],
                const SizedBox(height: 8),
                const Text(
                  '覆盖安装会自动保留你的全部单机存档、偏好设置与自定义音乐。',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppPalette.textSecondary,
                  ),
                ),
              ],
            ),
          _UpdateStage.needPermission => const Text(
              '首次使用 App 内一键升级，需要在系统设置中为本应用开启「允许安装未知应用」。\n\n'
              '点下方按钮打开开关后返回即可继续覆盖安装。',
              style: TextStyle(fontSize: 13, height: 1.45),
            ),
          _UpdateStage.downloading => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LinearProgressIndicator(
                  value: progress,
                  minHeight: 8,
                  backgroundColor: AppPalette.surface,
                  valueColor: const AlwaysStoppedAnimation(AppPalette.cyanEvo),
                ),
                const SizedBox(height: 10),
                Text(
                  _totalBytes > 0
                      ? '${_formatMb(_receivedBytes)} / ${_formatMb(_totalBytes)}'
                          '  (${((progress ?? 0) * 100).round()}%)'
                      : '已下载 ${_formatMb(_receivedBytes)}…',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppPalette.textPrimary,
                  ),
                ),
              ],
            ),
          _UpdateStage.verifying => const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '正在校验安装包 SHA-256 并唤起系统安装器…',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          _UpdateStage.error => Text(
              _errorMsg ?? '未知错误',
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFFFFB4A9),
                height: 1.45,
              ),
            ),
        },
      ),
      actions: switch (_stage) {
        _UpdateStage.checking || _UpdateStage.verifying => [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        _UpdateStage.upToDate => [
            TextButton(
              onPressed: _runCheck,
              child: const Text('重新检查'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('知道了'),
            ),
          ],
        _UpdateStage.available => [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('稍后再说'),
            ),
            FilledButton.icon(
              key: const Key('update_start_btn'),
              onPressed: _startDownloadAndInstall,
              icon: const Icon(Icons.download_rounded, size: 17),
              label: Text(
                _downloadedFile != null && _downloadedFile!.existsSync()
                    ? '立即安装'
                    : '立即升级',
              ),
            ),
          ],
        _UpdateStage.needPermission => [
            TextButton(
              onPressed: () => setState(() => _stage = _UpdateStage.available),
              child: const Text('返回'),
            ),
            FilledButton.icon(
              key: const Key('update_open_perm_btn'),
              onPressed: () => widget.updater.openInstallPermissionSettings(),
              icon: const Icon(Icons.settings_rounded, size: 17),
              label: const Text('前往开启权限'),
            ),
          ],
        _UpdateStage.downloading => [
            TextButton(
              onPressed: () => _cancelToken?.cancel(),
              child: const Text('取消下载'),
            ),
          ],
        _UpdateStage.error => [
            if (widget.onOpenSettings != null)
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onOpenSettings!();
                },
                child: const Text('修改源地址'),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: _runCheck,
              child: const Text('重试'),
            ),
          ],
      },
    );
  }
}
