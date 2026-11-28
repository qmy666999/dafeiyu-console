import 'package:dafeiyu_console/api/console.dart';
import 'package:dafeiyu_console/app_state.dart';
import 'package:dafeiyu_console/appearance.dart';
import 'package:dafeiyu_console/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('版本号从 package_info_plus 读，不在代码里写死', () async {
    PackageInfo.setMockInitialValues(
      appName: '大肥鱼控制台',
      packageName: 'chat.dafeiyu.console',
      version: '0.3.0',
      buildNumber: '3',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final app = AppState();
    await app.load();
    expect(app.appVersion, '0.3.0 (3)');
    expect(app.appVersionLabel, '0.3.0 (3)');
  });

  test('内置两个地址：局域网直连 9200、出门走 tailscale serve 的 8443', () {
    expect(AppState.lanBaseUrl, 'http://192.168.31.154:9200');
    expect(AppState.remoteBaseUrl, 'https://qmypc.tail7337aa.ts.net:8443/console');
    expect(AppState.defaultBaseUrl, AppState.remoteBaseUrl);
  });

  test('网络错误里必须带实际请求地址', () {
    final uri = Uri.parse('https://qmypc.tail7337aa.ts.net/console/api/ping');
    final message = describeNetworkError(Exception('Failed to fetch'), uri);
    expect(message.contains('https://qmypc.tail7337aa.ts.net/console/api/ping'), isTrue);
    expect(message.contains('请求地址'), isTrue);
  });

  test('外观默认值：跟随系统 + 跟随壁纸 + 紫色种子', () {
    final appearance = AppearanceController();
    expect(appearance.themeMode, ThemeModeSetting.system);
    expect(appearance.seedSource, SeedSource.dynamic);
    expect(appearance.seed.toARGB32(), 0xFF7C4DFF);
    expect(appearance.materialThemeMode, ThemeMode.system);
  });

  test('外观设置写进 shared_preferences，重新 load 能读回来', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final first = AppearanceController();
    await first.setThemeMode(ThemeModeSetting.light);
    await first.setSeedSource(SeedSource.custom);
    await first.setSeed(const Color(0xFF43A047));

    final again = AppearanceController();
    await again.load();

    expect(again.themeMode, ThemeModeSetting.light);
    expect(again.seedSource, SeedSource.custom);
    expect(again.seed.toARGB32(), 0xFF43A047);
    expect(again.materialThemeMode, ThemeMode.light);
  });

  test('供应商列表：脱敏 key、云端/本机判定、副标题拼装', () {
    final provider = ProviderInfo.fromJson(<String, dynamic>{
      'id': 'deepseek',
      'name': 'DeepSeek',
      'baseUrl': 'https://api.deepseek.com/v1',
      'kind': '云端',
      'models': <String>['deepseek-chat', 'deepseek-reasoner'],
      'activeModel': 'deepseek-chat',
      'vision': false,
      'visionModel': '',
      'enabled': true,
      'hasKey': true,
      'keyMasked': 'sk-a1b2****5678',
      'active': false,
    });
    expect(provider.isLocal, isFalse);
    expect(provider.keyMasked, 'sk-a1b2****5678');
    expect(provider.summary, 'deepseek-chat · 云端 · 不支持看图');
    expect(provider.modelLabel, 'deepseek-chat');
  });

  test('状态里的供应商字段能解析，缺字段时不为 null 崩掉', () {
    final status = AppStatus.fromJson(<String, dynamic>{
      'synapse': <String, dynamic>{'up': true},
      'bot': <String, dynamic>{'up': true},
      'asr': <String, dynamic>{'up': true},
      'ollama': <String, dynamic>{'up': true},
      'mediaProxy': <String, dynamic>{'up': true},
      'model': <String, dynamic>{
        'provider': 'local-ollama',
        'providerName': '本机 Ollama',
        'model': 'qwen3:14b',
        'kind': '本机',
        'vision': true,
      },
    });
    expect(status.modelProviderName, '本机 Ollama');
    expect(status.modelName, 'qwen3:14b');
    expect(status.modelKind, '本机');
    expect(status.modelVision, isTrue);

    final legacy = AppStatus.fromJson(<String, dynamic>{'synapse': <String, dynamic>{'up': true}});
    expect(legacy.modelProviderName, isNull);
  });

  testWidgets('启动先出界面，不等网络', (tester) async {
    final app = AppState();
    final appearance = AppearanceController();
    await tester.pumpWidget(DafeiyuApp(app: app, appearance: appearance));

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
  });
}
