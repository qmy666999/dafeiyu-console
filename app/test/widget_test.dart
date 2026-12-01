import 'dart:convert';
import 'dart:io';

import 'package:dafeiyu_console/api/console.dart';
import 'package:dafeiyu_console/app_state.dart';
import 'package:dafeiyu_console/appearance.dart';
import 'package:dafeiyu_console/main.dart';
import 'package:dafeiyu_console/switching.dart';
import 'package:dafeiyu_console/vision.dart';
import 'package:dafeiyu_console/update/update_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('版本号从 package_info_plus 读，不在代码里写死', () async {
    PackageInfo.setMockInitialValues(
      appName: '大肥鱼控制台',
      packageName: 'chat.dafeiyu.console',
      version: '0.11.1',
      buildNumber: '15',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final app = AppState();
    await app.load();
    expect(app.appVersion, '0.11.1 (15)');
    expect(app.appVersionLabel, '0.11.1 (15)');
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
    await tester.pumpWidget(
      DafeiyuApp(app: app, appearance: appearance, switching: SwitchingState(app: app)),
    );

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
  });

  group('应用内更新', () {
    Map<String, dynamic> manifestJson({int code = 4, String name = '0.3.1', String? sha}) {
      return <String, dynamic>{
        'version_code': code,
        'version_name': name,
        'display_name': '大肥鱼服务器 v$name',
        'apk_url': '/updates/dafeiyu-console-v$name.apk',
        'sha256': sha ?? List<String>.filled(64, 'a').join(),
        'size': 19000000,
        'min_version_code': 1,
        'changelog': '1. 供应商\n2. 外观',
      };
    }

    test('清单解析：sha 转大写、相对地址补成 Host、文件名用中文', () {
      final manifest = UpdateManifest.fromJson(manifestJson(sha: List<String>.filled(64, 'b').join()));
      expect(manifest.versionCode, 4);
      expect(manifest.sha256, List<String>.filled(64, 'B').join());
      expect(manifest.apkUri.toString(), 'https://qmypc.tail7337aa.ts.net/updates/dafeiyu-console-v0.3.1.apk');
      expect(manifest.localFileName, '大肥鱼服务器-v0.3.1.apk');
      expect(manifest.sizeLabel, '18.1 MB');
      expect(manifest.changelogLines, <String>['1. 供应商', '2. 外观']);
    });

    test('版本比较只看 version_code', () {
      final manifest = UpdateManifest.fromJson(manifestJson());
      expect(isNewerThan(manifest, 3), isTrue);
      expect(isNewerThan(manifest, 4), isFalse);
      expect(isNewerThan(manifest, 5), isFalse);
      expect(isTooOldFor(manifest, 0), isTrue);
      expect(isTooOldFor(manifest, 1), isFalse);
    });

    test('清单字段不对时给出具体原因，不是泛泛的失败', () {
      expect(
        () => UpdateManifest.fromJson(manifestJson()..['version_code'] = '4'),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('version_code'))),
      );
      expect(
        () => UpdateManifest.fromJson(manifestJson(sha: 'too-short')),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('sha256'))),
      );
    });

    test('拉清单：200 能解析，404 说清状态码，坏 JSON 说清是 JSON 问题', () async {
      final ok = UpdateService(
        client: MockClient((request) async => http.Response.bytes(
          utf8.encode(json.encode(manifestJson())),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        )),
      );
      final manifest = await ok.fetchManifest();
      expect(manifest.versionName, '0.3.1');

      final missing = UpdateService(
        client: MockClient((request) async => http.Response('<html>404</html>', 404)),
      );
      await expectLater(
        missing.fetchManifest(),
        throwsA(isA<UpdateException>().having((e) => e.fullText, 'text', contains('HTTP 404'))),
      );

      final broken = UpdateService(
        client: MockClient((request) async => http.Response('not json', 200)),
      );
      await expectLater(
        broken.fetchManifest(),
        throwsA(isA<UpdateException>().having((e) => e.fullText, 'text', contains('JSON'))),
      );
    });

    test('断网时检查更新给的是具体原因（含请求地址）', () async {
      final offline = UpdateService(
        client: MockClient((request) async => throw SocketException('Connection refused')),
      );
      await expectLater(
        offline.fetchManifest(),
        throwsA(isA<UpdateException>().having(
          (e) => e.fullText,
          'text',
          allOf(contains('请求地址'), contains('updates/console.json')),
        )),
      );
    });
  });

  group('看图默认值', () {
    test('本地的 qwen3:14b 默认支持，云端纯文本默认不支持', () {
      expect(defaultVisionFor('qwen3:14b'), isTrue);
      expect(defaultVisionFor('qwen3-vl:4b'), isTrue);
      expect(defaultVisionFor('qwen2.5-vl:3b'), isTrue);
      expect(defaultVisionFor('deepseek-chat'), isFalse);
      expect(defaultVisionFor('deepseek-reasoner'), isFalse);
      expect(defaultVisionFor('qwen-max'), isFalse);
      expect(defaultVisionFor('glm-4-plus'), isFalse);
      expect(defaultVisionFor('moonshot-v1-8k'), isFalse);
      expect(defaultVisionFor('Qwen/Qwen2.5-72B-Instruct'), isFalse);
      expect(defaultVisionFor(''), isFalse);
    });

    test('名字里带 vl / vision 的认成能看图', () {
      expect(defaultVisionFor('some-vl-model'), isTrue);
      expect(defaultVisionFor('internal-vision-preview'), isTrue);
    });
  });

  testWidgets('没在切换时，顶部提示条不占位置', (tester) async {
    final state = SwitchingState(app: AppState());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SwitchingBar(state: state))));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('正在切换'), findsNothing);
  });

  group('大肥鱼性格', () {
    test('PersonaInfo 解析：字数、更新时间、是否默认', () {
      final info = PersonaInfo.fromJson(<String, dynamic>{
        'content': '你是一只叫大肥鱼的小鱼……',
        'length': 1284,
        'updated_at': '2026-11-29 07:30:12',
        'path': r'C:\matrix-ai\persona.md',
        'is_default': false,
      });
      expect(info.length, 1284);
      expect(info.clockLabel, '07:30:12');
      expect(info.isDefault, isFalse);
      expect(info.content.startsWith('你是一只'), isTrue);
    });

    test('PersonaInfo 缺 length 时按正文算，没 updated_at 时 clockLabel 为空', () {
      final info = PersonaInfo.fromJson(<String, dynamic>{
        'content': '一二三',
        'is_default': true,
      });
      expect(info.length, 3);
      expect(info.clockLabel, '');
      expect(info.isDefault, isTrue);
    });
  });

  group('对话规则', () {
    test('AccessInfo 解析：全局模式、名单、单人规则摘要', () {
      final info = AccessInfo.fromJson(<String, dynamic>{
        'global': <String, dynamic>{
          'mode': 'whitelist',
          'whitelist': <String>['@me:qmypc.tail7337aa.ts.net', '@qzr:qmypc.tail7337aa.ts.net'],
          'blacklist': <String>[],
        },
        'per_user': <Map<String, dynamic>>[
          <String, dynamic>{
            'user_id': '@qzr:qmypc.tail7337aa.ts.net',
            'display_name': 'QZR',
            'enabled': true,
            'proactive': false,
            'voice': false,
            'stickers': false,
            'topics': <String>['技术', '工作'],
            'blocked_topics': <String>['政治'],
            'extra_prompt': '简短一点',
          },
          <String, dynamic>{
            'user_id': '@zh:qmypc.tail7337aa.ts.net',
            'display_name': '珠何',
            'enabled': false,
          },
        ],
        'owner': '@me:qmypc.tail7337aa.ts.net',
        'summary': '仅名单内 · 2 人单独设置',
      });
      expect(info.modeLabel, '仅名单内');
      expect(info.names.length, 2);
      expect(info.ruleFor('@qzr:qmypc.tail7337aa.ts.net')!.summary, '允许 · 只聊 技术/工作');
      expect(info.ruleFor('@zh:qmypc.tail7337aa.ts.net')!.summary, '已禁止');
      expect(info.isOwner('@me:qmypc.tail7337aa.ts.net'), isTrue);
      expect(info.perUser.first.shortId, '@qzr');
      expect(info.perUser.first.voice, isFalse);
    });

    test('显示名缺失时回退成 id 前缀，不会是空白', () {
      final user = DirectoryUser.fromJson(<String, dynamic>{
        'user_id': '@qmyu:qmypc.tail7337aa.ts.net',
        'display_name': '   ',
        'room_count': 3,
        'is_self': false,
      });
      expect(user.displayName, 'qmyu');
      expect(user.shortId, '@qmyu');
      expect(user.roomCount, 3);
    });

    test('多人（群聊）里中文话题不会被吞', () {
      final rule = AccessRule.fromJson(<String, dynamic>{
        'user_id': '@qzr:x',
        'display_name': '珠何',
        'topics': <String>['技术', '技术', ' 工作 '],
      });
      expect(rule.topics, <String>['技术', '工作']);
      expect(rule.summary, '允许 · 只聊 技术/工作');
    });
  });

  group('管理', () {
    test('AdminUser 解析：显示名、房间数、废弃标记、摘要', () {
      final user = AdminUser.fromJson(<String, dynamic>{
        'user_id': '@qzr:qmypc.tail7337aa.ts.net',
        'display_name': 'QZRU',
        'room_count': 3,
        'message_count': 12,
        'last_seen_at': '2026-11-01 10:00',
        'last_seen_days': 28,
        'created_at': '2026-10-01 09:00',
        'is_owner': false,
        'is_bot': false,
        'is_admin': false,
        'deactivated': false,
        'flags': <String>['60 天没活跃'],
        'suspicious': false,
      });
      expect(user.shortId, '@qzr');
      expect(user.initial, 'Q');
      expect(user.meta, '3 个房间 · 12 条消息 · 28 天前活跃');
      expect(user.suspicious, isFalse);
    });

    test('AdminUser 从未登录时摘要写「从未登录」，消息数缺失不炸', () {
      final user = AdminUser.fromJson(<String, dynamic>{
        'user_id': '@nobody:qmypc.tail7337aa.ts.net',
        'display_name': '',
        'room_count': 0,
        'last_seen_days': null,
      });
      expect(user.displayName, '');
      expect(user.initial, '?');
      expect(user.meta, '0 个房间 · 从未登录');
    });

    test('AdminRoomDetail 解析成员、媒体数与释放空间', () {
      final room = AdminRoomDetail.fromJson(<String, dynamic>{
        'room_id': '!a:qmypc.tail7337aa.ts.net',
        'name': '老群',
        'raw_name': '老群',
        'members': 2,
        'messages': 40,
        'media_count': 3,
        'media_bytes': 3 * 1024 * 1024,
        'last_message_at': '2026-01-01 12:00',
        'creator': '@me:qmypc.tail7337aa.ts.net',
        'flags': <String>['90 天没消息'],
        'suspicious': true,
        'member_list': <Map<String, dynamic>>[
          {'user_id': '@me:qmypc.tail7337aa.ts.net', 'display_name': 'QMY', 'is_owner': true, 'is_bot': false},
          {'user_id': '@qzr:qmypc.tail7337aa.ts.net', 'display_name': 'QZRU', 'is_owner': false, 'is_bot': false},
        ],
      });
      expect(room.memberList.length, 2);
      expect(room.memberList.first.isOwner, isTrue);
      expect(room.freeEstimate, '约 3.0 MB');
      expect(room.meta, '2 人 · 40 条消息 · 最后 2026-01-01 12:00');
    });

    test('算不出媒体字节时写「无法估算」', () {
      final room = AdminRoomDetail.fromJson(<String, dynamic>{
        'room_id': '!b:qmypc.tail7337aa.ts.net',
        'name': '空房间',
        'members': 1,
        'messages': 0,
        'media_count': null,
        'media_bytes': null,
        'flags': <String>['没有消息', '只有一个人'],
        'suspicious': true,
        'member_list': const <Map<String, dynamic>>[],
      });
      expect(room.freeEstimate, '无法估算');
      expect(room.suspicious, isTrue);
    });
  });
  test('双槽位：/api/bot 的 chat 与 vision 两段能解析出上下文和模式', () {
    final bot = BotInfo.fromJson(<String, dynamic>{
      'model': 'deepseek-chat',
      'persona': '大肥鱼',
      'running': true,
      'chat': <String, dynamic>{
        'provider': 'deepseek',
        'providerName': 'DeepSeek',
        'model': 'deepseek-chat',
        'kind': '云端',
        'contextWindow': 65536,
        'visionCapable': false,
      },
      'vision': <String, dynamic>{
        'enabled': true,
        'provider': 'local-ollama',
        'providerName': '本机 Ollama',
        'model': 'qwen3-vl:4b',
        'kind': '本机',
        'reachable': true,
      },
      'mode': 'relay',
    });
    expect(bot.visionStandalone, isTrue);
    expect(bot.chat!.contextLabel, '64K');
    expect(bot.chat!.display, 'DeepSeek · deepseek-chat');
    expect(bot.visionSlot!.display, '本机 Ollama · qwen3-vl:4b');
    expect(bot.visionSubtitle, '本机 · 可达 · 转述模式');
    expect(bot.chatSubtitle, '云端 · 上下文 64K');
  });

  test('看图槽位没配时给出「未设置」的说明', () {
    final bot = BotInfo.fromJson(<String, dynamic>{
      'model': 'deepseek-chat',
      'persona': '大肥鱼',
      'running': true,
      'mode': 'off',
    });
    expect(bot.visionStandalone, isFalse);
    expect(bot.visionSubtitle, '未设置 · 发图时会提示看不清');
  });
}
