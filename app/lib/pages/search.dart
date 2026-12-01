import 'dart:async';

import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../widgets/ui.dart';

/// 消息搜索：关键字 + 可选房间，结果按时间倒序，滑到底再要下一页。
class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.app});

  final AppState app;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _keyword = TextEditingController();
  /// 部分输入法（尤其中文）在组词未提交时 controller.text 还是空的，这里留一份 onChanged 的值兜底。
  String _typed = '';
  final ScrollController _scroll = ScrollController();

  List<SearchHit> _hits = const <SearchHit>[];
  List<({String id, String name})> _rooms = const <({String id, String name})>[];
  String? _room;
  String? _error;
  String? _hint;
  bool _busy = false;
  int _total = 0;
  int? _nextOffset;
  String _lastQuery = '';
  int _elapsedMs = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_loadRooms());
  }

  @override
  void dispose() {
    _scroll.dispose();
    _keyword.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 220) {
      unawaited(_search(more: true));
    }
  }

  Future<void> _loadRooms() async {
    try {
      final page = await widget.app.api.adminRooms();
      final rooms = page.rooms;
      if (!mounted) return;
      setState(() {
        _rooms = rooms
            .map((r) => (id: r.roomId, name: r.title))
            .toList(growable: false);
      });
    } catch (e) {
      debugPrint('读房间列表失败：$e');
    }
  }

  Future<void> _search({bool more = false}) async {
    final typed = _keyword.text.trim().isEmpty ? _typed.trim() : _keyword.text.trim();
    if (_keyword.text != typed && typed.isNotEmpty) {
      _keyword.text = typed;
    }
    final keyword = typed;
    if (keyword.isEmpty) {
      setState(() => _hint = '输入关键字再搜');
      return;
    }
    if (keyword.characters.length < 2) {
      setState(() => _hint = '关键字太短了，至少两个字');
      return;
    }
    if (more) {
      if (_nextOffset == null || _busy) return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _hint = null;
      if (!more) {
        _hits = const <SearchHit>[];
        _total = 0;
        _nextOffset = null;
      }
    });
    try {
      final page = await widget.app.api.search(
        keyword,
        room: _room,
        offset: more ? (_nextOffset ?? 0) : 0,
      );
      if (!mounted) return;
      setState(() {
        _lastQuery = keyword;
        _hits = more ? <SearchHit>[..._hits, ...page.hits] : page.hits;
        _total = page.total;
        _nextOffset = page.nextOffset;
        _elapsedMs = page.elapsedMs;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '搜索失败：$e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: pageAppBar(context, '消息搜索'),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              children: <Widget>[
                TextField(
                  controller: _keyword,
                  onChanged: (value) => _typed = value,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  decoration: InputDecoration(
                    hintText: '搜聊天记录，比如「吃饭」',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.arrow_forward_rounded),
                      onPressed: _busy ? null : () => _search(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        initialValue: _room,
                        isDense: true,
                        decoration: const InputDecoration(labelText: '房间（可选）', isDense: true),
                        items: <DropdownMenuItem<String?>>[
                          const DropdownMenuItem<String?>(value: null, child: Text('全部房间')),
                          ..._rooms.map(
                            (r) => DropdownMenuItem<String?>(
                              value: r.id,
                              child: Text(r.name, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                        ],
                        onChanged: (value) => setState(() => _room = value),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.tonal(
                      onPressed: _busy ? null : () => _search(),
                      child: Text(_busy ? '搜索中…' : '搜索'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_hint != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(_hint!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _search(),
              child: ListView(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: <Widget>[
                  if (_error != null)
                    SectionError(message: _error!, onRetry: () => _search())
                  else if (_busy && _hits.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_hits.isEmpty && _hint == null)
                    EmptyCard(text: _lastQuery.isEmpty ? '输入关键字搜一下' : '没搜到「$_lastQuery」')
                  else ...<Widget>[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '「$_lastQuery」共 $_total 条 · ${_elapsedMs}ms',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                    ..._hits.map((hit) => _HitTile(hit: hit, keyword: _lastQuery)),
                    if ((_nextOffset != null && _busy))
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_nextOffset != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: TextButton(
                            onPressed: () => _search(more: true),
                            child: const Text('再加载 30 条'),
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: Text('没有更多了', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HitTile extends StatelessWidget {
  const _HitTile({required this.hit, required this.keyword});

  final SearchHit hit;
  final String keyword;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    hit.roomName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600),
                  ),
                ),
                Text(hit.time, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${hit.senderName} · ${hit.roomId.split(':').first}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            _highlighted(context, hit.snippet.isEmpty ? hit.body : hit.snippet, keyword),
          ],
        ),
      ),
    );
  }

  Widget _highlighted(BuildContext context, String text, String keyword) {
    final theme = Theme.of(context);
    final base = theme.textTheme.bodyMedium ?? const TextStyle();
    if (keyword.isEmpty) return Text(text, style: base);
    final spans = <TextSpan>[];
    final lower = text.toLowerCase();
    final key = keyword.toLowerCase();
    var start = 0;
    while (true) {
      final idx = lower.indexOf(key, start);
      if (idx < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (idx > start) spans.add(TextSpan(text: text.substring(start, idx)));
      spans.add(TextSpan(
        text: text.substring(idx, idx + keyword.length),
        style: base.copyWith(
          color: theme.colorScheme.onPrimaryContainer,
          backgroundColor: theme.colorScheme.primaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ));
      start = idx + keyword.length;
    }
    return Text.rich(TextSpan(style: base, children: spans));
  }
}