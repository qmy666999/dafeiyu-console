import 'package:flutter/material.dart';

import '../api/console.dart';
import '../widgets/ui.dart';

/// 群聊管理：一页列表 + 点进去看单个房间。
class AdminRoomsPage extends StatefulWidget {
  const AdminRoomsPage({super.key, required this.api});

  final ApiClient api;

  @override
  State<AdminRoomsPage> createState() => _AdminRoomsPageState();
}

class _AdminRoomsPageState extends State<AdminRoomsPage> {
  List<AdminRoom> _rooms = const <AdminRoom>[];
  String? _error;
  bool _loading = true;
  bool _onlySuspicious = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final rows = await widget.api.adminRooms(refresh: true);
      // 有名字的排前面，再按人数、消息数：一眼看到活跃的群。
      rows.sort((a, b) {
        final rank = a.sortRank.compareTo(b.sortRank);
        if (rank != 0) return rank;
        final byMembers = b.members.compareTo(a.members);
        if (byMembers != 0) return byMembers;
        return (b.messages ?? 0).compareTo(a.messages ?? 0);
      });
      if (!mounted) return;
      setState(() {
        _rooms = rows;
        _error = null;
        _loading = false;
      });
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final suspicious = _rooms.where((r) => r.suspicious).length;
    final rows = _onlySuspicious ? _rooms.where((r) => r.suspicious).toList() : _rooms;

    return Scaffold(
      appBar: pageAppBar(
        context,
        '群聊管理',
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : () => _load(),
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(silent: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: <Widget>[
            Text(
              '${_rooms.length} 个房间 · $suspicious 个疑似废弃',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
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
              ],
            ),
            const SizedBox(height: 12),
            if (_error != null)
              SectionError(title: '房间列表没读到', message: _error!, onRetry: () => _load()),
            if (_error == null && !_loading && rows.isEmpty) const EmptyCard(text: '没有符合条件的房间'),
            if (_error == null)
              Card.outlined(
                child: Column(
                  children: <Widget>[
                    for (var i = 0; i < rows.length; i++) ...<Widget>[
                      if (i > 0) const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: Icon(
                          rows[i].suspicious ? Icons.cleaning_services_rounded : Icons.forum_rounded,
                          color: rows[i].suspicious ? scheme.error : scheme.primary,
                        ),
                        title: Text(rows[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(rows[i].meta, maxLines: 2, overflow: TextOverflow.ellipsis),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () async {
                          await Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => AdminRoomPage(api: widget.api, roomId: rows[i].roomId),
                            ),
                          );
                          if (mounted) reloadSoon(this, _load);
                        },
                      ),
                    ],
                  ],
                ),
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

  Future<void> _delete() async {
    final expect = _room?.rawName.isNotEmpty == true ? _room!.rawName : _room!.name;
    final controller = TextEditingController();
    final typed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解散这个房间？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('消息 ${_room?.messages ?? '未知'} 条 · 媒体 ${_room?.mediaCount ?? '未知'} 个 · 预计释放 ${_room?.freeEstimate ?? '无法估算'}'),
            const SizedBox(height: 8),
            const Text('解散会踢掉所有人并把房间删掉，不可恢复。要解散就原样输入房间名：'),
            const SizedBox(height: 8),
            SelectableText(expect, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(labelText: '输入房间名'),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('解散'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (typed == null) return;
    if (typed != expect) {
      if (!mounted) return;
      showCapsuleToast(context, '房间名对不上，没有解散，没有删', isError: true);
      return;
    }
    await _run('解散房间', () => widget.api.adminDeleteRoom(widget.roomId, typed), close: true);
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
                    onTap: _busy ? null : _delete,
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
