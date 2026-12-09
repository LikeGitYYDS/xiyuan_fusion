import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:ffi/ffi.dart';

/// Rust 原生校园网核心的 C ABI 绑定。
///
/// 原生库导出（见 `rust/campus_network_ffi/src/lib.rs`）：
/// - `cn_version() -> char*`：版本号，调用方负责 `cn_free_string`
/// - `cn_call(const char* cmd_json) -> char*`：JSON 命令，返回 JSON，调用方释放
/// - `cn_free_string(char*)`：释放上面两个函数的返回值
///
/// 设计要点：
/// 1. 网络检测/登录是阻塞调用（内部 block_on），必须在独立 isolate 里跑，
///    否则会卡住 Flutter UI 线程；
/// 2. 每次调用重新 `DynamicLibrary.open`（OS 会缓存句柄），
///    这样 isolate 拆除后不留下跨 isolate 的 native 句柄；
/// 3. 原生库缺失时 `isAvailable()` 返回 false 并记录原因，
///    上层（[CampusNetworkEngine]）自动降级到 Dart 兼容探测。
class CampusNetworkBridge {
  CampusNetworkBridge._();

  static final CampusNetworkBridge instance = CampusNetworkBridge._();

  static const String _windowsLib = 'campus_network_ffi.dll';
  static const String _linuxLib = 'libcampus_network_ffi.so';
  static const String _macLib = 'libcampus_network_ffi.dylib';

  /// 测试用：强制视为原生核心不可用。
  @visibleForTesting
  bool debugForceUnavailable = false;

  String? _libPath;
  String? _loadError;
  String? _version;
  bool _checked = false;

  /// 原生库绝对路径（Android 为 soname）
  String? get libPath => _libPath;

  /// 加载失败原因（供页面「兼容模式」提示）
  String? get loadError => _loadError;

  /// 原生库版本（仅 `{ok:true}` 后可用）
  String? get version => _version;

  /// 探测并加载原生库（只探测一次，结果缓存）。
  Future<bool> isAvailable() async {
    if (_checked) return _libPath != null;
    _checked = true;
    if (debugForceUnavailable) {
      _libPath = null;
      _loadError = '（测试）原生校园网核心不可用';
      return false;
    }

    final path = _resolveLibraryPath();
    if (path == null) {
      _loadError = '未找到原生校园网核心（${_libraryName()}），当前为 Dart 兼容模式';
      return false;
    }

    try {
      final raw = _invokeRaw(path, jsonEncode({'cmd': 'version'}));
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['ok'] == true) {
        final data = decoded['data'];
        _version = data is Map
            ? (data['version'] ?? data['Version'])?.toString()
            : data?.toString();
        _libPath = path;
        _loadError = null;
        return true;
      }
      _loadError = '原生校园网核心返回错误：'
          '${decoded is Map ? (decoded['error'] ?? '未知错误') : raw}';
      return false;
    } catch (e) {
      _loadError = '加载原生校园网核心失败：$e';
      _libPath = null;
      return false;
    }
  }

  /// 调用一个命令，返回 `data` 字段；失败抛 [StateError]。
  Future<Object?> call(Map<String, dynamic> cmd) async {
    final path = _libPath;
    if (path == null) {
      throw StateError(_loadError ?? '原生校园网核心不可用');
    }
    final payload = jsonEncode(cmd);
    final raw = await Isolate.run<String>(
      () => _invokeRaw(path, payload),
    );
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw StateError('原生校园网核心返回了非 JSON 对象：$raw');
    }
    if (decoded['ok'] != true) {
      throw StateError((decoded['error'] ?? '原生校园网核心调用失败').toString());
    }
    return decoded['data'];
  }

  /// 重置探测状态（测试用）。
  void resetForTest() {
    debugForceUnavailable = false;
    _checked = false;
    _libPath = null;
    _loadError = null;
    _version = null;
  }

  String _libraryName() {
    if (Platform.isWindows) return _windowsLib;
    if (Platform.isMacOS) return _macLib;
    if (Platform.isAndroid) return _linuxLib;
    return _linuxLib;
  }

  /// 查找原生库：Android 交给系统按 soname 在 APK nativeLibraryDir 里找；
  /// 桌面端依次查 exe 目录、当前目录、开发期 rust/target/release。
  String? _resolveLibraryPath() {
    final name = _libraryName();
    if (Platform.isAndroid) return name;

    final dirs = <String>[];
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      dirs.add(exeDir);
    } catch (_) {
      // resolvedExecutable 在某些嵌入环境不可用，忽略
    }
    try {
      dirs.add(Directory.current.path);
    } catch (_) {
      // 忽略
    }
    try {
      dirs.add(
        '${Directory.current.path}${Platform.pathSeparator}rust'
        '${Platform.pathSeparator}target${Platform.pathSeparator}release',
      );
    } catch (_) {
      // 忽略
    }

    for (final dir in dirs) {
      final candidate = '$dir${Platform.pathSeparator}$name';
      try {
        if (File(candidate).existsSync()) return candidate;
      } catch (_) {
        // 路径非法（如空串），继续下一个
      }
    }
    return null;
  }
}

/// 顶层函数：在专属 isolate 里加载并调用原生库。
String _invokeRaw(String libPath, String payload) {
  final lib = DynamicLibrary.open(libPath);
  final callFn = lib.lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>)>('cn_call');
  final freeFn = lib.lookupFunction<
      Void Function(Pointer<Utf8>),
      void Function(Pointer<Utf8>)>('cn_free_string');

  final arg = payload.toNativeUtf8();
  Pointer<Utf8> result;
  try {
    result = callFn(arg);
  } finally {
    malloc.free(arg);
  }

  if (result == nullptr) {
    return jsonEncode({'ok': false, 'error': '原生校园网核心返回空指针'});
  }
  try {
    return result.toDartString();
  } finally {
    freeFn(result);
  }
}