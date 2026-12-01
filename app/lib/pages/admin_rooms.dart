import 'package:flutter/material.dart';

import '../admin_cache.dart';
import '../api/console.dart';
import '../app_state.dart';
import '../widgets/ui.dart';

/// 群聊管理：一页一页拉，进页面先用上次的数据顶着。
class AdminRoomsPage extends StatefulWidget {
  const AdminRoomsPage({super.key, required this.app});

  final AppState app;

  @override
  State<AdminRoomsPage> createState() => _AdminRoomsPageState();
}

class _AdminRoomsPageState extends State<AdminRoomsPage> {
  static const int _pageSize = 50;

  final ScrollController _scroll = ScrollController();
  List<AdminRoom> _rooms = const <AdminRoom>[];
  int _total = 0;
  int? _nextFrom;
  bool _partial = false;
  String? _error;
  bool _loading = false;
  bool _loadingMore = false;
  bool _onlySuspicious = false;
  bool _selecting = false;
  final Set<String> _selected = <String>{};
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
    if (position.pixels >= position.maxScrollExtent - 240) _loadMore();
  }

  Future<void> _boot() async {
    final cached = await AdminCache.loadRooms();
    if (!mounted) return;
    if (cached != null && cached.rows.isNotEmpty) {
      setState(() {
        _rooms = _sort(cached.rows);
        _total = cached.total;
        _updatedAt = cached.at;
        _fromCache = true;
      });
    }
    await _load(silent: cached != null && cached.rows.isNotEmpty);
  }

  /// 有名字的排前面，再按人数、消息数：一眼看到活跃的群。
  static List<AdminRoom> _sort(List<AdminRoom> rows) {
    final copy = <AdminRoom>[...rows];
    copy.sort((a, b) {
      final rank = a.sortRank.compareTo(b.sortRank);
      if (rank != 0) return rank;
      final byMembers = b.members.compareTo(a.members);
      if (byMembers != 0) return byMembers;
      return (b.messages ?? 0).compareTo(a.messages ?? 0);
    });
    return copy;
  }

  Future<void> _load({bool silent = false, bool refresh = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      if (!silent) _error = null;
    });
    try {
      final page = await widget.app.api.adminRooms(limit: _pageSize, from: 0, refresh: refresh);
      if (!mounted) return;
      setState(() {
        _rooms = _sort(page.rooms);
        _total = page.total;
        _nextFrom = page.nextFrom;
        _partial = page.partial;
        _error = null;
        _updatedAt = DateTime.now();
        _fromCache = false;
        _loading = false;
      });
      await AdminCache.saveRooms(page);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      debugPrint('拉房间列表失败：$e');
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
      final page = await widget.app.api.adminRooms(limit: _pageSize, from: from);
      if (!mounted) return;
      setState(() {
        _rooms = <AdminRoom>[..._rooms, ...page.rooms];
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
    final suspicious = _rooms.where((r) => r.suspicious).length;
    final rows = _onlySuspicious ? _rooms.where((r) => r.suspicious).toList() : _rooms;
    final updated = _updatedAt == null
        ? ''
        : _fromCache
            ? ' · 上次数据 ${_clock(_updatedAt!)}'
            : ' · 更新于 ${_clock(_updatedAt!)}';

    return Scaffold(
      appBar: pageAppBar(
        context,
        _selecting ? '已选 ${_selected.length} 个房间' : '群聊管理',
        actions: <Widget>[
          if (_selecting) ...<Widget>[
            TextButton(
              onPressed: () {
                setState(() {
                  final selectable = _rooms.where((r) => !r.protected).map((r) => r.roomId).toSet();
                  if (_selected.length == selectable.length) {
                    _selected.clear();
                  } else {
                    _selected
                      ..clear()
                      ..addAll(selectable);
                  }
                });
              },
              child: Text(_selected.length == _rooms.where((r) => !r.protected).length ? '全不选' : '全选'),
            ),
            TextButton(
              onPressed: () => setState(() {
                _selecting = false;
                _selected.clear();
              }),
              child: const Text('取消'),
            ),
          ],
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : () => _load(refresh: true),
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      bottomNavigationBar: !_selecting
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: _selected.isEmpty ? null : _batchDissolve,
                  icon: const Icon(Icons.delete_sweep_rounded),
                  label: Text('解散选中的 ${_selected.length} 个'),
                ),
              ),
            ),
      body: RefreshIndicator(
        onRefresh: () => _load(silent: true, refresh: true),
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: <Widget>[
            Text(
              '$_total 个房间 · $suspicious 个疑似废弃$updated',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (_partial) ...<Widget>[
              const SizedBox(height: 6),
              Text('部分统计没取到（Synapse 超时），数字可能偏小',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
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
            if (_error != null && _rooms.isEmpty)
              SectionError(
                title: '房间列表没读到',
                message: _error!,
                onRetry: () => _load(),
                action: AddressSwitchButton(
                  currentBaseUrl: widget.app.baseUrl,
                  onSwitch: _switchAddress,
                ),
              ),
            if (_error != null && _rooms.isNotEmpty)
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
              const EmptyCard(text: '没有符合条件的房间'),
            if (rows.isNotEmpty)
              Card.outlined(
                child: Column(
                  children: <Widget>[
                    for (var i = 0; i < rows.length; i++) ...<Widget>[
                      if (i > 0) const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: _selecting && !rows[i].protected
                            ? Icon(
                                _selected.contains(rows[i].roomId)
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: _selected.contains(rows[i].roomId) ? scheme.primary : scheme.onSurfaceVariant,
                              )
                            : Icon(
                                rows[i].protected
                                    ? Icons.lock_rounded
                                    : (rows[i].suspicious ? Icons.cleaning_services_rounded : Icons.forum_rounded),
                                color: rows[i].protected
                                    ? scheme.onSurfaceVariant
                                    : (rows[i].suspicious ? scheme.error : scheme.primary),
                              ),
                        title: Text(rows[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          rows[i].protected ? '${rows[i].meta} · ${rows[i].protectedReason}' : rows[i].meta,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: rows[i].protected
                            ? Text('🔒 保护',
                                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
                            : const Icon(Icons.chevron_right_rounded),
                        onLongPress: rows[i].protected
                            ? null
                            : () => setState(() {
                                  _selecting = true;
                                  _selected.add(rows[i].roomId);
                                }),
                        onTap: () async {
                          if (_selecting) {
                            if (rows[i].protected) {
                              showCapsuleToast(context, '受保护房间：${rows[i].protectedReason}', isError: true);
                              return;
                            }
                            setState(() {
                              if (!_selected.remove(rows[i].roomId)) _selected.add(rows[i].roomId);
                            });
                            return;
                          }
                          await Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => AdminRoomPage(api: widget.app.api, roomId: rows[i].roomId),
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
              '「疑似废弃」= 没有消息 / 没有成员 / 只有一个人 / 90 天没消息 / 房间名乱码，占一条就算。',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
  Future<void> _batchDissolve() async {
    final targets = _rooms.where((r) => _selected.contains(r.roomId) && !r.protected).toList();
    if (targets.isEmpty) return;
    final totalMembers = targets.fold<int>(0, (sum, r) => sum + r.members);
    final preview = targets.length <= 3
        ? targets.map((r) => '${r.title} (${r.members})').join(' · ')
        : '${targets.take(3).map((r) => '${r.title} (${r.members})').join(' · ')} 等 ${targets.length} 个';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('解散 ${targets.length} 个房间？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('会踢出共 $totalMembers 人：'),
            const SizedBox(height: 6),
            Text(preview),
            const SizedBox(height: 12),
            const Text('解散后不可再加入，聊天数据保留。'),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          _HoldButton(label: '按住 1.5 秒解散', onDone: () => Navigator.of(ctx).pop(true)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    showBlocking(context, '正在解散 ${targets.length} 个房间…');
    List<Map<String, dynamic>> results;
    try {
      results = await widget.app.api.adminBatchDissolve(targets.map((r) => r.roomId).toList());
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    if (!mounted) return;

    final failed = results.where((r) => r['status'] == 'failed').toList();
    final okCount = results.where((r) => r['status'] == 'ok').length;
    final skipped = results.where((r) => r['status'] == 'skipped').length;
    setState(() {
      _selecting = false;
      _selected.clear();
    });
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('完成：$okCount 个成功${failed.isEmpty ? '' : '，${failed.length} 个失败'}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (skipped > 0) Text('跳过 $skipped 个（受保护）'),
            for (final f in failed)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${f['roomId']} — ${f['error'] ?? '失败'}',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('完成')),
        ],
      ),
    );
    await _load(refresh: true);
  }

}

String _clock(DateTime at) {
  final diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  return '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
}

class AdminRoomPage extends StatefulWidget {
  const AdminRoomPage({super.key, required this.api, required this.roomId});

  final ApiClient api;
  final String roomId;

  @override
  State<AdminRoomPage> createState() => _AdminRoomPageState();
}

class _AdminRoomPageState extends State<AdminRoomPage> {
  AdminRoomDetail? _room;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    try {
      final room = await widget.api.adminRoomDetail(widget.roomId);
      if (!mounted) return;
      setState(() {
        _room = room;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      debugPrint('拉房间详情失败：$e');
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _run(String label, Future<void> Function() action, {bool close = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    showBlocking(context, label);
    try {
      await action();
      if (!mounted) return;
      Navigator.of(context).pop();
      showCapsuleToast(context, '$label成功');
      if (close) {
        Navigator.of(context).pop();
        return;
      }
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

  Future<void> _rename() async {
    final controller = TextEditingController(text: _room?.rawName ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('改房间名'),
        content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: '房间名')),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(controller.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.trim().isEmpty) return;
    await _run('改房间名', () => widget.api.adminRenameRoom(widget.roomId, value.trim()));
  }

  Future<void> _purge() async {
    final ok = await confirmAction(
      context,
      title: '清空这个房间的历史？',
      message: '会把房间里的消息从服务器上清掉，房间本身还在。动作不可撤销。',
      confirmText: '清空',
      destructive: true,
    );
    if (!ok) return;
    await _run('清空历史', () => widget.api.adminPurgeRoom(widget.roomId));
  }

  Future<void> _dissolve() async {
    final room = _room;
    if (room == null) return;
    if (room.protected) {
      showCapsuleToast(context, '受保护房间：${room.protectedReason}', isError: true);
      return;
    }

    final names = room.memberList.map((m) => m.displayName).toList();
    final preview = names.isEmpty
        ? '没有其他成员'
        : (names.length <= 3 ? names.join('、') : '${names.take(3).join('、')} 等 ${names.length} 人');

    final timeBits = <String>[
      if (room.createdAt != null) '建立于 ${room.createdAt}',
      if (room.lastMessageAt != null) '最近活跃 ${room.lastMessageAt}',
    ];

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text('解散「${room.title}」？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('${room.members} 名成员会被踢出：', style: Theme.of(ctx).textTheme.bodyMedium),
              const SizedBox(height: 6),
              Text(preview, style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(color: scheme.onSurface)),
              if (timeBits.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                Text(timeBits.join(' · '), style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
              const SizedBox(height: 12),
              Text(
                '解散后这个房间不可再加入，但聊天数据会保留。',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
            _HoldButton(
              label: '按住 1.5 秒解散',
              onDone: () => Navigator.of(ctx).pop(true),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _run('解散房间', () => widget.api.adminDissolveRoom(widget.roomId), close: true);
  }

  Future<void> _kick(RoomMember member) async {
    final ok = await confirmAction(
      context,
      title: '把 ${member.displayName} 踢出房间？',
      message: '踢出去之后对方还能重新进来（房间不是公开的话需要邀请）。',
      confirmText: '踢出',
      destructive: true,
    );
    if (!ok) return;
    await _run('踢出成员', () => widget.api.adminKick(widget.roomId, member.userId));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final room = _room;

    return Scaffold(
      appBar: pageAppBar(context, room?.title ?? '房间'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: <Widget>[
          if (_error != null)
            SectionError(title: '房间详情没读到', message: _error!, onRetry: () => _load())
          else if (room == null)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
          else ...<Widget>[
            SectionLabel('房间'),
            Card.outlined(
              child: Column(
                children: <Widget>[
                  _KV(label: '房间名', value: room.title),
                  _KV(label: 'room_id', value: room.roomId, selectable: true),
                  _KV(label: '人数', value: '${room.members} 人'),
                  _KV(label: '消息', value: room.messages == null ? '统计不到' : '${room.messages} 条'),
                  _KV(label: '媒体', value: room.mediaCount == null ? '无法估算' : '${room.mediaCount} 个'),
                  _KV(label: '最后消息', value: room.lastMessageAt ?? '没有消息'),
                  _KV(label: '创建时间', value: room.createdAt ?? '未知'),
                ],
              ),
            ),
            if (room.flags.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Card.filled(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    '疑似废弃：${room.flags.join(' / ')}',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 20),
            SectionLabel('成员（${room.memberList.length}）'),
            Card.outlined(
              child: Column(
                children: <Widget>[
                  for (var i = 0; i < room.memberList.length; i++) ...<Widget>[
                    if (i > 0) const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: scheme.secondaryContainer,
                        foregroundColor: scheme.onSecondaryContainer,
                        child: Text(room.memberList[i].displayName.isEmpty
                            ? '?'
                            : (room.memberList[i].displayName.isEmpty ? '?' : room.memberList[i].displayName.substring(0, 1))),
                      ),
                      title: Text(room.memberList[i].displayName),
                      subtitle: Text(room.memberList[i].shortId),
                      trailing: room.memberList[i].isOwner
                          ? Text('房主', style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary))
                          : IconButton(
                              tooltip: '踢出',
                              onPressed: _busy ? null : () => _kick(room.memberList[i]),
                              icon: const Icon(Icons.person_remove_rounded),
                            ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
            SectionLabel('能做什么'),
            Card.outlined(
              child: Column(
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.drive_file_rename_outline_rounded),
                    title: const Text('改房间名'),
                    onTap: _busy ? null : _rename,
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: Icon(Icons.cleaning_services_rounded, color: scheme.tertiary),
                    title: const Text('清空历史'),
                    subtitle: const Text('消息清掉，房间还在'),
                    onTap: _busy ? null : _purge,
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: Icon(Icons.delete_forever_rounded, color: scheme.error),
                    title: Text('解散房间', style: TextStyle(color: scheme.error)),
                    subtitle: Text('不可恢复 · 预计释放 ${room.freeEstimate}'),
                    onTap: _busy ? null : _dissolve,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _KV extends StatelessWidget {
  const _KV({required this.label, required this.value, this.selectable = false});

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

class _HoldButton extends StatefulWidget {
  const _HoldButton({required this.label, required this.onDone});

  final String label;
  final VoidCallback onDone;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onDone();
      }
    });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _start() {
    _c.forward(from: 0);
  }

  void _cancel() {
    if (_c.value < 0.999 && _c.isAnimating) {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTapDown: (_) => _start(),
      onTapUp: (_) => _cancel(),
      onTapCancel: _cancel,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          return Container(
            width: 150,
            height: 40,
            decoration: BoxDecoration(
              color: Color.lerp(scheme.errorContainer, scheme.error, _c.value),
              borderRadius: BorderRadius.circular(20),
            ),
            alignment: Alignment.center,
            child: Text(
              widget.label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color.lerp(scheme.onErrorContainer, scheme.onError, _c.value),
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          );
        },
      ),
    );
  }
}
