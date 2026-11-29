import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../api/types.dart';
import '../widgets/ui.dart';

/// 大肥鱼性格：查看 / 编辑服务器上的人设正文（persona.md）。
///
/// 人设是机器人每次请求时读的文件，所以改完**下一条消息**就生效，不需要重启。
class PersonaPage extends StatefulWidget {
  const PersonaPage({super.key, required this.app});

  final AppState app;

  @override
  State<PersonaPage> createState() => _PersonaPageState();
}

class _PersonaPageState extends State<PersonaPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();

  PersonaInfo? _info;
  String _savedContent = '';
  bool _loading = true;
  bool _editing = false;
  bool _saving = false;
  String? _error;

  bool get _dirty => _editing && _controller.text != _savedContent;

  @override
  void initState() {
    super.initState();
    _load();
    _controller.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final info = await widget.app.api.persona();
      if (!mounted) return;
      setState(() {
        _info = info;
        _savedContent = info.content;
        _controller.text = info.content;
        _loading = false;
        _error = null;
        _editing = false;
      });
    } on ApiException catch (e) {
      debugPrint('读人设失败：${e.message}');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  void _startEdit() {
    setState(() {
      _editing = true;
      _controller.text = _savedContent;
      _controller.selection = const TextSelection.collapsed(offset: 0);
    });
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    _focus.requestFocus();
  }

  void _cancelEdit() {
    setState(() {
      _editing = false;
      _controller.text = _savedContent;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      showCapsuleToast(context, '人设不能为空', isError: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final info = await widget.app.api.savePersona(text);
      if (!mounted) return;
      setState(() {
        _info = info;
        _savedContent = info.content;
        _controller.text = info.content;
        _editing = false;
        _saving = false;
      });
      showCapsuleToast(context, '已保存，下一条消息生效');
    } on ApiException catch (e) {
      debugPrint('保存人设失败：${e.message}');
      if (!mounted) return;
      setState(() => _saving = false);
      showCapsuleToast(context, '没保存：${e.message}', isError: true);
    }
  }

  Future<void> _reset() async {
    final ok = await confirmAction(
      context,
      title: '恢复默认人设？',
      message: '会恢复成内置的默认人设，当前的会先备份。确定？',
      confirmText: '恢复默认',
      destructive: true,
    );
    if (!ok || !mounted) return;

    setState(() => _saving = true);
    try {
      final info = await widget.app.api.resetPersona();
      if (!mounted) return;
      setState(() {
        _info = info;
        _savedContent = info.content;
        _controller.text = info.content;
        _editing = false;
        _saving = false;
      });
      showCapsuleToast(context, '已恢复默认人设');
    } on ApiException catch (e) {
      debugPrint('恢复默认人设失败：${e.message}');
      if (!mounted) return;
      setState(() => _saving = false);
      showCapsuleToast(context, '没恢复：${e.message}', isError: true);
    }
  }

  Future<void> _handleBack() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    final leave = await confirmAction(
      context,
      title: '改动还没保存',
      message: '要放弃这次改的内容吗？',
      cancelText: '继续编辑',
      confirmText: '放弃',
      destructive: true,
    );
    if (leave && mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBack();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: scheme.surface,
          surfaceTintColor: Colors.transparent,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _handleBack,
          ),
          title: Text(
            '大肥鱼性格',
            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
          actions: <Widget>[
            if (!_loading && _error == null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _editing
                    ? TextButton(
                        onPressed: _saving ? null : _cancelEdit,
                        child: const Text('完成'),
                      )
                    : TextButton.icon(
                        onPressed: _startEdit,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('编辑'),
                      ),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? ListView(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                      children: <Widget>[
                        ErrorCard(message: _error!, onRetry: () => _load()),
                      ],
                    )
                  : RefreshIndicator(
                      onRefresh: () => _load(silent: true),
                      child: Column(
                        children: <Widget>[
                          Expanded(child: _body(theme)),
                          _bottomBar(theme),
                        ],
                      ),
                    ),
        ),
      ),
    );
  }

  Widget _body(ThemeData theme) {
    final scheme = theme.colorScheme;
    final info = _info;
    final count = _editing ? _controller.text.trim().length : (info?.length ?? 0);
    final clock = info?.clockLabel ?? '';

    final header = Row(
      children: <Widget>[
        Expanded(
          child: Text(
            clock.isEmpty ? '$count 字' : '$count 字 · 最后修改 $clock',
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        if (_editing)
          Text(
            '上限 20000 字',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
      ],
    );

    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: <Widget>[
        header,
        const SizedBox(height: 10),
        if (_editing)
          TextField(
            controller: _controller,
            focusNode: _focus,
            maxLines: null,
            minLines: 18,
            keyboardType: TextInputType.multiline,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: 'monospace',
              height: 1.5,
            ),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              alignLabelWithHint: true,
              hintText: '你是一只叫大肥鱼的小鱼……',
              helperText: '改完下一条消息就生效，不用重启大肥鱼',
            ),
          )
        else
          Card.outlined(
            margin: EdgeInsets.zero,
            color: scheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: SelectableText(
                info?.content ?? '',
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
              ),
            ),
          ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '改完下一条消息就生效，不用重启大肥鱼。',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            if (!_editing)
              IconButton(
                tooltip: '复制全文',
                icon: const Icon(Icons.copy_all_outlined, size: 18),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: info?.content ?? ''));
                  if (!mounted) return;
                  showCapsuleToast(context, '已复制全文');
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _bottomBar(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5))),
      ),
      child: Row(
        children: <Widget>[
          if (!_editing)
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _saving ? null : _reset,
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: const Text('恢复默认'),
              ),
            )
          else
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : _cancelEdit,
                child: const Text('取消'),
              ),
            ),
          const SizedBox(width: 12),
          if (_editing)
            Expanded(
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined, size: 18),
                label: Text(_saving ? '保存中' : '保存'),
              ),
            )
          else
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: _saving ? null : () => _load(silent: true),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('刷新'),
              ),
            ),
        ],
      ),
    );
  }
}
