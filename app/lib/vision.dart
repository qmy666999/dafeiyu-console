/// 模型「能不能看图」的默认判断。
///
/// 和后端 `bot/providers.py` 里的 `VISION_BY_MODEL` / `default_vision()` 保持一致：
/// 后端会在没勾选时用同一张表推断，App 这里只是为了把勾选框的默认值放对。
library;

const Map<String, bool> _knownVision = <String, bool>{
  // 本地
  'qwen3:14b': true,
  'qwen3-vl:4b': true,
  'qwen2.5-vl:3b': true,
  'qwen-vl-max': true,
  'qwen-vl-plus': true,
  'glm-4v': true,
  // 云端纯文本
  'deepseek-chat': false,
  'deepseek-reasoner': false,
  'qwen-max': false,
  'qwen-plus': false,
  'qwen-turbo': false,
  'glm-4-plus': false,
  'glm-4-flash': false,
};

/// 默认值：不确定就当「不支持」。
/// 宁可让用户自己勾上，也不要把图片悄悄发给看不了图的云端模型。
bool defaultVisionFor(String model) {
  final name = model.trim();
  if (name.isEmpty) return false;

  final known = _knownVision[name];
  if (known != null) return known;

  // 去掉 tag 再查一次，比如 qwen3:14b-instruct
  final head = name.contains(':') ? name.split(':').first : name;
  final knownHead = _knownVision[head];
  if (knownHead != null) return knownHead;

  if (name.startsWith('moonshot-v1')) return false;
  final lower = name.toLowerCase();
  if (lower.contains('-vl') || lower.contains('vision')) return true;
  if (lower.contains('llava')) return true;
  return false;
}


/// 按名字判断看不了图的模型（true / false / null=不确定）。
bool? isVisionModel(String name) {
  final n = name.toLowerCase();
  if (RegExp(r'(^|[-_.:/])(bge|embed|all-minilm|nomic-embed|rerank|whisper)([-_.:/]|$)').hasMatch(n)) {
    return false;
  }
  if (RegExp(r'(vl|llava|moondream|minicpm-v|internvl|pixtral|gemma3|qwen2\.5-vl|qwen3-vl)').hasMatch(n)) {
    return true;
  }
  return null;
}
