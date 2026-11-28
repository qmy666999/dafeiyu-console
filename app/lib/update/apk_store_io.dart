import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'install_bridge.dart';

/// 下载下来的那个 APK。
class ApkFile {
  const ApkFile({required this.path, required this.size, required this.installable});

  final String path;
  final int size;
  final bool installable;

  String get sizeLabel {
    const mb = 1024 * 1024;
    if (size >= mb) return '${(size / mb).toStringAsFixed(1)} MB';
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }
}

/// 往 `<临时目录>/update/大肥鱼服务器-vX.apk` 里写。
class ApkDownload {
  ApkDownload._(this._file, this._sink);

  final File _file;
  final IOSink _sink;
  int _written = 0;

  String get location => _file.path;

  int get writtenBytes => _written;

  static Future<ApkDownload> create(String fileName) async {
    final temp = await getTemporaryDirectory();
    final dir = Directory('${temp.path}${Platform.pathSeparator}update');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    if (file.existsSync()) file.deleteSync();
    return ApkDownload._(file, file.openWrite());
  }

  void add(List<int> chunk) {
    _sink.add(chunk);
    _written += chunk.length;
  }

  Future<ApkFile> finish() async {
    await _sink.flush();
    await _sink.close();
    final size = _file.existsSync() ? _file.lengthSync() : 0;
    return ApkFile(path: _file.path, size: size, installable: true);
  }

  /// 取消或出错时把半截文件删掉，别留垃圾。
  Future<void> abort() async {
    try {
      await _sink.flush();
      await _sink.close();
    } catch (_) {
      // 关不掉的流不用管，下面删文件才是正事
    }
    if (_file.existsSync()) _file.deleteSync();
  }
}

Future<bool> verifyApk(ApkFile file, String expectedSha256) async {
  if (expectedSha256.isEmpty) return false;
  final f = File(file.path);
  if (!f.existsSync()) return false;
  final digest = sha256.convert(await f.readAsBytes());
  return digest.toString().toUpperCase() == expectedSha256.toUpperCase();
}

Future<void> installApk(ApkFile file) => InstallBridge.install(file.path);

/// 校验没过就把坏包删掉，免得下次误装。
Future<void> discardApk(ApkFile file) async {
  final f = File(file.path);
  if (f.existsSync()) f.deleteSync();
}
