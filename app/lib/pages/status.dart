import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import '../admin_cache.dart';
import '../api/console.dart';
import '../app_state.dart';
import '../vision.dart';
import '../switching.dart';
import '../widgets/slot_picker.dart';
import '../widgets/ui.dart';
import 'access.dart';
import 'admin_rooms.dart';
import 'admin_users.dart';
import 'models.dart';
import 'persona.dart';
import 'search.dart';
import 'tasks.dart';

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

  /// 断线自愈：每 5 秒 ping 一次，连续失败 60 次后放宽到 15 秒。
  Timer? _recoveryTimer;
  int _retryIn = 0;
  int _failStreak = 0;
  bool _retrying = false;
  bool _wasOffline = false;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  /// 管理区块的计数（账号 / 群聊），拉不到就显示「点进去看看」。
  int? _userCount;
  int? _suspiciousUsers;
  int? _roomCount;
  int? _suspiciousRooms;
  DateTime? _adminUpdatedAt;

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
    _connectivitySub = Connectivity().onConnectivityChanged.listen((_) {
      debugPrint('网络状态变了，立刻重试一次');
      _retryNow();
    });
  }

  @override
  void dispose() {
    widget.switching.removeListener(_onSwitchingChanged);
    _timer?.cancel();
    _stopRecovery();
    unawaited(_connectivitySub?.cancel());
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
      if (_wasOffline) _retryNow();
    } else {
      _stopTimer();
      _pauseRecovery();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (widget.active) {
        _startTimer();
        _refreshStatus(silent: true);
        if (_wasOffline) _retryNow();
      }
    } else {
      _stopTimer();
      _pauseRecovery();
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

  /// 掉线了：开始自动重试（不动 30 秒常规刷新，那是另一条线）。
  void _goOffline(String message) {
    final wasOffline = _wasOffline;
    _wasOffline = true;
    if (!wasOffline) {
      debugPrint('进入断线自愈：$message');
    }
    if (_recoveryTimer == null && _retryIn == 0) {
      _scheduleRecovery();
    }
  }

  int get _retryInterval => _failStreak >= 60 ? 15 : 5;

  void _scheduleRecovery() {
    _recoveryTimer?.cancel();
    _retryIn = _retryInterval;
    if (mounted) setState(() {});
    _recoveryTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_retryIn > 1) {
        setState(() => _retryIn -= 1);
      } else {
        timer.cancel();
        _recoveryTimer = null;
        setState(() => _retryIn = 0);
        _retryNow();
      }
    });
  }

  /// 暂停心跳（切到后台 / 切到别的 Tab），回来时再立刻重试一次。
  void _pauseRecovery() {
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
    if (mounted && _retryIn != 0) setState(() => _retryIn = 0);
  }

  void _stopRecovery() {
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
    _retryIn = 0;
  }

  /// 立刻试一次（单飞：正在试的时候再点不会叠加）。
  Future<void> _retryNow() async {
    if (_retrying) return;
    _retrying = true;
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
    if (mounted && _retryIn != 0) setState(() => _retryIn = 0);
    try {
      await widget.app.api.ping();
      _failStreak = 0;
      final recovered = _wasOffline;
      _wasOffline = false;
      _stopRecovery();
      if (!mounted) return;
      if (recovered) showCapsuleToast(context, '已恢复连接');
      setState(() {});
      await _refreshAll(silent: true);
    } catch (e) {
      debugPrint('重试仍然失败：$e');
      _failStreak += 1;
      if (!mounted) return;
      _scheduleRecovery();
    } finally {
      _retrying = false;
    }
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
      _goOffline(e.message);
    } catch (e) {
      debugPrint('刷新状态失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _statusError = '刷新失败：$e');
      _goOffline('$e');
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

  /// 「管理」区块的计数只从本地缓存读，**不发任何网络请求**。
  ///
  /// 进状态页就去拉账号和房间，是之前「一进来就转圈」的主因：
  /// 两个接口都要逐个问 Synapse，跟首屏其他请求抢线程。
  /// 现在改成：点进去才拉，状态页只回放上次的条数。
  Future<void> _loadAdminCounts() async {
    final users = await AdminCache.loadUsers();
    final rooms = await AdminCache.loadRooms();
    if (!mounted) return;
    setState(() {
      _userCount = users?.total;
      _suspiciousUsers = users?.suspicious;
      _roomCount = rooms?.total;
      _suspiciousRooms = rooms?.suspicious;
      _adminUpdatedAt = users?.at;
    });
  }

  Future<void> _openAdminUsers() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => AdminUsersPage(app: widget.app)),
    );
    if (!mounted) return;
    await _loadAdminCounts();
  }

  Future<void> _openAdminRooms() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => AdminRoomsPage(app: widget.app)),
    );
    if (!mounted) return;
    await _loadAdminCounts();
  }

  /// 下拉 / 右上 ⟳：全部区块一起刷。
  /// 地址选错时（在家里填了远程、在外面填了局域网），错误卡里直接给一键切换。
  /// 自定义地址就把两个都摆出来，用户点一下就走。
  Widget? _addressSuggestion() {
    final current = widget.app.baseUrl;
    final options = <(String, String)>[];
    if (current != AppState.remoteBaseUrl) {
      options.add((AppState.remoteBaseUrl, '用远程地址'));
    }
    if (current != AppState.lanBaseUrl) {
      options.add((AppState.lanBaseUrl, '用局域网地址'));
    }
    if (options.isEmpty) return null;
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 4,
      children: <Widget>[
        for (final option in options)
          TextButton.icon(
            onPressed: () => _switchTo(option.$1, option.$2),
            style: TextButton.styleFrom(
              foregroundColor: scheme.onErrorContainer,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
            label: Text(option.$2),
          ),
      ],
    );
  }

  Future<void> _switchTo(String url, String label) async {
    await widget.app.updateSettings(baseUrl: url, token: widget.app.token);
    if (!mounted) return;
    showCapsuleToast(context, '已切换到 $url');
    await _refreshAll();
  }

  Future<void> _refreshAll({bool silent = false}) async {
    if (_busy) {
      _refreshAgain = true;
      return;
    }
    _busy = true;
    try {
      // 首屏只抢这几样：服务状态、性格字数、模型列表。
      await Future.wait<void>(<Future<void>>[
        _refreshStatus(silent: silent),
        _refreshPersona(),
        _modelsState.currentState?.reload(silent: true) ?? Future<void>.value(),
      ]);
      // 对话规则和管理计数放后面单独拉：管理接口要逐个问 Synapse（5–8 秒），
      // 跟首屏挤在一起会把其他请求挤到超时，状态页就整片「读不到」。
      unawaited(_refreshAccess());
      unawaited(_loadAdminCounts());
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
                      onRetry: () => _retryNow(),
                      title: '服务状态没读到',
                      countdown: _retryIn > 0 ? _retryIn : null,
                      retryLabel: '立即重试',
                      action: _addressSuggestion(),
                    )
                  else
                    _servicesCard(status),
                  const SizedBox(height: 18),
                  SectionLabel('管理'),
                  _adminCard(),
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
                  _modelCards(status),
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

  Widget _adminCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final at = _adminUpdatedAt;
    final stamp = at == null
        ? ''
        : ' · 上次 ${at.month}/${at.day} ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    final userSub = _userCount == null
        ? '点击查看$stamp'
        : '$_userCount 个用户 · $_suspiciousUsers 个疑似废弃$stamp';
    final roomSub = _roomCount == null
        ? '点击查看$stamp'
        : '$_roomCount 个房间 · $_suspiciousRooms 个疑似废弃$stamp';

    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Column(
        children: <Widget>[
          ListTile(
            leading: Icon(Icons.people_alt_rounded, color: scheme.primary),
            title: const Text('账号管理'),
            subtitle: Text(userSub),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _openAdminUsers,
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.forum_rounded, color: scheme.primary),
            title: const Text('群聊管理'),
            subtitle: Text(roomSub),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _openAdminRooms,
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.search_rounded, color: scheme.primary),
            title: const Text('消息搜索'),
            subtitle: const Text('翻聊天记录，按关键字查'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => SearchPage(app: widget.app)),
            ),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.alarm_rounded, color: scheme.primary),
            title: const Text('定时任务'),
            subtitle: const Text('按点或按间隔让它说话'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => TasksPage(app: widget.app)),
            ),
          ),
        ],
      ),
    );
  }

  /// 「大肥鱼正在用」：供应商 · 模型 + 位置 / 看图 + [换]。
  Widget _modelCards(AppStatus? status) {
    final bot = _bot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _slotCard(
          title: '对话模型',
          icon: Icons.forum_rounded,
          name: bot?.chat?.display.isEmpty ?? true
              ? (bot?.chat?.model.isNotEmpty == true ? bot!.chat!.model : '读取失败')
              : bot!.chat!.display,
          subtitle: bot?.chatSubtitle ?? (bot == null ? '正在读取…' : '读取失败'),
          onPick: () => _openSlotSheet('chat'),
        ),
        const SizedBox(height: 10),
        _slotCard(
          title: '看图模型',
          icon: Icons.image_rounded,
          name: (bot?.visionSlot?.model.isNotEmpty ?? false)
              ? (bot!.visionSlot!.display)
              : '未设置',
          subtitle: bot?.visionSubtitle ?? '未设置 · 发图时会提示看不清',
          dim: !(bot?.visionStandalone ?? false),
          onPick: () => _openSlotSheet('vision'),
        ),
      ],
    );
  }

  Widget _slotCard({
    required String title,
    required IconData icon,
    required String name,
    required String subtitle,
    required VoidCallback onPick,
    bool dim = false,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = dim ? scheme.onSurfaceVariant : scheme.onSurface;
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: <Widget>[
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: dim ? scheme.surfaceContainerHighest : scheme.primaryContainer,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(icon, size: 20, color: dim ? scheme.onSurfaceVariant : scheme.onPrimaryContainer),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: fg),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            FilledButton.tonal(
              onPressed: onPick,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              child: const Text('换'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSlotSheet(String role) async {
    final api = widget.app.api;
    final providers = await api.providers();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return DefaultTabController(
          length: 2,
          initialIndex: role == 'vision' ? 1 : 0,
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.72,
            child: Column(
              children: <Widget>[
                const TabBar(tabs: <Widget>[Tab(text: '对话模型'), Tab(text: '看图模型')]),
                Expanded(
                  child: TabBarView(
                    children: <Widget>[
                      _sheetList(sheetContext, providers, 'chat'),
                      SlotPicker(app: widget.app, role: 'vision', onPicked: () => _refreshAll(silent: true)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sheetList(BuildContext sheetContext, List<ProviderInfo> providers, String role) {
    final theme = Theme.of(sheetContext);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: <Widget>[
        for (final provider in providers)
          if (provider.models.isNotEmpty) ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
              child: Text(
                '${provider.name} · ${provider.kind}',
                style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            for (final model in provider.models)
              Builder(builder: (tileContext) {
                final supported = provider.isLocal || defaultVisionFor(model);
                final disabled = role == 'vision' && !supported;
                final current = role == 'chat'
                    ? (_bot?.chat?.provider == provider.id && _bot?.chat?.model == model)
                    : (_bot?.visionSlot?.provider == provider.id && _bot?.visionSlot?.model == model);
                return ListTile(
                  dense: true,
                  enabled: !disabled,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  title: Text(model, style: theme.textTheme.bodyMedium),
                  subtitle: disabled ? Text('不支持看图', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)) : null,
                  trailing: current ? Icon(Icons.check_rounded, color: scheme.primary) : null,
                  onTap: disabled
                      ? null
                      : () async {
                          Navigator.of(sheetContext).pop();
                          try {
                            await widget.app.api.setBotModel(role, provider.id, model);
                            if (!mounted) return;
                            showCapsuleToast(context, role == 'vision' ? '看图模型已换成 $model' : '对话模型已换成 $model');
                            await _refreshAll(silent: true);
                          } on ApiException catch (e) {
                            if (mounted) showCapsuleToast(context, '没换成：${e.message}', isError: true);
                          }
                        },
                );
              }),
          ],
        if (role == 'vision') ...<Widget>[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () async {
              try {
                final (desc, ms) = await widget.app.api.visionTest();
                if (!mounted) return;
                showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('看图模型说'),
                    content: Text(desc.isEmpty ? '它没说出什么' : '$desc\n\n耗时 $ms ms'),
                    actions: <Widget>[TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('知道了'))],
                  ),
                );
              } on ApiException catch (e) {
                if (mounted) showCapsuleToast(context, '测试失败：${e.message}', isError: true);
              }
            },
            icon: const Icon(Icons.visibility_rounded),
            label: const Text('测试看图'),
          ),
        ],
      ],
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
