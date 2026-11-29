import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import '../appearance.dart';
import '../widgets/ui.dart';
import 'appearance.dart';
import 'persona.dart';
import 'update.dart';

/// 设置主页：外观 / 服务器地址 / Token / 关于，点进去分别是二级页。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.app, required this.appearance});

  final AppState app;
  final AppearanceController appearance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: pageAppBar(context, '设置'),
      body: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[app, appearance]),
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
            children: <Widget>[
              Card.outlined(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: <Widget>[
                    _PersonaTile(app: app),
                    Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                    ListTile(
                      leading: const Icon(Icons.palette_outlined),
                      title: const Text('外观'),
                      subtitle: Text(_appearanceSummary()),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AppearancePage(appearance: appearance),
                        ),
                      ),
                    ),
                    Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                    ListTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: const Text('服务器地址'),
                      subtitle: Text(
                        app.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openServer(context, focusToken: false),
                    ),
                    Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                    ListTile(
                      leading: const Icon(Icons.key_outlined),
                      title: const Text('Token'),
                      subtitle: Text(app.token.isEmpty ? '还没填' : '已保存（存在系统安全存储里）'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openServer(context, focusToken: true),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Card.outlined(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: const Icon(Icons.info_outline_rounded),
                  title: const Text('关于'),
                  subtitle: Text(app.appVersionLabel),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => _AboutPage(app: app),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  'v1 只做状态、模型、设置三页。账号管理和注册窗口留给 v2。',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  String _appearanceSummary() {
    final mode = switch (appearance.themeMode) {
      ThemeModeSetting.system => '跟随系统',
      ThemeModeSetting.light => '浅色',
      ThemeModeSetting.dark => '深色',
    };
    final source = switch (appearance.seedSource) {
      SeedSource.dynamic => '跟随壁纸',
      SeedSource.custom => '自选颜色',
    };
    return '$mode · $source';
  }

  void _openServer(BuildContext context, {required bool focusToken}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ServerPage(app: app, focusToken: focusToken),
      ),
    );
  }
}

/// 服务器地址 + Token + 测试连接 + 保存。
class _ServerPage extends StatefulWidget {
  const _ServerPage({required this.app, required this.focusToken});

  final AppState app;
  final bool focusToken;

  @override
  State<_ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends State<_ServerPage> {
  late final TextEditingController _urlController;
  late final TextEditingController _tokenController;
  final FocusNode _tokenFocus = FocusNode();
  bool _obscure = true;
  bool _testing = false;
  bool _saving = false;
  String? _urlError;
  String? _testMessage;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.app.baseUrl);
    _tokenController = TextEditingController(text: widget.app.token);
    if (widget.focusToken) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _tokenFocus.requestFocus());
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    _tokenFocus.dispose();
    super.dispose();
  }

  String get _enteredUrl => _urlController.text.trim();

  String? _validateUrl(String value) {
    if (value.isEmpty) return '地址不能为空';
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme) return '要写完整地址，例如 http://192.168.31.154:9200';
    if (uri.scheme != 'http' && uri.scheme != 'https') return '只支持 http 或 https';
    if (uri.host.isEmpty) return '地址里没有主机名';
    return null;
  }

  Future<void> _testConnection() async {
    final error = _validateUrl(_enteredUrl);
    if (error != null) {
      setState(() {
        _urlError = error;
        _testMessage = null;
      });
      return;
    }

    setState(() {
      _urlError = null;
      _testing = true;
      _testMessage = null;
    });

    final client = ApiClient(baseUrl: _enteredUrl, token: _tokenController.text.trim());
    try {
      final pong = await client.ping();
      if (!mounted) return;
      setState(() {
        _testOk = true;
        _testMessage = '连接成功 · 往返 ${pong.ms} ms · 服务器时间 ${pong.time}';
      });
    } on ApiException catch (e) {
      debugPrint('测试连接失败：$e');
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testMessage = e.message;
      });
    } catch (e) {
      debugPrint('测试连接失败（未知异常）：$e');
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testMessage = '测试失败：$e';
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    final error = _validateUrl(_enteredUrl);
    if (error != null) {
      setState(() => _urlError = error);
      return;
    }
    setState(() {
      _urlError = null;
      _saving = true;
    });
    try {
      await widget.app.updateSettings(
        baseUrl: _enteredUrl,
        token: _tokenController.text.trim(),
      );
      if (!mounted) return;
      showCapsuleToast(context, '设置已保存');
    } catch (e) {
      debugPrint('保存设置失败：$e');
      if (!mounted) return;
      showCapsuleToast(context, '保存失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _applyPreset(String url) {
    _urlController.text = url;
    setState(() {
      _urlError = null;
      _testMessage = null;
    });
  }

  bool get _dirty =>
      (_urlController.text.trim() != widget.app.baseUrl) ||
      (_tokenController.text.trim() != widget.app.token);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: pageAppBar(context, '服务器'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: <Widget>[
          const SectionLabel('连接'),
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  TextField(
                    controller: _urlController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    onChanged: (_) {
                      if (_urlError != null) setState(() => _urlError = null);
                    },
                    decoration: InputDecoration(
                      labelText: '服务器地址',
                      hintText: AppState.lanBaseUrl,
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.link_rounded),
                      errorText: _urlError,
                      helperText: '在家：http://192.168.31.154:9200（直连电脑 9200）\n'
                          '出门：https://qmypc.tail7337aa.ts.net:8443/console（手机要开 Tailscale）',
                      helperMaxLines: 3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      ActionChip(
                        avatar: const Icon(Icons.wifi_rounded, size: 18),
                        label: const Text('用局域网地址'),
                        onPressed: () => _applyPreset(AppState.lanBaseUrl),
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.public_rounded, size: 18),
                        label: const Text('用远程地址'),
                        onPressed: () => _applyPreset(AppState.remoteBaseUrl),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _tokenController,
                    focusNode: _tokenFocus,
                    obscureText: _obscure,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'Token',
                      hintText: '服务器 .env 里的 CONSOLE_TOKEN',
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.key_rounded),
                      suffixIcon: IconButton(
                        tooltip: _obscure ? '显示' : '隐藏',
                        onPressed: () => setState(() => _obscure = !_obscure),
                        icon: Icon(
                          _obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                        ),
                      ),
                      helperText: '存在手机系统安全存储里，不写进普通配置',
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _testing ? null : _testConnection,
                          icon: _testing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.network_check_rounded),
                          label: Text(_testing ? '正在测试…' : '测试连接'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _saving ? null : _save,
                          icon: const Icon(Icons.save_rounded),
                          label: const Text('保存'),
                        ),
                      ),
                    ],
                  ),
                  if (_dirty) ...<Widget>[
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Icon(Icons.edit_note_rounded, size: 18, color: scheme.tertiary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '改了还没保存，上面的测试用的是输入框里的值',
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_testMessage != null) ...<Widget>[
            const SizedBox(height: 12),
            Card.filled(
              margin: EdgeInsets.zero,
              color: _testOk ? scheme.secondaryContainer : scheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      _testOk ? Icons.check_circle_rounded : Icons.error_rounded,
                      color: _testOk ? scheme.onSecondaryContainer : scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SelectableText(
                        _testMessage ?? '',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: _testOk ? scheme.onSecondaryContainer : scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 关于：版本、当前服务器、凭据放哪。
class _AboutPage extends StatelessWidget {
  const _AboutPage({required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: pageAppBar(context, '关于'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: <Widget>[
          Card.outlined(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: <Widget>[
                ListTile(
                  leading: const Icon(Icons.info_outline_rounded),
                  title: const Text('版本'),
                  subtitle: Text(app.appVersionLabel),
                ),
                Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                ListTile(
                  leading: const Icon(Icons.system_update_rounded),
                  title: const Text('检查更新'),
                  subtitle: const Text('从服务器上的 console.json 看有没有新版本'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (context) => UpdatePage(app: app),
                    ),
                  ),
                ),
                Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                ListTile(
                  leading: const Icon(Icons.dns_rounded),
                  title: const Text('当前连的服务器'),
                  subtitle: Text(app.baseUrl, maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                const ListTile(
                  leading: Icon(Icons.shield_outlined),
                  title: Text('凭据放在哪'),
                  subtitle: Text('Token 存 flutter_secure_storage，只有这个 App 读得到'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '大肥鱼控制台 · 手机端监控与控制大肥鱼服务',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// 设置页第一行：大肥鱼性格。副标题是当前字数（进去改完回来会重新取一次）。
class _PersonaTile extends StatefulWidget {
  const _PersonaTile({required this.app});

  final AppState app;

  @override
  State<_PersonaTile> createState() => _PersonaTileState();
}

class _PersonaTileState extends State<_PersonaTile> {
  int? _count;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final info = await widget.app.api.persona();
      if (!mounted) return;
      setState(() {
        _count = info.length;
        _failed = false;
      });
    } on ApiException catch (e) {
      debugPrint('取人设字数失败：${e.message}');
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  String get _subtitle {
    if (_failed) return '点进去看看';
    final count = _count;
    return count == null ? '读取中…' : '$count 字';
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.psychology_alt_outlined),
      title: const Text('大肥鱼性格'),
      subtitle: Text(_subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => PersonaPage(app: widget.app)),
        );
        if (!mounted) return;
        _refresh();
      },
    );
  }
}