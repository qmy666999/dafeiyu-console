import 'package:flutter/material.dart';
import 'package:material_ui/material_ui.dart' as mui;
import 'package:shared_preferences/shared_preferences.dart';

/// 主题模式三选一。
enum ThemeModeSetting { system, light, dark }

/// 主题色从哪来：跟壁纸（Material You）还是自选。
enum SeedSource { dynamic, custom }

/// 外观设置的只读快照，方便界面一次性读走。
@immutable
class AppearanceSettings {
  const AppearanceSettings({
    this.themeMode = ThemeModeSetting.system,
    this.seedSource = SeedSource.dynamic,
    this.seedColorValue = defaultSeedValue,
  });

  static const int defaultSeedValue = 0xFF7C4DFF;

  final ThemeModeSetting themeMode;
  final SeedSource seedSource;
  final int seedColorValue;

  Color get seedColor => Color(seedColorValue);

  AppearanceSettings copyWith({
    ThemeModeSetting? themeMode,
    SeedSource? seedSource,
    int? seedColorValue,
  }) {
    return AppearanceSettings(
      themeMode: themeMode ?? this.themeMode,
      seedSource: seedSource ?? this.seedSource,
      seedColorValue: seedColorValue ?? this.seedColorValue,
    );
  }
}

/// 外观设置：明暗模式、颜色来源、自选颜色。
///
/// 存 shared_preferences（key 见 [_keyMode] 等），改完立刻 notifyListeners，
/// 顶层的 MaterialApp 跟着重建，不用重启 App。
class AppearanceController extends ChangeNotifier {
  static const String _keyMode = 'appearance.themeMode';
  static const String _keySource = 'appearance.seedSource';
  static const String _keyColor = 'appearance.seedColor';

  /// 自选颜色的预设色块（任务书补充需求里给的六个）。
  static const List<Color> presets = <Color>[
    Color(0xFF7C4DFF), // 紫（默认）
    Color(0xFF1E88E5), // 蓝
    Color(0xFF43A047), // 绿
    Color(0xFFF9A825), // 金
    Color(0xFFE53935), // 红
    Color(0xFF00897B), // 青
  ];

  AppearanceSettings _settings = const AppearanceSettings();
  bool _loaded = false;

  AppearanceSettings get settings => _settings;
  ThemeModeSetting get themeMode => _settings.themeMode;
  SeedSource get seedSource => _settings.seedSource;
  Color get seed => _settings.seedColor;
  bool get loaded => _loaded;

  ThemeMode get materialThemeMode {
    return switch (_settings.themeMode) {
      ThemeModeSetting.system => ThemeMode.system,
      ThemeModeSetting.light => ThemeMode.light,
      ThemeModeSetting.dark => ThemeMode.dark,
    };
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _settings = AppearanceSettings(
        themeMode: _parseMode(prefs.getString(_keyMode)),
        seedSource: _parseSource(prefs.getString(_keySource)),
        seedColorValue: prefs.getInt(_keyColor) ?? AppearanceSettings.defaultSeedValue,
      );
    } catch (e) {
      debugPrint('读取外观设置失败，用默认值：$e');
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeModeSetting value) async {
    if (value == _settings.themeMode) return;
    _settings = _settings.copyWith(themeMode: value);
    notifyListeners();
    await _write(_keyMode, value.name);
  }

  Future<void> setSeedSource(SeedSource value) async {
    if (value == _settings.seedSource) return;
    _settings = _settings.copyWith(seedSource: value);
    notifyListeners();
    await _write(_keySource, value.name);
  }

  Future<void> setSeed(Color color) async {
    final value = color.toARGB32();
    if (value == _settings.seedColorValue) return;
    _settings = _settings.copyWith(seedColorValue: value);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_keyColor, value);
    } catch (e) {
      debugPrint('保存主题色失败：$e');
    }
  }

  Future<void> _write(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (e) {
      debugPrint('保存外观设置失败（$key）：$e');
    }
  }

  static ThemeModeSetting _parseMode(String? raw) {
    return switch (raw) {
      'light' => ThemeModeSetting.light,
      'dark' => ThemeModeSetting.dark,
      _ => ThemeModeSetting.system,
    };
  }

  static SeedSource _parseSource(String? raw) {
    return switch (raw) {
      'custom' => SeedSource.custom,
      _ => SeedSource.dynamic,
    };
  }
}

/// 把 dynamic_color 给的 material_ui 配色整份搬到 Flutter 的 ColorScheme。
///
/// 两个包的 ColorScheme 不是同一个类，但颜色角色一一对应，逐项复制即可。
ColorScheme schemeFromDynamic(mui.ColorScheme source) {
  final brightness =
      source.brightness == mui.Brightness.dark ? Brightness.dark : Brightness.light;
  return ColorScheme(
    brightness: brightness,
    primary: source.primary,
    onPrimary: source.onPrimary,
    primaryContainer: source.primaryContainer,
    onPrimaryContainer: source.onPrimaryContainer,
    secondary: source.secondary,
    onSecondary: source.onSecondary,
    secondaryContainer: source.secondaryContainer,
    onSecondaryContainer: source.onSecondaryContainer,
    tertiary: source.tertiary,
    onTertiary: source.onTertiary,
    tertiaryContainer: source.tertiaryContainer,
    onTertiaryContainer: source.onTertiaryContainer,
    error: source.error,
    onError: source.onError,
    errorContainer: source.errorContainer,
    onErrorContainer: source.onErrorContainer,
    surface: source.surface,
    onSurface: source.onSurface,
    surfaceDim: source.surfaceDim,
    surfaceBright: source.surfaceBright,
    surfaceContainerLowest: source.surfaceContainerLowest,
    surfaceContainerLow: source.surfaceContainerLow,
    surfaceContainer: source.surfaceContainer,
    surfaceContainerHigh: source.surfaceContainerHigh,
    surfaceContainerHighest: source.surfaceContainerHighest,
    onSurfaceVariant: source.onSurfaceVariant,
    outline: source.outline,
    outlineVariant: source.outlineVariant,
    shadow: source.shadow,
    scrim: source.scrim,
    inverseSurface: source.inverseSurface,
    onInverseSurface: source.onInverseSurface,
    inversePrimary: source.inversePrimary,
    surfaceTint: source.surfaceTint,
  );
}

/// 告诉下面“这台设备有没有动态取色”，外观页据此禁用「跟随壁纸」。
class DynamicPalette extends InheritedWidget {
  const DynamicPalette({super.key, required this.available, required super.child});

  final bool available;

  static bool availableOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<DynamicPalette>()?.available ?? false;
  }

  @override
  bool updateShouldNotify(DynamicPalette oldWidget) => oldWidget.available != available;
}
