import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../storage_service.dart';
import 'ocs_review_store.dart';

/// 学习空间：访客与每个教务账号各一份题库 + 一份网课登录状态。
///
/// 规则来自方案「本地题库、进度与账号隔离」：
/// - 初次即能以访客使用，绑定账号后换到独立空间；
/// - 账号和课程名都**不直接用作文件夹名**（可能含非法字符，也不该在磁盘上
///   暴露学号），所以目录名是账号的哈希；
/// - 访客题目不清空，由学生决定是否迁入账号空间。
class OcsSpace {
  OcsSpace._();

  static const String guest = 'guest';

  /// 当前应使用的空间。读不到登录状态时按访客处理 —— 绝不让题库打不开。
  static Future<String> currentKey() async {
    try {
      final config = await StorageService.loadUserConfig();
      return keyForUsername(config.username);
    } catch (_) {
      return guest;
    }
  }

  static String keyForUsername(String username) {
    final trimmed = username.trim();
    if (trimmed.isEmpty) return guest;
    return 'acct_${_hash(trimmed.toLowerCase())}';
  }

  /// 稳定的两路 32 位哈希。这里不是安全用途（只是不让学号出现在路径里），
  /// 所以不引 crypto；但要求**跨进程稳定**，不能用 hashCode（每次运行会变）。
  static String _hash(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x1000193;
    for (final unit in input.codeUnits) {
      h1 = ((h1 ^ unit) * 16777619) & 0xFFFFFFFF;
      h2 = ((h2 + unit) * 31 + (h1 & 0xFF)) & 0xFFFFFFFF;
    }
    return h1.toRadixString(16).padLeft(8, '0') +
        h2.toRadixString(16).padLeft(8, '0');
  }

  /// 题库、浏览器数据共用的空间根目录。
  static Future<Directory> directoryFor(String spaceKey) async {
    final base = await getApplicationSupportDirectory();
    return Directory(
      '${base.path}${Platform.pathSeparator}ocs'
      '${Platform.pathSeparator}${OcsReviewStore.sanitizeSpaceKey(spaceKey)}',
    );
  }
}

/// 退出账号时的 OCS 清理。
///
/// 与 [DataWipe] 的分工：那边清 SharedPreferences / 安全存储，这边清磁盘上的
/// 题库目录和 WebView2 数据目录。这里**不用 SharedPreferences 存清理标记** ——
/// 标记必须活得比 wipeAll 久，否则「清到一半失败，下次启动重试」就失效了。
class OcsStorageWipe {
  OcsStorageWipe._();

  static const int _maxAttempts = 3;

  static Future<Directory> _root() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}ocs');
  }

  static Future<File> _pendingFile() async {
    final root = await _root();
    return File('${root.path}${Platform.pathSeparator}pending_wipe.json');
  }

  /// 清理一个空间：先停写并关掉打开着的库，再删目录。
  ///
  /// [openStore] 是当前页面持有的库。传进来后会被 dispose，页面上的后续写入
  /// 会抛「学习空间已关闭」，从而挡住退出过程中的并发写入。
  ///
  /// WebView2 的 `msedgewebview2.exe` 可能还占着数据目录，所以删除带重试；
  /// 仍失败就记 pending，下次启动补清 —— **不因为删不掉而静默放过旧账号数据**。
  static Future<void> wipeSpace(
    String spaceKey, {
    OcsReviewStore? openStore,
  }) async {
    final dir = await OcsSpace.directoryFor(spaceKey);
    openStore?.dispose();
    final ok = await _deleteWithRetry(dir);
    if (ok) {
      await _removePending(spaceKey);
    } else {
      await _addPending(spaceKey);
      // 解绑前的最后一步由调用方决定；这里抛出让 UI 提示「清理未完成，可重试」。
      throw OcsWipePendingException(spaceKey);
    }
  }

  /// 启动时补清上次没删干净的空间（浏览器进程当时还占着目录）。
  static Future<void> resumePending() async {
    final file = await _pendingFile();
    if (!await file.exists()) return;
    List<String> keys;
    try {
      final raw = jsonDecode(await file.readAsString());
      keys = (raw is List ? raw : const []).whereType<String>().toList();
    } catch (_) {
      // 标记文件坏了也不能挡住启动；保守起见不清任何目录，只重建空标记。
      keys = const [];
    }
    for (final key in keys) {
      final dir = await OcsSpace.directoryFor(key);
      if (await _deleteWithRetry(dir)) {
        await _removePending(key);
      } else {
        debugPrint('[ocs] 空间 $key 的目录仍被占用，留待下次启动清理');
      }
    }
  }

  static Future<bool> _deleteWithRetry(Directory dir) async {
    if (!await dir.exists()) return true;
    for (var attempt = 0; attempt < _maxAttempts; attempt++) {
      try {
        await dir.delete(recursive: true);
        return true;
      } on FileSystemException catch (e) {
        debugPrint('[ocs] 删除 ${dir.path} 失败（第 ${attempt + 1} 次）: $e');
        if (attempt + 1 < _maxAttempts) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    }
    return !(await dir.exists());
  }

  static Future<List<String>> _readPending() async {
    final file = await _pendingFile();
    if (!await file.exists()) return const [];
    try {
      final raw = jsonDecode(await file.readAsString());
      return (raw is List ? raw : const []).whereType<String>().toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> _addPending(String key) async {
    final keys = await _readPending();
    if (keys.contains(key)) return;
    await _writePending([...keys, key]);
  }

  static Future<void> _removePending(String key) async {
    final keys = await _readPending();
    if (!keys.contains(key)) return;
    await _writePending(keys.where((k) => k != key).toList());
  }

  static Future<void> _writePending(List<String> keys) async {
    final file = await _pendingFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(keys), flush: true);
  }
}

/// 目录被占用，清理没做完。调用方据此保留绑定关系并允许重试。
class OcsWipePendingException implements Exception {
  const OcsWipePendingException(this.spaceKey);
  final String spaceKey;

  @override
  String toString() => 'OCS 学习空间 $spaceKey 的本地文件仍被占用，清理未完成';
}
