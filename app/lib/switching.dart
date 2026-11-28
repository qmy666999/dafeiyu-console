import 'dart:async';

import 'package:flutter/material.dart';

import 'api/console.dart';
import 'app_state.dart';

/// 切换模型 / 供应商的全局状态。
///
/// 切换是后台动作：后端现在只改配置、不重启机器人，通常几十毫秒就返回。
/// 所以界面上**不弹模态框**，只在顶部显示一条细进度条，期间什么都能点。
class SwitchingState extends ChangeNotifier {
  SwitchingState({required this.app});

  final AppState app;

  bool _switching = false;
  String? _target;
  String? _error;
  Future<bool> Function()? _lastAction;
  Timer? _errorTimer;

  /// 切换动作完成的次数：状态页据此决定要不要刷新。
  int _done = 0;

  bool get switching => _switching;
  String? get targetName => _target;
  String? get error => _error;
  int get doneCount => _done;

  /// 切本机模型（走的还是 /api/bot/model，后端按当前供应商处理）。
  Future<bool> switchLocalModel(String model) async {
    return _run(
      label: model,
      action: () => app.api.switchModel(model),
    );
  }

  Future<bool> switchProvider(String providerId, String model, {String? name}) async {
    return _run(
      label: name == null ? model : '$name / $model',
      action: () => app.api.switchProvider(providerId, model: model),
    );
  }

  /// 失败后重试上一次动作。
  Future<bool> retry() async {
    final last = _lastAction;
    if (last == null) return false;
    return last();
  }

  void clearError() {
    if (_error == null) return;
    _error = null;
    _errorTimer?.cancel();
    notifyListeners();
  }

  Future<bool> _run({
    required String label,
    required Future<void> Function() action,
  }) async {
    // 连点两次：第二次直接拦住，不排队、不重复请求
    if (_switching) {
      debugPrint('已经在切换中（$label），忽略这次点击');
      return false;
    }

    _errorTimer?.cancel();
    _lastAction = () => _run(label: label, action: action);
    _switching = true;
    _target = label;
    _error = null;
    notifyListeners();

    try {
      await action();
      _switching = false;
      _target = null;
      _done++;
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      debugPrint('切换失败：$e');
      _fail(e.message);
      return false;
    } catch (e) {
      debugPrint('切换失败（未知异常）：$e');
      _fail('切换失败：$e');
      return false;
    }
  }

  void _fail(String message) {
    _switching = false;
    _target = null;
    _error = message;
    notifyListeners();
    // 顶部那条失败提示自己消失，不用用户去关
    _errorTimer?.cancel();
    _errorTimer = Timer(const Duration(seconds: 6), () {
      if (_error == null) return;
      _error = null;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _errorTimer?.cancel();
    super.dispose();
  }
}

/// 页面顶部的切换提示条：2–3dp 的来回滚动进度条 + 一行小字。
///
/// 不拦截任何点击（没有 AbsorbPointer / ModalBarrier），切 Tab 照常。
class SwitchingBar extends StatelessWidget {
  const SwitchingBar({super.key, required this.state});

  final SwitchingState state;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final failed = state.error != null;

        if (!state.switching && !failed) {
          return const SizedBox.shrink();
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  backgroundColor: failed
                      ? scheme.errorContainer
                      : scheme.surfaceContainerHighest,
                  color: failed ? scheme.error : scheme.primary,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: <Widget>[
                  Icon(
                    failed ? Icons.error_outline_rounded : Icons.sync_rounded,
                    size: 14,
                    color: failed ? scheme.error : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      failed
                          ? '切换失败：${state.error}'
                          : '正在切换到 ${state.targetName ?? ''}…',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: failed ? scheme.error : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (failed)
                    TextButton(
                      onPressed: () => state.retry(),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text('重试'),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
