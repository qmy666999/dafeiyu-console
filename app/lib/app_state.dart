import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/console.dart';

/// 全局设置：服务器地址存 shared_preferences，Token 存系统安全存储。
///
/// 启动时先出界面，再异步读本地设置（不碰网络）。
class AppState extends ChangeNotifier {
  /// 出门（手机开着 Tailscale）走这条；Tailscale serve 把 /console 转给 9200，
  /// 公网走 443 的 /console（Tailscale Funnel），手机不用装 Tailscale。
  /// 旧地址 https://qmypc.tail7337aa.ts.net:8443/console 只在装了 Tailscale 时可用。
  static const String remoteBaseUrl = 'https://qmypc.tail7337aa.ts.net/console';

  /// 在家同一 Wi-Fi：直连电脑的 9200，不经过 Tailscale。
  static const String lanBaseUrl = 'http://192.168.31.154:9200';

  static const String defaultBaseUrl = remoteBaseUrl;
  /// 版本号从 package_info_plus 读（来源是 pubspec 的 version），不在代码里写死。
  String appVersion = '';

  /// 界面直接用的版本文案，例如「0.2.0 (2)」。
  String get appVersionLabel => appVersion.isEmpty ? '版本读取中…' : appVersion;

  String _baseUrl = defaultBaseUrl;
  String _token = '';
  bool _ready = false;
  ApiClient _api = ApiClient(baseUrl: defaultBaseUrl);

  String get baseUrl => _baseUrl;
  String get token => _token;
  bool get ready => _ready;
  ApiClient get api => _api;

  Future<void> load() async {
    await _loadVersion();
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString('server_base_url');
      if (stored != null && stored.trim().isNotEmpty) {
        _baseUrl = stored.trim();
      }
      const storage = FlutterSecureStorage();
      final token = await storage.read(key: 'console_token');
      if (token != null) _token = token;
    } catch (e) {
      debugPrint('读取本地设置失败，先用默认值：$e');
    }
    _api = ApiClient(baseUrl: _baseUrl, token: _token);
    _ready = true;
    notifyListeners();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final build = info.buildNumber.trim();
      appVersion = build.isEmpty ? info.version : '${info.version} ($build)';
    } catch (e) {
      debugPrint('读版本号失败：$e');
      appVersion = '未知版本';
    }
  }

  Future<void> updateSettings({required String baseUrl, required String token}) async {
    _baseUrl = baseUrl.trim();
    _token = token.trim();
    _api = ApiClient(baseUrl: _baseUrl, token: _token);
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('server_base_url', _baseUrl);
    } catch (e) {
      debugPrint('保存服务器地址失败：$e');
    }
    try {
      const storage = FlutterSecureStorage();
      await storage.write(key: 'console_token', value: _token);
    } catch (e) {
      debugPrint('保存 Token 失败：$e');
    }
  }
}
