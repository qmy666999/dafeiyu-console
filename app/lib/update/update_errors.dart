/// 更新相关的小类型：报错和取消。
class UpdateException implements Exception {
  UpdateException(this.message, {this.detail});

  final String message;
  final String? detail;

  String get fullText => detail == null ? message : '$message（$detail）';

  @override
  String toString() => fullText;
}

class UpdateCancelled implements Exception {
  const UpdateCancelled();

  @override
  String toString() => '已取消';
}
