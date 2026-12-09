import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'campus_network_types.dart';

/// 校园网账号存储（多账号）。
///
/// 存储分工与融合方案一致：
/// - 账号列表（学号 + 运营商 + 别名）→ SharedPreferences（非敏感，便于列表展示）
/// - 密码 → 系统安全存储（Windows DPAPI / Android Keystore），键为
///   `campus_net_pwd_<username>`，绝不写 SharedPreferences 明文
///
/// 与教务会话、WebVPN 会话互相独立：这里的账号只用于 Portal 校园网认证。
class CampusAccountStore {
  CampusAccountStore._();

  static const String _kAccounts = 'campus_net_accounts';
  static const String _kActive = 'campus_net_active_account';
  static const String _kLastOperator = 'campus_net_last_operator';

  static const FlutterSecureStorage _secure = FlutterSecureStorage();

  static String _pwdKey(String username) => 'campus_net_pwd_$username';

  /// 读取全部账号（坏数据回退为空列表，不抛异常）。
  static Future<List<CampusNetAccount>> loadAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kAccounts);
    if (raw == null || raw.isEmpty) return <CampusNetAccount>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <CampusNetAccount>[];
      final accounts = <CampusNetAccount>[];
      for (final item in decoded) {
        if (item is Map) {
          final account =
              CampusNetAccount.fromJson(Map<String, dynamic>.from(item));
          if (account.username.isNotEmpty) accounts.add(account);
        }
      }
      return accounts;
    } catch (_) {
      return <CampusNetAccount>[];
    }
  }

  static Future<void> saveAccounts(List<CampusNetAccount> accounts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kAccounts,
      jsonEncode(accounts.map((a) => a.toJson()).toList()),
    );
  }

  /// 新增或更新账号（按 username 去重，保留原别名）。
  static Future<List<CampusNetAccount>> upsertAccount(
    CampusNetAccount account,
  ) async {
    final accounts = await loadAccounts();
    final index = accounts.indexWhere((a) => a.username == account.username);
    if (index >= 0) {
      final old = accounts[index];
      accounts[index] = account.copyWith(
        label: account.label.isEmpty ? old.label : account.label,
      );
    } else {
      accounts.add(account);
    }
    await saveAccounts(accounts);
    return accounts;
  }

  /// 删除账号：同时清理安全存储里的密码。
  static Future<List<CampusNetAccount>> removeAccount(String username) async {
    final accounts = await loadAccounts();
    accounts.removeWhere((a) => a.username == username);
    await saveAccounts(accounts);
    try {
      await _secure.delete(key: _pwdKey(username));
    } catch (_) {
      // 安全存储不可用时忽略，避免删除流程整体失败
    }
    final active = await loadActiveUsername();
    if (active == username) {
      await setActiveUsername(accounts.isEmpty ? null : accounts.first.username);
    }
    return accounts;
  }

  static Future<String?> loadActiveUsername() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_kActive);
    if (name == null || name.isEmpty) return null;
    return name;
  }

  static Future<void> setActiveUsername(String? username) async {
    final prefs = await SharedPreferences.getInstance();
    if (username == null || username.isEmpty) {
      await prefs.remove(_kActive);
    } else {
      await prefs.setString(_kActive, username);
    }
  }

  /// 当前账号对象（找不到返回 null）。
  static Future<CampusNetAccount?> loadActiveAccount() async {
    final username = await loadActiveUsername();
    if (username == null) return null;
    final accounts = await loadAccounts();
    for (final a in accounts) {
      if (a.username == username) return a;
    }
    return null;
  }

  static Future<String> loadPassword(String username) async {
    try {
      return await _secure.read(key: _pwdKey(username)) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> savePassword(String username, String password) async {
    try {
      if (password.isEmpty) {
        await _secure.delete(key: _pwdKey(username));
        return;
      }
      await _secure.write(key: _pwdKey(username), value: password);
    } catch (_) {
      // 安全存储不可用（部分桌面环境 / 单测）时静默降级：只是不记住密码，
      // 不影响本次登录。
    }
  }

  static Future<void> clearPassword(String username) async {
    try {
      await _secure.delete(key: _pwdKey(username));
    } catch (_) {
      // 忽略
    }
  }

  /// 记住上一次选择的运营商（即使账号被删也可保留偏好）。
  static Future<String> loadLastOperator() async {
    final prefs = await SharedPreferences.getInstance();
    final op = prefs.getString(_kLastOperator) ?? '';
    return CampusOperators.isValid(op) ? op : '';
  }

  static Future<void> saveLastOperator(String operator) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kLastOperator,
      CampusOperators.isValid(operator) ? operator : '',
    );
  }
}