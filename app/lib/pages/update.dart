import 'package:flutter/material.dart';

import '../app_state.dart';
import '../update/apk_store.dart';
import '../update/install_bridge.dart';
import '../update/update_service.dart';
import '../widgets/ui.dart';

enum _Phase { checking, failed, latest, available, downloading, verifying, installing }

/// 设置 → 关于 → 检查更新。
///
/// 检查失败只在页面上写原因，不弹错误框（任务书 3.2）；有新版本才弹对话框。
class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key, required this.app, this.promptOnNewVersion = true});

  final AppState app;

  /// 从「关于」点进来时，发现新版本直接弹框；重试时不重复弹。
  final bool promptOnNewVersion;

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  final UpdateService _service = UpdateService();

  _Phase _phase = _Phase.checking;
  UpdateManifest? _manifest;
  UpdateSource? _source;
  String _error = '';
  bool _prompted = false;

  int _received = 0;
  int _total = 0;
  double _speed = 0;
  bool _cancelRequested = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  int get _currentCode {
    final label = widget.app.appVersion;
    final match = RegExp(r'\((\d+)\)').firstMatch(label);
    if (match != null) return int.tryParse(match.group(1) ?? '') ?? 0;
    return 0;
  }

  Future<void> _check() async {
    setState(() {
      _phase = _Phase.checking;
      _error = '';
    });
    try {
      final pref = await UpdatePrefs.load();
      if (pref == 'off') {
        if (!mounted) return;
        setState(() {
          _phase = _Phase.latest;
          _error = '';
        });
        return;
      }
      final check = await _service.checkFromSources(UpdateSource.forPreference(pref));
      final manifest = check.manifest;
      _source = check.source;
      if (!mounted) return;
      if (!isNewerThan(manifest, _currentCode)) {
        setState(() => _phase = _Phase.latest);
        return;
      }
      setState(() {
        _manifest = manifest;
        _phase = _Phase.available;
      });
      if (widget.promptOnNewVersion && !_prompted) {
        _prompted = true;
        await _showUpdateDialog(manifest);
      }
    } on UpdateException catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _error = e.fullText;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _error = '检查更新失败：$e';
      });
    }
  }

  Future<void> _showUpdateDialog(UpdateManifest manifest) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AlertDialog(
          icon: const Icon(Icons.system_update_rounded),
          title: Text('新版本 ${manifest.versionName}'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(manifest.sizeLabel, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 10),
                Text('更新说明：', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 4),
                ...manifest.changelogLines.map(
                  (line) => Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(line, style: TextStyle(color: scheme.onSurfaceVariant)),
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('稍后')),
            FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('立即更新')),
          ],
        );
      },
    );
    if (go == true && mounted) await _download();
  }

  Future<void> _download() async {
    final manifest = _manifest;
    if (manifest == null) return;
    setState(() {
      _phase = _Phase.downloading;
      _received = 0;
      _total = manifest.size;
      _speed = 0;
      _cancelRequested = false;
    });

    ApkDownload? download;
    try {
      final pref = await UpdatePrefs.load();
      final response = await _service.openApkStream(manifest, sources: UpdateSource.forPreference(pref));
      final total = response.contentLength ?? manifest.size;
      final dl = await ApkDownload.create(manifest.localFileName);
      download = dl;
      final stopwatch = Stopwatch()..start();

      await for (final chunk in response.stream) {
        if (_cancelRequested) {
          await dl.abort();
          if (!mounted) return;
          setState(() => _phase = _Phase.available);
          showCapsuleToast(context, '已取消下载', isError: false);
          return;
        }
        dl.add(chunk);
        final received = dl.writtenBytes;
        final seconds = stopwatch.elapsedMilliseconds / 1000.0;
        if (mounted) {
          setState(() {
            _received = received;
            _total = total;
            _speed = seconds <= 0 ? 0 : received / seconds;
          });
        }
      }

      final file = await dl.finish();
      if (!mounted) return;
      setState(() => _phase = _Phase.verifying);

      final ok = await verifyApk(file, manifest.sha256);
      if (!ok) {
        await discardApk(file);
        if (!mounted) return;
        setState(() => _phase = _Phase.available);
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            icon: Icon(Icons.gpp_bad_rounded, color: Theme.of(context).colorScheme.error),
            title: const Text('文件校验失败'),
            content: const Text('下载下来的包和清单里的 SHA256 对不上，已经删掉了，请重试。'),
            actions: <Widget>[
              FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('知道了')),
            ],
          ),
        );
        return;
      }

      if (!mounted) return;
      setState(() => _phase = _Phase.installing);
      await installApk(file);
      if (!mounted) return;
      final installable = file.installable;
      setState(() => _phase = _Phase.available);
      showCapsuleToast(
        context,
        installable ? '已交给系统安装器，装完回来看版本号' : '网页版只跑到校验这一步，安装要在手机上',
      );
    } on UpdateCancelled {
      await download?.abort();
      if (!mounted) return;
      setState(() => _phase = _Phase.available);
      showCapsuleToast(context, '已取消下载', isError: false);
    } on UpdateException catch (e) {
      await download?.abort();
      if (!mounted) return;
      setState(() => _phase = _Phase.available);
      await _showInstallHelp(e);
    } catch (e) {
      await download?.abort();
      if (!mounted) return;
      setState(() => _phase = _Phase.available);
      await _showInstallHelp(UpdateException('下载/安装失败：$e'));
    }
  }

  Future<void> _showInstallHelp(UpdateException e) async {
    final needsSettings = e.message.contains('不允许') || e.message.contains('设置');
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(Icons.error_outline_rounded, color: Theme.of(context).colorScheme.error),
        title: const Text('没装成'),
        content: Text(e.fullText),
        actions: <Widget>[
          if (needsSettings)
            TextButton(
              onPressed: () {
                InstallBridge.openInstallSettings().catchError((Object error) {
                  debugPrint('打开安装设置失败：$error');
                });
              },
              child: const Text('去设置里允许'),
            ),
          FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('知道了')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: pageAppBar(context, '检查更新'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: <Widget>[
          Card.filled(
            margin: EdgeInsets.zero,
            color: scheme.surfaceContainerHighest,
            child: ListTile(
              leading: const Icon(Icons.phone_android_rounded),
              title: const Text('当前版本'),
              subtitle: Text(widget.app.appVersionLabel),
            ),
          ),
          const SizedBox(height: 14),
          ..._buildPhase(context),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '更新清单：${Uri.parse(updateManifestUrl).path}（${Uri.parse(updateHost).host}）',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildPhase(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (_phase) {
      case _Phase.checking:
        return <Widget>[
          Card.outlined(
            margin: EdgeInsets.zero,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: <Widget>[
                  SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
                  SizedBox(height: 14),
                  Text('正在检查…'),
                ],
              ),
            ),
          ),
        ];
      case _Phase.failed:
        return <Widget>[ErrorCard(message: _error, onRetry: _check)];
      case _Phase.latest:
        return <Widget>[
          Card.filled(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(Icons.check_circle_rounded, color: scheme.primary),
                      const SizedBox(width: 10),
                      Text('已是最新版本', style: Theme.of(context).textTheme.titleMedium),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '服务器上没有比 ${widget.app.appVersionLabel} 更新的版本。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonal(onPressed: _check, child: const Text('再检查一次')),
                  ),
                ],
              ),
            ),
          ),
        ];
      case _Phase.available:
        final manifest = _manifest;
        if (manifest == null) return <Widget>[];
        return <Widget>[
          Card.filled(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(Icons.system_update_rounded, color: scheme.primary),
                      const SizedBox(width: 10),
                      Text('新版本 ${manifest.versionName}', style: Theme.of(context).textTheme.titleMedium),
                      const Spacer(),
                      Text(manifest.sizeLabel, style: TextStyle(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                  if (_source != null) ...<Widget>[
                    const SizedBox(height: 4),
                    Text('更新来源：${_source!.label}', style: TextStyle(color: scheme.onSurfaceVariant)),
                  ],
                  const SizedBox(height: 10),
                  ...manifest.changelogLines.map(
                    (line) => Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(line, style: TextStyle(color: scheme.onSurfaceVariant)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OutlinedButton(onPressed: _check, child: const Text('稍后')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _download,
                          icon: const Icon(Icons.download_rounded),
                          label: const Text('立即更新'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ];
      case _Phase.downloading:
        final fraction = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
        final percent = fraction == null ? '--' : '${(fraction * 100).toStringAsFixed(0)}%';
        return <Widget>[
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const Icon(Icons.downloading_rounded),
                      const SizedBox(width: 10),
                      Text('正在下载', style: Theme.of(context).textTheme.titleMedium),
                      const Spacer(),
                      Text(percent, style: Theme.of(context).textTheme.titleMedium),
                    ],
                  ),
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(value: fraction, minHeight: 8),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '${_fmtBytes(_received)} / ${_fmtBytes(_total)} · ${_fmtBytes(_speed.round())}/s',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonalIcon(
                      onPressed: () => setState(() => _cancelRequested = true),
                      icon: const Icon(Icons.close_rounded),
                      label: const Text('取消'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ];
      case _Phase.verifying:
        return <Widget>[
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                children: <Widget>[
                  const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3)),
                  const SizedBox(height: 12),
                  const Text('正在校验文件…'),
                  const SizedBox(height: 4),
                  Text('SHA256', style: TextStyle(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ];
      case _Phase.installing:
        return <Widget>[
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                children: <Widget>[
                  const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3)),
                  const SizedBox(height: 12),
                  const Text('正在拉起系统安装器…'),
                  const SizedBox(height: 4),
                  Text('装完回到 App 就能看到新版本号', style: TextStyle(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ];
    }
  }

  static String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const kb = 1024;
    const mb = kb * 1024;
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }
}
