import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../switching.dart';
import '../vision.dart';
import '../widgets/ui.dart';
import 'providers.dart';

/// 状态页里的「模型」区块：分段切本机模型 / 供应商，标题行右侧是新增按钮。
///
/// 它只是页面里的一段，不自己带 Scaffold、不自己滚动——滚动交给外面的状态页，
/// 这样下拉刷新、顶部细进度条、跨区块滚动都不打架。
class ModelsSection extends StatefulWidget {
  const ModelsSection({
    super.key,
    required this.app,
    required this.switching,
    required this.active,
  });

  final AppState app;
  final SwitchingState switching;
  final bool active;

  @override
  State<ModelsSection> createState() => ModelsSectionState();
}

class ModelsSectionState extends State<ModelsSection> {
  Set<String>? _collapsed;
  List<ModelInfo> _models = const <ModelInfo>[];
  String? _current;
  String? _error;
  bool _starting = true;

  bool _pulling = false;
  String? _pullTarget;
  PullProgress? _progress;

  /// 本机供应商（kind=本机）的 id：点本机模型时切到它下面。
  String? _localProviderId;
  String? _localProviderName;

  /// 0 = 本机模型，1 = 供应商。
  int _segment = 0;
  final GlobalKey<ProvidersViewState> _providersKey = GlobalKey<ProvidersViewState>();

  @override
  void initState() {
    super.initState();
    unawaited(_loadCollapsed());
    _load();
  }

  @override
  void didUpdateWidget(covariant ModelsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load(silent: true);
  }

  bool get _busy => _pulling || _starting;

  /// 切到供应商分段（「换」按钮会用）。
  void showProviders() {
    if (_segment == 1) return;
    setState(() => _segment = 1);
  }

  /// 刷新本机模型（下拉刷新 / 右上 ⟳ 会调）。
  Future<void> reload({bool silent = true}) => _load(silent: silent);

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _starting = true;
      });
    }
    try {
      final api = widget.app.api;
      final models = await api.models();
      String? current;
      try {
        current = (await api.bot()).model;
      } catch (e) {
        debugPrint('读取当前模型失败（列表仍可显示）：$e');
      }
      // 本机模型列表点一下要落到「本机供应商」上，不然当前在云端时会切不过去
      String? localId;
      String? localName;
      try {
        for (final p in await api.providers()) {
          if (p.isLocal) {
            localId = p.id;
            localName = p.name;
            break;
          }
        }
      } catch (e) {
        debugPrint('读取供应商列表失败（本机切换退回复位方式）：$e');
      }
      if (!mounted) return;
      setState(() {
        _models = models;
        _localProviderId = localId;
        _localProviderName = localName;
        if (current != null) _current = current;
        _error = null;
      });
    } on ApiException catch (e) {
      debugPrint('读取模型列表失败：$e');
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      debugPrint('读取模型列表失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _error = '读取模型列表失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _starting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onProviders = _segment == 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '模型',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 10),
            _SegmentBar(
              value: _segment,
              labels: const <String>['本机模型', '供应商'],
              onChanged: (next) {
                if (next == _segment) return;
                setState(() => _segment = next);
              },
            ),
            const Spacer(),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      if (onProviders) {
                        _providersKey.currentState?.openAdd();
                      } else {
                        _openPullSheet();
                      }
                    },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(
                onProviders ? '＋ 新增供应商' : '＋ 下载模型',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: _busy
                      ? theme.colorScheme.onSurfaceVariant
                      : theme.colorScheme.primary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        AnimatedBuilder(
          animation: widget.switching,
          builder: (context, _) {
            return onProviders
                ? ProvidersView(
                    key: _providersKey,
                    app: widget.app,
                    switching: widget.switching,
                    active: widget.active && onProviders,
                  )
                : _localBody(theme);
          },
        ),
      ],
    );
  }

  Widget _localBody(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_error != null)
          SectionError(
            message: _error!,
            onRetry: () => _load(),
            title: '模型列表没读到',
          ),
        if (_pulling) ...<Widget>[
          _progressCard(theme),
          const SizedBox(height: 10),
        ],
        _listCard(theme),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            _pulling ? '下载中，其他操作先等一下。' : '点模型切换 · 左滑删除 · 右上「＋ 下载模型」拉新的',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _progressCard(ThemeData theme) {
    final scheme = theme.colorScheme;
    final p = _progress;
    final fraction = p?.fraction;
    final percent = fraction == null ? null : (fraction * 100).toStringAsFixed(0);

    return Card.filled(
      margin: EdgeInsets.zero,
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.downloading_rounded, color: scheme.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '正在下载 ${_pullTarget ?? ''}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
                Text(
                  percent == null ? '…' : '$percent%',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: fraction,
              minHeight: 8,
              borderRadius: BorderRadius.circular(6),
              backgroundColor: scheme.surface.withValues(alpha: 0.5),
              color: scheme.primary,
            ),
            const SizedBox(height: 8),
            Text(
              p?.label ?? '正在连接 Ollama…',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
            ),
          ],
        ),
      ),
    );
  }

  Widget _listCard(ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_starting && _models.isEmpty) {
      return const Card.outlined(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (_models.isEmpty) {
      return EmptyCard(
        text: _error == null ? '还没有下载任何模型，点「＋ 下载模型」拉一个下来' : '暂时读不到模型列表',
      );
    }

    // 按能力分组：看图 / 对话 / 其他，规则与选择器共用 isVisionModel。
    final groups = <String, List<ModelInfo>>{'看图': <ModelInfo>[], '对话': <ModelInfo>[], '其他': <ModelInfo>[]};
    for (final m in _models) {
      final c = isVisionModel(m.name);
      groups[c == true ? '看图' : (c == false ? '其他' : '对话')]!.add(m);
    }
    final flat = <Widget>[];
    for (final entry in groups.entries) {
      if (entry.value.isEmpty) continue;
      final open = _groupOpen(entry.key);
      flat.add(InkWell(
        onTap: () => _toggleGroup(entry.key),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
          child: Row(
            children: <Widget>[
              Icon(open ? Icons.expand_more_rounded : Icons.chevron_right_rounded,
                  size: 18, color: scheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Expanded(
                child: Text('${entry.key}模型 (${entry.value.length})',
                    style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            ],
          ),
        ),
      ));
      if (!open) continue;
      for (var i = 0; i < entry.value.length; i++) {
        flat.add(_modelTile(theme, entry.value[i]));
        if (i != entry.value.length - 1) {
          flat.add(Divider(
            height: 1,
            indent: 72,
            endIndent: 16,
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ));
        }
      }
    }
    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(children: flat),
    );
  }

  bool _groupOpen(String name) {
    final saved = _collapsed;
    if (saved == null) return name == '看图';
    return !saved.contains(name);
  }

  Future<void> _toggleGroup(String name) async {
    final next = <String>{...(_collapsed ?? <String>{'对话', '其他'})};
    if (next.contains(name)) {
      next.remove(name);
    } else {
      next.add(name);
    }
    setState(() => _collapsed = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('models.collapsed', next.toList());
    } catch (e) {
      debugPrint('记住折叠状态失败：$e');
    }
  }

  Future<void> _loadCollapsed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('models.collapsed');
      if (!mounted) return;
      setState(() => _collapsed = list?.toSet());
    } catch (e) {
      debugPrint('读折叠状态失败：$e');
    }
  }

  Widget _modelTile(ThemeData theme, ModelInfo model) {
    final scheme = theme.colorScheme;
    final isCurrent = model.name == _current;
    // 切换进行中只把这一行压暗（别处照常可点），不做全屏阻塞
    final dimmed = _busy || widget.switching.switching;

    final tile = ListTile(
      enabled: !dimmed,
      onTap: dimmed ? null : () => _onTapModel(model),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: (isCurrent ? scheme.primary : scheme.surfaceContainerHighest)
              .withValues(alpha: isCurrent ? 1 : 0.6),
          shape: BoxShape.circle,
        ),
        child: Icon(
          isCurrent
              ? Icons.check_rounded
              : (model.loaded ? Icons.bolt_rounded : Icons.memory_rounded),
          size: 21,
          color: isCurrent ? scheme.onPrimary : scheme.onSurfaceVariant,
        ),
      ),
      title: Text(
        model.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
          color: isCurrent ? scheme.primary : null,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          model.summary,
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
      trailing: isCurrent
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '在用',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          : Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
    );

    // 切换中把这一行压暗（ListTile 的 enabled 不会改自绘文字颜色，这里显式压一层）
    Widget dim(Widget child) => Opacity(opacity: dimmed ? 0.55 : 1, child: child);

    if (isCurrent || dimmed) return dim(tile);

    return Dismissible(
      key: ValueKey<String>('model-${model.name}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        color: scheme.errorContainer,
        child: Icon(Icons.delete_outline_rounded, color: scheme.onErrorContainer),
      ),
      confirmDismiss: (_) => _confirmDelete(model),
      onDismissed: (_) {
        setState(() => _models = List<ModelInfo>.of(_models)
          ..removeWhere((m) => m.name == model.name));
        unawaited(_deleteRemote(model));
      },
      child: dim(tile),
    );
  }

  Future<void> _onTapModel(ModelInfo model) async {
    if (model.name == _current) {
      showCapsuleToast(context, '已经是大肥鱼在用的模型了');
      return;
    }
    if (widget.switching.switching) {
      showCapsuleToast(context, '正在切换中，等这一下完成');
      return;
    }

    final ok = await confirmAction(
      context,
      title: '切换模型？',
      message: '把大肥鱼切到 ${model.name}？\n\n'
          '换的是配置，不重启机器人，下一条消息就用新模型。',
      confirmText: '切换',
    );
    if (!ok || !mounted) return;

    // 不弹模态、不阻塞：进度条由 SwitchingBar 显示，期间可以照常滚动
    final localId = _localProviderId;
    final model0 = model.name;
    final done = localId == null
        ? await widget.switching.switchLocalModel(model0)
        : await widget.switching.switchProvider(
            localId,
            model0,
            name: _localProviderName ?? '本机 Ollama',
          );
    if (!mounted) return;
    if (done) {
      setState(() => _current = model.name);
      showCapsuleToast(context, '大肥鱼已切到 ${model.name}');
      unawaited(_load(silent: true));
    }
  }

  Future<void> _openPullSheet() async {
    if (_pulling) return;
    final name = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _PullSheet(),
    );
    if (name == null || !mounted) return;
    await _startPull(name);
  }

  Future<void> _startPull(String name) async {
    final ok = await confirmAction(
      context,
      title: '下载模型？',
      message: '从 Ollama 拉取 $name。\n\n'
          '大模型通常有几个 GB，会占服务器磁盘，下载时间看网速。下载时 App 里其他操作会先停着。',
      confirmText: '开始下载',
    );
    if (!ok || !mounted) return;

    setState(() {
      _pulling = true;
      _pullTarget = name;
      _progress = null;
    });

    var finished = false;
    try {
      await for (final progress in widget.app.api.pullModel(name)) {
        if (!mounted) return;
        finished = progress.status == 'done';
        setState(() => _progress = progress);
      }
      if (!mounted) return;
      if (finished) {
        showCapsuleToast(context, '$name 下载完成');
      } else {
        showCapsuleToast(context, '$name 下载结束（没有收到完成标记）', isError: true);
      }
    } on ApiException catch (e) {
      debugPrint('下载模型失败：$e');
      if (mounted) showCapsuleToast(context, e.message, isError: true);
    } catch (e) {
      debugPrint('下载模型失败（未知异常）：$e');
      if (mounted) showCapsuleToast(context, '下载失败：$e', isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _pulling = false;
          _pullTarget = null;
          _progress = null;
        });
        unawaited(_load(silent: true));
      }
    }
  }

  Future<bool> _confirmDelete(ModelInfo model) async {
    if (_busy) return false;
    if (model.name == _current) {
      showCapsuleToast(context, '正在用的模型不能删，先切到别的', isError: true);
      return false;
    }

    final first = await confirmAction(
      context,
      title: '删除模型？',
      message: '把 ${model.name}（${model.sizeLabel}）从服务器上删掉。\n\n'
          '以后还要用的话，得重新下载。',
      confirmText: '继续',
      destructive: true,
    );
    if (!first || !mounted) return false;

    final second = await confirmAction(
      context,
      title: '再确认一次',
      message: '删除 ${model.name} 之后无法撤销。',
      cancelText: '算了',
      confirmText: '删除',
      destructive: true,
    );
    return second;
  }

  Future<void> _deleteRemote(ModelInfo model) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BlockingDialog(text: '正在删除 ${model.name}…'),
    );
    try {
      await widget.app.api.deleteModel(model.name);
      if (!mounted) return;
      navigator.pop();
      showCapsuleToast(context, '已删除 ${model.name}');
    } catch (e) {
      debugPrint('删除模型失败：$e');
      if (!mounted) return;
      navigator.pop();
      showCapsuleToast(
        context,
        e is ApiException ? e.message : '删除失败：$e',
        isError: true,
      );
    } finally {
      if (mounted) unawaited(_load(silent: true));
    }
  }
}

/// 输入或选一个模型名，返回用户确认的名字。
class _PullSheet extends StatefulWidget {
  const _PullSheet();

  @override
  State<_PullSheet> createState() => _PullSheetState();
}

class _PullSheetState extends State<_PullSheet> {
  static const List<String> _suggestions = <String>[
    'qwen3:14b',
    'qwen3:8b',
    'deepseek-r1:8b',
    'bge-m3:latest',
    'qwen3-vl:4b',
  ];

  final TextEditingController _controller = TextEditingController(text: 'qwen3:14b');
  String? _hint;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _hint = '先填一个模型名，例如 qwen3:8b');
      return;
    }
    if (name.contains(' ')) {
      setState(() => _hint = '模型名里不能有空格');
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 0,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('下载模型', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            '名字就是 Ollama 的模型标签，比如 qwen3:8b。服务器会去 Ollama 仓库拉。',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: '模型名',
              hintText: 'qwen3:8b',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.memory_rounded),
              errorText: _hint,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '常用',
            style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final name in _suggestions)
                ActionChip(
                  label: Text(name),
                  onPressed: () => setState(() {
                    _controller.text = name;
                    _hint = null;
                  }),
                ),
            ],
          ),
          const SizedBox(height: 22),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _submit,
                  icon: const Icon(Icons.download_rounded),
                  label: const Text('开始下载'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 两段式分段控件：自己画，避免 SegmentedButton 把中文标签压成两行/被裁。
class _SegmentBar extends StatelessWidget {
  const _SegmentBar({
    required this.value,
    required this.labels,
    required this.onChanged,
  });

  final int value;
  final List<String> labels;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      height: 34,
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(17),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < labels.length; i++)
            Semantics(
              button: true,
              selected: i == value,
              label: labels[i],
              child: InkWell(
              onTap: () => onChanged(i),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                color: i == value ? scheme.secondaryContainer : Colors.transparent,
                child: Text(
                  labels[i],
                  maxLines: 1,
                  softWrap: false,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: i == value ? FontWeight.w700 : FontWeight.w500,
                    color: i == value ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              ),
            ),
        ],
      ),
    );
  }
}