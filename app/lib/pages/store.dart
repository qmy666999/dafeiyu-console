import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api/console.dart';
import '../api/types.dart';
import '../app_state.dart';
import '../widgets/ui.dart';

class _Item {
  _Item(this.json);
  final Map<String, dynamic> json;
  String get name => (json['name'] as String?) ?? '';
  String get params => (json['params'] as String?) ?? '';
  String get sizeText => (json['sizeText'] as String?) ?? '';
  int get sizeBytes => (json['sizeBytes'] as num?)?.toInt() ?? 0;
  List<String> get tags => ((json['tags'] as List?) ?? const <dynamic>[]).cast<String>();
  bool get downloaded => json['downloaded'] == true;
  bool get recommended => json['recommended'] == true;
}

/// 模型商店：搜 Ollama 官方库 / HF 镜像，离线时退回内置目录。
class StorePage extends StatefulWidget {
  const StorePage({super.key, required this.app});
  final AppState app;

  @override
  State<StorePage> createState() => _StorePageState();
}

class _StorePageState extends State<StorePage> {
  final TextEditingController _q = TextEditingController(text: 'qwen');
  final _client = http.Client();
  List<_Item> _items = <_Item>[];
  bool _loading = true;
  bool _degraded = false;
  String _source = 'ollama';
  String _filter = '全部';
  String? _error;
  double _freeGB = 0;
  double _totalGB = 0;
  double _modelsGB = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_disk());
    unawaited(_search());
  }

  @override
  void dispose() {
    _q.dispose();
    _client.close();
    super.dispose();
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = widget.app.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path').replace(queryParameters: query);
  }

  Map<String, String> get _headers => <String, String>{
        if (widget.app.token.isNotEmpty) 'Authorization': 'Bearer ${widget.app.token}',
      };

  Future<void> _disk() async {
    try {
      final r = await _client.get(_uri('/api/system/disk'), headers: _headers).timeout(const Duration(seconds: 10));
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final d = (body['data'] as Map).cast<String, dynamic>();
      if (!mounted) return;
      setState(() {
        _freeGB = (d['freeGB'] as num?)?.toDouble() ?? 0;
        _totalGB = (d['totalGB'] as num?)?.toDouble() ?? 0;
        _modelsGB = (d['modelsGB'] as num?)?.toDouble() ?? 0;
      });
    } catch (_) {
      if (mounted) setState(() => _freeGB = 0);
    }
  }

  Future<void> _search({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _client
          .get(_uri('/api/catalog/search', <String, String>{
            'q': _q.text.trim(),
            'source': _source,
            'limit': '40',
            if (refresh) 'refresh': '1',
          }), headers: _headers)
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      if (body['ok'] != true) {
        throw ApiException((body['error'] as String?) ?? '搜索失败');
      }
      final data = (body['data'] as Map).cast<String, dynamic>();
      final items = ((data['items'] as List?) ?? const <dynamic>[])
          .map((e) => _Item((e as Map).cast<String, dynamic>()))
          .toList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _degraded = data['degraded'] == true;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() { _loading = false; _error = e.message; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = '搜索失败：$e'; });
    }
  }

  List<_Item> get _shown {
    if (_filter == '全部') return _items;
    return _items.where((i) => i.tags.contains(_filter) || (_filter == '看图' && i.name.contains('vl'))).toList();
  }

  Future<void> _download(_Item item) async {
    final need = item.sizeBytes / (1024 * 1024 * 1024);
    final tooBig = _freeGB > 0 && need > 0 && _freeGB < need * 1.5;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('下载 ${item.name}？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('大小      ${item.sizeText}'),
            Text('磁盘剩余  ${_freeGB.toStringAsFixed(1)} GB'),
            const SizedBox(height: 8),
            Text(
              tooBig ? '磁盘剩余不足（需要模型大小的 1.5 倍），先清点东西再下。' : '下载期间电脑会变卡，建议不用的时候下。\n预计时间按下载中的实时速度算。',
              style: TextStyle(color: tooBig ? Theme.of(ctx).colorScheme.error : null),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          FilledButton(
            onPressed: tooBig ? null : () => Navigator.of(ctx).pop(true),
            child: const Text('开始下载'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _pull(item);
  }

  Future<void> _pull(_Item item) async {
    final progress = ValueNotifier<PullProgress?>(null);
    final cancel = ValueNotifier<bool>(false);
    if (!mounted) return;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text('正在下载 ${item.name}'),
        content: ValueListenableBuilder<PullProgress?>(
          valueListenable: progress,
          builder: (_, p, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              LinearProgressIndicator(value: p?.fraction),
              const SizedBox(height: 8),
              Text(p?.label ?? '连接中…'),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () { cancel.value = true; Navigator.of(ctx).pop(); },
            child: const Text('取消'),
          ),
        ],
      ),
    ));
    try {
      await for (final p in widget.app.api.pullModel(item.name)) {
        progress.value = p;
        if (cancel.value) break;
      }
    } on ApiException catch (e) {
      if (mounted) showCapsuleToast(context, '下载失败：${e.message}', isError: true);
      return;
    } finally {
      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    }
    if (!mounted) return;
    showCapsuleToast(context, '${item.name} 下载完成');
    await _search(refresh: true);
    await _disk();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shown = _shown;
    return Scaffold(
      appBar: pageAppBar(context, '模型商店', actions: <Widget>[
        IconButton(
          tooltip: '刷新',
          onPressed: _loading ? null : () => _search(refresh: true),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ]),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              controller: _q,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: '搜模型名，比如 qwen / llava',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.arrow_forward_rounded),
                  onPressed: () => _search(),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                for (final s in <String>['ollama', 'hf', 'offline'])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(s == 'ollama' ? 'Ollama' : (s == 'hf' ? 'HF 镜像' : '离线目录')),
                      selected: _source == s,
                      onSelected: (_) { setState(() => _source = s); unawaited(_search()); },
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: <Widget>[
                for (final f in <String>['全部', '看图', '对话', '代码', '嵌入'])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: Text(f),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                    ),
                  ),
              ],
            ),
          ),
          if (_degraded)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text('当前用的是离线清单（上游没拉到），大小是估算值。',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
                              const SizedBox(height: 12),
                              FilledButton.tonal(onPressed: () => _search(), child: const Text('重试')),
                            ],
                          ),
                        ),
                      )
                    : shown.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text('没有找到，试试直接输入完整模型名（比如 qwen3-vl:4b）',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            itemCount: shown.length,
                            itemBuilder: (_, i) {
                              final item = shown[i];
                              final need = item.sizeBytes / (1024 * 1024 * 1024);
                              final noSpace = _freeGB > 0 && need > 0 && _freeGB < need * 1.5;
                              return Card.outlined(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  title: Text(item.name, style: theme.textTheme.bodyMedium),
                                  subtitle: Text('${item.params} · ${item.sizeText}'
                                      '${item.tags.isEmpty ? '' : ' · ${item.tags.join(' ')}'}'),
                                  trailing: item.downloaded
                                      ? Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(Icons.check_circle_rounded, size: 18, color: scheme.primary),
                                            const SizedBox(width: 4),
                                            const Text('已下载'),
                                          ],
                                        )
                                      : FilledButton.tonal(
                                          onPressed: noSpace ? null : () => _download(item),
                                          child: Text(noSpace ? '空间不足' : '下载'),
                                        ),
                                ),
                              );
                            },
                          ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Row(
                children: <Widget>[
                  Icon(Icons.storage_rounded, size: 16, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text('磁盘剩余 ${_freeGB.toStringAsFixed(1)} GB / 共 ${_totalGB.toStringAsFixed(1)} GB · 模型占 ${_modelsGB.toStringAsFixed(1)} GB',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
