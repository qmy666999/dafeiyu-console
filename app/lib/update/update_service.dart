import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../api/console.dart';
import 'update_errors.dart';

export 'update_errors.dart';

/// 更新清单和 APK 都在这个站上（FluffyChatX 的清单也在这儿，控制台单独一个 console.json）。
const String updateHost = 'https://qmypc.tail7337aa.ts.net';
const String updateManifestUrl = '$updateHost/updates/console.json';

// 三个更新源：局域网最快，GitHub 兜外网，自家公网最后兜底。
const String lanUpdateHost = 'http://192.168.31.154:8011';
const String githubOwner = 'qmy666999';
const String githubRepo = 'dafeiyu-console';
const String githubUpdateBase =
    'https://github.com/$githubOwner/$githubRepo/releases/latest/download';
const String githubApkBase = 'https://github.com/$githubOwner/$githubRepo/releases/download';

/// 一个更新源。
class UpdateSource {
  const UpdateSource({required this.id, required this.label, required this.manifestUrl});

  final String id;
  final String label;
  final String manifestUrl;

  static const UpdateSource lan = UpdateSource(
    id: 'lan',
    label: '局域网',
    manifestUrl: '$lanUpdateHost/updates/console.json',
  );
  static const UpdateSource github = UpdateSource(
    id: 'github',
    label: 'GitHub',
    manifestUrl: '$githubUpdateBase/console.json',
  );
  static const UpdateSource server = UpdateSource(
    id: 'server',
    label: '服务器',
    manifestUrl: '$updateHost/updates/console.json',
  );

  static const List<UpdateSource> all = <UpdateSource>[lan, github, server];

  static List<UpdateSource> forPreference(String pref) => switch (pref) {
        'lan' => const <UpdateSource>[lan],
        'github' => const <UpdateSource>[github],
        'server' => const <UpdateSource>[server],
        _ => all,
      };
}

/// 从哪个源查到的。
class UpdateCheck {
  const UpdateCheck({required this.manifest, required this.source});

  final UpdateManifest manifest;
  final UpdateSource source;
}

/// 安装包在手机上显示成中文名，服务器上仍然是 ASCII 名。
const String updateAppCnName = '大肥鱼服务器';

/// 清单里的一个版本。字段和服务器上的 console.json 一一对应。

/// changelog 允许「一行字符串」或「字符串数组」，也容忍其它类型（宁可少显示，不许崩）。
String _asLines(Object? raw) {
  if (raw is String) return raw;
  if (raw is List) {
    return raw.map((e) => e?.toString() ?? '').where((e) => e.trim().isNotEmpty).join('\n');
  }
  return '';
}

class UpdateManifest {
  UpdateManifest({
    required this.versionCode,
    required this.versionName,
    required this.displayName,
    required this.apkUrl,
    required this.sha256,
    required this.size,
    this.minVersionCode = 0,
    required this.changelog,
    this.url,
  });

  final int versionCode;
  final String versionName;
  final String displayName;
  final String apkUrl;
  final String sha256;
  final int size;
  final int minVersionCode;
  final String changelog;
  final String? url;

  /// GitHub 的清单写绝对 url；自家清单写 /updates/xxx.apk，要补成完整地址。
  Uri apkUriFor(UpdateSource source) {
    final direct = url;
    if (direct != null && direct.startsWith('http')) return Uri.parse(direct);
    return Uri.parse(source.manifestUrl).resolve(apkUrl);
  }

  Uri get apkUri => apkUriFor(UpdateSource.server);

  String get sizeLabel {
    if (size <= 0) return '大小未知';
    const mb = 1024 * 1024;
    if (size >= mb) return '${(size / mb).toStringAsFixed(1)} MB';
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }

  List<String> get changelogLines =>
      changelog.split('\n').map((line) => line.trimRight()).where((line) => line.isNotEmpty).toList();

  /// 下载后存成什么名字：大肥鱼服务器-v0.3.0.apk
  String get localFileName => '$updateAppCnName-v$versionName.apk';

  static UpdateManifest fromJson(Map<String, dynamic> json) {
    final code = json['version_code'];
    final name = json['version_name'];
    // 自家清单写 apk_url（相对），GitHub 清单写 url（绝对），两种都认。
    final apk = json['apk_url'] ?? json['url'];
    final digest = json['sha256'];
    if (code is! int) {
      throw UpdateException('清单里的 version_code 不是整数', detail: '$code');
    }
    if (name is! String || name.isEmpty) {
      throw UpdateException('清单里没有 version_name');
    }
    if (apk is! String || apk.isEmpty) {
      throw UpdateException('清单里没有 apk 下载地址');
    }
    if (digest is! String || digest.length != 64) {
      throw UpdateException('清单里的 sha256 不像个 SHA256', detail: '$digest');
    }
    final size = json['size'];
    final minCode = json['min_version_code'];
    final display = json['display_name'];
    return UpdateManifest(
      versionCode: code,
      versionName: name,
      displayName: display is String && display.trim().isNotEmpty
          ? display.trim()
          : '$updateAppCnName v$name',
      apkUrl: apk,
      sha256: digest.toUpperCase(),
      size: size is int ? size : 0,
      minVersionCode: minCode is int ? minCode : 0,
      changelog: _asLines(json['changelog']),
      url: json['url'] as String?,
    );
  }
}

/// 新版本判断：只看 version_code（整数），版本名字符串不参与比较。
bool isNewerThan(UpdateManifest manifest, int currentCode) => manifest.versionCode > currentCode;

/// 当前版本低于清单要求的 min_version_code 时，也不该升级（防跨版本跳级）。
bool isTooOldFor(UpdateManifest manifest, int currentCode) => manifest.minVersionCode > currentCode;

class UpdateService {
  UpdateService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Future<UpdateManifest> fetchManifest({Duration timeout = const Duration(seconds: 12)}) async {
    final uri = Uri.parse(updateManifestUrl);
    try {
      final response = await _client.get(uri, headers: {'Cache-Control': 'no-cache'}).timeout(timeout);
      final text = utf8.decode(response.bodyBytes, allowMalformed: true);
      if (response.statusCode != 200) {
        throw UpdateException(
          '检查更新失败：服务器返回 HTTP ${response.statusCode}',
          detail: snippetOf(text),
        );
      }
      final decoded = json.decode(text);
      if (decoded is! Map<String, dynamic>) {
        throw UpdateException('检查更新失败：清单格式不对', detail: snippetOf(text));
      }
      return UpdateManifest.fromJson(decoded);
    } on UpdateException {
      rethrow;
    } on TimeoutException catch (e) {
      throw UpdateException('检查更新失败：等了 ${timeout.inSeconds} 秒没响应', detail: '$e');
    } on FormatException catch (e) {
      throw UpdateException('检查更新失败：清单不是合法 JSON', detail: e.message);
    } catch (e) {
      throw UpdateException(describeNetworkError(e, uri));
    }
  }

  /// 并发探测三个源：每个 3 秒超时，谁先返回合法清单用谁。
  ///
  /// 失败时逐源报原因（数据格式错误 / 连接失败 / 非 200），**不再一律说「网络错误」**。
  Future<UpdateCheck> checkFromSources(List<UpdateSource> sources, {Duration perSource = const Duration(seconds: 3)}) async {
    if (sources.isEmpty) {
      throw UpdateException('没有可用的更新源（设置里关掉了自动检查？）');
    }
    final settled = await Future.wait(
      sources.map((source) async {
        try {
          return await _checkOne(source, perSource);
        } catch (e) {
          return e;
        }
      }),
    );
    for (final item in settled) {
      if (item is UpdateCheck) return item;
    }
    final reasons = <String>[];
    for (var i = 0; i < settled.length; i++) {
      final err = settled[i];
      reasons.add(err is UpdateException ? err.message : '${sources[i].label}：$err');
    }
    throw UpdateException('每个源都没查到新版本：${reasons.join('；')}');
  }

  Future<UpdateCheck> _checkOne(UpdateSource source, Duration timeout) async {
    final uri = Uri.parse(source.manifestUrl);
    final http.Response response;
    try {
      response = await _client
          .get(uri, headers: const <String, String>{'Cache-Control': 'no-cache'})
          .timeout(timeout);
    } on TimeoutException {
      throw UpdateException('${source.label}：连接超时（${timeout.inSeconds} 秒）');
    } catch (e) {
      throw UpdateException('${source.label}：${describeNetworkError(e, uri)}');
    }
    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    if (response.statusCode != 200) {
      throw UpdateException('${source.label}：HTTP ${response.statusCode}', detail: snippetOf(text));
    }
    final Object? decoded;
    try {
      decoded = json.decode(text);
    } on FormatException catch (e) {
      throw UpdateException('${source.label}：数据格式错误（不是合法 JSON）', detail: e.message);
    }
    if (decoded is! Map<String, dynamic>) {
      throw UpdateException('${source.label}：数据格式错误（返回的不是清单，可能是网页）', detail: snippetOf(text));
    }
    try {
      return UpdateCheck(manifest: UpdateManifest.fromJson(decoded), source: source);
    } on FormatException catch (e) {
      throw UpdateException('${source.label}：数据格式错误（${e.message}）', detail: snippetOf(text));
    } catch (e) {
      throw UpdateException('${source.label}：数据格式错误（$e）', detail: snippetOf(text));
    }
  }

  /// 打开 APK 的字节流；下载进度由调用方边读边报。
  Future<http.StreamedResponse> openApkStream(UpdateManifest manifest, {List<UpdateSource>? sources}) async {
    final candidates = sources == null || sources.isEmpty ? <UpdateSource>[UpdateSource.server] : sources;
    Object? lastError;
    for (final source in candidates) {
      final uri = manifest.apkUriFor(source);
      try {
        final response = await _client.send(http.Request('GET', uri)).timeout(const Duration(seconds: 20));
        if (response.statusCode ~/ 100 != 2) {
          lastError = UpdateException('${source.label} 下载失败：HTTP ${response.statusCode}');
          continue;
        }
        return response;
      } catch (e) {
        lastError = e;
        continue;
      }
    }
    throw UpdateException('三个源都下载不了：${lastError ?? '未知错误'}');
  }

  void dispose() => _client.close();
}

String snippetOf(String text) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (flat.length <= 120) return flat;
  return '${flat.substring(0, 120)}…';
}

/// 更新源偏好：auto / lan / github / server / off。
class UpdatePrefs {
  static const String key = 'update.source';

  static const List<(String, String)> options = <(String, String)>[
    ('auto', '自动（推荐）'),
    ('lan', '只用局域网'),
    ('github', '只用 GitHub'),
    ('server', '只用服务器'),
    ('off', '关闭自动检查'),
  ];

  static Future<String> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key) ?? 'auto';
    } catch (_) {
      return 'auto';
    }
  }

  static Future<void> save(String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (_) {}
  }

  static String labelOf(String value) {
    for (final option in options) {
      if (option.$1 == value) return option.$2;
    }
    return '自动（推荐）';
  }
}
