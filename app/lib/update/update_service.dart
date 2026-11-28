import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api/console.dart';
import 'update_errors.dart';

export 'update_errors.dart';

/// 更新清单和 APK 都在这个站上（FluffyChatX 的清单也在这儿，控制台单独一个 console.json）。
const String updateHost = 'https://qmypc.tail7337aa.ts.net';
const String updateManifestUrl = '$updateHost/updates/console.json';

/// 安装包在手机上显示成中文名，服务器上仍然是 ASCII 名。
const String updateAppCnName = '大肥鱼服务器';

/// 清单里的一个版本。字段和服务器上的 console.json 一一对应。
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
  });

  final int versionCode;
  final String versionName;
  final String displayName;
  final String apkUrl;
  final String sha256;
  final int size;
  final int minVersionCode;
  final String changelog;

  /// 相对地址补成完整 URL（清单里写的是 /updates/xxx.apk）。
  Uri get apkUri => Uri.parse(updateHost).resolve(apkUrl);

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
    final apk = json['apk_url'];
    final digest = json['sha256'];
    if (code is! int) {
      throw UpdateException('清单里的 version_code 不是整数', detail: '$code');
    }
    if (name is! String || name.isEmpty) {
      throw UpdateException('清单里没有 version_name');
    }
    if (apk is! String || apk.isEmpty) {
      throw UpdateException('清单里没有 apk_url');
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
      changelog: (json['changelog'] as String?) ?? '',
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

  /// 打开 APK 的字节流；下载进度由调用方边读边报。
  Future<http.StreamedResponse> openApkStream(UpdateManifest manifest) async {
    final uri = manifest.apkUri;
    try {
      final response = await _client.send(http.Request('GET', uri));
      if (response.statusCode != 200) {
        throw UpdateException('下载失败：服务器返回 HTTP ${response.statusCode}', detail: uri.toString());
      }
      return response;
    } on UpdateException {
      rethrow;
    } catch (e) {
      throw UpdateException(describeNetworkError(e, uri));
    }
  }

  void dispose() => _client.close();
}

String snippetOf(String text) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (flat.length <= 120) return flat;
  return '${flat.substring(0, 120)}…';
}
