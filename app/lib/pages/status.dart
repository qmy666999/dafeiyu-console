import 'dart:async';

import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../switching.dart';
import '../widgets/ui.dart';
import 'models.dart';
import 'access.dart';
import 'persona.dart';

/// 首页（状态）：服务状态 + 当前模型 + 模型管理 + 机器信息 + 快捷操作，全在一块。
///
/// 每个区块自己加载、自己显示错误——某一块挂了只影响那一块，不会整页红屏。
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
  PersonaInfo? _persona;
  AccessInfo? _access;
  String? _statusError;
  String? _personaError;
  String? _accessError;
  DateTime? _updatedAt;

  bool _loading = false;
  bool _busy = false;
  Timer? _timer;
  int _seenSwitches = 0;

  /// 刷新途中又被要求刷新时置位，本轮结束后补刷一次。
  bool _refreshAgain = false;

  final GlobalKey _modelsAnchor = GlobalKey();
  final GlobalKey<ModelsSectionState> _modelsState = GlobalKey<ModelsSectionState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _seenSwitches = widget.switching.doneCount;
    widget.switching.addListener(_onSwitchingChanged);
    _refreshAll();
    if (widget.active) _startTimer();
  }

  @override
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
      _refreshStatus(silent: true);
    } else {
      _stopTimer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (widget.active) {
        _startTimer();
        _refreshStatus(silent: true);
      }
    } else {
      _stopTimer();
    }
  }

  void _startTimer() {
    _timer?.cancel();
    // 30 秒只刷状态接口：模型列表不会自己变，别每次都拉全量
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refreshStatus(silent: true));
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  /// 切换成功后立刻刷一次，让「大肥鱼正在用」和新模型对上。
  void _onSwitchingChanged() {
    if (!mounted) return;
    final done = widget.switching.doneCount;
    if (done == _seenSwitches) return;
    _seenSwitches = done;
    debugPrint('切换完成，刷新状态页');
    _refreshStatus(silent: true);
    unawaited(_modelsState.currentState?.reload(silent: true));
  }

  /// 服务 + 当前模型（快，先出）。
  Future<void> _refreshStatus({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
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
        _statusError = null;
        _updatedAt = DateTime.now();
      });
    } on ApiException catch (e) {
      debugPrint('刷新状态失败：$e');
      if (!mounted) return;
      setState(() => _statusError = e.message);
    } catch (e) {
      debugPrint('刷新状态失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _statusError = '刷新失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 性格字数（单独一个接口，失败也不影响别的区块）。
  Future<void> _refreshPersona() async {
    try {
      final info = await widget.app.api.persona();
      if (!mounted) return;
      setState(() {
        _persona = info;
        _personaError = null;
      });
    } on ApiException catch (e) {
      debugPrint('读取性格字数失败：$e');
      if (!mounted) return;
      setState(() => _personaError = e.message);
    } catch (e) {
      debugPrint('读取性格字数失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _personaError = '读取失败：$e');
    }
  }

  /// 对话规则摘要（单独一个接口，失败也不影响别的区块）。
  Future<void> _refreshAccess() async {
    try {
      final info = await widget.app.api.access();
      if (!mounted) return;
      setState(() {
        _access = info;
        _accessError = null;
      });
    } on ApiException catch (e) {
      debugPrint('读取对话规则失败：$e');
      if (!mounted) return;
      setState(() => _accessError = e.message);
    } catch (e) {
      debugPrint('读取对话规则失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _accessError = '读取失败：$e');
    }
  }

  /// 下拉 / 右上 ⟳：全部区块一起刷。
  Future<void> _refreshAll({bool silent = false}) async {
    if (_busy) {
      _refreshAgain = true;
      return;
    }
    _busy = true;
    try {
      await Future.wait<void>(<Future<void>>[
        _refreshStatus(silent: silent),
        _refreshPersona(),
        _refreshAccess(),
        _modelsState.currentState?.reload(silent: true) ?? Future<void>.value(),
      ]);
    } finally {
      _busy = false;
      if (_refreshAgain) {
        _refreshAgain = false;
        unawaited(_refreshAll(silent: true));
      }
    }
  }

  Future<void> _openPersona() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PersonaPage(app: widget.app)),
    );
    if (!mounted) return;
    await _refreshPersona();
  }

  Future<void> _openAccess() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AccessPage(app: widget.app)),
    );
    if (!mounted) return;
    await _refreshAccess();
  }

  Future<void> _jumpToModels() async {
    final ctx = _modelsAnchor.currentContext;
    if (ctx == null) return;
    await Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: 0.02,
    );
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
            onPressed: _loading ? null : () => _refreshAll(),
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
              onRefresh: () => _refreshAll(silent: true),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                children: <Widget>[
                  const SectionLabel('服务'),
                  if (_statusError != null)
                    SectionError(
                      message: _statusError!,
                      onRetry: () => _refreshAll(),
                      title: '服务状态没读到',
                    )
                  else
                    _servicesCard(status),
                  const SizedBox(height: 18),
                  SectionLabel(
                    '大肥鱼正在用',
                    trailing: status == null || _bot == null
                        ? null
                        : Text(
                            _updatedAt == null ? '' : '更新于 ${_clock(_updatedAt!)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                  ),
                  _currentModelCard(status),
                  const SizedBox(height: 18),
                  KeyedSubtree(
                    key: _modelsAnchor,
                    child: ModelsSection(
                      key: _modelsState,
                      app: widget.app,
                      switching: widget.switching,
                      active: widget.active,
                    ),
                  ),
                  const SizedBox(height: 18),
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
                  if (_statusError != null)
                    const EmptyCard(text: '还没拿到这台机器的数据')
                  else
                    _machineCard(status),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _restartBot,
                      icon: const Icon(Icons.restart_alt_rounded),
                      label: const Text('重启大肥鱼'),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: Text(
                      status == null ? '还没有数据，下拉刷新试试' : '每 30 秒自动刷新服务状态 · 切到后台会暂停',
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

  /// 「大肥鱼正在用」：供应商 · 模型 + 位置 / 看图 + [换]。
  Widget _currentModelCard(AppStatus? status) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final providerName = status?.modelProviderName ?? _bot?.providerName;
    final modelName = status?.modelName ?? _bot?.model;
    final kind = status?.modelKind ?? _bot?.providerKind;
    final vision = status?.modelVision ?? _bot?.vision;
    final isCloud = kind == '云端';
    final loaded = providerName != null && modelName != null;
    // 云端已经用徽标写过一次了，副标题不再重复「云端」。
    final bits = <String>[
      if (!isCloud) kind ?? '未知位置',
      if (vision != null) (vision ? '支持看图' : '不支持看图'),
    ];
    final subtitle = bits.isEmpty ? (kind ?? '未知位置') : bits.join(' · ');

    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: <Widget>[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(Icons.smart_toy_rounded, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    loaded ? '$providerName · $modelName' : '还没读到当前模型',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      if (isCloud) ...<Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '云端',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSecondaryContainer,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            FilledButton.tonal(
              onPressed: _jumpToModels,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: const Text('换'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _servicesCard(AppStatus? status) {
    final scheme = Theme.of(context).colorScheme;
    final persona = _persona;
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
        key: 'persona',
        name: '性格',
        icon: Icons.psychology_alt_rounded,
        up: _personaError != null ? false : (persona == null ? null : true),
        detail: _personaError != null
            ? '读不到字数 · 点进去重试'
            : (persona == null
                ? '状态未知'
                : '${persona.length} 字 · ${persona.clockLabel} 更新'),
      ),
      _ServiceRow(
        key: 'access',
        name: '对话规则',
        icon: Icons.forum_rounded,
        up: _accessError != null ? false : (_access == null ? null : true),
        detail: _accessError != null
            ? '读不到规则 · 点进去重试'
            : (_access == null ? '状态未知' : _access!.summary),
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
              onTap: () => _onTapService(rows[i]),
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

  void _onTapService(_ServiceRow row) {
    if (row.key == 'persona') {
      _openPersona();
      return;
    }
    if (row.key == 'access') {
      _openAccess();
      return;
    }
    _showServiceSheet(row);
  }

  void _showServiceSheet(_ServiceRow row) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;
    final ok = row.up == true && !row.warn;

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
                  _SheetRow(
                    label: '心跳',
                    value: status.heartbeatAge == null ? '未知' : '${status.heartbeatAge} 秒前',
                  ),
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
      unawaited(_refreshStatus(silent: true));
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
  });

  final String key;
  final String name;
  final IconData icon;
  final bool? up;
  final String detail;
  final bool warn;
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
        child: Text(
          row.detail,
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
