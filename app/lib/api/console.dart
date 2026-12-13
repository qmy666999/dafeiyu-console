import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'types.dart';

export 'types.dart';

/// 大肥鱼控制台后端（console.py）的客户端。
///
/// 约定：
///  - 读接口 10 秒超时；切换模型 / 重启 bot 会等进程拉起，放宽到 120 秒。
///  - 所有失败都转成 [ApiException]，里面带“人话”原因，界面直接显示。
class ApiClient {
  ApiClient({required String baseUrl, String token = ''})
      : _baseUrl = baseUrl.trim(),
        _token = token.trim();

  static const Duration readTimeout = Duration(seconds: 10);
  /// 探活只判断「地址通不通」，别让人站在 4G 上等默认的 20 秒连接超时。
  static const Duration probeTimeout = Duration(seconds: 3);
  static const Duration actionTimeout = Duration(seconds: 120);
  /// 管理列表：后端单页最多等 5 秒，这里留余量；超时就直接报「服务器没响应」。
  static const Duration adminTimeout = Duration(seconds: 8);

  final String _baseUrl;
  final String _token;
  final http.Client _client = http.Client();

  String get baseUrl => _baseUrl;

  /// 播放器不能带请求头，试听音频用 ?token= 鉴权
  String voiceAudioUrl(String name) =>
      '$baseUrl/api/voice/audio/$name?token=${Uri.encodeComponent(_token)}';
  bool get hasToken => _token.isNotEmpty;

  Uri _uri(String path) {
    var base = _baseUrl;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    try {
      return Uri.parse('$base$path');
    } on FormatException catch (e) {
      throw ApiException('服务器地址格式不对：$_baseUrl（$e）');
    }
  }

  Map<String, String> get _headers => <String, String>{
        'Accept': 'application/json',
        if (_token.isNotEmpty) 'Authorization': 'Bearer $_token',
      };

  Future<PingResult> ping() async {
    final watch = Stopwatch()..start();
    final body = await _get('/api/ping', probeTimeout);
    watch.stop();
    final data = _dataMap(body);
    return PingResult(
      ms: watch.elapsedMilliseconds,
      time: '${data['time'] ?? '未知'}',
    );
  }

  /// 轻量探活：校验 token + 拿服务器时间，不触发任何服务探测。
  Future<PingResult> health() async {
    final watch = Stopwatch()..start();
    final body = await _get('/api/health', probeTimeout);
    watch.stop();
    final data = _dataMap(body);
    return PingResult(
      ms: watch.elapsedMilliseconds,
      time: '${data['server_time'] ?? '未知'}',
      version: '${data['version'] ?? ''}',
    );
  }

  Future<AppStatus> status() async {
    // 状态接口在服务端已经压到 <400ms，这里用 3 秒探活超时：
    // 身在 4G 却填了局域网地址时，最多等 3 秒就报错，不会卡 20 秒。
    final body = await _get('/api/status', probeTimeout);
    return AppStatus.fromJson(_dataMap(body));
  }

  Future<BotInfo> bot() async {
    final body = await _get('/api/bot', readTimeout);
    return BotInfo.fromJson(_dataMap(body));
  }

  Future<List<ModelInfo>> models() async {
    final body = await _get('/api/models', readTimeout);
    final data = body['data'];
    if (data is! List) {
      throw ApiException('服务器返回的模型列表格式不对');
    }
    return <ModelInfo>[
      for (final item in data)
        if (item is Map<String, dynamic>) ModelInfo.fromJson(item),
    ];
  }

  /// 把大肥鱼切到 [model]；后端会改配置并重启 bot，最长等 120 秒。
  Future<void> switchModel(String model) async {
    await _post('/api/bot/model', <String, dynamic>{'model': model}, actionTimeout);
  }

  Future<void> restartBot() async {
    await _post('/api/bot/restart', const <String, dynamic>{}, actionTimeout);
  }

  Future<void> deleteModel(String model) async {
    final uri = _uri('/api/models/$model');
    try {
      final response = await _client.delete(uri, headers: _headers).timeout(readTimeout);
      _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('DELETE $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  // ---------------- 模型供应商 ----------------

  /// 全部供应商。api_key 一律是后端脱敏后的值。
  /// 切某个槽位（role = chat | vision），不重启机器人。
  Future<void> setBotModel(String role, String provider, String model) async {
    await _post('/api/bot/model', <String, dynamic>{
      'role': role,
      'provider': provider,
      'model': model,
    }, actionTimeout);
  }

  /// 开关「用独立的看图模型」。
  Future<void> setVisionEnabled(bool enabled) async {
    await _post('/api/bot/vision', <String, dynamic>{'enabled': enabled}, actionTimeout);
  }

  /// 用内置测试图跑一遍看图模型。
  Future<(String, int)> visionTest() async {
    final body = await _post('/api/bot/vision/test', <String, dynamic>{}, actionTimeout);
    final d = _dataMap(body);
    final text = d['description'] is String ? d['description'] as String : '';
    final ms = (d['ms'] as num?)?.toInt() ?? 0;
    return (text, ms);
  }

  Future<List<ProviderInfo>> providers() async {
    final body = await _get('/api/providers', readTimeout);
    final data = body['data'];
    if (data is! Map<String, dynamic>) {
      throw ApiException('服务器返回的供应商列表格式不对');
    }
    final list = data['providers'];
    if (list is! List) {
      throw ApiException('服务器返回的供应商列表格式不对');
    }
    return <ProviderInfo>[
      for (final item in list)
        if (item is Map<String, dynamic>) ProviderInfo.fromJson(item),
    ];
  }

  /// 新增供应商。[apiKey] 只在这一刻发给后端，App 不落地保存。
  Future<ProviderInfo> addProvider({
    required String name,
    required String baseUrl,
    required String apiKey,
    required List<String> models,
    required String activeModel,
    required bool vision,
    String visionModel = '',
  }) async {
    final body = await _post(
      '/api/providers',
      <String, dynamic>{
        'name': name,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'models': models,
        'activeModel': activeModel,
        'vision': vision,
        if (visionModel.isNotEmpty) 'visionModel': visionModel,
      },
      readTimeout,
    );
    return ProviderInfo.fromJson(_dataMap(body));
  }

  /// 改已有供应商：id 不能改；[apiKey] 传空表示“不变”。
  Future<ProviderInfo> updateProvider(
    String id, {
    String? name,
    String? baseUrl,
    String? apiKey,
    List<String>? models,
    String? activeModel,
    bool? vision,
    String? visionModel,
    int? ctxOverride,
    String? balanceAdapter,
  }) async {
    final payload = <String, dynamic>{
      'name': ?name,
      'baseUrl': ?baseUrl,
      if (apiKey != null && apiKey.isNotEmpty) 'apiKey': apiKey,
      'models': ?models,
      'activeModel': ?activeModel,
      'vision': ?vision,
      'visionModel': ?visionModel,
      'ctxOverride': ?ctxOverride,
      'balanceAdapter': ?balanceAdapter,
    };
    final body = await _patch('/api/providers/${Uri.encodeComponent(id)}', payload, readTimeout);
    return ProviderInfo.fromJson(_dataMap(body));
  }

  /// 上下文长度 + 余额：两条路各自独立，谁挂了都能显示另一个。
  Future<ProviderMeta> providerMeta(String id, {bool refresh = false}) async {
    final path = '/api/providers/${Uri.encodeComponent(id)}/meta${refresh ? '?refresh=1' : ''}';
    final body = await _get(path, readTimeout);
    // _get 返回的是整个 {"ok":true,"data":{...}}，这里要拆开。
    return ProviderMeta.fromJson(_dataMap(body));
  }

  Future<void> deleteProvider(String id) async {
    final uri = _uri('/api/providers/${Uri.encodeComponent(id)}');
    try {
      final response = await _client.delete(uri, headers: _headers).timeout(readTimeout);
      _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('DELETE $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  /// 用该供应商发一次最小请求，拿回往返毫秒数和对方回的话。
  Future<ProviderTestResult> testProvider(String id) async {
    final body = await _post(
      '/api/providers/${Uri.encodeComponent(id)}/test',
      const <String, dynamic>{},
      actionTimeout,
    );
    return ProviderTestResult.fromJson(_dataMap(body));
  }

  /// 拉对方的 `/v1/models`；拉不到后端返回空数组（不报错）。
  Future<List<String>> providerModels(String id) async {
    final body = await _get('/api/providers/${Uri.encodeComponent(id)}/models', actionTimeout);
    final data = body['data'];
    final list = data is Map<String, dynamic> ? data['models'] : null;
    if (list is! List) return <String>[];
    return <String>[
      for (final item in list)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  /// 把大肥鱼切到某家供应商的某个模型；会重启 bot，最长等 120 秒。
  Future<void> switchProvider(String providerId, {String? model}) async {
    await _post(
      '/api/bot/provider',
      <String, dynamic>{
        'provider': providerId,
        if (model != null && model.isNotEmpty) 'model': model,
      },
      actionTimeout,
    );
  }

  /// 下载模型：后端返回 SSE，每行 `data: {...}`，最后一条是 {"status":"done"}。
  Stream<PullProgress> pullModel(String model) async* {
    final uri = _uri('/api/models/pull');
    final request = http.Request('POST', uri)
      ..headers.addAll(<String, String>{
        ..._headers,
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'text/event-stream',
      })
      ..body = jsonEncode(<String, dynamic>{'model': model});

    http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(const Duration(seconds: 30));
    } catch (e) {
      debugPrint('下载请求失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }

    if (response.statusCode != 200) {
      final text = await response.stream.bytesToString();
      throw ApiException(_errorText(text, response.statusCode, uri));
    }

    var buffer = '';
    await for (final chunk in response.stream.transform(utf8.decoder)) {
      buffer += chunk;
      var index = buffer.indexOf('\n');
      while (index >= 0) {
        final line = buffer.substring(0, index).trim();
        buffer = buffer.substring(index + 1);
        index = buffer.indexOf('\n');
        if (line.isEmpty || !line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty) continue;
        Map<String, dynamic> json;
        try {
          final decoded = jsonDecode(payload);
          if (decoded is! Map<String, dynamic>) continue;
          json = decoded;
        } catch (e) {
          debugPrint('下载进度行解析失败（跳过）：$payload（$e）');
          continue;
        }
        final error = json['error'];
        if (error != null) {
          throw ApiException('下载失败：$error${_at(uri)}');
        }
        final status = '${json['status'] ?? ''}';
        final total = (json['total'] as num?)?.toInt();
        final completed = (json['completed'] as num?)?.toInt();
        if (status == 'done' || status == 'success') {
          yield PullProgress(status: 'done', total: total, completed: total ?? completed);
          return;
        }
        yield PullProgress(
          status: status,
          total: total,
          completed: completed,
          digest: json['digest'] as String?,
        );
      }
    }
  }

  // ---------------- 大肥鱼性格（人设） ----------------

  /// 读当前人设正文。人是存在服务器上的 persona.md，机器每次请求都读它。
  Future<PersonaInfo> persona() async {
    final body = await _get('/api/persona', readTimeout);
    return PersonaInfo.fromJson(_dataMap(body));
  }

  /// 保存人设：后端会先备份旧文件再原子写。
  Future<PersonaInfo> savePersona(String content) async {
    final body = await _put(
      '/api/persona',
      <String, dynamic>{'content': content},
      actionTimeout,
    );
    return PersonaInfo.fromJson(_dataMap(body));
  }

  /// 恢复成内置默认人设（后端也会先备份）。
  Future<PersonaInfo> resetPersona() async {
    final body = await _post('/api/persona/reset', <String, dynamic>{}, actionTimeout);
    return PersonaInfo.fromJson(_dataMap(body));
  }

  // ---------------- 对话规则（谁能聊、聊什么） ----------------

  /// 全局模式 + 所有人的单独规则。
  Future<AccessInfo> access() async {
    final body = await _get('/api/access', readTimeout);
    return AccessInfo.fromJson(_dataMap(body));
  }

  /// 服务器里的用户（带显示名），后端缓存 5 分钟。
  Future<List<DirectoryUser>> directory({bool refresh = false}) async {
    final body = await _get('/api/directory/users${refresh ? '?refresh=1' : ''}', actionTimeout);
    final data = body['data'];
    final raw = data is Map<String, dynamic> ? data['users'] : null;
    final out = <DirectoryUser>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) out.add(DirectoryUser.fromJson(Map<String, dynamic>.from(item)));
      }
    }
    return out;
  }

  /// 改全局模式/名单。
  Future<AccessInfo> setAccessGlobal({
    String? mode,
    List<String>? whitelist,
    List<String>? blacklist,
  }) async {
    final body = await _put(
      '/api/access/global',
      <String, dynamic>{
        'mode': ?mode,
        'whitelist': ?whitelist,
        'blacklist': ?blacklist,
      },
      actionTimeout,
    );
    return AccessInfo.fromJson(_dataMap(body));
  }

  /// 新增或修改某个人的规则（只传要改的字段）。
  Future<AccessInfo> setAccessUser(
    String userId, {
    bool? enabled,
    bool? proactive,
    bool? voice,
    bool? stickers,
    List<String>? topics,
    List<String>? blockedTopics,
    String? extraPrompt,
  }) async {
    final body = await _put(
      '/api/access/user/${Uri.encodeComponent(userId)}',
      <String, dynamic>{
        'enabled': ?enabled,
        'proactive': ?proactive,
        'voice': ?voice,
        'stickers': ?stickers,
        'topics': ?topics,
        'blocked_topics': ?blockedTopics,
        'extra_prompt': ?extraPrompt,
      },
      actionTimeout,
    );
    return AccessInfo.fromJson(_dataMap(body));
  }

  /// 删掉某个人的规则（回到默认）。
  Future<AccessInfo> deleteAccessUser(String userId) async {
    final uri = _uri('/api/access/user/${Uri.encodeComponent(userId)}');
    final http.Response response;
    try {
      response = await _client.delete(uri, headers: _headers).timeout(actionTimeout);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('DELETE $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
    return AccessInfo.fromJson(_dataMap(_decode(response, uri)));
  }

  // ---------- 管理：账号 / 群聊 ----------

  /// 一页账号（默认 50 条）。列表只拿轻量字段，详情点进去再查。
  Future<AdminUsersData> adminUsers({int limit = 50, int from = 0, bool refresh = false}) async {
    final body = await _get(
      '/api/admin/users?limit=$limit&from=$from&refresh=${refresh ? 1 : 0}',
      adminTimeout,
    );
    return AdminUsersData.fromJson(_dataMap(body));
  }
  Future<AdminUserDetail> adminUserDetail(String userId) async {
    final body = await _get('/api/admin/users/${_enc(userId)}', readTimeout);
    return AdminUserDetail.fromJson(_dataMap(body));
  }

  Future<void> adminSetPassword(String userId, String password) async {
    await _post('/api/admin/users/${_enc(userId)}/password',
        <String, dynamic>{'password': password}, actionTimeout);
  }

  Future<void> adminSetDisplayname(String userId, String displayname) async {
    await _post('/api/admin/users/${_enc(userId)}/displayname',
        <String, dynamic>{'displayname': displayname}, actionTimeout);
  }

  Future<void> adminSetAdmin(String userId, bool admin) async {
    await _post('/api/admin/users/${_enc(userId)}/admin',
        <String, dynamic>{'admin': admin}, actionTimeout);
  }

  Future<void> adminDisable(String userId) async {
    await _post('/api/admin/users/${_enc(userId)}/disable', const <String, dynamic>{}, actionTimeout);
  }

  Future<void> adminEnable(String userId) async {
    await _post('/api/admin/users/${_enc(userId)}/enable', const <String, dynamic>{}, actionTimeout);
  }

  Future<void> adminDeleteUser(String userId) async {
    await _delete('/api/admin/users/${_enc(userId)}?confirm=${_enc(userId)}', actionTimeout);
  }

  /// 一页群聊（默认 50 条）。
  Future<AdminRoomsData> adminRooms({int limit = 50, int from = 0, bool refresh = false}) async {
    final body = await _get(
      '/api/admin/rooms?limit=$limit&from=$from&refresh=${refresh ? 1 : 0}',
      adminTimeout,
    );
    return AdminRoomsData.fromJson(_dataMap(body));
  }
  /// 解散房间：踢人 + 设为不可加入，不 purge（数据还在）。
  Future<Map<String, dynamic>> adminDissolveRoom(String roomId) async {
    final body = await _post('/api/admin/rooms/${_enc(roomId)}/dissolve', const <String, dynamic>{}, actionTimeout);
    return _dataMap(body);
  }

  /// 批量解散：串行，最多 50 个。
  Future<List<Map<String, dynamic>>> adminBatchDissolve(List<String> roomIds) async {
    final body = await _post('/api/admin/rooms/batch-dissolve', <String, dynamic>{'roomIds': roomIds}, actionTimeout);
    final data = _dataMap(body);
    final list = data['results'];
    if (list is List) {
      return list.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    }
    return const <Map<String, dynamic>>[];
  }

  Future<AdminRoomDetail> adminRoomDetail(String roomId) async {
    final body = await _get('/api/admin/rooms/${_enc(roomId)}', readTimeout);
    return AdminRoomDetail.fromJson(_dataMap(body));
  }

  Future<void> adminKick(String roomId, String userId) async {
    await _post('/api/admin/rooms/${_enc(roomId)}/kick',
        <String, dynamic>{'user_id': userId}, actionTimeout);
  }

  Future<void> adminRenameRoom(String roomId, String name) async {
    await _post('/api/admin/rooms/${_enc(roomId)}/name', <String, dynamic>{'name': name}, actionTimeout);
  }

  Future<void> adminPurgeRoom(String roomId) async {
    await _post('/api/admin/rooms/${_enc(roomId)}/purge', const <String, dynamic>{}, actionTimeout);
  }

  Future<void> adminDeleteRoom(String roomId, String confirm) async {
    await _delete('/api/admin/rooms/${_enc(roomId)}?confirm=${_enc(confirm)}', actionTimeout);
  }

  /// 管理接口在这个后端上到底能不能用（Synapse 版本不够 / token 不对时返回 false）。
  Future<bool> adminAvailable() async {
    try {
      final body = await _get('/api/admin/health', readTimeout);
      return _dataMap(body)['available'] == true;
    } on ApiException {
      return false;
    }
  }

  String _enc(String value) => Uri.encodeComponent(value);

  Future<Map<String, dynamic>> _delete(String path, Duration timeout) async {
    final uri = _uri(path);
    try {
      final response = await _client.delete(uri, headers: _headers).timeout(timeout);
      return _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('DELETE $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  // ---------------------------------------------------------------- 搜索 & 定时任务

  Future<SearchResult> search(String keyword, {String? room, int offset = 0, int limit = 30}) async {
    final params = <String, String>{
      'q': keyword,
      'limit': '$limit',
      'offset': '$offset',
      if (room != null && room.isNotEmpty) 'room': room,
    };
    final query = params.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
    final body = await _get('/api/search?$query', readTimeout);
    return SearchResult.fromJson(_dataMap(body));
  }

  Future<List<TaskInfo>> tasks() async {
    final body = await _get('/api/tasks', readTimeout);
    final data = _dataMap(body);
    return (data['tasks'] as List<dynamic>? ?? <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(TaskInfo.fromJson)
        .toList();
  }

  Future<TaskInfo> createTask({required String name, required String roomId, required String roomName, required String text, required Map<String, dynamic> schedule}) async {
    final body = await _post('/api/tasks', <String, dynamic>{
      'name': name,
      'room_id': roomId,
      'room_name': roomName,
      'text': text,
      'schedule': schedule,
    }, readTimeout);
    return TaskInfo.fromJson(_dataMap(body));
  }

  Future<TaskInfo> updateTask(String id, Map<String, dynamic> patch) async {
    final body = await _patch('/api/tasks/${Uri.encodeComponent(id)}', patch, readTimeout);
    return TaskInfo.fromJson(_dataMap(body));
  }

  Future<void> deleteTask(String id) async {
    await _delete('/api/tasks/${Uri.encodeComponent(id)}', readTimeout);
  }

  Future<String> runTask(String id) async {
    final body = await _post('/api/tasks/${Uri.encodeComponent(id)}/run', <String, dynamic>{}, actionTimeout);
    final data = _dataMap(body);
    if (data['ok'] == false) throw ApiException((data['message'] as String?) ?? '没跑成');
    return (data['message'] as String?) ?? '已发送';
  }
  Future<Map<String, dynamic>> _get(String path, Duration timeout) async {
    final uri = _uri(path);
    try {
      final response = await _client.get(uri, headers: _headers).timeout(timeout);
      return _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('GET $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    final uri = _uri(path);
    try {
      final response = await _client
          .post(
            uri,
            headers: <String, String>{
              ..._headers,
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: jsonEncode(payload),
          )
          .timeout(timeout);
      return _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('POST $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  Future<Map<String, dynamic>> _patch(
    String path,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    final uri = _uri(path);
    try {
      final response = await _client
          .patch(
            uri,
            headers: <String, String>{
              ..._headers,
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: jsonEncode(payload),
          )
          .timeout(timeout);
      return _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('PATCH $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  Future<Map<String, dynamic>> _put(
    String path,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    final uri = _uri(path);
    try {
      final response = await _client
          .put(
            uri,
            headers: <String, String>{
              ..._headers,
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: jsonEncode(payload),
          )
          .timeout(timeout);
      return _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      debugPrint('PUT $uri 失败: $e');
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  Map<String, dynamic> _decode(http.Response response, Uri uri) {
    String text;
    try {
      text = utf8.decode(response.bodyBytes);
    } catch (e) {
      debugPrint('响应不是 UTF-8（$uri）：$e');
      text = response.body;
    }

    Object? body;
    try {
      body = jsonDecode(text);
    } catch (e) {
      debugPrint('响应不是 JSON（$uri）：$e；原文：$text');
    }

    if (response.statusCode == 401) {
      throw ApiException(
        (_token.isEmpty ? '服务器要 Token，但还没填（HTTP 401）' : 'Token 无效，去设置里核对一下（HTTP 401）') +
            _at(uri),
        status: 401,
      );
    }

    if (body is Map<String, dynamic> && body['ok'] == false) {
      throw ApiException(
        '${body['error'] ?? '服务器返回失败'}（HTTP ${response.statusCode}）${_at(uri)}'
        '${_snippet(text)}',
        status: response.statusCode,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _errorText(text, response.statusCode, uri),
        status: response.statusCode,
      );
    }

    if (body is! Map<String, dynamic>) {
      throw ApiException('服务器返回的不是 JSON 对象${_at(uri)}${_snippet(text)}');
    }
    return body;
  }

  /// 错误里必须能看出“到底打到了哪个地址”，否则 404 全靠猜。
  String _at(Uri uri) => '\n请求地址：$uri';

  /// 响应片段：HTML 错误页 / 网关返回的正文，截前 120 字。
  String _snippet(String text) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return '';
    final cut = flat.length > 120 ? '${flat.substring(0, 120)}…' : flat;
    return '\n响应片段：$cut';
  }

  String _errorText(String text, int status, Uri uri) {
    String? friendly;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic> && decoded['error'] != null) {
        friendly = '${decoded['error']}';
      }
    } catch (e) {
      debugPrint('错误响应不是 JSON：$e');
    }
    final detail = friendly ?? (text.length > 160 ? '${text.substring(0, 160)}…' : text);
    return '服务返回 HTTP $status：$detail${_at(uri)}';
  }

  Map<String, dynamic> _dataMap(Map<String, dynamic> body) {
    final data = body['data'];
    if (data is Map<String, dynamic>) return data;
    throw ApiException('服务器返回缺少 data 字段');
  }

  // ---------------- 语音：引擎 / 声音模型 / 参考音频 ----------------

  Future<VoiceInfo> voiceInfo() async {
    final body = await _get('/api/voice', actionTimeout);
    return VoiceInfo.fromJson(_dataMap(body));
  }

  Future<({bool needsRestart, String localModel})> saveVoice({
    String? engine,
    String? ref,
    String? edgeVoice,
    String? localModel,
  }) async {
    final payload = <String, dynamic>{};
    if (engine != null) payload['engine'] = engine;
    if (ref != null) payload['ref'] = ref;
    if (edgeVoice != null) payload['edge_voice'] = edgeVoice;
    if (localModel != null) payload['local_model'] = localModel;
    final body = await _post('/api/voice', payload, actionTimeout);
    final d = _dataMap(body);
    final cfg = (d['config'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    return (
      needsRestart: d['needsRestart'] == true,
      localModel: (cfg['local_model'] ?? '').toString(),
    );
  }

  /// 手机上传 wav 到服务器（原始字节，省掉 multipart 依赖）。
  Future<void> uploadVoiceRef({
    required String filename,
    required List<int> bytes,
    String folder = '待克隆',
  }) async {
    final path = '/api/voice/upload?name=${Uri.encodeQueryComponent(filename)}'
        '&folder=${Uri.encodeQueryComponent(folder)}';
    final uri = _uri(path);
    try {
      final response = await _client
          .post(uri, headers: <String, String>{
            ..._headers,
            'Content-Type': 'application/octet-stream',
          }, body: bytes)
          .timeout(actionTimeout);
      _decode(response, uri);
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException(describeNetworkError(e, uri));
    }
  }

  /// 在 待克隆 / 已克隆 / work / prompts 之间挪音频。
  Future<void> moveVoiceRef({
    required String name,
    required String from,
    required String to,
  }) async {
    await _post('/api/voice/move', <String, dynamic>{
      'name': name,
      'from': from,
      'to': to,
    }, actionTimeout);
  }

  Future<VoiceTestResult> testVoice(String text) async {
    final body = await _post('/api/voice/test', <String, dynamic>{'text': text}, const Duration(seconds: 240));
    return VoiceTestResult.fromJson(_dataMap(body));
  }

  Future<bool> restartLocalVoice() async {
    final body = await _post('/api/voice/restart-local', const <String, dynamic>{}, const Duration(seconds: 150));
    return _dataMap(body)['up'] == true;
  }
}

/// 把底层异常翻译成能直接给用户看的一句话。
///
/// 末尾一定带上实际请求的 URL —— 上次排查 404 全靠手动 curl，
/// 就是因为界面只说“服务返回 HTTP 404”。
String describeNetworkError(Object error, Uri uri) {
  final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
  final target = '${uri.host}:$port';
  final at = '\n请求地址：$uri';

  if (error is TimeoutException) {
    return '请求超时：$target 在限时内没有响应（服务卡住或网络不通）$at';
  }

  final raw = error.toString();
  final lower = raw.toLowerCase();

  if (lower.contains('connection refused') ||
      lower.contains('errno = 111') ||
      lower.contains('actively refused')) {
    return '连接被拒绝：$target（服务没启动，或端口不对）$at';
  }
  if (lower.contains('failed host lookup') ||
      lower.contains('name or service not known') ||
      lower.contains('nodename nor servname')) {
    return '找不到服务器：${uri.host}（域名解析失败）$at';
  }
  if (lower.contains('connection timed out') || lower.contains('timed out')) {
    return '连接超时：$target$at';
  }
  if (lower.contains('handshake') ||
      lower.contains('certificate') ||
      lower.contains('tls')) {
    return 'TLS 握手失败：$target（证书或端口不对）$at';
  }
  if (lower.contains('xmlhttprequest error') || lower.contains('failed to fetch')) {
    return '连不上 $target（服务没启动、端口不对，或被跨域拦截）$at';
  }
  if (lower.contains('connection reset') ||
      lower.contains('connection closed') ||
      lower.contains('broken pipe')) {
    return '连接被断开：$target$at';
  }

  return '网络错误：$target — $raw$at';
}
