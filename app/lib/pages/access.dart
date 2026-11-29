import 'dart:async';

import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../widgets/ui.dart';

/// 对话规则：谁能和它说话、每个人能不能聊、聊什么。
class AccessPage extends StatefulWidget {
  const AccessPage({super.key, required this.app});

  final AppState app;

  @override
  State<AccessPage> createState() => _AccessPageState();
}

class _AccessPageState extends State<AccessPage> {
  AccessInfo? _info;
  String? _error;
  bool _loading = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      if (!silent) _error = null;
    });
    try {
      final info = await widget.app.api.access();
      if (!mounted) return;
      setState(() {
        _info = info;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String message, {bool isError = false}) {
    if (!mounted) return;
    showCapsuleToast(context, message, isError: isError);
  }

  Future<void> _setMode(String mode) async {
    final before = _info;
    if (before == null || before.mode == mode || _busy) return;
    setState(() {
      _busy = true;
      _info = AccessInfo(
        mode: mode,
        whitelist: before.whitelist,
        blacklist: before.blacklist,
        perUser: before.perUser,
        owner: before.owner,
        summary: before.summary,
      );
    });
    try {
      final info = await widget.app.api.setAccessGlobal(mode: mode);
      if (!mounted) return;
      setState(() => _info = info);
      _toast('已改成「${info.modeLabel}」');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _info = before);
      _toast('没保存：${e.message}', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openPicker({required bool forRule}) async {
    final info = _info;
    if (info == null) return;
    final taken = <String>{
      for (final rule in info.perUser) rule.userId,
      if (!forRule) ...info.names,
    };
    final picked = await Navigator.of(context).push<DirectoryUser>(
      MaterialPageRoute(
        builder: (_) => UserPickerPage(app: widget.app, taken: taken),
      ),
    );
    if (picked == null || !mounted) return;
    if (forRule) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => AccessUserPage(app: widget.app, user: picked, rule: null),
        ),
      );
      await _load(silent: true);
    } else {
      await _addToList(picked.userId);
    }
  }

  Future<void> _addToList(String userId) async {
    final info = _info;
    if (info == null || _busy) return;
    setState(() => _busy = true);
    try {
      final mode = info.mode == 'blacklist' ? 'blacklist' : 'whitelist';
      final names = <String>[...info.names];
      if (!names.contains(userId)) names.add(userId);
      final next = await widget.app.api.setAccessGlobal(
        mode: mode,
        whitelist: mode == 'whitelist' ? names : null,
        blacklist: mode == 'blacklist' ? names : null,
      );
      if (!mounted) return;
      setState(() => _info = next);
      _toast('已加入名单');
    } on ApiException catch (e) {
      _toast('没加上：${e.message}', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeFromList(String userId) async {
    final info = _info;
    if (info == null || _busy) return;
    if (info.owner == userId) {
      _toast('房主不能从名单里去掉', isError: true);
      return;
    }
    final ok = await confirmAction(
      context,
      title: '从名单里去掉？',
      message: '去掉之后，$userId 就不能和它说话了。',
      confirmText: '去掉',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      final mode = info.mode == 'blacklist' ? 'blacklist' : 'whitelist';
      final names = info.names.where((u) => u != userId).toList();
      final next = await widget.app.api.setAccessGlobal(
        mode: mode,
        whitelist: mode == 'whitelist' ? names : null,
        blacklist: mode == 'blacklist' ? names : null,
      );
      if (!mounted) return;
      setState(() => _info = next);
      _toast('已从名单去掉');
    } on ApiException catch (e) {
      _toast('没去掉：${e.message}', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openUser(AccessRule rule) async {
    final info = _info;
    if (info == null) return;
    final directory = await _directoryFor(rule.userId, rule.displayName);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AccessUserPage(app: widget.app, user: directory, rule: rule),
      ),
    );
    await _load(silent: true);
  }

  /// 拿一个人的显示信息；目录里找不到就临时造一个（不显示空白）。
  Future<DirectoryUser> _directoryFor(String userId, String displayName) async {
    try {
      final users = await widget.app.api.directory();
      for (final user in users) {
        if (user.userId == userId) return user;
      }
    } on ApiException catch (e) {
      debugPrint('取用户目录失败：${e.message}');
    }
    return DirectoryUser(
      userId: userId,
      displayName: displayName.isEmpty ? DirectoryUser.localpartOf(userId) : displayName,
      avatarUrl: '',
      roomCount: 0,
      isSelf: false,
      isBot: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final info = _info;
    return Scaffold(
      appBar: pageAppBar(
        context,
        '对话规则',
        actions: [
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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            if (_error != null) ...[
              ErrorCard(message: _error!, onRetry: () => _load()),
              const SizedBox(height: 16),
            ],
            if (info == null && _error == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 60),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (info != null) ..._content(scheme, info),
          ],
        ),
      ),
    );
  }

  List<Widget> _content(ColorScheme scheme, AccessInfo info) {
    final names = info.names;
    return [
      const SectionLabel('谁能和它说话'),
      Card.outlined(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            _ModeTile(
              title: '所有人都可以',
              subtitle: '谁找它都回',
              selected: info.mode == 'everyone',
              onTap: () => _setMode('everyone'),
            ),
            const Divider(height: 1, indent: 60),
            _ModeTile(
              title: '只有名单里的人',
              subtitle: '名单外的完全不回',
              selected: info.mode == 'whitelist',
              onTap: () => _setMode('whitelist'),
            ),
            const Divider(height: 1, indent: 60),
            _ModeTile(
              title: '名单里的人不行',
              subtitle: '其他人都能聊',
              selected: info.mode == 'blacklist',
              onTap: () => _setMode('blacklist'),
            ),
          ],
        ),
      ),
      if (info.mode != 'everyone') ...[
        const SizedBox(height: 20),
        SectionLabel('名单（${names.length} 人）',
          trailing: TextButton.icon(
            onPressed: _busy ? null : () => _openPicker(forRule: false),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('管理'),
          ),
        ),
        Card.outlined(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < names.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 60),
                _NameTile(
                  userId: names[i],
                  displayName: info.owner == names[i]
                      ? '房主（@me）'
                      : DirectoryUser.localpartOf(names[i]),
                  isOwner: info.owner == names[i],
                  onRemove: info.owner == names[i] ? null : () => _removeFromList(names[i]),
                ),
              ],
            ],
          ),
        ),
      ],
      const SizedBox(height: 20),
      SectionLabel('按人设置',
        trailing: TextButton.icon(
          onPressed: _busy ? null : () => _openPicker(forRule: true),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('添加'),
        ),
      ),
      if (info.perUser.isEmpty)
        const EmptyCard(text: '还没给任何人单独设置。点右上「添加」挑个人。')
      else
        Card.outlined(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < info.perUser.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 60),
                _RuleTile(
                  rule: info.perUser[i],
                  isOwner: info.isOwner(info.perUser[i].userId),
                  onTap: () => _openUser(info.perUser[i]),
                ),
              ],
            ],
          ),
        ),
      const SizedBox(height: 16),
      Text(
        '⚠️ 话题限制是引导，不是硬拦截。「不提这些话题」里的词会被直接拦掉；'
        '「只聊这些」靠提示词引导，模型偶尔会跑题。',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
    ];
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      onTap: onTap,
      leading: Icon(
        selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(title, style: TextStyle(fontWeight: selected ? FontWeight.w600 : FontWeight.w500)),
      subtitle: Text(subtitle),
      trailing: selected ? Icon(Icons.check_rounded, size: 18, color: scheme.primary) : null,
    );
  }
}

class _NameTile extends StatelessWidget {
  const _NameTile({
    required this.userId,
    required this.displayName,
    required this.isOwner,
    required this.onRemove,
  });

  final String userId;
  final String displayName;
  final bool isOwner;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: scheme.secondaryContainer,
        child: Text(
          displayName.characters.first,
          style: TextStyle(color: scheme.onSecondaryContainer, fontWeight: FontWeight.w600),
        ),
      ),
      title: Text(displayName),
      subtitle: Text(
        isOwner ? '房主，不可移除' : _short(userId),
        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
      ),
      trailing: onRemove == null
          ? null
          : IconButton(
              tooltip: '从名单去掉',
              onPressed: onRemove,
              icon: const Icon(Icons.remove_circle_outline_rounded),
            ),
    );
  }

  static String _short(String userId) {
    final at = userId.indexOf(':');
    return at >= 0 ? userId.substring(0, at) : userId;
  }
}

class _RuleTile extends StatelessWidget {
  const _RuleTile({required this.rule, required this.isOwner, required this.onTap});

  final AccessRule rule;
  final bool isOwner;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: rule.enabled ? scheme.primaryContainer : scheme.surfaceContainerHighest,
        child: Text(
          rule.displayName.characters.first,
          style: TextStyle(
            color: rule.enabled ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      title: Text(rule.displayName),
      subtitle: Text(
        '${rule.shortId}${isOwner ? ' · 房主' : ''}\n${rule.summary}',
        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12, height: 1.4),
      ),
      isThreeLine: true,
      trailing: Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
    );
  }
}

/// 单人规则页：开关即时保存，失败回滚。
class AccessUserPage extends StatefulWidget {
  const AccessUserPage({
    super.key,
    required this.app,
    required this.user,
    required this.rule,
  });

  final AppState app;
  final DirectoryUser user;
  final AccessRule? rule;

  @override
  State<AccessUserPage> createState() => _AccessUserPageState();
}

class _AccessUserPageState extends State<AccessUserPage> {
  static const presets = ['技术', '工作', '学习', '日常', '情感', '游戏', '健康', '天气'];

  late AccessRule _rule;
  late final TextEditingController _prompt;
  final FocusNode _promptFocus = FocusNode();
  bool _busy = false;
  bool _dirtyPrompt = false;

  @override
  void initState() {
    super.initState();
    _rule = widget.rule ??
        AccessRule(
          userId: widget.user.userId,
          displayName: widget.user.displayName,
          enabled: true,
          proactive: false,
          voice: true,
          stickers: true,
          topics: const <String>[],
          blockedTopics: const <String>[],
          extraPrompt: '',
        );
    _prompt = TextEditingController(text: _rule.extraPrompt);
    _promptFocus.addListener(() {
      if (!_promptFocus.hasFocus && _dirtyPrompt) {
        _savePrompt();
      }
    });
  }

  @override
  void dispose() {
    _prompt.dispose();
    _promptFocus.dispose();
    super.dispose();
  }


  void _toast(String message, {bool isError = false}) {
    if (!mounted) return;
    showCapsuleToast(context, message, isError: isError);
  }

  Future<void> _patch(Map<String, dynamic> body, AccessRule optimistic) async {
    if (_busy) return;
    final before = _rule;
    setState(() {
      _busy = true;
      _rule = optimistic;
    });
    try {
      final info = await widget.app.api.setAccessUser(
        _rule.userId,
        enabled: body['enabled'] as bool?,
        proactive: body['proactive'] as bool?,
        voice: body['voice'] as bool?,
        stickers: body['stickers'] as bool?,
        topics: body['topics'] as List<String>?,
        blockedTopics: body['blocked_topics'] as List<String>?,
        extraPrompt: body['extra_prompt'] as String?,
      );
      final fresh = info.ruleFor(_rule.userId);
      if (!mounted) return;
      setState(() {
        if (fresh != null) _rule = fresh;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _rule = before);
      _toast('没保存：${e.message}', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _savePrompt() async {
    final text = _prompt.text.trim();
    if (text == _rule.extraPrompt) {
      _dirtyPrompt = false;
      return;
    }
    _dirtyPrompt = false;
    await _patch({'extra_prompt': text}, _rule.copyWith(extraPrompt: text));
  }

  Future<void> _addTopic({required bool blocked}) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _TopicDialog(presets: presets),
    );
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    final word = picked.trim();
    final topics = <String>[..._rule.topics];
    final blockedTopics = <String>[..._rule.blockedTopics];
    final list = blocked ? blockedTopics : topics;
    if (list.contains(word)) {
      _toast('「$word」已经在里面了');
      return;
    }
    list.add(word);
    await _patch(
      blocked ? {'blocked_topics': blockedTopics} : {'topics': topics},
      blocked
          ? _rule.copyWith(blockedTopics: blockedTopics)
          : _rule.copyWith(topics: topics),
    );
  }

  Future<void> _removeTopic(String word, {required bool blocked}) async {
    final topics = _rule.topics.where((t) => t != word).toList();
    final blockedTopics = _rule.blockedTopics.where((t) => t != word).toList();
    await _patch(
      blocked ? {'blocked_topics': blockedTopics} : {'topics': topics},
      blocked
          ? _rule.copyWith(blockedTopics: blockedTopics)
          : _rule.copyWith(topics: topics),
    );
  }

  Future<void> _deleteRule() async {
    final ok1 = await confirmAction(
      context,
      title: '删除这条规则？',
      message: '删掉之后，${_rule.displayName} 回到默认（允许、不限话题）。',
      confirmText: '删除',
      destructive: true,
    );
    if (!ok1 || !mounted) return;
    try {
      await widget.app.api.deleteAccessUser(_rule.userId);
      if (!mounted) return;
      _toast('已删除');
      Navigator.of(context).pop();
    } on ApiException catch (e) {
      _toast('没删掉：${e.message}', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: pageAppBar(context, _rule.displayName),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          Text(
            _rule.userId,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
          const SizedBox(height: 16),
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                SwitchListTile(
                  value: _rule.enabled,
                  onChanged: widget.user.isSelf
                      ? null
                      : (v) => _patch({'enabled': v}, _rule.copyWith(enabled: v)),
                  title: const Text('允许和它聊天'),
                  subtitle: Text(widget.user.isSelf ? '房主不能被禁止' : '关掉就完全不理这个人'),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  value: _rule.proactive,
                  onChanged: (v) => _patch({'proactive': v}, _rule.copyWith(proactive: v)),
                  title: const Text('可以主动找他'),
                  subtitle: const Text('关掉之后不主动发消息'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const SectionLabel('聊天方式'),
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                SwitchListTile(
                  value: _rule.voice,
                  onChanged: (v) => _patch({'voice': v}, _rule.copyWith(voice: v)),
                  title: const Text('给他发语音'),
                  subtitle: const Text('关掉就只发文字'),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  value: _rule.stickers,
                  onChanged: (v) => _patch({'stickers': v}, _rule.copyWith(stickers: v)),
                  title: const Text('给他发表情包'),
                  subtitle: const Text('关掉就不配图'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          SectionLabel('只聊这些话题（留空 = 不限）',
            trailing: TextButton.icon(
              onPressed: () => _addTopic(blocked: false),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加'),
            ),
          ),
          _Chips(
            words: _rule.topics,
            emptyText: '不限话题',
            onRemove: (w) => _removeTopic(w, blocked: false),
          ),
          const SizedBox(height: 20),
          SectionLabel('不提这些话题（命中就硬拦）',
            trailing: TextButton.icon(
              onPressed: () => _addTopic(blocked: true),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加'),
            ),
          ),
          _Chips(
            words: _rule.blockedTopics,
            emptyText: '没有禁用话题',
            onRemove: (w) => _removeTopic(w, blocked: true),
          ),
          const SizedBox(height: 20),
          const SectionLabel('对这个人的额外要求'),
          const SizedBox(height: 8),
          TextField(
            controller: _prompt,
            focusNode: _promptFocus,
            minLines: 3,
            maxLines: 6,
            onChanged: (_) => _dirtyPrompt = true,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: '比如：和他说话简短一点，不要撒娇',
              helperText: '会追加到人设里，只对这个人生效',
            ),
          ),
          const SizedBox(height: 20),
          Text(
            '⚠️ 「不提这些话题」是硬拦：消息里出现这些词就直接回「这个我不聊」，不会发给模型。\n'
            '「只聊这些」是软引导：靠提示词把话带回话题，模型偶尔会跑题。',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12, height: 1.5),
          ),
          if (widget.rule != null && !widget.user.isSelf) ...[
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _deleteRule,
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('删除这条规则'),
              style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
            ),
          ],
          if (_busy) ...[
            const SizedBox(height: 16),
            const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
          ],
        ],
      ),
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({required this.words, required this.emptyText, required this.onRemove});

  final List<String> words;
  final String emptyText;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (words.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(emptyText, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final word in words)
            InputChip(
              label: Text(word),
              onDeleted: () => onRemove(word),
              deleteIcon: const Icon(Icons.close_rounded, size: 16),
            ),
        ],
      ),
    );
  }
}

/// 加话题：输入框 + 回车即加 + 常用预设。
class _TopicDialog extends StatefulWidget {
  const _TopicDialog({required this.presets});

  final List<String> presets;

  @override
  State<_TopicDialog> createState() => _TopicDialogState();
}

class _TopicDialogState extends State<_TopicDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('加一个话题'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(hintText: '比如：技术', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final word in widget.presets)
                ActionChip(
                  label: Text(word),
                  onPressed: () => Navigator.of(context).pop(word),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        FilledButton(onPressed: _submit, child: const Text('添加')),
      ],
    );
  }
}

/// 选人：带显示名、可按名字或 id 搜、已加过的标灰。
class UserPickerPage extends StatefulWidget {
  const UserPickerPage({super.key, required this.app, required this.taken});

  final AppState app;
  final Set<String> taken;

  @override
  State<UserPickerPage> createState() => _UserPickerPageState();
}

class _UserPickerPageState extends State<UserPickerPage> {
  List<DirectoryUser> _users = const <DirectoryUser>[];
  String? _error;
  bool _loading = true;
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final users = await widget.app.api.directory();
      if (!mounted) return;
      setState(() {
        _users = users.where((u) => !u.isBot).toList();
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<DirectoryUser> get _filtered {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _users;
    return _users
        .where((u) =>
            u.displayName.toLowerCase().contains(q) || u.userId.toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: pageAppBar(context, '选择用户'),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: '搜索名字或 id…',
                border: const OutlineInputBorder(),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () => _search.clear(),
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: [ErrorCard(message: _error!, onRetry: _load)],
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                        itemCount: _filtered.length,
                        separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
                        itemBuilder: (context, index) {
                          final user = _filtered[index];
                          final added = widget.taken.contains(user.userId);
                          return ListTile(
                            onTap: added ? null : () => Navigator.of(context).pop(user),
                            leading: CircleAvatar(
                              backgroundColor: user.isSelf
                                  ? scheme.primaryContainer
                                  : scheme.secondaryContainer,
                              child: Text(
                                user.displayName.characters.first,
                                style: TextStyle(
                                  color: user.isSelf
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSecondaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            title: Text(user.displayName),
                            subtitle: Text(
                              '${user.shortId}${user.isSelf ? ' · 你自己' : ''}',
                              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                            ),
                            trailing: added
                                ? Text('已添加',
                                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12))
                                : Icon(Icons.add_circle_outline_rounded, color: scheme.primary),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
