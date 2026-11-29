/// 数据模型：把后端 `{"ok": true, "data": ...}` 里的 data 转成强类型对象。
library;

class ApiException implements Exception {
  ApiException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

class PingResult {
  const PingResult({required this.ms, required this.time});

  final int ms;
  final String time;
}

class AppStatus {
  const AppStatus({
    required this.synapseUp,
    required this.botUp,
    required this.heartbeatAge,
    required this.asrUp,
    required this.ollamaUp,
    required this.loadedModel,
    required this.mediaProxyUp,
    required this.diskFree,
    required this.diskTotal,
    required this.cpu,
    required this.mem,
    required this.uptime,
    this.modelProviderName,
    this.modelName,
    this.modelKind,
    this.modelVision,
  });

  final bool synapseUp;
  final bool botUp;
  final int? heartbeatAge;
  final bool asrUp;
  final bool ollamaUp;
  final String? loadedModel;
  final bool mediaProxyUp;
  final String diskFree;
  final String diskTotal;
  final double cpu;
  final double mem;
  final String uptime;

  /// 后端 0.3.0 起多给的 `model` 段：大肥鱼现在用哪家供应商的哪个模型。
  final String? modelProviderName;
  final String? modelName;
  final String? modelKind;
  final bool? modelVision;

  factory AppStatus.fromJson(Map<String, dynamic> d) {
    Map<String, dynamic> sub(String key) {
      final value = d[key];
      return value is Map<String, dynamic> ? value : const <String, dynamic>{};
    }

    double number(Object? value) {
      if (value is num) return value.toDouble();
      return double.tryParse('${value ?? ''}') ?? 0;
    }

    final synapse = sub('synapse');
    final bot = sub('bot');
    final asr = sub('asr');
    final ollama = sub('ollama');
    final proxy = sub('mediaProxy');
    final loaded = ollama['loaded'];
    final model = sub('model');
    final providerName = model['providerName'];
    final modelName = model['model'];
    final modelKind = model['kind'];
    return AppStatus(
      synapseUp: synapse['up'] == true,
      botUp: bot['up'] == true,
      heartbeatAge: (bot['heartbeatAge'] as num?)?.toInt(),
      asrUp: asr['up'] == true,
      ollamaUp: ollama['up'] == true,
      loadedModel: loaded is String && loaded.isNotEmpty ? loaded : null,
      mediaProxyUp: proxy['up'] == true,
      diskFree: '${d['diskFree'] ?? '—'}',
      diskTotal: '${d['diskTotal'] ?? '—'}',
      cpu: number(d['cpu']),
      mem: number(d['mem']),
      uptime: '${d['uptime'] ?? '—'}',
      modelProviderName: providerName is String && providerName.isNotEmpty ? providerName : null,
      modelName: modelName is String && modelName.isNotEmpty ? modelName : null,
      modelKind: modelKind is String && modelKind.isNotEmpty ? modelKind : null,
      modelVision: model['vision'] is bool ? model['vision'] as bool : null,
    );
  }

  /// 后端返回的是 "86.5 GB" 这样的字符串，这里取出数字。
  static double gigabytes(String text) {
    final match = RegExp(r'[\d.]+').firstMatch(text);
    return double.tryParse(match?.group(0) ?? '') ?? 0;
  }

  double get diskFreeGB => gigabytes(diskFree);
  double get diskTotalGB => gigabytes(diskTotal);

  double get diskUsedFraction {
    final total = diskTotalGB;
    if (total <= 0) return 0;
    final used = total - diskFreeGB;
    return (used / total).clamp(0.0, 1.0);
  }

  bool get botHeartbeatStale => heartbeatAge != null && heartbeatAge! > 120;
}

class ModelInfo {
  const ModelInfo({
    required this.name,
    required this.sizeBytes,
    required this.sizeGB,
    required this.params,
    required this.quant,
    required this.loaded,
    required this.modified,
  });

  final String name;
  final int sizeBytes;
  final double sizeGB;
  final String? params;
  final String? quant;
  final bool loaded;
  final String? modified;

  factory ModelInfo.fromJson(Map<String, dynamic> d) {
    final size = d['size'];
    final params = d['params'];
    final quant = d['quant'];
    final modified = d['modified'];
    return ModelInfo(
      name: '${d['name'] ?? '未知模型'}',
      sizeBytes: size is num ? size.toInt() : 0,
      sizeGB: (d['sizeGB'] as num?)?.toDouble() ?? 0,
      params: params is String && params.isNotEmpty ? params : null,
      quant: quant is String && quant.isNotEmpty ? quant : null,
      loaded: d['loaded'] == true,
      modified: modified is String ? modified : null,
    );
  }

  String get sizeLabel => sizeGB >= 1
      ? '${sizeGB.toStringAsFixed(2)} GB'
      : '${(sizeGB * 1024).round()} MB';

  String get summary =>
      [sizeLabel, ?params, ?quant].join(' · ');
}

class BotInfo {
  const BotInfo({
    required this.model,
    required this.persona,
    required this.running,
    required this.temperature,
    this.provider,
    this.providerName,
    this.providerKind,
    this.vision,
  });

  final String model;
  final String persona;
  final bool running;
  final double? temperature;
  final String? provider;
  final String? providerName;
  final String? providerKind;
  final bool? vision;

  factory BotInfo.fromJson(Map<String, dynamic> d) {
    final provider = d['provider'];
    final providerName = d['providerName'];
    final providerKind = d['providerKind'];
    return BotInfo(
      model: '${d['model'] ?? '未知'}',
      persona: '${d['persona'] ?? '大肥鱼'}',
      running: d['running'] == true,
      temperature: (d['temperature'] as num?)?.toDouble(),
      provider: provider is String && provider.isNotEmpty ? provider : null,
      providerName: providerName is String && providerName.isNotEmpty ? providerName : null,
      providerKind: providerKind is String && providerKind.isNotEmpty ? providerKind : null,
      vision: d['vision'] is bool ? d['vision'] as bool : null,
    );
  }
}

class PullProgress {
  const PullProgress({
    required this.status,
    this.total,
    this.completed,
    this.digest,
  });

  final String status;
  final int? total;
  final int? completed;
  final String? digest;

  double? get fraction {
    final t = total;
    final c = completed;
    if (t == null || c == null || t <= 0) return null;
    return (c / t).clamp(0.0, 1.0);
  }

  String get label {
    final t = total;
    final c = completed;
    if (t != null && t > 0 && c != null) {
      return '正在下载 ${_size(c)} / ${_size(t)}';
    }
    switch (status) {
      case 'pulling manifest':
        return '正在获取清单…';
      case 'verifying sha256 digest':
        return '正在校验文件…';
      case 'writing manifest':
        return '正在写入清单…';
      case 'removing any unused layers':
        return '正在清理旧文件…';
      case 'success':
      case 'done':
        return '下载完成';
      default:
        return status.isEmpty ? '正在准备…' : status;
    }
  }

  static String _size(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
}

/// 一家模型供应商（本机 Ollama 只是其中一家）。
class ProviderInfo {
  const ProviderInfo({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.kind,
    required this.models,
    required this.activeModel,
    required this.vision,
    required this.visionModel,
    required this.enabled,
    required this.hasKey,
    required this.keyMasked,
    required this.active,
  });

  final String id;
  final String name;
  final String baseUrl;

  /// 后端算好的「本机」/「云端」。
  final String kind;
  final List<String> models;
  final String activeModel;
  final bool vision;
  final String visionModel;
  final bool enabled;
  final bool hasKey;

  /// 形如 `sk-a1b2****5678`；永远拿不到完整 key。
  final String keyMasked;
  final bool active;

  factory ProviderInfo.fromJson(Map<String, dynamic> d) {
    final models = d['models'];
    final list = <String>[];
    if (models is List) {
      for (final item in models) {
        if (item is String && item.trim().isNotEmpty) list.add(item.trim());
      }
    }
    String text(Object? value) => value is String ? value.trim() : '';
    return ProviderInfo(
      id: text(d['id']),
      name: text(d['name']),
      baseUrl: text(d['baseUrl']),
      kind: text(d['kind']).isEmpty ? '本机' : text(d['kind']),
      models: list,
      activeModel: text(d['activeModel']),
      vision: d['vision'] == true,
      visionModel: text(d['visionModel']),
      enabled: d['enabled'] != false,
      hasKey: d['hasKey'] == true,
      keyMasked: text(d['keyMasked']),
      active: d['active'] == true,
    );
  }

  bool get isLocal => kind == '本机';

  String get modelLabel => activeModel.isEmpty
      ? (models.isEmpty ? '还没选模型' : models.first)
      : activeModel;

  /// 「qwen3:14b · 局域网 · 支持看图」
  String get summary => [modelLabel, isLocal ? '局域网' : '云端', vision ? '支持看图' : '不支持看图'].join(' · ');
}

class ProviderTestResult {
  const ProviderTestResult({
    required this.reachable,
    required this.latencyMs,
    required this.model,
    required this.reply,
  });

  final bool reachable;
  final int latencyMs;
  final String model;
  final String reply;

  factory ProviderTestResult.fromJson(Map<String, dynamic> d) {
    return ProviderTestResult(
      reachable: d['reachable'] == true,
      latencyMs: (d['latency_ms'] as num?)?.toInt() ?? 0,
      model: '${d['model'] ?? ''}',
      reply: '${d['reply'] ?? ''}',
    );
  }
}

/// 大肥鱼人设（persona.md）。
class PersonaInfo {
  const PersonaInfo({
    required this.content,
    required this.length,
    required this.updatedAt,
    required this.path,
    required this.isDefault,
  });

  final String content;
  final int length;
  final String updatedAt;
  final String path;
  final bool isDefault;

  factory PersonaInfo.fromJson(Map<String, dynamic> d) {
    final content = '${d['content'] ?? ''}';
    return PersonaInfo(
      content: content,
      length: (d['length'] as num?)?.toInt() ?? content.trim().length,
      updatedAt: '${d['updated_at'] ?? ''}',
      path: '${d['path'] ?? ''}',
      isDefault: d['is_default'] == true,
    );
  }

  /// 07:30:12 这种时分秒，空的话不显示。
  String get clockLabel {
    if (updatedAt.isEmpty) {
      return '';
    }
    final parts = updatedAt.split(' ');
    return parts.length > 1 ? parts[1] : updatedAt;
  }
}