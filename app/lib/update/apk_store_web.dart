import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'update_errors.dart';

/// 网页版没有文件系统，也没有系统安装器：这里只把字节收在内存里，
/// 用来在浏览器里把「下载进度 / 校验」这两步跑通，真正安装要在手机上。
class ApkFile {
  const ApkFile({required this.path, required this.size, required this.installable, this.bytes});

  final String path;
  final int size;
  final bool installable;
  final Uint8List? bytes;

  String get sizeLabel {
    const mb = 1024 * 1024;
    if (size >= mb) return '${(size / mb).toStringAsFixed(1)} MB';
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }
}

class ApkDownload {
  ApkDownload._(this._fileName);

  final String _fileName;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  int _written = 0;

  String get location => '内存（网页版）';

  int get writtenBytes => _written;

  static Future<ApkDownload> create(String fileName) async => ApkDownload._(fileName);

  void add(List<int> chunk) {
    _buffer.add(chunk);
    _written += chunk.length;
  }

  Future<ApkFile> finish() async {
    final bytes = _buffer.takeBytes();
    return ApkFile(path: _fileName, size: bytes.length, installable: false, bytes: bytes);
  }

  Future<void> abort() async {
    _buffer.clear();
    _written = 0;
  }
}

Future<bool> verifyApk(ApkFile file, String expectedSha256) async {
  if (expectedSha256.isEmpty) return false;
  final bytes = file.bytes;
  if (bytes == null) return false;
  final digest = sha256.convert(bytes);
  return digest.toString().toUpperCase() == expectedSha256.toUpperCase();
}

Future<void> installApk(ApkFile file) async {
  throw UpdateException('网页里装不了 APK：这一步要在 Android 手机上做');
}

Future<void> discardApk(ApkFile file) async {
  // 网页版本来就没落盘，没东西可删
}
