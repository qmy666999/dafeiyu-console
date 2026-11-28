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
  });

  final String model;
  final String persona;
  final bool running;
  final double? temperature;

  factory BotInfo.fromJson(Map<String, dynamic> d) {
    return BotInfo(
      model: '${d['model'] ?? '未知'}',
      persona: '${d['persona'] ?? '大肥鱼'}',
      running: d['running'] == true,
      temperature: (d['temperature'] as num?)?.toDouble(),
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
