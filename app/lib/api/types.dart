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

/// 服务器里的一个用户（带显示名，选人时看得懂）。
class DirectoryUser {
  const DirectoryUser({
    required this.userId,
    required this.displayName,
    required this.avatarUrl,
    required this.roomCount,
    required this.isSelf,
    required this.isBot,
  });

  final String userId;
  final String displayName;
  final String avatarUrl;
  final int roomCount;
  final bool isSelf;
  final bool isBot;

  factory DirectoryUser.fromJson(Map<String, dynamic> d) {
    final uid = '${d['user_id'] ?? ''}';
    final name = '${d['display_name'] ?? ''}'.trim();
    return DirectoryUser(
      userId: uid,
      displayName: name.isEmpty ? localpartOf(uid) : name,
      avatarUrl: '${d['avatar_url'] ?? ''}',
      roomCount: (d['room_count'] as num?)?.toInt() ?? 0,
      isSelf: d['is_self'] == true,
      isBot: d['is_bot'] == true,
    );
  }

  /// `@qzr:host` -> `qzr`
  static String localpartOf(String userId) {
    final at = userId.indexOf(':');
    final head = at >= 0 ? userId.substring(0, at) : userId;
    return head.startsWith('@') ? head.substring(1) : head;
  }

  /// `@qzr:host` -> `@qzr`（列表里的小灰字）
  String get shortId {
    final at = userId.indexOf(':');
    return at >= 0 ? userId.substring(0, at) : userId;
  }

  bool get hasAvatar => avatarUrl.startsWith('mxc://');
}

/// 某个人的单独规则。
class AccessRule {
  const AccessRule({
    required this.userId,
    required this.displayName,
    required this.enabled,
    required this.proactive,
    required this.voice,
    required this.stickers,
    required this.topics,
    required this.blockedTopics,
    required this.extraPrompt,
  });

  final String userId;
  final String displayName;
  final bool enabled;
  final bool proactive;
  final bool voice;
  final bool stickers;
  final List<String> topics;
  final List<String> blockedTopics;
  final String extraPrompt;

  factory AccessRule.fromJson(Map<String, dynamic> d) {
    List<String> list(Object? value) {
      final out = <String>[];
      if (value is List) {
        for (final item in value) {
          final text = '$item'.trim();
          if (text.isNotEmpty && !out.contains(text)) out.add(text);
        }
      }
      return out;
    }

    final uid = '${d['user_id'] ?? ''}';
    final name = '${d['display_name'] ?? ''}'.trim();
    return AccessRule(
      userId: uid,
      displayName: name.isEmpty ? DirectoryUser.localpartOf(uid) : name,
      enabled: d['enabled'] != false,
      proactive: d['proactive'] == true,
      voice: d['voice'] != false,
      stickers: d['stickers'] != false,
      topics: list(d['topics']),
      blockedTopics: list(d['blocked_topics']),
      extraPrompt: '${d['extra_prompt'] ?? ''}'.trim(),
    );
  }

  AccessRule copyWith({
    bool? enabled,
    bool? proactive,
    bool? voice,
    bool? stickers,
    List<String>? topics,
    List<String>? blockedTopics,
    String? extraPrompt,
  }) {
    return AccessRule(
      userId: userId,
      displayName: displayName,
      enabled: enabled ?? this.enabled,
      proactive: proactive ?? this.proactive,
      voice: voice ?? this.voice,
      stickers: stickers ?? this.stickers,
      topics: topics ?? this.topics,
      blockedTopics: blockedTopics ?? this.blockedTopics,
      extraPrompt: extraPrompt ?? this.extraPrompt,
    );
  }

  /// 列表副标题：已禁止 / 允许 · 不限话题 / 允许 · 只聊 技术/工作
  String get summary {
    if (!enabled) {
      return '已禁止';
    }
    if (topics.isEmpty) {
      return '允许 · 不限话题';
    }
    return '允许 · 只聊 ${topics.join('/')}';
  }

  String get shortId {
    final at = userId.indexOf(':');
    return at >= 0 ? userId.substring(0, at) : userId;
  }
}

/// 全局规则 + 所有人的规则。
class AccessInfo {
  const AccessInfo({
    required this.mode,
    required this.whitelist,
    required this.blacklist,
    required this.perUser,
    required this.owner,
    required this.summary,
  });

  final String mode;
  final List<String> whitelist;
  final List<String> blacklist;
  final List<AccessRule> perUser;
  final String owner;
  final String summary;

  factory AccessInfo.fromJson(Map<String, dynamic> d) {
    List<String> list(Object? value) {
      final out = <String>[];
      if (value is List) {
        for (final item in value) {
          final text = '$item'.trim();
          if (text.isNotEmpty) out.add(text);
        }
      }
      return out;
    }

    final glob = d['global'];
    final g = glob is Map ? glob : const <String, dynamic>{};
    final users = <AccessRule>[];
    final raw = d['per_user'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) users.add(AccessRule.fromJson(Map<String, dynamic>.from(item)));
      }
    }
    return AccessInfo(
      mode: '${g['mode'] ?? 'everyone'}',
      whitelist: list(g['whitelist']),
      blacklist: list(g['blacklist']),
      perUser: users,
      owner: '${d['owner'] ?? ''}',
      summary: '${d['summary'] ?? ''}',
    );
  }

  String get modeLabel => switch (mode) {
        'whitelist' => '仅名单内',
        'blacklist' => '名单里的人不行',
        _ => '所有人都可以',
      };

  List<String> get names => switch (mode) {
        'whitelist' => whitelist,
        'blacklist' => blacklist,
        _ => const <String>[],
      };

  AccessRule? ruleFor(String userId) {
    for (final rule in perUser) {
      if (rule.userId == userId) return rule;
    }
    return null;
  }

  bool isOwner(String userId) => owner.isNotEmpty && userId == owner;
}