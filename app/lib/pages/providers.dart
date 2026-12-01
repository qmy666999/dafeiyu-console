import 'dart:async';

import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../switching.dart';
import '../vision.dart';
import '../widgets/ui.dart';

/// 供应商页（模型页的第二个 Tab）：看有哪些供应商、切到哪家、增删改。
class ProvidersView extends StatefulWidget {
  const ProvidersView({
    super.key,
    required this.app,
    required this.switching,
    required this.active,
  });

  final AppState app;
  final SwitchingState switching;
  final bool active;

  @override
  State<ProvidersView> createState() => ProvidersViewState();
}

class ProvidersViewState extends State<ProvidersView> {
  List<ProviderInfo> _providers = const <ProviderInfo>[];
  String? _error;
  bool _loading = false;
  bool _switching = false;
  bool _started = false;
  String? _expandedId;

  /// 上下文 / 余额：按供应商懒查，查到一条显示一条，任何一条挂了不影响别的。
  final Map<String, ProviderMeta> _metas = <String, ProviderMeta>{};
  final Set<String> _metaLoading = <String>{};

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  void didUpdateWidget(covariant ProvidersView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      reload(silent: true);
    }
  }

  bool get busy => _switching;

  Future<void> _loadMetas({bool refresh = false}) async {
    for (final provider in _providers) {
      if (!refresh && _metas.containsKey(provider.id)) continue;
      unawaited(_loadMeta(provider.id, refresh: refresh));
    }
  }

  Future<void> _loadMeta(String id, {bool refresh = false}) async {
    if (_metaLoading.contains(id)) return;
    _metaLoading.add(id);
    try {
      final meta = await widget.app.api.providerMeta(id, refresh: refresh);
      if (!mounted) return;
      setState(() => _metas[id] = meta);
    } on ApiException catch (e) {
      debugPrint('查 $id 的上下文/余额失败：${e.message}');
    } catch (e) {
      debugPrint('查 $id 的上下文/余额失败：$e');
    } finally {
      _metaLoading.remove(id);
    }
  }

  /// 供 AppBar 的刷新按钮调用。
  Future<void> reload({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _started = true;
      });
    }
    try {
      final list = await widget.app.api.providers();
      if (!mounted) return;
      setState(() {
        _providers = list;
        _error = null;
        // 展开的那条如果没了就收起来
        if (_expandedId != null && !list.any((p) => p.id == _expandedId)) {
          _expandedId = null;
        }
      });
    } on ApiException catch (e) {
      debugPrint('读取供应商失败：$e');
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      debugPrint('读取供应商失败（未知异常）：$e');
      if (!mounted) return;
      setState(() => _error = '读取供应商失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _started = true;
        });
      }
        unawaited(_loadMetas());
    }
  }

  /// 供 AppBar 的 ＋ 调用。
  Future<void> openAdd() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProviderEditorPage(app: widget.app),
      ),
    );
    if (saved == true) reload(silent: true);
  }

  Future<void> _openEdit(ProviderInfo provider) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProviderEditorPage(app: widget.app, provider: provider),
      ),
    );
    if (saved == true) reload(silent: true);
  }

  /// 长按：编辑 / 删除。
  Future<void> _openActions(ProviderInfo provider) async {
    final scheme = Theme.of(context).colorScheme;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: const Text('编辑'),
              subtitle: Text(provider.name),
              onTap: () => Navigator.of(ctx).pop('edit'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
              title: Text('删除', style: TextStyle(color: scheme.error)),
              subtitle: const Text('删了就恢复不了，API Key 也会一起没'),
              onTap: () => Navigator.of(ctx).pop('delete'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'edit') {
      await _openEdit(provider);
    } else if (action == 'delete') {
      await _delete(provider);
    }
  }

  Future<void> _switchTo(ProviderInfo provider, String model) async {
    if (busy) return;
    if (widget.switching.switching) {
      showCapsuleToast(context, '正在切换中，等这一下完成');
      return;
    }
    final ok = await confirmAction(
      context,
      title: '切换模型？',
      message: '把大肥鱼切到「${provider.name} / $model」？\n\n'
          '换的是配置，不重启机器人，下一条消息就用新模型。',
      confirmText: '切换',
    );
    if (!ok) return;
    if (!mounted) return;

    // 不再弹模态框：顶部进度条由 SwitchingBar 负责，页面照常可操作
    final done = await widget.switching.switchProvider(
      provider.id,
      model,
      name: provider.name,
    );
    if (!mounted) return;
    if (!done) return;

    showCapsuleToast(context, '切到 ${provider.name} / $model');
    setState(() => _expandedId = null);
    await reload(silent: true);
  }

  Future<void> _delete(ProviderInfo provider) async {
    if (provider.active) {
      showCapsuleToast(context, '这是当前在用的供应商，先把大肥鱼切到别的再删', isError: true);
      return;
    }
    final first = await confirmAction(
      context,
      title: '删除供应商？',
      message: '要从列表里删掉「${provider.name}」吗？\n\n'
          '删掉后它的 API Key 也会一起没掉，要用只能重新加。',
      confirmText: '继续',
      destructive: true,
    );
    if (!first || !mounted) return;
    final second = await confirmAction(
      context,
      title: '真的删掉？',
      message: '「${provider.name}」删了就恢复不了。',
      confirmText: '删除',
      destructive: true,
    );
    if (!second || !mounted) return;
    setState(() => _switching = true);
    showBlocking(context, '正在删除…');
    try {
      await widget.app.api.deleteProvider(provider.id);
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, '已删除 ${provider.name}');
      await reload(silent: true);
    } on ApiException catch (e) {
      debugPrint('删除供应商失败：$e');
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, e.message, isError: true);
    } catch (e) {
      debugPrint('删除供应商失败（未知异常）：$e');
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, '删除失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_error != null)
          SectionError(
            message: _error!,
            onRetry: () => reload(),
            title: '供应商列表没读到',
          ),
        if (!_started && _loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_providers.isEmpty && _error == null)
          const EmptyCard(text: '还没有供应商，点右上「＋ 新增供应商」加一家')
        else
          Card.outlined(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: <Widget>[
                for (var i = 0; i < _providers.length; i++) ...<Widget>[
                  if (i > 0) const Divider(height: 1, indent: 72),
                  _providerTile(theme, _providers[i]),
                ],
              ],
            ),
          ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '点一条展开模型 · 长按可编辑或删除',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _providerTile(ThemeData theme, ProviderInfo provider) {
    final scheme = theme.colorScheme;
    final expanded = _expandedId == provider.id;
    return Column(
      children: <Widget>[
        InkWell(
          onTap: () => setState(() => _expandedId = expanded ? null : provider.id),
          onLongPress: () => _openActions(provider),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: <Widget>[
                CircleAvatar(
                  radius: 20,
                  backgroundColor: provider.active
                      ? scheme.secondaryContainer
                      : scheme.surfaceContainerHighest,
                  child: Icon(
                    provider.isLocal ? Icons.dns_rounded : Icons.cloud_rounded,
                    size: 20,
                    color: provider.active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              provider.name,
                              style: theme.textTheme.titleSmall?.copyWith(fontSize: 16),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (provider.active) ...<Widget>[
                            const SizedBox(width: 8),
                            _pill(theme, '在用', scheme.secondaryContainer, scheme.onSecondaryContainer),
                          ],
                          if (!provider.enabled) ...<Widget>[
                            const SizedBox(width: 6),
                            Text(
                              '停用',
                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.error),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        provider.summary,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      _metaLine(theme, provider),
                    ],
                  ),
                ),
                Icon(
                  expanded ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (expanded) _modelChooser(theme, provider),
      ],
    );
  }

  /// 两行小字：上下文一行、余额一行。余额点开看明细。
  Widget _metaLine(ThemeData theme, ProviderInfo provider) {
    final scheme = theme.colorScheme;
    final meta = _metas[provider.id];
    final loading = _metaLoading.contains(provider.id);
    final style = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, fontSize: 12);

    final String ctxText;
    if (meta == null) {
      ctxText = loading ? '上下文读取中…' : '上下文待读取';
    } else if (!meta.ctxKnown) {
      ctxText = '上下文 未知（可在编辑里手填）';
    } else if (provider.isLocal) {
      final running = meta.runningContext == null
          ? '当前未加载'
          : '当前运行 ${ProviderMeta.shortTokens(meta.runningContext)}';
      ctxText = '模型支持 ${ProviderMeta.shortTokens(meta.contextWindow)} · $running';
    } else {
      final out = meta.maxOutput == null ? '' : ' · 最大输出 ${ProviderMeta.shortTokens(meta.maxOutput)}';
      ctxText = '上下文 ${ProviderMeta.shortTokens(meta.contextWindow)}$out';
    }

    final balance = meta?.balance;
    final balanceText = balance == null ? '余额待读取' : balance.line;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(ctxText, style: style, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 2),
        InkWell(
          onTap: () => _showBalance(provider, meta),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: Text(
                    balanceText,
                    style: style?.copyWith(
                      color: balance?.error != null ? scheme.error : scheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.info_outline_rounded, size: 13, color: scheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showBalance(ProviderInfo provider, ProviderMeta? meta) async {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final balance = meta?.balance;
    final rows = <List<String>>[
      if (balance != null && balance.supported) ...<List<String>>[
        <String>['总额', balance.total == null ? '未知' : '${balance.symbol}${balance.total!.toStringAsFixed(2)}'],
        <String>['赠送', balance.granted == null ? '—' : '${balance.symbol}${balance.granted!.toStringAsFixed(2)}'],
        <String>['充值', balance.toppedUp == null ? '—' : '${balance.symbol}${balance.toppedUp!.toStringAsFixed(2)}'],
        <String>['可用', balance.available == null ? '未知' : '${balance.symbol}${balance.available!.toStringAsFixed(2)}'],
      ],
      <String>['更新时间', balance?.checkedAt ?? '还没查过'],
    ];

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('${provider.name} 的余额', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              balance == null
                  ? '余额还没读到'
                  : balance.error != null
                      ? balance.error!
                      : balance.supported
                          ? '来自供应商的官方余额接口'
                          : (balance.reason ?? '这家不支持查询余额'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: balance?.error != null ? scheme.error : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 88,
                      child: Text(row[0], style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                    ),
                    Expanded(child: Text(row[1], style: theme.textTheme.bodyMedium)),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: () async {
                    Navigator.of(sheetContext).pop();
                    await _loadMeta(provider.id, refresh: true);
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('刷新'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('关闭'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _pill(ThemeData theme, String text, Color background, Color foreground) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: theme.textTheme.labelSmall?.copyWith(color: foreground)),
    );
  }

  Widget _modelChooser(ThemeData theme, ProviderInfo provider) {
    final scheme = theme.colorScheme;
    if (provider.models.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(60, 0, 16, 14),
        child: Text(
          '这家还没填模型，长按进去加一个。',
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(60, 0, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final model in provider.models)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: InkWell(
                onTap: (busy || widget.switching.switching)
                    ? null
                    : () => _switchTo(provider, model),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        provider.active && provider.activeModel == model
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 18,
                        color: provider.active && provider.activeModel == model
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          model,
                          style: theme.textTheme.bodyMedium,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (provider.active && provider.activeModel == model)
                        Text(
                          '在用',
                          style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 新增 / 编辑供应商。
class ProviderEditorPage extends StatefulWidget {
  const ProviderEditorPage({super.key, required this.app, this.provider});

  final AppState app;
  final ProviderInfo? provider;

  @override
  State<ProviderEditorPage> createState() => _ProviderEditorPageState();
}

/// 常见云端供应商的预设：点一下就把名字和地址填好。
class _Preset {
  const _Preset(this.label, this.name, this.baseUrl, this.model, {this.vision = false});

  final String label;
  final String name;
  final String baseUrl;
  final String model;
  final bool vision;
}

/// 「看图」默认值按模型表推断：云端纯文本模型（DeepSeek / qwen-max / moonshot-v1…）
/// 默认不勾，本机 qwen3:14b 这种默认勾上。
final List<_Preset> _presets = <_Preset>[
  for (final row in <List<String>>[
    <String>['DeepSeek', 'DeepSeek', 'https://api.deepseek.com/v1', 'deepseek-chat'],
    <String>['通义千问', '通义千问', 'https://dashscope.aliyuncs.com/compatible-mode/v1', 'qwen-max'],
    <String>['Kimi', 'Kimi', 'https://api.moonshot.cn/v1', 'moonshot-v1-8k'],
    <String>['智谱', '智谱', 'https://open.bigmodel.cn/api/paas/v4', 'glm-4-plus'],
    <String>['硅基流动', '硅基流动', 'https://api.siliconflow.cn/v1', 'Qwen/Qwen2.5-72B-Instruct'],
    <String>['本机 Ollama', '本机 Ollama', 'http://192.168.31.154:11434/v1', 'qwen3:14b'],
  ])
    _Preset(row[0], row[1], row[2], row[3], vision: defaultVisionFor(row[3])),
];

class _ProviderEditorPageState extends State<ProviderEditorPage> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _apiKey;
  late final TextEditingController _modelInput;
  late final TextEditingController _ctxOverride;
  String? _balanceAdapter;

  final List<String> _models = <String>[];
  bool _vision = false;
  bool _visionTouched = false;
  bool _obscureKey = true;
  bool _busy = false;
  String? _resultText;
  bool _resultOk = false;

  bool get _isEdit => widget.provider != null;

  @override
  void initState() {
    super.initState();
    final p = widget.provider;
    _name = TextEditingController(text: p?.name ?? '');
    _baseUrl = TextEditingController(text: p?.baseUrl ?? '');
    _apiKey = TextEditingController();
    _modelInput = TextEditingController();
    // 这个字段是后加的：不初始化就会 LateInitializationError（编辑页整屏崩）。
    // 后端列表暂时不回传 ctxOverride，编辑时留空 = 保持原值。
    _ctxOverride = TextEditingController();
    if (p != null) {
      _models.addAll(p.models);
      _vision = p.vision;
      if (p.activeModel.isNotEmpty && !_models.contains(p.activeModel)) {
        _models.insert(0, p.activeModel);
      }
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _modelInput.dispose();
    _ctxOverride.dispose();
    super.dispose();
  }

  void _applyPreset(_Preset preset) {
    setState(() {
      _name.text = preset.name;
      _baseUrl.text = preset.baseUrl;
      if (_models.isEmpty) _models.add(preset.model);
      _vision = preset.vision;
      _resultText = null;
    });
  }

  void _addModel([String? value]) {
    final text = (value ?? _modelInput.text).trim();
    if (text.isEmpty) return;
    if (text.contains(RegExp(r'\s'))) {
      showCapsuleToast(context, '模型名里不能有空格', isError: true);
      return;
    }
    setState(() {
      final added = !_models.contains(text);
      if (added) _models.add(text);
      _modelInput.clear();
      // 用户没自己动过勾选框时，按模型表给个默认值（DeepSeek 这类默认不勾）
      if (added && !_visionTouched) _vision = defaultVisionFor(text);
    });
  }

  String get _activeModel => _models.isEmpty ? '' : _models.first;

  /// 0 → 表示「按接口 / 内置表自动判断」，所以传的是 0 而不是 null。
  int get _ctxValue {
    final text = _ctxOverride.text.trim();
    if (text.isEmpty) return 0;
    final n = int.tryParse(text.replaceAll(RegExp(r'[,_\\s]'), ''));
    return n == null || n < 0 ? 0 : n;
  }

  bool _validate() {
    if (_name.text.trim().isEmpty) {
      showCapsuleToast(context, '先给这家供应商起个名字', isError: true);
      return false;
    }
    final url = _baseUrl.text.trim();
    final parsed = Uri.tryParse(url);
    if (url.isEmpty || parsed == null || !(parsed.scheme == 'http' || parsed.scheme == 'https') || parsed.host.isEmpty) {
      showCapsuleToast(context, '接口地址要写成 http(s)://… 的样子', isError: true);
      return false;
    }
    if (!_isEdit && _apiKey.text.trim().isEmpty) {
      showCapsuleToast(context, 'API Key 还没填', isError: true);
      return false;
    }
    return true;
  }

  /// 「（临时）」只是内部标记，错误文案里去掉，免得用户以为自己建了个临时供应商。
  String _clean(String message) => message.replaceAll('（临时）', '');

  /// 新供应商还没保存时，先建一个临时的，测完 / 拉完立刻删掉。
  Future<T> _withTemporary<T>(Future<T> Function(String id) action) async {
    final created = await widget.app.api.addProvider(
      name: '${_name.text.trim()}（临时）',
      baseUrl: _baseUrl.text.trim(),
      apiKey: _apiKey.text.trim(),
      models: _models,
      activeModel: _activeModel,
      vision: _vision,
    );
    try {
      return await action(created.id);
    } finally {
      try {
        await widget.app.api.deleteProvider(created.id);
      } catch (e) {
        debugPrint('清理临时供应商失败（不影响结果）：$e');
      }
    }
  }

  Future<void> _test() async {
    if (!_validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _resultText = null;
    });
    try {
      final result = _isEdit
          ? await widget.app.api.testProvider(widget.provider?.id ?? '')
          : await _withTemporary((id) => widget.app.api.testProvider(id));
      if (!mounted) return;
      setState(() {
        _resultOk = result.reachable;
        final reply = result.reply.trim();
        _resultText = '成功 · 往返 ${result.latencyMs} ms · 模型 ${result.model}'
            '${reply.isEmpty ? '' : ' · 它回了「$reply」'}';
      });
    } on ApiException catch (e) {
      debugPrint('测试供应商失败：$e');
      if (!mounted) return;
      setState(() {
        _resultOk = false;
        _resultText = _clean(e.message);
      });
    } catch (e) {
      debugPrint('测试供应商失败（未知异常）：$e');
      if (!mounted) return;
      setState(() {
        _resultOk = false;
        _resultText = '测试失败：$e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pullModels() async {
    if (!_validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final list = _isEdit
          ? await widget.app.api.providerModels(widget.provider?.id ?? '')
          : await _withTemporary((id) => widget.app.api.providerModels(id));
      if (!mounted) return;
      if (list.isEmpty) {
        setState(() {
          _resultOk = false;
          _resultText = '这家没开 /v1/models，手动在下面填模型名就行。';
        });
      } else {
        setState(() {
          for (final name in list) {
            if (!_models.contains(name)) _models.add(name);
          }
          _resultOk = true;
          _resultText = '拉到 ${list.length} 个模型';
        });
      }
    } on ApiException catch (e) {
      debugPrint('拉取模型列表失败：$e');
      if (!mounted) return;
      setState(() {
        _resultOk = false;
        _resultText = _clean(e.message);
      });
    } catch (e) {
      debugPrint('拉取模型列表失败（未知异常）：$e');
      if (!mounted) return;
      setState(() {
        _resultOk = false;
        _resultText = '拉取失败：$e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!_validate()) return;
    if (_models.isEmpty) {
      showCapsuleToast(context, '至少填一个模型名', isError: true);
      return;
    }
    setState(() => _busy = true);
    setState(() => _busy = true);
    showBlocking(context, '正在保存…');
    try {
      if (_isEdit) {
        await widget.app.api.updateProvider(
          widget.provider!.id,
          name: _name.text.trim(),
          baseUrl: _baseUrl.text.trim(),
          apiKey: _apiKey.text.trim(),
          models: _models,
          activeModel: _activeModel,
          vision: _vision,
          ctxOverride: _ctxValue,
          balanceAdapter: _balanceAdapter,
        );
      } else {
        final created = await widget.app.api.addProvider(
          name: _name.text.trim(),
          baseUrl: _baseUrl.text.trim(),
          apiKey: _apiKey.text.trim(),
          models: _models,
          activeModel: _activeModel,
          vision: _vision,
        );
        // 新增接口只收基本字段，上下文 / 余额在 PATCH 里补一次。
        if (_ctxValue > 0 || _balanceAdapter != null) {
          await widget.app.api.updateProvider(
            created.id,
            ctxOverride: _ctxValue,
            balanceAdapter: _balanceAdapter ?? '',
          );
        }
      }
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      debugPrint('保存供应商失败：$e');
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, e.message, isError: true);
      setState(() => _busy = false);
    } catch (e) {
      debugPrint('保存供应商失败（未知异常）：$e');
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      showCapsuleToast(context, '保存失败：$e', isError: true);
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final p = widget.provider;
    final keyMasked = p?.keyMasked ?? '';

    return Scaffold(
      appBar: pageAppBar(context, _isEdit ? '编辑供应商' : '新增供应商'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: <Widget>[
          if (!_isEdit) ...<Widget>[
            const SectionLabel('快速添加'),
            Card.outlined(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: <Widget>[
                    for (final preset in _presets)
                      ActionChip(
                        label: Text(preset.label),
                        onPressed: _busy ? null : () => _applyPreset(preset),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
          ],
          const SectionLabel('基本信息'),
          Card.outlined(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                children: <Widget>[
                  TextField(
                    controller: _name,
                    enabled: !_busy,
                    decoration: const InputDecoration(
                      labelText: '名称',
                      hintText: '比如 DeepSeek',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _baseUrl,
                    enabled: !_busy,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: '接口地址',
                      hintText: 'https://api.deepseek.com/v1',
                      helperText: '到 /v1 为止，后面不用带 /chat/completions',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _apiKey,
                    enabled: !_busy,
                    obscureText: _obscureKey,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'API Key',
                      hintText: _isEdit ? '不填就是不改' : 'sk-...',
                      helperText: _isEdit
                          ? '现在存的是 ${keyMasked.isEmpty ? '（空）' : keyMasked}，只改名字地址就不用重填'
                          : '只发给你自己的服务器，App 不保存',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        onPressed: () => setState(() => _obscureKey = !_obscureKey),
                        tooltip: _obscureKey ? '显示' : '遮住',
                        icon: Icon(_obscureKey ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          SectionLabel(
            '模型',
            trailing: TextButton.icon(
              onPressed: _busy ? null : _pullModels,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('拉取列表'),
            ),
          ),
          Card.outlined(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (_models.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        '还没填模型，手动加一个，或者点「拉取列表」试试。',
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: <Widget>[
                          for (final model in _models)
                            InputChip(
                              label: Text(model),
                              onDeleted: _busy ? null : () => setState(() => _models.remove(model)),
                            ),
                        ],
                      ),
                    ),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _modelInput,
                          enabled: !_busy,
                          onSubmitted: (value) => _addModel(value),
                          decoration: const InputDecoration(
                            labelText: '模型名',
                            hintText: 'deepseek-chat',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        onPressed: _busy ? null : () => _addModel(),
                        tooltip: '加进列表',
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  CheckboxListTile(
                    value: _vision,
                    onChanged: _busy
                  ? null
                  : (value) => setState(() {
                        _vision = value ?? false;
                        _visionTouched = true;
                      }),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('这个模型支持看图'),
                    subtitle: Text(
                      '云端多数不支持，拿不准就别勾。勾了发图会直接发给它。',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          SectionLabel('上下文与余额（可选）'),
          const SizedBox(height: 8),
          Card.outlined(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
              child: Column(
                children: <Widget>[
                  TextField(
                    controller: _ctxOverride,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '上下文长度（token）',
                      hintText: '例如 65536，留空则按接口 / 内置表自动判断',
                      helperText: '留空：云端先看供应商 /models，再看内置对照表；本地看 Ollama 报告。',
                      helperMaxLines: 2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: (_balanceAdapter == null || _balanceAdapter!.isEmpty) ? '' : _balanceAdapter,
                    decoration: const InputDecoration(
                      labelText: '余额接口',
                      helperText: '只在后端查，API Key 不会出现在 App 里。没配就显示「暂不支持」。',
                      helperMaxLines: 2,
                    ),
                    items: const <DropdownMenuItem<String>>[
                      DropdownMenuItem<String>(value: '', child: Text('不查询（暂不支持）')),
                      DropdownMenuItem<String>(value: 'deepseek', child: Text('DeepSeek')),
                      DropdownMenuItem<String>(value: 'moonshot', child: Text('Moonshot / Kimi')),
                      DropdownMenuItem<String>(value: 'openrouter', child: Text('OpenRouter')),
                      DropdownMenuItem<String>(value: 'siliconflow', child: Text('硅基流动')),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                              _balanceAdapter = (value == null || value.isEmpty) ? null : value;
                            }),
                  ),
                ],
              ),
            ),
          ),
          if (_resultText != null) ...<Widget>[
            const SizedBox(height: 16),
            Card.filled(
              color: _resultOk ? scheme.secondaryContainer : scheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      _resultOk ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                      color: _resultOk ? scheme.onSecondaryContainer : scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SelectableText(
                        _resultText!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: _resultOk ? scheme.onSecondaryContainer : scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 22),
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _test,
                  icon: const Icon(Icons.wifi_tethering_rounded),
                  label: Text(_busy ? '稍等…' : '测试连接'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _save,
                  icon: const Icon(Icons.save_rounded),
                  label: const Text('保存'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            _isEdit
                ? 'id 不能改（换 id 等于换一家）；API Key 留空表示保持不变。'
                : 'API Key 只发给控制台后端，App 里不落地保存。',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
