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
  static const Duration actionTimeout = Duration(seconds: 120);

  final String _baseUrl;
  final String _token;
  final http.Client _client = http.Client();

  String get baseUrl => _baseUrl;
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
    final body = await _get('/api/ping', readTimeout);
    watch.stop();
    final data = _dataMap(body);
    return PingResult(
      ms: watch.elapsedMilliseconds,
      time: '${data['time'] ?? '未知'}',
    );
  }

  Future<AppStatus> status() async {
    final body = await _get('/api/status', readTimeout);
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
