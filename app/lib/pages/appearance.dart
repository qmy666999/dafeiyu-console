import 'package:flutter/material.dart';

import '../appearance.dart';
import '../widgets/ui.dart';

/// 外观二级页：明暗三选一、颜色来源二选一、自选色块、预览。
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key, required this.appearance});

  final AppearanceController appearance;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: pageAppBar(context, '外观'),
      body: AnimatedBuilder(
        animation: appearance,
        builder: (context, _) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          final dynamicAvailable = DynamicPalette.availableOf(context);
          final settings = appearance.settings;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
            children: <Widget>[
              const SectionLabel('主题模式'),
              Card.outlined(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: <Widget>[
                    _ChoiceTile(
                      icon: Icons.brightness_auto_rounded,
                      title: '跟随系统',
                      subtitle: '系统切深色，App 跟着切',
                      selected: settings.themeMode == ThemeModeSetting.system,
                      onTap: () => appearance.setThemeMode(ThemeModeSetting.system),
                    ),
                    const Divider(height: 1, indent: 56),
                    _ChoiceTile(
                      icon: Icons.light_mode_rounded,
                      title: '浅色',
                      selected: settings.themeMode == ThemeModeSetting.light,
                      onTap: () => appearance.setThemeMode(ThemeModeSetting.light),
                    ),
                    const Divider(height: 1, indent: 56),
                    _ChoiceTile(
                      icon: Icons.dark_mode_rounded,
                      title: '深色',
                      selected: settings.themeMode == ThemeModeSetting.dark,
                      onTap: () => appearance.setThemeMode(ThemeModeSetting.dark),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const SectionLabel('主题色来源'),
              Card.outlined(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: <Widget>[
                    _ChoiceTile(
                      icon: Icons.wallpaper_rounded,
                      title: '跟随壁纸（Material You）',
                      subtitle: dynamicAvailable
                          ? '用系统的动态取色'
                          : '此设备不支持（需要 Android 12 及以上，且系统开了取色）',
                      selected: settings.seedSource == SeedSource.dynamic,
                      enabled: dynamicAvailable,
                      onTap: dynamicAvailable
                          ? () => appearance.setSeedSource(SeedSource.dynamic)
                          : null,
                    ),
                    const Divider(height: 1, indent: 56),
                    _ChoiceTile(
                      icon: Icons.palette_rounded,
                      title: '自选颜色',
                      subtitle: '从下面六个色里挑一个当主题色',
                      selected: settings.seedSource == SeedSource.custom,
                      onTap: () => appearance.setSeedSource(SeedSource.custom),
                    ),
                  ],
                ),
              ),
              if (!dynamicAvailable) ...<Widget>[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(Icons.info_outline_rounded, size: 16, color: scheme.tertiary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '这台设备没有动态取色，主题先用下面的自选颜色。',
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (settings.seedSource == SeedSource.custom) ...<Widget>[
                const SizedBox(height: 20),
                const SectionLabel('颜色选择'),
                Card.outlined(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: <Widget>[
                            for (final color in AppearanceController.presets)
                              _ColorDot(
                                color: color,
                                selected: settings.seedColorValue == color.toARGB32(),
                                onTap: () => appearance.setSeed(color),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '选中后整页配色立刻变，不用重启。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              const SectionLabel('预览'),
              Card.filled(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          FilledButton(
                            onPressed: () {},
                            child: const Text('主按钮'),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.tonal(
                            onPressed: () {},
                            child: const Text('次按钮'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        spacing: 8,
                        children: <Widget>[
                          _Swatch(color: scheme.primary, label: 'primary'),
                          _Swatch(color: scheme.secondary, label: 'secondary'),
                          _Swatch(color: scheme.tertiary, label: 'tertiary'),
                          _Swatch(color: scheme.error, label: 'error'),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '设置会存到本机，杀掉 App 再打开还在。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 单选项（自己画的，避免 Radio 的 groupValue 在新版本里被弃用）。
class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.icon,
    required this.title,
    required this.selected,
    this.subtitle,
    this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dim = enabled ? null : scheme.onSurfaceVariant.withValues(alpha: 0.7);

    final tile = ListTile(
      enabled: enabled,
      onTap: enabled ? onTap : null,
      leading: Icon(icon, color: dim),
      title: Text(title, style: TextStyle(color: dim)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle ?? '',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
      trailing: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        color: enabled
            ? (selected ? scheme.primary : scheme.onSurfaceVariant)
            : scheme.onSurfaceVariant.withValues(alpha: 0.5),
      ),
    );

    // 不可用时整行压暗，让人一眼看出点不动。
    return enabled ? tile : Opacity(opacity: 0.55, child: tile);
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color, required this.selected, required this.onTap});

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: '主题色 ${color.toARGB32().toRadixString(16)}',
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.onSurface : scheme.outlineVariant,
              width: selected ? 3 : 1,
            ),
          ),
          child: selected
              ? Icon(
                  Icons.check_rounded,
                  size: 22,
                  color: ThemeData.estimateBrightnessForColor(color) == Brightness.dark
                      ? Colors.white
                      : Colors.black,
                )
              : null,
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            height: 28,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
