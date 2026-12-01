import 'package:flutter/material.dart';

import '../admin_cache.dart';
import '../api/console.dart';
import '../app_state.dart';
import '../widgets/ui.dart';

/// 账号管理：一页一页拉，进页面先用上次的数据顶着。
///
/// 三个状态必须分得清：正在读 / 读到了 / 读不到（带原因）。
/// 读不到时不再显示「正在读…」，也不会白屏——有缓存就先摆缓存。
class AdminUsersPage extends StatefulWidget {
  const AdminUsersPage({super.key, required this.app});

  final AppState app;

  @override
  State<AdminUsersPage> createState() => _AdminUsersPageState();
}

class _AdminUsersPageState extends State<AdminUsersPage> {
  static const int _pageSize = 50;

  final ScrollController _scroll = ScrollController();
  List<AdminUser> _users = const <AdminUser>[];
  int _total = 0;
  int? _nextFrom;
  bool _partial = false;
  String? _error;
  bool _loading = false;
  bool _loadingMore = false;
  bool _onlySuspicious = false;
  DateTime? _updatedAt;
  bool _fromCache = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _boot();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  /// 先摆上次的缓存（不白屏），再去拉第一页。
  Future<void> _boot() async {
    final cached = await AdminCache.loadUsers();
    if (!mounted) return;
    if (cached != null && cached.rows.isNotEmpty) {
      setState(() {
        _users = cached.rows;
        _total = cached.total;
        _updatedAt = cached.at;
        _fromCache = true;
      });
    }
    await _load(silent: cached != null && cached.rows.isNotEmpty);
  }

  Future<void> _load({bool silent = false, bool refresh = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      if (!silent) _error = null;
    });
    try {
      final page = await widget.app.api.adminUsers(limit: _pageSize, from: 0, refresh: refresh);
      if (!mounted) return;
      setState(() {
        _users = page.users;
        _total = page.total;
        _nextFrom = page.nextFrom;
        _partial = page.partial;
        _error = null;
        _updatedAt = DateTime.now();
        _fromCache = false;
        _loading = false;
      });
      await AdminCache.saveUsers(page);
    } on ApiException catch (e) {
      debugPrint('拉账号列表失败：${e.message}');
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      debugPrint('拉账号列表失败（未知异常）：$e');
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final from = _nextFrom;
    if (from == null || _loading || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.app.api.adminUsers(limit: _pageSize, from: from);
      if (!mounted) return;
      setState(() {
        _users = <AdminUser>[..._users, ...page.users];
        _nextFrom = page.nextFrom;
        _loadingMore = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      showCapsuleToast(context, '加载下一页失败：${e.message}', isError: true);
    } catch (e) {
      debugPrint('加载下一页失败：$e');
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  Future<void> _switchAddress(String url, String label) async {
    await widget.app.updateSettings(baseUrl: url, token: widget.app.token);
    if (!mounted) return;
    showCapsuleToast(context, '已切换到 $url');
    await _load(refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rows = _onlySuspicious ? _users.where((u) => u.suspicious).toList() : _users;
    final suspicious = _users.where((u) => u.suspicious).length;
    final updated = _updatedAt == null
        ? ''
        : _fromCache
            ? ' · 上次数据 ${_timeLabel(_updatedAt!)}'
            : ' · 更新于 ${_timeLabel(_updatedAt!)}';

    return Scaffold(
      appBar: pageAppBar(
        context,
        '账号管理',
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : () => _load(refresh: true),
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(silent: true, refresh: true),
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: <Widget>[
            Text(
              '$_total 个用户 · $suspicious 个疑似废弃$updated',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (_partial) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                '部分统计没取到（Synapse 超时），数字可能偏小',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                FilterChip(
                  label: const Text('全部'),
                  selected: !_onlySuspicious,
                  onSelected: (_) => setState(() => _onlySuspicious = false),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('疑似废弃'),
                  selected: _onlySuspicious,
                  onSelected: (_) => setState(() => _onlySuspicious = true),
                ),
                const Spacer(),
                if (_loading)
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
            const SizedBox(height: 12),
            if (_error != null && _users.isEmpty)
              SectionError(
                title: '账号列表没读到',
                message: _error!,
                onRetry: () => _load(),
                action: AddressSwitchButton(
                  currentBaseUrl: widget.app.baseUrl,
                  onSwitch: _switchAddress,
                ),
              ),
            if (_error != null && _users.isNotEmpty)
              SectionError(
                title: '这次没更新成功',
                message: '$_error!\n下面显示的是上次读到的数据，点「重试」再拉一次。',
                onRetry: () => _load(),
                action: AddressSwitchButton(
                  currentBaseUrl: widget.app.baseUrl,
                  onSwitch: _switchAddress,
                ),
              ),
            if (_error == null && !_loading && rows.isEmpty)
              const EmptyCard(text: '没有符合条件的账号'),
            if (rows.isNotEmpty)
              Card.outlined(
                child: Column(
                  children: <Widget>[
                    for (var i = 0; i < rows.length; i++) ...<Widget>[
                      if (i > 0) const Divider(height: 1, indent: 72),
                      _UserTile(
                        user: rows[i],
                        onTap: () async {
                          await Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => AdminUserPage(api: widget.app.api, userId: rows[i].userId),
                            ),
                          );
                          if (mounted) reloadSoon(this, _load);
                        },
                      ),
                    ],
                  ],
                ),
              ),
            if (_loadingMore)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
              ),
            if (!_loadingMore && _nextFrom == null && rows.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('全部 $_total 个都在这里了',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            const SizedBox(height: 16),
            Text(
              '「疑似废弃」= 没有房间 / 没发过消息 / 没登录过 / 60 天没活跃，占两条及以上。房主永远不会被标废弃。',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

String _timeLabel(DateTime at) {
  final diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  return '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
}

class _UserTile extends StatelessWidget {
  const _UserTile({required this.user, required this.onTap});

  final AdminUser user;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bad = user.suspicious;
    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: bad ? scheme.errorContainer : scheme.secondaryContainer,
        foregroundColor: bad ? scheme.onErrorContainer : scheme.onSecondaryContainer,
        child: Text(user.initial),
      ),
      title: Row(
        children: <Widget>[
          Flexible(child: Text(user.displayName, overflow: TextOverflow.ellipsis)),
          if (user.isOwner) _Badge(text: '房主', tone: scheme.tertiaryContainer, onTone: scheme.onTertiaryContainer),
          if (user.isBot) _Badge(text: '机器人', tone: scheme.secondaryContainer, onTone: scheme.onSecondaryContainer),
          if (user.deactivated) _Badge(text: '已禁用', tone: scheme.errorContainer, onTone: scheme.onErrorContainer),
        ],
      ),
      subtitle: Text('${user.shortId} · ${user.meta}', maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right_rounded),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.tone, required this.onTone});

  final String text;
  final Color tone;
  final Color onTone;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: tone, borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: TextStyle(fontSize: 11, color: onTone)),
    );
  }
}

/// 单个账号：信息 + 六个操作。
class AdminUserPage extends StatefulWidget {
  const AdminUserPage({super.key, required this.api, required this.userId});

  final ApiClient api;
  final String userId;

  @override
  State<AdminUserPage> createState() => _AdminUserPageState();
}

class _AdminUserPageState extends State<AdminUserPage> {
  AdminUserDetail? _user;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    try {
      final user = await widget.api.adminUserDetail(widget.userId);
      if (!mounted) return;
      setState(() {
        _user = user;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      debugPrint('拉账号详情失败：$e');
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _run(String label, Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    showBlocking(context, label);
    try {
      await action();
      if (!mounted) return;
      Navigator.of(context).pop();
      showCapsuleToast(context, '$label成功');
      await _load(silent: true);
    } on ApiException catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      showCapsuleToast(context, e.message, isError: true);
    } catch (e) {
      debugPrint('$label失败：$e');
      if (!mounted) return;
      Navigator.of(context).pop();
      showCapsuleToast(context, '$label失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword() async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重置密码'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '新密码（至少 6 位）'),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('重置'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.isEmpty) return;
    await _run('重置密码', () => widget.api.adminSetPassword(widget.userId, value));
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: _user?.displayName ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('改显示名'),
        content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: '显示名')),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(controller.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.trim().isEmpty) return;
    await _run('改显示名', () => widget.api.adminSetDisplayname(widget.userId, value.trim()));
  }

  Future<void> _toggleAdmin(bool admin) async {
    await _run(admin ? '设为管理员' : '取消管理员', () => widget.api.adminSetAdmin(widget.userId, admin));
  }

  Future<void> _toggleDisabled(bool disabled) async {
    final ok = await confirmAction(
      context,
      title: disabled ? '禁用这个账号？' : '恢复这个账号？',
      message: disabled
          ? '禁用只是停用：聊天记录和房间都还在，随时能恢复。'
          : '恢复后这个账号可以重新登录。',
      confirmText: disabled ? '禁用' : '恢复',
      destructive: disabled,
    );
    if (!ok) return;
    await _run(disabled ? '禁用' : '恢复',
        () => disabled ? widget.api.adminDisable(widget.userId) : widget.api.adminEnable(widget.userId));
  }

  Future<void> _delete() async {
    final controller = TextEditingController();
    final typed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个账号？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text('删除会抹掉数据，不能恢复。要删就原样输入一遍这个账号的 id：'),
            const SizedBox(height: 8),
            SelectableText(widget.userId, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(labelText: '输入上面的 id'),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (typed == null) return;
    if (typed != widget.userId) {
      if (!mounted) return;
      showCapsuleToast(context, '输入的 id 对不上，没有删除', isError: true);
      return;
    }
    await _run('删除账号', () => widget.api.adminDeleteUser(widget.userId));
    if (mounted && _user != null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final user = _user;

    return Scaffold(
      appBar: pageAppBar(context, user?.displayName ?? '账号'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: <Widget>[
          if (_error != null)
            SectionError(title: '账号详情没读到', message: _error!, onRetry: () => _load())
          else if (user == null)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
          else ...<Widget>[
            SectionLabel('账号'),
            Card.outlined(
              child: Column(
                children: <Widget>[
                  _Row(label: '显示名', value: user.displayName),
                  _Row(label: 'user_id', value: user.userId, selectable: true),
                  _Row(label: '注册时间', value: user.createdAt ?? '未知'),
                  _Row(label: '最后活跃', value: user.lastSeenAt ?? '从未登录'),
                  _Row(label: '房间', value: '${user.roomCount} 个'),
                  _Row(label: '消息', value: user.messageCount == null ? '统计不到' : '${user.messageCount} 条'),
                  _Row(label: '管理员', value: user.isAdmin ? '是' : '不是'),
                  _Row(label: '状态', value: user.deactivated ? '已禁用' : '正常'),
                ],
              ),
            ),
            if (user.flags.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Card.filled(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    '疑似废弃：${user.flags.join(' / ')}',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 20),
            SectionLabel('能做什么'),
            Card.outlined(
              child: Column(
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.password_rounded),
                    title: const Text('重置密码'),
                    subtitle: const Text('会同时踢掉已登录的设备'),
                    onTap: user.isOwner || _busy ? null : _resetPassword,
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.badge_rounded),
                    title: const Text('改显示名'),
                    onTap: _busy ? null : _rename,
                  ),
                  const Divider(height: 1, indent: 56),
                  SwitchListTile(
                    secondary: const Icon(Icons.shield_rounded),
                    title: const Text('管理员'),
                    subtitle: Text(user.isOwner ? '房主天然是管理员' : '开起来能进 Synapse 管理后台'),
                    value: user.isAdmin,
                    onChanged: user.isOwner || _busy ? null : _toggleAdmin,
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: Icon(Icons.pause_circle_rounded, color: scheme.tertiary),
                    title: Text(user.deactivated ? '恢复这个账号' : '禁用这个账号'),
                    subtitle: const Text('禁用不删数据，随时能恢复'),
                    onTap: user.isOwner || _busy ? null : () => _toggleDisabled(!user.deactivated),
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: Icon(Icons.delete_forever_rounded, color: scheme.error),
                    title: Text('删除这个账号', style: TextStyle(color: scheme.error)),
                    subtitle: const Text('不可恢复，要手动输入 id 确认'),
                    onTap: user.isOwner || _busy ? null : _delete,
                  ),
                ],
              ),
            ),
            if (user.isOwner)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '这是房主账号，所有危险操作都被后端挡住了。',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value, this.selectable = false});

  final String label;
  final String value;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 78,
            child: Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: selectable
                ? SelectableText(value, style: theme.textTheme.bodyMedium)
                : Text(value, style: theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}