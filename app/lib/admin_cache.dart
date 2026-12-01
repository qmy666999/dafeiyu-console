import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/types.dart';

/// 管理列表的本地快照：断网进来先把上次的数据摆出来，总比白屏强。
///
/// 只存第一页（50 条）——翻页数据留在内存里，重进 App 没必要回放几十页。
class AdminSnapshot<T> {
  const AdminSnapshot({required this.rows, required this.total, required this.suspicious, required this.at});

  final List<T> rows;
  final int total;
  final int suspicious;
  final DateTime at;

  String get agoLabel {
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    return '${diff.inDays} 天前';
  }
}

class AdminCache {
  static const String usersKey = 'cache.admin.users';
  static const String roomsKey = 'cache.admin.rooms';

  static Future<void> saveUsers(AdminUsersData page) async {
    await _save(usersKey, <String, dynamic>{
      'at': DateTime.now().toIso8601String(),
      'total': page.total,
      'suspicious': page.suspicious,
      'rows': <Map<String, dynamic>>[for (final row in page.users) row.toJson()],
    });
  }

  static Future<void> saveRooms(AdminRoomsData page) async {
    await _save(roomsKey, <String, dynamic>{
      'at': DateTime.now().toIso8601String(),
      'total': page.total,
      'suspicious': page.suspicious,
      'rows': <Map<String, dynamic>>[for (final row in page.rooms) row.toJson()],
    });
  }

  static Future<AdminSnapshot<AdminUser>?> loadUsers() async {
    final data = await _load(usersKey);
    if (data == null) return null;
    final rows = <AdminUser>[
      for (final row in (data['rows'] as List<dynamic>? ?? const <dynamic>[]))
        if (row is Map<String, dynamic>) AdminUser.fromJson(row),
    ];
    return AdminSnapshot<AdminUser>(
      rows: rows,
      total: (data['total'] as num?)?.toInt() ?? rows.length,
      suspicious: (data['suspicious'] as num?)?.toInt() ?? rows.where((u) => u.suspicious).length,
      at: DateTime.tryParse('${data['at'] ?? ''}') ?? DateTime.now(),
    );
  }

  static Future<AdminSnapshot<AdminRoom>?> loadRooms() async {
    final data = await _load(roomsKey);
    if (data == null) return null;
    final rows = <AdminRoom>[
      for (final row in (data['rows'] as List<dynamic>? ?? const <dynamic>[]))
        if (row is Map<String, dynamic>) AdminRoom.fromJson(row),
    ];
    return AdminSnapshot<AdminRoom>(
      rows: rows,
      total: (data['total'] as num?)?.toInt() ?? rows.length,
      suspicious: (data['suspicious'] as num?)?.toInt() ?? rows.where((r) => r.suspicious).length,
      at: DateTime.tryParse('${data['at'] ?? ''}') ?? DateTime.now(),
    );
  }

  static Future<void> _save(String key, Map<String, dynamic> payload) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(payload));
    } catch (e) {
      debugPrint('写管理缓存失败（$key）：$e');
    }
  }

  static Future<Map<String, dynamic>?> _load(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return null;
      final data = jsonDecode(raw);
      return data is Map<String, dynamic> ? data : null;
    } catch (e) {
      debugPrint('读管理缓存失败（$key）：$e');
      return null;
    }
  }
}
