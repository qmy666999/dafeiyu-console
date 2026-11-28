import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';

import 'app_state.dart';
import 'appearance.dart';
import 'pages/home.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final app = AppState();
  final appearance = AppearanceController();
  runApp(DafeiyuApp(app: app, appearance: appearance));
  // 故意不 await：先把界面画出来，再异步读本地设置（不碰网络）。
  app.load();
  appearance.load();
}

class DafeiyuApp extends StatelessWidget {
  const DafeiyuApp({super.key, required this.app, required this.appearance});

  final AppState app;
  final AppearanceController appearance;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        return AnimatedBuilder(
          animation: appearance,
          builder: (context, _) {
            return DynamicColorBuilder(
              builder: (lightDynamic, darkDynamic) {
                final available = lightDynamic != null || darkDynamic != null;
                final useDynamic =
                    appearance.seedSource == SeedSource.dynamic && available;

                // 「跟随壁纸」且系统支持：整份搬系统配色；
                // 否则用自选色（默认 0xFF7C4DFF）当种子生成。
                final lightScheme = useDynamic && lightDynamic != null
                    ? schemeFromDynamic(lightDynamic)
                    : ColorScheme.fromSeed(seedColor: appearance.seed);
                final darkScheme = useDynamic && darkDynamic != null
                    ? schemeFromDynamic(darkDynamic)
                    : ColorScheme.fromSeed(
                        seedColor: appearance.seed,
                        brightness: Brightness.dark,
                      );

                return DynamicPalette(
                  available: available,
                  child: MaterialApp(
                    title: '大肥鱼控制台',
                    debugShowCheckedModeBanner: false,
                    themeMode: appearance.materialThemeMode,
                    theme: _theme(lightScheme),
                    darkTheme: _theme(darkScheme),
                    home: HomeShell(app: app, appearance: appearance),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  ThemeData _theme(ColorScheme scheme) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
    );
  }
}
