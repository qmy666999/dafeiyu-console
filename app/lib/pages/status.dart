import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../switching.dart';
import '../widgets/ui.dart';

class StatusPage extends StatefulWidget {
  const StatusPage({
    super.key,
    required this.app,
    required this.switching,
    required this.active,
  });

  final AppState app;
  final SwitchingState switching;
  final bool active;

  @override
  State<StatusPage> createState() => _StatusPageState();
}

class _StatusPageState extends State<StatusPage> with WidgetsBindingObserver {
  AppStatus? _status;
  BotInfo? _bot;
  String? _error;
  DateTime? _updatedAt;
  bool _loading = false;
  bool _busy = false;
  Timer? _timer;
  int _seenSwitches = 0;

  /// 刷新途中又被要求刷新时置位，本轮结束后补刷一次。
  bool _refreshAgain = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _seenSwitches = widget.switching.doneCount;
    widget.switching.addListener(_onSwitchingChanged);
    _refresh();
    if (widget.active) _startTimer();
  }

  /// 切换成功后立刻刷新一次，让「模型」那行马上换成新模型。
  void _onSwitchingChanged() {
    if (!mounted) return;
    final done = widget.switching.doneCount;
    if (done == _seenSwitches) return;
    _seenSwitches = done;
    debugPrint('切换完成，刷新状态页');
    _refresh(silent: true);
  }  @override
  void dispose() {
    widget.switching.removeListener(_onSwitchingChanged);
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant StatusPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active) return;
    if (widget.active) {
      _startTimer();
      _refresh(silent: true);
    } else {
      _stopTimer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (widget.active) {
        _startTimer();
        _refresh(silent: true);
      }
    } else {
      _stopTimer();
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh(silent: true));
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_busy) {
      // 正在刷的时候又要求刷新（比如切换刚完成）→ 这一轮结束再补一次，别丢掉
      _refreshAgain = true;
      return;
    }
    _busy = true;
    if (!silent && mounted) {
      setState(() => _loading = true);
    }
    try {
      final api = widget.app.api;
      final status = await api.status();
      BotInfo? bot;
      try {
        bot = await api.bot();
      } catch (e) {
        debugPrint('读取大肥鱼配置失败（状态仍可显示）：$e');
      }
      if (!mounted) return;
      setState(() {
        _status = status;
        if (bot != null) _bot = bot;
        _error = null;
        _updatedAt = DateTime.now();
      });
    } on ApiException catch (e) {
      debugPrint('刷新状态失败：$e');
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      debugPrint('刷新状态失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _error = '刷新失败：$e');
    } finally {
      _busy = false;
      if (mounted) {
        setState(() => _loading = false);
      }
      if (_refreshAgain) {
        _refreshAgain = false;
        unawaited(_refresh(silent: true));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;

    return Scaffold(
      appBar: pageAppBar(
        context,
        '状态',
        actions: <Widget>[
          IconButton(
            onPressed: _loading ? null : () => _refresh(),
            tooltip: '刷新',
            icon: _loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          SwitchingBar(state: widget.switching),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _refresh(silent: true),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                children: <Widget>[
                  if (_error != null)
                    ErrorCard(message: _error!, onRetry: () => _refresh()),
                  const SectionLabel('服务'),
                  _servicesCard(status),
                  const SizedBox(height: 8),
                  SectionLabel(
                    '这台机器',
                    trailing: _updatedAt == null
                        ? null
                        : Text(
                            '更新于 ${_clock(_updatedAt!)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                  ),
                  _machineCard(status),
                  const SizedBox(height: 20),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _restartBot,
                          icon: const Icon(Icons.restart_alt_rounded),
                          label: const Text('重启大肥鱼'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _showMoreSheet,
                          icon: const Icon(Icons.more_horiz_rounded),
                          label: const Text('更多'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: Text(
                      status == null ? '还没有数据，下拉刷新试试' : '每 30 秒自动刷新 · 切到后台会暂停',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _servicesCard(AppStatus? status) {
    final scheme = Theme.of(context).colorScheme;
    final botModel = _bot?.model;
    final providerName = status?.modelProviderName ?? _bot?.providerName ?? '本机 Ollama';
    final modelName = status?.modelName ?? botModel;
    final kind = status?.modelKind ?? _bot?.providerKind ?? '本机';
    final isCloud = kind == '云端';
    final vision = status?.modelVision ?? _bot?.vision;
    final rows = <_ServiceRow>[
      _ServiceRow(
        key: 'synapse',
        name: 'Synapse',
        icon: Icons.dns_rounded,
        up: status?.synapseUp,
        detail: status == null
            ? '状态未知'
            : (status.synapseUp ? '正常 · 端口 8008' : '不可用 · 端口 8008'),
      ),
      _ServiceRow(
        key: 'bot',
        name: '大肥鱼',
        icon: Icons.smart_toy_rounded,
        up: status?.botUp,
        warn: status?.botHeartbeatStale ?? false,
        detail: status == null
            ? '状态未知'
            : (status.botUp
                ? (status.heartbeatAge != null ? '运行中 · 心跳 ${status.heartbeatAge} 秒前' : '运行中')
                : '没在运行'),
      ),
      _ServiceRow(
        key: 'asr',
        name: '语音服务',
        icon: Icons.mic_rounded,
        up: status?.asrUp,
        detail: status == null
            ? '状态未知'
            : (status.asrUp ? '正常 · 端口 9100' : '不可用 · 端口 9100'),
      ),
      _ServiceRow(
        key: 'model',
        name: '模型',
        icon: Icons.memory_rounded,
        up: status == null ? null : (isCloud ? status.botUp : status.ollamaUp),
        detail: status == null
            ? '状态未知'
            : (!isCloud && !status.ollamaUp
                ? '没在运行 · 端口 11434'
                : <String>[
                    providerName,
                    modelName ?? '还没选模型',
                    kind,
                  ].join(' · ')),
        // 「不支持看图」单独一段、用更淡的颜色，一眼能看出这家看不了图
        tail: status == null ? null : (vision == null ? null : (vision ? '支持看图' : '不支持看图')),
        tailStrong: vision == true,
      ),
    ];

    return Card.filled(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: <Widget>[
          for (var i = 0; i < rows.length; i++) ...<Widget>[
            _ServiceTile(
              row: rows[i],
              onTap: () => _showServiceSheet(rows[i]),
            ),
            if (i != rows.length - 1)
              Divider(
                height: 1,
                indent: 72,
                endIndent: 16,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
          ],
        ],
      ),
    );
  }

  Widget _machineCard(AppStatus? status) {
    if (status == null) {
      return const EmptyCard(text: '还没拿到这台机器的数据');
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final diskColor = status.diskUsedFraction > 0.9 ? scheme.error : scheme.primary;

    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  '磁盘',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                Text(
                  '可用 ${status.diskFree} / 共 ${status.diskTotal}',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: status.diskUsedFraction,
              minHeight: 8,
              borderRadius: BorderRadius.circular(6),
              backgroundColor: scheme.surfaceContainerHighest,
              color: diskColor,
            ),
            const SizedBox(height: 6),
            Text(
              '已用 ${(status.diskUsedFraction * 100).toStringAsFixed(1)}%',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Row(
              children: <Widget>[
                Expanded(
                  child: _Metric(
                    label: 'CPU',
                    value: '${status.cpu.toStringAsFixed(0)}%',
                    fraction: (status.cpu / 100).clamp(0.0, 1.0),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: _Metric(
                    label: '内存',
                    value: '${status.mem.toStringAsFixed(0)}%',
                    fraction: (status.mem / 100).clamp(0.0, 1.0),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Row(
              children: <Widget>[
                Icon(Icons.schedule_rounded, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Text(
                  '已运行 ${status.uptime}',
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showServiceSheet(_ServiceRow row) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;
    final ok = row.up == true && !row.warn;
    final providerName = status?.modelProviderName ?? _bot?.providerName ?? '本机 Ollama';
    final modelName = status?.modelName ?? _bot?.model;
    final kind = status?.modelKind ?? _bot?.providerKind ?? '本机';
    final vision = status?.modelVision ?? _bot?.vision;
    final isCloud = kind == '云端';

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: ok ? scheme.primaryContainer : scheme.errorContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        row.icon,
                        color: ok ? scheme.onPrimaryContainer : scheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(row.name, style: theme.textTheme.titleLarge),
                          const SizedBox(height: 2),
                          Text(
                            row.detail,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: ok ? scheme.onSurfaceVariant : scheme.error,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                if (row.key == 'bot' && status != null) ...<Widget>[
                  _SheetRow(label: '心跳', value: status.heartbeatAge == null ? '未知' : '${status.heartbeatAge} 秒前'),
                  _SheetRow(label: '当前模型', value: _bot?.model ?? '未知'),
                  _SheetRow(label: '角色', value: _bot?.persona ?? '大肥鱼'),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        _restartBot();
                      },
                      icon: const Icon(Icons.restart_alt_rounded),
                      label: const Text('重启大肥鱼'),
                    ),
                  ),
                ] else if (row.key == 'model' && status != null) ...<Widget>[
                  _SheetRow(label: '供应商', value: providerName),
                  _SheetRow(label: '模型', value: modelName ?? '还没选模型'),
                  _SheetRow(label: '位置', value: kind),
                  _SheetRow(label: '看图', value: vision == null ? '未知' : (vision ? '支持' : '不支持')),
                  if (!isCloud) _SheetRow(label: '本机已加载', value: status.loadedModel ?? '没有加载模型'),
                  const SizedBox(height: 16),
                  Text(
                    '换供应商、加 Key、下载模型都在「模型 → 供应商 / 本机模型」里。',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ] else ...<Widget>[
                  _SheetRow(label: '状态', value: row.detail),
                  const SizedBox(height: 16),
                  Text(
                    '这个服务暂时只能到服务器上重启，App 里先只做监控。',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _restartBot() async {
    final ok = await confirmAction(
      context,
      title: '重启大肥鱼？',
      message: '正在进行的对话会中断，通常 10–40 秒后恢复。',
      confirmText: '重启',
      destructive: true,
    );
    if (!ok || !mounted) return;

    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const BlockingDialog(text: '正在重启大肥鱼…'),
    );
    try {
      await widget.app.api.restartBot();
      if (!mounted) return;
      navigator.pop();
      showCapsuleToast(context, '大肥鱼已重启');
      unawaited(_refresh(silent: true));
    } catch (e) {
      debugPrint('重启大肥鱼失败：$e');
      if (!mounted) return;
      navigator.pop();
      showCapsuleToast(
        context,
        e is ApiException ? e.message : '重启失败：$e',
        isError: true,
      );
    }
  }

  void _showMoreSheet() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: const Icon(Icons.refresh_rounded),
                title: const Text('刷新数据'),
                subtitle: const Text('立刻重新拉一次状态'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _refresh();
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('复制服务器地址'),
                subtitle: Text(
                  widget.app.baseUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: widget.app.baseUrl));
                  if (!ctx.mounted) return;
                  Navigator.of(ctx).pop();
                  if (!mounted) return;
                  showCapsuleToast(context, '地址已复制');
                },
              ),
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text('关于'),
                subtitle: Text('大肥鱼控制台 ${widget.app.appVersionLabel}'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _showAbout();
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  void _showAbout() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.smart_toy_rounded),
        title: const Text('大肥鱼控制台'),
        content: Text(
          '手机端监控和控制大肥鱼的服务。\n\n'
          'v1 只有三页：状态、模型、设置。账号管理和注册窗口在 v2。\n\n'
          '版本 ${widget.app.appVersionLabel}',
        ),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  String _clock(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

class _ServiceRow {
  const _ServiceRow({
    required this.key,
    required this.name,
    required this.icon,
    required this.up,
    required this.detail,
    this.warn = false,
    this.tail,
    this.tailStrong = false,
  });

  final String key;
  final String name;
  final IconData icon;
  final bool? up;
  final String detail;
  final bool warn;

  /// 副标题最后一段（比如「支持看图 / 不支持看图」），单独上色。
  final String? tail;

  /// 最后一段是否用「正常色」；false 时用更淡的 onSurfaceVariant。
  final bool tailStrong;
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile({required this.row, required this.onTap});

  final _ServiceRow row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final abnormal = row.up == false || row.warn;
    final color = row.up == null
        ? scheme.outline
        : (abnormal ? scheme.error : scheme.primary);

    return ListTile(
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          shape: BoxShape.circle,
        ),
        child: Icon(row.icon, size: 21, color: color),
      ),
      title: Text(
        row.name,
        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text.rich(
          TextSpan(
            children: <InlineSpan>[
              TextSpan(text: row.detail),
              if (row.tail != null)
                TextSpan(
                  text: ' · ${row.tail}',
                  style: TextStyle(
                    // 支持看图用正常字色，不支持用更淡的 onSurfaceVariant
                    color: row.tailStrong
                        ? (abnormal ? scheme.error : scheme.onSurface)
                        : scheme.onSurfaceVariant,
                    fontWeight: row.tailStrong ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
            ],
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: abnormal ? scheme.error : scheme.onSurfaceVariant,
          ),
        ),
      ),
      trailing: Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, required this.fraction});

  final String label;
  final String value;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = fraction > 0.9 ? scheme.error : scheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const Spacer(),
            Text(
              value,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
        const SizedBox(height: 6),
        LinearProgressIndicator(
          value: fraction,
          minHeight: 6,
          borderRadius: BorderRadius.circular(4),
          backgroundColor: scheme.surfaceContainerHighest,
          color: color,
        ),
      ],
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
