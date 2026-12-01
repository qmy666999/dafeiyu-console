import 'dart:async';

import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../widgets/ui.dart';

/// 定时任务：让大肥鱼按点 / 按间隔在某个房间说句话。
class TasksPage extends StatefulWidget {
  const TasksPage({super.key, required this.app});

  final AppState app;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<TaskInfo> _tasks = const <TaskInfo>[];
  List<({String id, String name})> _rooms = const <({String id, String name})>[];
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadRooms());
  }

  Future<void> _loadRooms() async {
    try {
      final page = await widget.app.api.adminRooms();
      final rooms = page.rooms;
      if (!mounted) return;
      setState(() => _rooms = rooms.map((r) => (id: r.roomId, name: r.title)).toList(growable: false));
    } catch (e) {
      debugPrint('读房间失败：$e');
    }
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await widget.app.api.tasks();
      if (!mounted) return;
      setState(() {
        _tasks = rows;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    }
  }

  Future<void> _toggle(TaskInfo task, bool value) async {
    try {
      await widget.app.api.updateTask(task.id, <String, dynamic>{'enabled': value});
      if (!mounted) return;
      showCapsuleToast(context, value ? '已打开：${task.name}' : '已暂停：${task.name}');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      showCapsuleToast(context, e.message, isError: true);
    }
  }

  Future<void> _runNow(TaskInfo task) async {
    showBlocking(context, '正在让它说话…');
    try {
      final message = await widget.app.api.runTask(task.id);
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, '${task.name} · $message');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, e.message, isError: true);
      await _load();
    }
  }

  Future<void> _delete(TaskInfo task) async {
    final yes = await confirmAction(
      context,
      title: '删掉这个任务？',
      message: '「${task.name}」删掉就不再跑了。',
      confirmText: '删除',
      destructive: true,
    );
    if (!yes) return;
    try {
      await widget.app.api.deleteTask(task.id);
      if (!mounted) return;
      showCapsuleToast(context, '已删除：${task.name}');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      showCapsuleToast(context, e.message, isError: true);
    }
  }

  Future<void> _edit({TaskInfo? task}) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _TaskDialog(app: widget.app, rooms: _rooms, task: task),
    );
    if (!mounted) return;
    if (changed == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: pageAppBar(
        context,
        '定时任务',
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _busy ? null : _load,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.add_alarm_rounded),
        label: const Text('新任务'),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: <Widget>[
            Text(
              '任务由控制台后端到点执行，App 关掉也会跑。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            if (_error != null)
              SectionError(message: _error!, onRetry: _load)
            else if (_busy && _tasks.isEmpty)
              const Padding(padding: EdgeInsets.symmetric(vertical: 40), child: Center(child: CircularProgressIndicator()))
            else if (_tasks.isEmpty)
              const EmptyCard(text: '还没有任务。点右下角「新任务」加一个。')
            else
              ..._tasks.map(
                (task) => Card.outlined(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 6, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(task.name, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                            ),
                            Switch(value: task.enabled, onChanged: (v) => _toggle(task, v)),
                          ],
                        ),
                        Text(
                          '${task.scheduleLabel} · ${task.roomName}',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 4),
                        Text('下次：${task.nextRunLabel}', style: theme.textTheme.bodySmall),
                        if (task.lastResult.isNotEmpty)
                          Text(
                            '上次：${task.lastResult}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: task.lastResult.startsWith('成功')
                                  ? theme.colorScheme.onSurfaceVariant
                                  : theme.colorScheme.error,
                            ),
                          ),
                        Row(
                          children: <Widget>[
                            TextButton.icon(
                              onPressed: () => _runNow(task),
                              icon: const Icon(Icons.play_arrow_rounded, size: 18),
                              label: const Text('现在跑一次'),
                            ),
                            TextButton(onPressed: () => _edit(task: task), child: const Text('编辑')),
                            const Spacer(),
                            IconButton(
                              tooltip: '删除',
                              onPressed: () => _delete(task),
                              icon: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TaskDialog extends StatefulWidget {
  const _TaskDialog({required this.app, required this.rooms, this.task});

  final AppState app;
  final List<({String id, String name})> rooms;
  final TaskInfo? task;

  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late final TextEditingController _name;
  late final TextEditingController _text;
  late final TextEditingController _at;
  String _type = 'daily';
  String? _roomId;
  int _minutes = 60;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final task = widget.task;
    _name = TextEditingController(text: task?.name ?? '');
    _text = TextEditingController(text: task?.text ?? '');
    _at = TextEditingController(text: '09:00');
    final named = widget.rooms.where((r) => !r.name.startsWith('!')).toList();
    final pool = named.isNotEmpty ? named : widget.rooms;
    _roomId = task?.roomId ?? (pool.isNotEmpty ? pool.first.id : null);
  }

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    _at.dispose();
    super.dispose();
  }

  Map<String, dynamic> _schedule() {
    switch (_type) {
      case 'every':
        return <String, dynamic>{'type': 'every', 'minutes': _minutes};
      case 'once':
        return <String, dynamic>{'type': 'once', 'at': _at.text.trim()};
      default:
        return <String, dynamic>{'type': 'daily', 'at': _at.text.trim()};
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final text = _text.text.trim();
    if (name.isEmpty || text.isEmpty || _roomId == null) {
      setState(() => _error = '名字、内容和房间都得填');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final room = widget.rooms.firstWhere((r) => r.id == _roomId, orElse: () => (id: _roomId!, name: _roomId!));
    try {
      if (widget.task == null) {
        await widget.app.api.createTask(
          name: name,
          roomId: room.id,
          roomName: room.name,
          text: text,
          schedule: _schedule(),
        );
      } else {
        await widget.app.api.updateTask(widget.task!.id, <String, dynamic>{
          'name': name,
          'text': text,
          'room_id': room.id,
          'room_name': room.name,
          'schedule': _schedule(),
        });
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.task == null ? '新任务' : '编辑任务'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(controller: _name, decoration: const InputDecoration(labelText: '名字', hintText: '比如 每天早上问候')),
            const SizedBox(height: 8),
            TextField(controller: _text, maxLines: 3, decoration: const InputDecoration(labelText: '说什么', hintText: '早上好，今天也要好好的')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _roomId,
              isDense: true,
              decoration: const InputDecoration(labelText: '发到哪个房间'),
              items: widget.rooms
                  .map((r) => DropdownMenuItem<String>(value: r.id, child: Text(r.name, overflow: TextOverflow.ellipsis)))
                  .toList(),
              onChanged: (v) => setState(() => _roomId = v),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _type,
              isDense: true,
              decoration: const InputDecoration(labelText: '多久一次'),
              items: const <DropdownMenuItem<String>>[
                DropdownMenuItem<String>(value: 'daily', child: Text('每天固定时间')),
                DropdownMenuItem<String>(value: 'every', child: Text('每隔一段时间')),
                DropdownMenuItem<String>(value: 'once', child: Text('只发一次')),
              ],
              onChanged: (v) => setState(() => _type = v ?? 'daily'),
            ),
            if (_type == 'every') ...<Widget>[
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: _minutes,
                isDense: true,
                decoration: const InputDecoration(labelText: '间隔（分钟）'),
                items: const <DropdownMenuItem<int>>[
                  DropdownMenuItem<int>(value: 15, child: Text('15 分钟')),
                  DropdownMenuItem<int>(value: 30, child: Text('30 分钟')),
                  DropdownMenuItem<int>(value: 60, child: Text('1 小时')),
                  DropdownMenuItem<int>(value: 180, child: Text('3 小时')),
                  DropdownMenuItem<int>(value: 720, child: Text('12 小时')),
                ],
                onChanged: (v) => setState(() => _minutes = v ?? 60),
              ),
            ] else ...<Widget>[
              const SizedBox(height: 8),
              TextField(
                controller: _at,
                decoration: InputDecoration(
                  labelText: _type == 'once' ? '时间（2026-12-02 09:00）' : '时间（HH:MM）',
                  hintText: _type == 'once' ? '2026-12-02 09:00' : '09:00',
                ),
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(onPressed: _saving ? null : () => Navigator.of(context).pop(false), child: const Text('取消')),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? '保存中…' : '保存')),
      ],
    );
  }
}
