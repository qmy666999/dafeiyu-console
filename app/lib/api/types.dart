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
  const PingResult({required this.ms, required this.time, this.version = ''});

  final int ms;
  final String time;

  /// 服务器版本（`/api/health` 才有）。
  final String version;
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
    this.chat,
    this.visionSlot,
    this.mode,
  });

  final String model;
  final String persona;
  final bool running;
  final double? temperature;
  final String? provider;
  final String? providerName;
  final String? providerKind;
  final bool? vision;

  /// 双槽位：对话模型 / 看图模型。
  final ModelSlot? chat;
  final ModelSlot? visionSlot;

  /// direct = 主模型自己看图；relay = 看图模型转述；off = 没有独立看图。
  final String? mode;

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
      chat: ModelSlot.maybe(d['chat']),
      visionSlot: ModelSlot.maybe(d['vision']),
      mode: d['mode'] is String ? d['mode'] as String : null,
    );
  }

  bool get visionStandalone => visionSlot?.enabled == true;

  /// 「云端 · 上下文 64K · 输出 8K」
  String get chatSubtitle {
    final slot = chat;
    if (slot == null || slot.model.isEmpty) return '还没读到对话模型';
    final bits = <String>[
      slot.kind.isEmpty ? '未知位置' : slot.kind,
      if (slot.contextWindow != null) '上下文 ${slot.contextLabel}',
    ];
    return bits.join(' · ');
  }

  /// 「本机 · 可达 · 转述模式」/「未设置 · 发图时会提示看不清」
  String get visionSubtitle {
    final slot = visionSlot;
    if (slot == null || !slot.enabled || slot.model.isEmpty) {
      return '未设置 · 发图时会提示看不清';
    }
    final bits = <String>[
      slot.kind.isEmpty ? '未知位置' : slot.kind,
      slot.reachable ? '可达' : '连不上',
      switch (mode) {
        'relay' => '转述模式',
        'direct' => '主模型自己看',
        _ => '已关闭',
      },
    ];
    return bits.join(' · ');
  }
}

/// providers.json 里 roles.chat / roles.vision 的一份快照。
class ModelSlot {
  const ModelSlot({
    required this.provider,
    required this.providerName,
    required this.model,
    required this.kind,
    required this.enabled,
    required this.reachable,
    this.contextWindow,
    this.outputWindow,
    this.visionCapable = false,
    this.exists,
  });

  final String provider;
  final String providerName;
  final String model;
  final String kind;
  final bool enabled;
  final bool reachable;
  final int? contextWindow;

  /// 最大输出（token）。后端老版本没有这个字段，就为 null。
  final int? outputWindow;
  final bool visionCapable;

  /// true 已下载 / false 不在电脑上 / null 无法确认（连不上）
  final bool? exists;

  static ModelSlot? maybe(Object? raw) {
    if (raw is! Map) return null;
    final d = raw.cast<String, dynamic>();
    String text(Object? v) => v is String ? v.trim() : '';
    return ModelSlot(
      provider: text(d['provider']),
      providerName: text(d['providerName']),
      model: text(d['model']),
      kind: text(d['kind']),
      enabled: d['enabled'] != false,
      reachable: d['reachable'] == true,
      contextWindow: _ctxValue(d['contextWindow'], 0),
      outputWindow: _ctxValue(d['contextWindow'], 1),
      visionCapable: d['visionCapable'] == true,
      exists: d['exists'] is bool ? d['exists'] as bool : null,
    );
  }

  /// 后端的 contextWindow 历史上出现过三种形态：数字、[ctx, out] 数组、
  /// {context, output} 对象。这里统统兼容，避免一处类型不符就整页读取失败。
  static int? _ctxValue(Object? raw, int index) {
    if (raw is num) return index == 0 ? raw.toInt() : null;
    if (raw is List && raw.isNotEmpty) {
      final v = index < raw.length ? raw[index] : null;
      return v is num ? v.toInt() : null;
    }
    if (raw is Map) {
      final v = raw[index == 0 ? 'context' : 'output'];
      return v is num ? v.toInt() : null;
    }
    return null;
  }

  /// 65536 → 64K；1048576 → 1M
  String get contextLabel {
    final n = contextWindow;
    if (n == null || n <= 0) return '未知';
    if (n >= 1048576) return '${(n / 1048576).toStringAsFixed(0)}M';
    if (n >= 1024) return '${(n / 1024).round()}K';
    return '$n';
  }

  String get display => providerName.isEmpty ? model : '$providerName · $model';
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

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

List<String> _strings(Object? value) {
  if (value is List) {
    return <String>[for (final v in value) if (v != null) '$v'];
  }
  return const <String>[];
}
// ---------- 管理：账号 / 群聊 ----------

String _short(String uid) {
  final local = uid.split(':').first;
  return local.startsWith('@') ? local : '@$local';
}

/// 管理接口里的一行账号。
class AdminUser {
  const AdminUser({
    required this.userId,
    required this.displayName,
    required this.roomCount,
    required this.messageCount,
    required this.lastSeenAt,
    required this.lastSeenDays,
    required this.createdAt,
    required this.isOwner,
    required this.isBot,
    required this.isAdmin,
    required this.deactivated,
    required this.flags,
    required this.suspicious,
  });

  final String userId;
  final String displayName;
  final int roomCount;
  final int? messageCount;
  final String? lastSeenAt;
  final int? lastSeenDays;
  final String? createdAt;
  final bool isOwner;
  final bool isBot;
  final bool isAdmin;
  final bool deactivated;
  final List<String> flags;
  final bool suspicious;

  String get shortId => _short(userId);
  String get initial => displayName.isEmpty ? '?' : displayName.substring(0, 1);

  String get meta {
    final bits = <String>['$roomCount 个房间'];
    if (messageCount != null) bits.add('$messageCount 条消息');
    if (lastSeenDays == null) {
      bits.add('从未登录');
    } else if (lastSeenDays == 0) {
      bits.add('今天活跃');
    } else {
      bits.add('$lastSeenDays 天前活跃');
    }
    return bits.join(' · ');
  }

  /// 缓存到 shared_preferences 用：字段名和 fromJson 保持一致。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'user_id': userId,
        'display_name': displayName,
        'room_count': roomCount,
        'message_count': messageCount,
        'last_seen_at': lastSeenAt,
        'last_seen_days': lastSeenDays,
        'created_at': createdAt,
        'is_owner': isOwner,
        'is_bot': isBot,
        'is_admin': isAdmin,
        'deactivated': deactivated,
        'flags': flags,
        'suspicious': suspicious,
      };

  factory AdminUser.fromJson(Map<String, dynamic> d) => AdminUser(
        userId: '${d['user_id'] ?? ''}',
        displayName: '${d['display_name'] ?? ''}',
        roomCount: _int(d['room_count']) ?? 0,
        messageCount: _int(d['message_count']),
        lastSeenAt: d['last_seen_at'] as String?,
        lastSeenDays: _int(d['last_seen_days']),
        createdAt: d['created_at'] as String?,
        isOwner: d['is_owner'] == true,
        isBot: d['is_bot'] == true,
        isAdmin: d['is_admin'] == true,
        deactivated: d['deactivated'] == true,
        flags: _strings(d['flags']),
        suspicious: d['suspicious'] == true,
      );
}

/// 账号详情：列表字段 + 注册时间 / 是否管理员这些。
class AdminUserDetail extends AdminUser {
  const AdminUserDetail({
    required super.userId,
    required super.displayName,
    required super.roomCount,
    required super.messageCount,
    required super.lastSeenAt,
    required super.lastSeenDays,
    required super.createdAt,
    required super.isOwner,
    required super.isBot,
    required super.isAdmin,
    required super.deactivated,
    required super.flags,
    required super.suspicious,
    required this.threepids,
  });

  final List<String> threepids;

  factory AdminUserDetail.fromJson(Map<String, dynamic> d) => AdminUserDetail(
        userId: '${d['user_id'] ?? ''}',
        displayName: '${d['display_name'] ?? ''}',
        roomCount: _int(d['room_count']) ?? 0,
        messageCount: _int(d['message_count']),
        lastSeenAt: d['last_seen_at'] as String?,
        lastSeenDays: _int(d['last_seen_days']),
        createdAt: d['created_at'] as String?,
        isOwner: d['is_owner'] == true,
        isBot: d['is_bot'] == true,
        isAdmin: d['is_admin'] == true,
        deactivated: d['deactivated'] == true,
        flags: _strings(d['flags']),
        suspicious: d['suspicious'] == true,
        threepids: _strings(d['threepids']),
      );
}

/// 管理接口里的一行群聊。
class AdminRoom {
  const AdminRoom({
    required this.roomId,
    required this.name,
    required this.members,
    required this.messages,
    required this.mediaCount,
    required this.lastMessageAt,
    required this.creator,
    required this.flags,
    required this.suspicious,
    this.protected = false,
    this.protectedReason = '',
  });

  final String roomId;
  final String name;
  final int members;
  final int? messages;
  final int? mediaCount;
  final String? lastMessageAt;
  final String? creator;
  final List<String> flags;
  final bool suspicious;
  final bool protected;
  final String protectedReason;

  String get meta {
    final bits = <String>['$members 人'];
    if (messages != null) bits.add('$messages 条消息');
    bits.add(lastMessageAt == null ? '没有消息' : '最后 $lastMessageAt');
    return bits.join(' · ');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'room_id': roomId,
        'name': name,
        'members': members,
        'messages': messages,
        'media_count': mediaCount,
        'last_message_at': lastMessageAt,
        'creator': creator,
        'flags': flags,
        'suspicious': suspicious,
        'protected': protected,
        'protected_reason': protectedReason,
      };

  factory AdminRoom.fromJson(Map<String, dynamic> d) => AdminRoom(
        roomId: '${d['room_id'] ?? ''}',
        name: '${d['name'] ?? ''}',
        members: _int(d['members']) ?? 0,
        messages: _int(d['messages']),
        mediaCount: _int(d['media_count']),
        lastMessageAt: d['last_message_at'] as String?,
        creator: d['creator'] as String?,
        flags: _strings(d['flags']),
        suspicious: d['suspicious'] == true,
        protected: d['protected'] == true,
        protectedReason: '${d['protected_reason'] ?? ''}',
      );

  /// `!abcdef:server` 里取 `!abcdef`，列表和兜底名字都用它。
  String get shortId {
    final withoutServer = roomId.split(':').first;
    if (withoutServer.length <= 12) return withoutServer;
    return withoutServer.substring(0, 12);
  }

  /// 没有名字的房间用 id 片段顶上，列表里不至于一排「（没有名字）」。
  String get title {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.contains('没有名字')) return shortId;
    return trimmed;
  }

  /// 列表排序用：有名字的排前面，再按人数、消息数。
  int get sortRank => (name.trim().isEmpty || name.trim().contains('没有名字')) ? 1 : 0;

}

class RoomMember {
  const RoomMember({required this.userId, required this.displayName, required this.isOwner, required this.isBot});

  final String userId;
  final String displayName;
  final bool isOwner;
  final bool isBot;

  String get shortId => _short(userId);

  factory RoomMember.fromJson(Map<String, dynamic> d) => RoomMember(
        userId: '${d['user_id'] ?? ''}',
        displayName: '${d['display_name'] ?? ''}',
        isOwner: d['is_owner'] == true,
        isBot: d['is_bot'] == true,
      );
}

class AdminRoomDetail extends AdminRoom {
  const AdminRoomDetail({
    required super.roomId,
    required super.name,
    required super.members,
    required super.messages,
    required super.mediaCount,
    required super.lastMessageAt,
    required super.creator,
    required super.flags,
    required super.suspicious,
    required this.rawName,
    required this.memberList,
    required this.mediaBytes,
    required this.createdAt,
  });

  final String rawName;
  final List<RoomMember> memberList;
  final int? mediaBytes;
  final String? createdAt;

  String get freeEstimate {
    if (mediaBytes != null && mediaBytes! > 0) {
      final mb = mediaBytes! / (1024 * 1024);
      return '约 ${mb.toStringAsFixed(1)} MB';
    }
    return '无法估算';
  }

  factory AdminRoomDetail.fromJson(Map<String, dynamic> d) => AdminRoomDetail(
        roomId: '${d['room_id'] ?? ''}',
        name: '${d['name'] ?? ''}',
        members: _int(d['members']) ?? 0,
        messages: _int(d['messages']),
        mediaCount: _int(d['media_count']),
        lastMessageAt: d['last_message_at'] as String?,
        creator: d['creator'] as String?,
        flags: _strings(d['flags']),
        suspicious: d['suspicious'] == true,
        rawName: '${d['raw_name'] ?? ''}',
        memberList: <RoomMember>[
          for (final m in (d['member_list'] as List<dynamic>? ?? const <dynamic>[]))
            RoomMember.fromJson(m as Map<String, dynamic>),
        ],
        mediaBytes: _int(d['media_bytes']),
        createdAt: d['created_at'] as String?,
      );
}

/// 管理分页：一页数据 + 总数 + 下一页起点（null 表示到底了）。
class AdminUsersData {
  const AdminUsersData({
    required this.users,
    required this.total,
    required this.nextFrom,
    required this.partial,
    required this.suspicious,
  });

  final List<AdminUser> users;
  final int total;
  final int? nextFrom;
  final bool partial;
  final int suspicious;

  bool get hasMore => nextFrom != null;

  factory AdminUsersData.fromJson(Map<String, dynamic> d) {
    final raw = d['users'];
    final users = <AdminUser>[
      if (raw is List)
        for (final row in raw)
          if (row is Map<String, dynamic>) AdminUser.fromJson(row),
    ];
    return AdminUsersData(
      users: users,
      total: _int(d['total']) ?? users.length,
      nextFrom: _int(d['next_from']),
      partial: d['partial'] == true,
      suspicious: _int(d['suspicious']) ?? users.where((u) => u.suspicious).length,
    );
  }
}

class AdminRoomsData {
  const AdminRoomsData({
    required this.rooms,
    required this.total,
    required this.nextFrom,
    required this.partial,
    required this.suspicious,
  });

  final List<AdminRoom> rooms;
  final int total;
  final int? nextFrom;
  final bool partial;
  final int suspicious;

  bool get hasMore => nextFrom != null;

  factory AdminRoomsData.fromJson(Map<String, dynamic> d) {
    final raw = d['rooms'];
    final rooms = <AdminRoom>[
      if (raw is List)
        for (final row in raw)
          if (row is Map<String, dynamic>) AdminRoom.fromJson(row),
    ];
    return AdminRoomsData(
      rooms: rooms,
      total: _int(d['total']) ?? rooms.length,
      nextFrom: _int(d['next_from']),
      partial: d['partial'] == true,
      suspicious: _int(d['suspicious']) ?? rooms.where((r) => r.suspicious).length,
    );
  }
}

/// 供应商的上下文与余额（`GET /api/providers/{id}/meta`）。
class ProviderMeta {
  const ProviderMeta({
    this.providerId = '',
    this.model,
    this.kind,
    required this.contextWindow,
    required this.maxOutput,
    required this.ctxSource,
    required this.runningContext,
    required this.paramSize,
    required this.quantization,
    required this.balance,
    required this.error,
  });

  final String providerId;
  final String? model;
  final String? kind;
  final int? contextWindow;
  final int? maxOutput;
  final String ctxSource; // user / api / table / ollama_show / unknown
  final int? runningContext;
  final String? paramSize;
  final String? quantization;
  final ProviderBalance balance;
  final String? error;

  bool get ctxKnown => contextWindow != null && contextWindow! > 0;

  /// 65536 → 64K；32768 → 32K；131072 → 128K；零碎数字保留一位小数。
  static String shortTokens(int? n) {
    if (n == null || n <= 0) return '未知';
    if (n >= 1024) {
      final k = n / 1024;
      return k >= 10 ? '${k.round()}K' : '${k.toStringAsFixed(1)}K';
    }
    return '$n';
  }

  String get contextLabel {
    if (!ctxKnown) return '未知';
    final bits = <String>['上下文 ${shortTokens(contextWindow)}'];
    if (maxOutput != null && maxOutput! > 0) bits.add('输出 ${shortTokens(maxOutput)}');
    return bits.join(' · ');
  }

  String get sourceLabel => switch (ctxSource) {
        'user' => '手动填写',
        'api' => '接口返回',
        'table' => '内置对照表',
        'ollama_show' => 'Ollama 报告',
        _ => '未知',
      };

  /// 后端返回的是 {provider, model, kind, context:{...}, balance:{...}}，
  /// 上下文和余额是两条独立的路，任何一条挂了另一条照常显示。
  factory ProviderMeta.fromJson(Map<String, dynamic> d) {
    final ctx = d['context'];
    final c = ctx is Map<String, dynamic> ? ctx : const <String, dynamic>{};
    final b = d['balance'];
    return ProviderMeta(
      providerId: '${d['provider'] ?? ''}',
      model: d['model'] as String?,
      kind: d['kind'] as String?,
      contextWindow: _int(c['contextWindow']),
      maxOutput: _int(c['maxOutput']),
      ctxSource: '${c['source'] ?? 'unknown'}',
      runningContext: _int(c['runningContext']),
      paramSize: c['paramSize'] as String?,
      quantization: c['quantization'] as String?,
      balance: b is Map<String, dynamic> ? ProviderBalance.fromJson(b) : const ProviderBalance.unknown(),
      error: c['error'] as String?,
    );
  }
}

class ProviderBalance {
  const ProviderBalance({
    required this.supported,
    required this.currency,
    required this.total,
    required this.granted,
    required this.toppedUp,
    required this.available,
    required this.checkedAt,
    required this.reason,
    required this.error,
  });

  const ProviderBalance.unknown()
      : supported = false,
        currency = '',
        total = null,
        granted = null,
        toppedUp = null,
        available = null,
        checkedAt = null,
        reason = '还没查过',
        error = null;

  final bool supported;
  final String currency;
  final double? total;
  final double? granted;
  final double? toppedUp;
  final double? available;
  final String? checkedAt;
  final String? reason;
  final String? error;

  String get symbol => switch (currency.toUpperCase()) {
        'CNY' || 'RMB' => '¥',
        'USD' => r'$',
        _ => '',
      };

  /// 列表里那一行；查不到就说查不到，绝不显示 0。
  String get line {
    if (error != null) return '查询失败';
    if (!supported) return reason ?? '暂不支持查询余额';
    if (total == null) return '余额未知';
    return '余额 $symbol${total!.toStringAsFixed(2)}';
  }

  factory ProviderBalance.fromJson(Map<String, dynamic> d) => ProviderBalance(
        supported: d['supported'] == true,
        currency: '${d['currency'] ?? ''}',
        total: _double(d['total']),
        granted: _double(d['granted']),
        toppedUp: _double(d['toppedUp']),
        available: _double(d['available']),
        checkedAt: d['checkedAt'] as String?,
        reason: d['reason'] as String?,
        error: d['error'] as String?,
      );
}

double? _double(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

class SearchHit {
  const SearchHit({required this.eventId, required this.roomId, required this.roomName, required this.sender, required this.senderName, required this.ts, required this.time, required this.body, required this.snippet});

  final String eventId;
  final String roomId;
  final String roomName;
  final String sender;
  final String senderName;
  final int ts;
  final String time;
  final String body;
  final String snippet;

  factory SearchHit.fromJson(Map<String, dynamic> d) {
    final sender = (d['sender'] ?? '') as String? ?? '';
    final local = sender.startsWith('@') ? sender.substring(1).split(':').first : sender;
    final room = (d['roomName'] as String? ?? '');
    return SearchHit(
      eventId: d['eventId'] as String? ?? '',
      roomId: d['roomId'] as String? ?? '',
      roomName: room.isEmpty ? (d['roomId'] ?? '').toString().split(':').first : room,
      sender: sender,
      senderName: local.isEmpty ? '未知' : local,
      ts: _int(d['ts']) ?? 0,
      time: d['time'] as String? ?? '',
      body: d['body'] as String? ?? '',
      snippet: d['snippet'] as String? ?? '',
    );
  }
}

class SearchResult {
  const SearchResult({required this.query, required this.total, required this.hasMore, required this.nextOffset, required this.hits, required this.elapsedMs});

  final String query;
  final int total;
  final bool hasMore;
  final int? nextOffset;
  final List<SearchHit> hits;
  final int elapsedMs;

  factory SearchResult.fromJson(Map<String, dynamic> d) {
    final rows = (d['hits'] as List<dynamic>? ?? <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(SearchHit.fromJson)
        .toList();
    return SearchResult(
      query: d['query'] as String? ?? '',
      total: _int(d['total']) ?? rows.length,
      hasMore: d['hasMore'] == true,
      nextOffset: _int(d['nextOffset']),
      hits: rows,
      elapsedMs: _int(d['elapsedMs']) ?? 0,
    );
  }
}

class TaskInfo {
  const TaskInfo({required this.id, required this.name, required this.enabled, required this.roomId, required this.roomName, required this.text, required this.scheduleLabel, required this.lastResult, required this.nextRunLabel});

  final String id;
  final String name;
  final bool enabled;
  final String roomId;
  final String roomName;
  final String text;
  final String scheduleLabel;
  final String lastResult;
  final String nextRunLabel;

  factory TaskInfo.fromJson(Map<String, dynamic> d) => TaskInfo(
        id: d['id'] as String? ?? '',
        name: d['name'] as String? ?? '',
        enabled: d['enabled'] == true,
        roomId: d['roomId'] as String? ?? '',
        roomName: d['roomName'] as String? ?? '',
        text: d['text'] as String? ?? '',
        scheduleLabel: d['scheduleLabel'] as String? ?? '',
        lastResult: d['lastResult'] as String? ?? '',
        nextRunLabel: d['nextRunLabel'] as String? ?? '',
      );
}
/// 一段可选的参考音频（本地 TTS 的“嗓子”）。
class VoiceRef {
  const VoiceRef({
    required this.path,
    required this.name,
    required this.dir,
    required this.size,
    this.seconds,
  });

  final String path;
  final String name;
  final String dir;
  final int size;
  final double? seconds;

  String get sizeLabel {
    if (size >= 1024 * 1024) return '${(size / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }

  String get secondsLabel => seconds == null ? '时长未知' : '${seconds!.toStringAsFixed(1)} 秒';

  factory VoiceRef.fromJson(Map<String, dynamic> json) {
    return VoiceRef(
      path: (json['path'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      dir: (json['dir'] ?? '').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      seconds: (json['seconds'] as num?)?.toDouble(),
    );
  }
}

/// 本地 TTS 的模型目录（checkpoints 下的一个文件夹）。
class VoiceModel {
  const VoiceModel({required this.id, required this.size});

  final String id;
  final int size;

  String get sizeLabel {
    if (size <= 0) return '大小未知';
    return '${(size / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  factory VoiceModel.fromJson(Map<String, dynamic> json) {
    return VoiceModel(id: (json['id'] ?? '').toString(), size: (json['size'] as num?)?.toInt() ?? 0);
  }
}

/// edge-tts 的一个音色。
class VoiceChoice {
  const VoiceChoice({required this.id, required this.label});

  final String id;
  final String label;

  factory VoiceChoice.fromJson(Map<String, dynamic> json) {
    return VoiceChoice(id: (json['id'] ?? '').toString(), label: (json['label'] ?? '').toString());
  }
}

/// /api/voice 的完整返回。
class VoiceInfo {
  const VoiceInfo({
    required this.engine,
    required this.ref,
    required this.edgeVoice,
    required this.localModel,
    required this.refs,
    required this.models,
    required this.edgeVoices,
    required this.ttsUp,
    required this.modelLoaded,
    required this.asrUp,
  });

  final String engine;
  final String ref;
  final String edgeVoice;
  final String localModel;
  final List<VoiceRef> refs;
  final List<VoiceModel> models;
  final List<VoiceChoice> edgeVoices;
  final bool ttsUp;
  final bool modelLoaded;
  final bool asrUp;

  bool get isLocal => engine == 'local';

  factory VoiceInfo.fromJson(Map<String, dynamic> json) {
    final tts = (json['tts'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    return VoiceInfo(
      engine: (json['engine'] ?? 'local').toString(),
      ref: (json['ref'] ?? '').toString(),
      edgeVoice: (json['edgeVoice'] ?? '').toString(),
      localModel: (json['localModel'] ?? '').toString(),
      refs: ((json['refs'] as List?) ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => VoiceRef.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false),
      models: ((json['models'] as List?) ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => VoiceModel.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false),
      edgeVoices: ((json['edgeVoices'] as List?) ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => VoiceChoice.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false),
      ttsUp: tts['up'] == true,
      modelLoaded: tts['modelLoaded'] == true,
      asrUp: json['asrUp'] == true,
    );
  }
}

/// 试听结果。
class VoiceTestResult {
  const VoiceTestResult({
    required this.engine,
    required this.bytes,
    required this.durationMs,
    required this.elapsedMs,
    required this.refName,
    required this.preview,
  });

  final String engine;
  final int bytes;
  final int durationMs;
  final int elapsedMs;
  final String refName;
  final String preview;

  factory VoiceTestResult.fromJson(Map<String, dynamic> json) {
    return VoiceTestResult(
      engine: (json['engine'] ?? '').toString(),
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      refName: (json['ref'] ?? '').toString(),
      preview: (json['preview'] ?? '').toString(),
    );
  }
}
