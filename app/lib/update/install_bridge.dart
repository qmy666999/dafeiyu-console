import 'package:flutter/services.dart';

import 'update_errors.dart';

/// 调不到系统安装器时，告诉用户差在哪儿，并给他一个直达设置页的入口。
class InstallBridge {
  static const MethodChannel _channel = MethodChannel('chat.dafeiyu.console/installer');

  static Future<void> install(String path) async {
    try {
      await _channel.invokeMethod<String>('install', {'path': path});
    } on PlatformException catch (e) {
      throw UpdateException(_friendly(e.code), detail: e.message);
    } on MissingPluginException catch (e) {
      throw UpdateException('这台设备不支持应用内安装（只有 Android 能装 APK）', detail: '$e');
    }
  }

  static Future<void> openInstallSettings() async {
    try {
      await _channel.invokeMethod<String>('openInstallSettings');
    } on PlatformException catch (e) {
      throw UpdateException(_friendly(e.code), detail: e.message);
    } on MissingPluginException catch (e) {
      throw UpdateException('打不开安装设置页', detail: '$e');
    }
  }

  static String _friendly(String? code) {
    switch (code) {
      case 'no_installer':
        return '系统里没有安装器，装不了 APK';
      case 'no_permission':
        return '系统不让装：去「设置 → 应用 → 大肥鱼控制台 → 安装未知应用」里允许一下';
      case 'no_settings':
        return '打不开系统的「安装未知应用」设置页，手动去设置里找一下';
      case 'bad_args':
        return '安装失败：APK 路径不对';
      default:
        return '安装失败：$code';
    }
  }
}
