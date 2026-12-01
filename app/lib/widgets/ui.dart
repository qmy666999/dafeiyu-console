import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';

/// 从列表页回到上一页后，顺手把列表刷一遍（不 await，避免忘记）。
void reloadSoon(State<StatefulWidget> host, Future<void> Function({bool silent}) reload) {
  if (!host.mounted) return;
  unawaited(reload(silent: true));
}



const Duration kToastDuration = Duration(milliseconds: 2400);

/// 胶囊形状的轻提示，替代 SnackBar。
void showCapsuleToast(BuildContext context, String message, {bool isError = false}) {
  final overlay = Overlay.of(context, rootOverlay: true);
  final scheme = Theme.of(context).colorScheme;
  late final OverlayEntry entry;

  entry = OverlayEntry(
    builder: (ctx) {
      final media = MediaQuery.of(ctx);
      return Positioned(
        left: 20,
        right: 20,
        bottom: media.padding.bottom + 96,
        child: IgnorePointer(
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: 1),
              duration: const Duration(milliseconds: 220),
              builder: (context, value, child) => Opacity(
                opacity: value,
                child: Transform.translate(
                  offset: Offset(0, (1 - value) * 12),
                  child: child,
                ),
              ),
              child: Material(
                color: isError ? scheme.error : scheme.inverseSurface,
                elevation: 6,
                borderRadius: BorderRadius.circular(999),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: isError ? scheme.onError : scheme.onInverseSurface,
                      fontSize: 14,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  overlay.insert(entry);
  Timer(kToastDuration, () {
    if (entry.mounted) entry.remove();
  });
}

/// 统一二次确认弹窗。
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  String cancelText = '取消',
  String confirmText = '确定',
  bool destructive = false,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: Icon(
        destructive ? Icons.warning_amber_rounded : Icons.help_outline,
        color: destructive ? scheme.error : scheme.primary,
      ),
      title: Text(title),
      content: Text(message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(cancelText),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmText),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// 不可关闭的“处理中”弹窗（重启 / 切换模型时用）。
class BlockingDialog extends StatelessWidget {
  const BlockingDialog({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: <Widget>[
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 18),
            Expanded(child: Text(text)),
          ],
        ),
      ),
    );
  }
}

/// 弹出不可关闭的“处理中”弹窗；调用方负责 pop。
void showBlocking(BuildContext context, String text) {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => BlockingDialog(text: text),
  );
}

/// 统一的页面标题栏。
PreferredSizeWidget pageAppBar(
  BuildContext context,
  String title, {
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
}) {
  final scheme = Theme.of(context).colorScheme;
  return AppBar(
    title: Text(
      title,
      style: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    backgroundColor: scheme.surface,
    surfaceTintColor: Colors.transparent,
    scrolledUnderElevation: 2,
    actions: actions,
    bottom: bottom,
  );
}

/// 小标题，给分区增加层次。
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Row(
        children: <Widget>[
          Text(
            text,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
              letterSpacing: 0.6,
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }
}

/// 连接失败时顶部展示的卡片，带“重试”。
class ErrorCard extends StatelessWidget {
  const ErrorCard({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Card.filled(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 12),
      child: Container(
        color: scheme.errorContainer,
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.cloud_off_rounded, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '连不上服务器',
                    style: textTheme.titleSmall?.copyWith(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    message,
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 区块级的小错误卡片：只影响这一块，不盖整页。
class SectionError extends StatelessWidget {
  const SectionError({
    super.key,
    required this.message,
    required this.onRetry,
    this.title = '这一块没读到',
    this.countdown,
    this.retryLabel = '重试',
    this.action,
  });

  final String message;
  final VoidCallback onRetry;
  final String title;

  /// 不为空时显示「正在自动重试…（N 秒后）」，由调用方每秒刷新这个数字。
  final int? countdown;
  final String retryLabel;

  /// 额外的一个按钮，比如「改用远程地址」，直接摆在错误卡里，省得去设置页找。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Card.filled(
      margin: EdgeInsets.zero,
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(Icons.error_outline_rounded, size: 18, color: scheme.onErrorContainer),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: textTheme.labelLarge?.copyWith(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (countdown != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      '正在自动重试…（$countdown 秒后）',
                      style: textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                    ),
                  ],
                  const SizedBox(height: 2),
                  SelectableText(
                    message,
                    maxLines: 4,
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                      height: 1.3,
                    ),
                  ),
                  if (action != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: action,
                      ),
                    ),
                ],
              ),
            ),
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                          child: Text(retryLabel),
            ),
          ],
        ),
      ),
    );
  }
}

/// 空数据时的占位卡片。
class EmptyCard extends StatelessWidget {
  const EmptyCard({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Row(
          children: <Widget>[
            Icon(Icons.inbox_outlined, color: scheme.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(child: Text(text)),
          ],
        ),
      ),
    );
  }
}

/// 连不上时摆在错误卡里的「换个地址试试」。
///
/// 家里填了远程、或者外面填了局域网，是最高频的两种填错；
/// 直接把另一个地址做成按钮，点一下就走，不用进设置页翻。
class AddressSwitchButton extends StatelessWidget {
  const AddressSwitchButton({
    super.key,
    required this.currentBaseUrl,
    required this.onSwitch,
    this.color,
  });

  final String currentBaseUrl;
  final Future<void> Function(String url, String label) onSwitch;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final target = currentBaseUrl == AppState.lanBaseUrl
        ? (AppState.remoteBaseUrl, '用远程地址')
        : (AppState.lanBaseUrl, '用局域网地址');
    return TextButton.icon(
      onPressed: () => onSwitch(target.$1, target.$2),
      style: TextButton.styleFrom(
        foregroundColor: color ?? Theme.of(context).colorScheme.onErrorContainer,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        visualDensity: VisualDensity.compact,
      ),
      icon: const Icon(Icons.swap_horiz_rounded, size: 18),
      label: Text(target.$2),
    );
  }
}
