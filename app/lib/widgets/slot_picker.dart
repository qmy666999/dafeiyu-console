import 'dart:async';

import 'package:flutter/material.dart';

import '../api/console.dart';
import '../api/types.dart';
import '../app_state.dart';
import '../vision.dart';
import '../pages/store.dart';
import 'ui.dart';

/// 选模型：数据源一律实时拉（本机问 Ollama，云端问对方 /v1/models），
/// 5 分钟缓存 + 显式刷新；按名字判断能不能看图，不确定的折叠起来。
class SlotPicker extends StatefulWidget {
  const SlotPicker({
    super.key,
    required this.app,
    required this.role,
    required this.onPicked,
    this.currentProvider,
    this.currentModel,
  });

  final AppState app;
  final String role;
  final Future<void> Function() onPicked;
  final String? currentProvider;
  final String? currentModel;

  @override
  State<SlotPicker> createState() => _SlotPickerState();
}

class _Row {
  _Row(this.name, [this.note = '']);
  final String name;
  final String note;
}

class _PickerGroup {
  _PickerGroup(this.provider);
  final ProviderInfo provider;
  final List<_Row> solid = <_Row>[];
  final List<_Row> unsure = <_Row>[];
  String? error;
  bool loading = true;
  DateTime loadedAt = DateTime.now();
}

class _SlotPickerState extends State<SlotPicker> {
  final List<_PickerGroup> _groups = <_PickerGroup>[];
  bool _providersLoading = true;
  String? _providersError;
  bool _busy = false;
  bool _showUnsure = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAll());
  }

  Future<void> _loadAll() async {
    setState(() {
      _providersLoading = true;
      _providersError = null;
    });
    try {
      final providers = await widget.app.api.providers();
      if (!mounted) return;
      _groups
        ..clear()
        ..addAll(providers.map(_PickerGroup.new));
      setState(() => _providersLoading = false);
      await Future.wait(_groups.map((g) => _loadGroup(g)));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _providersLoading = false;
        _providersError = e.message;
      });
    }
  }

  Future<void> _loadGroup(_PickerGroup g) async {
    if (!mounted) return;
    setState(() {
      g.loading = true;
      g.error = null;
    });
    try {
      final List<_Row> rows;
      if (g.provider.isLocal) {
        final models = await widget.app.api.models();
        rows = models.map((m) => _Row(m.name, m.sizeLabel)).toList();
      } else {
        final names = await widget.app.api.providerModels(g.provider.id);
        rows = names.map((n) => _Row(n)).toList();
      }
      if (!mounted) return;
      setState(() {
        g.solid.clear();
        g.unsure.clear();
        for (final m in rows) {
          final capable = isVisionModel(m.name);
          if (widget.role == 'vision') {
            if (capable == false) continue; // 确定看不了图：完全不显示
            if (capable == true) {
              g.solid.add(m);
            } else {
              g.unsure.add(m);
            }
          } else {
            g.solid.add(m);
          }
        }
        g.loading = false;
        g.loadedAt = DateTime.now();
        if (g.unsure.any((r) => r.name == widget.currentModel) &&
            g.provider.id == widget.currentProvider) {
          _showUnsure = true;
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        g.loading = false;
        g.error = e.message;
      });
    }
  }

  Future<void> _pick(ProviderInfo p, String model, {required bool sure}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.app.api.setBotModel(widget.role, p.id, model);
      if (!mounted) return;
      final label = widget.role == 'vision' ? '看图模型' : '对话模型';
      showCapsuleToast(context, '$label 已换成 $model');
      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
      await widget.onPicked();
      if (!mounted) return;
    } on ApiException catch (e) {
      if (mounted) {
        showCapsuleToast(context, '没换成：${e.message}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_providersLoading) {
      return const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()));
    }
    if (_providersError != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(_providersError!, style: TextStyle(color: scheme.error)),
            const SizedBox(height: 8),
            FilledButton.tonal(onPressed: _loadAll, child: const Text('重试')),
          ],
        ),
      );
    }

    final rows = <Widget>[];
    for (final g in _groups) {
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text('${g.provider.name} · ${g.provider.kind}',
                  style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '刷新',
              onPressed: g.loading ? null : () => _loadGroup(g),
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        ),
      ));
      if (g.loading) {
        rows.add(const Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
        ));
        continue;
      }
      if (g.error != null) {
        rows.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('拉模型列表失败：${g.error}', style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
              TextButton(onPressed: () => _loadGroup(g), child: const Text('重试')),
            ],
          ),
        ));
        continue;
      }
      for (final m in g.solid) {
        final selected = g.provider.id == widget.currentProvider && m.name == widget.currentModel;
        rows.add(ListTile(
          dense: true,
          selected: selected,
          selectedTileColor: scheme.primary.withValues(alpha: 0.12),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(m.name,
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: selected ? FontWeight.w700 : null)),
          subtitle: Text(
            widget.role == 'vision' ? '能看图' : (m.note.isEmpty ? '—' : m.note),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          trailing: selected ? Icon(Icons.check_circle_rounded, color: scheme.primary, size: 20) : null,
          onTap: _busy ? null : () => _pick(g.provider, m.name, sure: true),
        ));
      }
      if (widget.role == 'vision' && g.unsure.isNotEmpty) {
        rows.add(InkWell(
          onTap: () => setState(() => _showUnsure = !_showUnsure),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Row(
              children: <Widget>[
                Icon(_showUnsure ? Icons.expand_more : Icons.chevron_right, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('其他模型（不确定是否支持看图）(${g.unsure.length})',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ),
              ],
            ),
          ),
        ));
        if (_showUnsure) {
          for (final m in g.unsure) {
            final sel = g.provider.id == widget.currentProvider && m.name == widget.currentModel;
            rows.add(ListTile(
              dense: true,
              selected: sel,
              selectedTileColor: scheme.primary.withValues(alpha: 0.12),
              contentPadding: const EdgeInsets.only(left: 24, right: 4),
              title: Text(m.name, style: theme.textTheme.bodySmall),
              trailing: sel ? Icon(Icons.check_circle_rounded, color: scheme.primary, size: 18) : null,
              onTap: _busy
                  ? null
                  : () async {
                      final ok = await confirmAction(
                        context,
                        title: '用 ${m.name} 看图？',
                        message: '这个模型可能不支持看图，选了可能失败。',
                        confirmText: '仍然使用',
                      );
                      if (ok) await _pick(g.provider, m.name, sure: false);
                    },
            ));
          }
        }
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
          child: Text(
            widget.currentModel == null || widget.currentModel!.isEmpty
                ? (widget.role == 'vision' ? '当前看图模型：未设置' : '当前对话模型：未设置')
                : '${widget.role == 'vision' ? '当前看图模型' : '当前对话模型'}：${widget.currentModel}',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        ...rows,
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => StorePage(app: widget.app)),
          ),
          icon: const Icon(Icons.storefront_rounded),
          label: const Text('去模型商店找'),
        ),
      ],
    );
  }
}
