import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api/console.dart';
import '../app_state.dart';
import 'package:audioplayers/audioplayers.dart';
import '../widgets/ui.dart';

/// 语音服务：换嗓子（声音模型）和参考音频。
///
/// 参考音频改完下一次合成即生效；本地模型要重启 IndexTTS2 才加载。
class VoicePage extends StatefulWidget {
  const VoicePage({super.key, required this.app});

  final AppState app;

  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  VoiceInfo? _info;
  String? _error;
  bool _busy = false;

  String _engine = 'local';
  String? _ref;
  String? _edgeVoice;
  String? _model;

  final AudioPlayer _player = AudioPlayer();
  bool _testing = false;
  bool _playing = false;
  VoiceTestResult? _lastTest;
  String? _testError;

  bool _saving = false;
  bool _restarting = false;
  bool _uploading = false;
  bool _expanded = false;
  String _refQuery = '';

  ApiClient get _api => widget.app.api;

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _uploadRef() async {
    setState(() => _uploading = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['wav'],
      );
      if (files.isEmpty) {
        if (mounted) setState(() => _uploading = false);
        return;
      }
      final file = files.first;
      final bytes = await file.xFile.readAsBytes();
      if (bytes.isEmpty) {
        throw '文件是空的';
      }
      await _api.uploadVoiceRef(filename: file.name, bytes: bytes);
      if (!mounted) return;
      showCapsuleToast(context, '已上传到「待克隆」：${file.name}');
      setState(() => _uploading = false);
      await _load(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _uploading = false);
      showCapsuleToast(context, '上传失败：$e', isError: true);
    }
  }

  Future<void> _moveRef(VoiceRef ref, String to) async {
    try {
      await _api.moveVoiceRef(name: ref.name, from: ref.dir, to: to);
      if (!mounted) return;
      showCapsuleToast(context, '已移动到「$to」：${ref.name}');
      await _load(silent: true);
    } catch (e) {
      if (!mounted) return;
      showCapsuleToast(context, '移动失败：$e', isError: true);
    }
  }

  Future<void> _playPreview(VoiceTestResult t) async {
    if (t.preview.isEmpty) return;
    try {
      await _player.stop();
      await _player.play(UrlSource(_api.voiceAudioUrl(t.preview)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _testError = '播放失败：$e');
    }
  }

  @override
  void initState() {
    super.initState();
    _player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      setState(() => _playing = state == PlayerState.playing);
    });
    unawaited(_load());
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _busy = true);
    try {
      final info = await _api.voiceInfo();
      if (!mounted) return;
      setState(() {
        _info = info;
        _error = null;
        _busy = false;
        _engine = info.isLocal ? 'local' : 'edge';
        _ref = info.ref.isEmpty ? null : info.ref;
        _edgeVoice = info.edgeVoice.isEmpty ? null : info.edgeVoice;
        _model = info.localModel.isEmpty ? null : info.localModel;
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
        _error = '读不到语音配置：$e';
        _busy = false;
      });
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _testError = null;
    });
    try {
      final result = await _api.saveVoice(
        engine: _engine,
        ref: _ref,
        edgeVoice: _edgeVoice,
        localModel: _model,
      );
      if (!mounted) return;
      setState(() => _saving = false);
      showCapsuleToast(
        context,
        result.needsRestart ? '已保存 · 本地模型要重启 TTS 才生效' : '已保存，下一条语音就用新嗓子',
      );
      unawaited(_load(silent: true));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showCapsuleToast(context, e.message, isError: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showCapsuleToast(context, '保存失败：$e', isError: true);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testError = null;
    });
    try {
      final r = await _api.testVoice('你好，我是大肥鱼，这是现在的嗓子。');
      if (!mounted) return;
      setState(() {
        _lastTest = r;
        _testing = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testError = '试听失败：$e';
      });
    }
  }

  Future<void> _restartLocal() async {
    final ok = await confirmAction(
      context,
      title: '重启本地 TTS？',
      message: '会重新加载声音模型，大约 30–90 秒。期间发的语音会退回 edge-tts。',
      confirmText: '重启',
    );
    if (!ok || !mounted) return;
    setState(() => _restarting = true);
    try {
      final up = await _api.restartLocalVoice();
      if (!mounted) return;
      setState(() => _restarting = false);
      showCapsuleToast(context, up ? '本地 TTS 已就绪' : '重启完成，但端口还没起来', isError: !up);
      unawaited(_load(silent: true));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _restarting = false);
      showCapsuleToast(context, e.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final info = _info;

    return Scaffold(
      appBar: pageAppBar(context, '语音服务', actions: <Widget>[
        IconButton(
          tooltip: '刷新',
          onPressed: _busy ? null : () => _load(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ]),
      body: RefreshIndicator(
        onRefresh: () => _load(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: <Widget>[
            if (_busy && info == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 60),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && info == null)
              SectionError(
                title: '语音配置没读到',
                message: _error!,
                onRetry: () => _load(),
              )
            else if (info != null) ...<Widget>[
              _statusCard(theme, info),
              const SizedBox(height: 18),
              const SectionLabel('声音来源'),
              _engineCard(theme, info),
              const SizedBox(height: 18),
              if (_engine == 'local') ...<Widget>[
                const SectionLabel('声音模型（本地 IndexTTS2）'),
                _modelCard(theme, info),
                const SizedBox(height: 18),
                const SectionLabel('音频参考（零样本克隆的嗓子）'),
                _refCard(theme, info),
              ] else ...<Widget>[
                const SectionLabel('edge 音色'),
                _edgeCard(theme, info),
              ],
              const SizedBox(height: 20),
              _testCard(theme, scheme),
              const SizedBox(height: 20),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _testing || _saving ? null : _test,
                      icon: _testing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_rounded),
                      label: Text(_testing ? '合成中…' : '试听'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save_rounded),
                      label: Text(_saving ? '保存中…' : '保存'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                '参考音频一改，下一条语音就换；本地模型要重启 TTS 才加载。'
                'edge 音色不需要重启，但情感和克隆效果会差一些。',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _statusCard(ThemeData theme, VoiceInfo info) {
    final scheme = theme.colorScheme;
    Widget dot(bool ok, String title, String detail) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            size: 18,
            color: ok ? scheme.primary : scheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$title · $detail',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: ok ? scheme.onSurface : scheme.error,
              ),
            ),
          ),
        ],
      );
    }

    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            dot(info.asrUp, '语音识别（9100）', info.asrUp ? '正常' : '没起来'),
            const SizedBox(height: 8),
            dot(
              info.ttsUp,
              '本地 TTS（7860）',
              info.ttsUp ? (info.modelLoaded ? '正常 · 模型已加载' : '正常 · 模型待加载') : '没起来',
            ),
            const SizedBox(height: 8),
            Text(
              '当前：${info.isLocal ? '本地 IndexTTS2' : 'edge-tts'}'
              '${info.isLocal ? ' · 模型 ${_shortModel(info.localModel)}' : ''}'
              '${info.isLocal ? ' · 参考 ${_shortRef(info.ref)}' : ' · ${_edgeLabel(info)}'}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _engineCard(ThemeData theme, VoiceInfo info) {
    final scheme = theme.colorScheme;
    Widget option(String id, String title, String detail, IconData icon) {
      final selected = _engine == id;
      return ListTile(
        enabled: !_saving,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        leading: Icon(icon, color: selected ? scheme.primary : scheme.onSurfaceVariant),
        title: Text(title, style: theme.textTheme.titleMedium),
        subtitle: Text(detail, style: theme.textTheme.bodySmall),
        trailing: Icon(
          selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
          color: selected ? scheme.primary : scheme.onSurfaceVariant,
        ),
        selected: selected,
        selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.28),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onTap: () => setState(() => _engine = id),
      );
    }

    return Column(
      children: <Widget>[
        option('local', '本地 IndexTTS2', '音色最像、支持情感；慢，占显存', Icons.graphic_eq_rounded),
        const SizedBox(height: 8),
        option('edge', 'edge-tts', '微软云音色，快且稳；没有克隆效果', Icons.cloud_outlined),
      ],
    );
  }

  Widget _modelCard(ThemeData theme, VoiceInfo info) {
    final scheme = theme.colorScheme;
    if (info.models.isEmpty) {
      return const EmptyCard(text: 'checkpoints 目录里没找到模型');
    }
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Column(
        children: <Widget>[
          for (var i = 0; i < info.models.length; i++) ...<Widget>[
            if (i > 0) const Divider(height: 1),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
              title: Text(info.models[i].id, style: theme.textTheme.titleSmall),
              subtitle: Text(info.models[i].sizeLabel, style: theme.textTheme.bodySmall),
              trailing: Icon(
                _model == info.models[i].id
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: _model == info.models[i].id ? scheme.primary : scheme.onSurfaceVariant,
              ),
              onTap: () => setState(() => _model = info.models[i].id),
            ),
          ],
        ],
      ),
    );
  }

  Widget _refCard(ThemeData theme, VoiceInfo info) {
    final scheme = theme.colorScheme;
    final query = _refQuery.trim().toLowerCase();
    final all = info.refs;
    final filtered = query.isEmpty
        ? all
        : all
            .where((r) =>
                r.name.toLowerCase().contains(query) || r.dir.toLowerCase().contains(query))
            .toList();
    final limit = _expanded ? filtered.length : 8;
    final shown = filtered.take(limit).toList(growable: false);

    Widget menuFor(VoiceRef ref) {
      return PopupMenuButton<String>(
        tooltip: '更多',
        icon: Icon(Icons.more_vert_rounded, size: 20, color: scheme.onSurfaceVariant),
        onSelected: (value) {
          if (value == 'ref') {
            setState(() => _ref = ref.path);
          } else {
            _moveRef(ref, value);
          }
        },
        itemBuilder: (context) => <PopupMenuEntry<String>>[
          const PopupMenuItem<String>(value: 'ref', child: Text('设为参考')),
          const PopupMenuDivider(),
          if (ref.dir != '待克隆')
            const PopupMenuItem<String>(value: '待克隆', child: Text('移动到「待克隆」')),
          if (ref.dir != '已克隆')
            const PopupMenuItem<String>(value: '已克隆', child: Text('移动到「已克隆」')),
          if (ref.dir != 'work')
            const PopupMenuItem<String>(value: 'work', child: Text('移动到 work')),
        ],
      );
    }

    return Column(
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                decoration: const InputDecoration(
                  hintText: '搜文件名或目录（待克隆 / 已克隆 / work）',
                  isDense: true,
                  prefixIcon: Icon(Icons.search_rounded, size: 18),
                ),
                onChanged: (value) => setState(() => _refQuery = value),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: _uploading ? null : _uploadRef,
              icon: _uploading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.upload_file_rounded, size: 18),
              label: Text(_uploading ? '上传中…' : '上传'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            '「待克隆」放准备学习/克隆的音频，「已克隆」放已经用过的；手机上可直接上传 wav。',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 8),
        if (all.isEmpty)
          const EmptyCard(text: '还没有音频。点「上传」传一个 wav 到「待克隆」。')
        else if (shown.isEmpty)
          const EmptyCard(text: '没有匹配的文件，换个关键词试试。')
        else
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Column(
              children: <Widget>[
                for (var i = 0; i < shown.length; i++) ...<Widget>[
                  if (i > 0) const Divider(height: 1),
                  ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.only(left: 14, right: 4, top: 2, bottom: 2),
                    title: Text(
                      shown[i].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    subtitle: Text(
                      '${shown[i].secondsLabel} · ${shown[i].sizeLabel} · ${shown[i].dir}',
                      style: theme.textTheme.bodySmall,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          _ref == shown[i].path
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: _ref == shown[i].path ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        menuFor(shown[i]),
                      ],
                    ),
                    onTap: () => setState(() => _ref = shown[i].path),
                  ),
                ],
              ],
            ),
          ),
        if (filtered.length > shown.length)
          TextButton(
            onPressed: () => setState(() => _expanded = true),
            child: Text('展开全部（还有 ${filtered.length - shown.length} 个）'),
          ),
        if (_expanded && filtered.length > 8)
          TextButton(
            onPressed: () => setState(() => _expanded = false),
            child: const Text('收起'),
          ),
        if (_engine == 'local' && _model != info.localModel)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              onPressed: _restarting ? null : _restartLocal,
              icon: _restarting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.restart_alt_rounded),
              label: Text(_restarting ? '重启中…' : '重启本地 TTS（切模型后需要）'),
            ),
          ),
      ],
    );
  }

  Widget _edgeCard(ThemeData theme, VoiceInfo info) {
    if (info.edgeVoices.isEmpty) {
      return const EmptyCard(text: '没有可选的 edge 音色');
    }
    final ids = info.edgeVoices.map((e) => e.id).toList(growable: false);
    final current = ids.contains(_edgeVoice) ? _edgeVoice! : ids.first;
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
        child: DropdownButtonFormField<String>(
          initialValue: current,
          decoration: const InputDecoration(labelText: '音色'),
          items: <DropdownMenuItem<String>>[
            for (final v in info.edgeVoices)
              DropdownMenuItem<String>(value: v.id, child: Text(v.label)),
          ],
          onChanged: (v) => setState(() => _edgeVoice = v),
        ),
      ),
    );
  }

  Widget _testCard(ThemeData theme, ColorScheme scheme) {
    final t = _lastTest;
    if (_testError != null) {
      return SectionError(title: '试听失败', message: _testError!, onRetry: _test);
    }
    if (t == null) return const SizedBox.shrink();
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: <Widget>[
            Icon(Icons.graphic_eq_rounded, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '合成成功 · ${t.engine == 'local' ? '本地' : 'edge'} · '
                    '${(t.durationMs / 1000).toStringAsFixed(1)} 秒音频 · '
                    '耗时 ${(t.elapsedMs / 1000).toStringAsFixed(1)} 秒'
                    '${t.refName.isEmpty ? '' : ' · 参考 ${_shortName(t.refName)}'}',
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (t.preview.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: _playing ? () => _player.stop() : () => _playPreview(t),
                      icon: Icon(_playing ? Icons.stop_rounded : Icons.play_arrow_rounded),
                      label: Text(_playing ? '停止' : '播放试听'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _shortModel(String id) => id.isEmpty ? '未知' : id;

  String _shortRef(String path) => _shortName(path.split(RegExp(r'[\\/]')).last);

  String _shortName(String name) {
    if (name.length <= 22) return name;
    return '${name.substring(0, 10)}…${name.substring(name.length - 8)}';
  }

  String _edgeLabel(VoiceInfo info) {
    for (final v in info.edgeVoices) {
      if (v.id == info.edgeVoice) return v.label;
    }
    return info.edgeVoice.isEmpty ? '默认' : info.edgeVoice;
  }
}
