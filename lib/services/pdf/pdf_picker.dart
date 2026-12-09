import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// 选一个 PDF 并读出字节。
///
/// 抽成函数类型是为了可测：widget 测试里 `FilePicker` 走原生通道（测试环境
/// 没有实现），把选择器注入进来就能把「选文件 → 解析 → 确认 → 落库」整条
/// 链路跑完，不用真的点系统文件框。
typedef PdfBytesPicker = Future<Uint8List?> Function();

/// 默认实现：系统文件选择器 → 只允许 pdf → 直接读字节。
///
/// `withData: true` 是必须的：PDF 要整包解析，只拿路径在 Android 的
/// content:// URI 上还需要额外权限，直接读字节最省事。
///
/// 用户取消时返回 null（不抛异常）—— 取消不是错误，界面不该弹红条。
Future<Uint8List?> pickPdfBytes() async {
  // file_picker 8.x 走 `.platform` 单例（11 起才改成静态调用）。
  // 这里刻意留在 8.x：11.x 的 android/build.gradle 用 `flutter.compileSdkVersion`，
  // 那是 Flutter 3.29+ 才注入的 Gradle 扩展，fusion 用的 3.24.3 会在
  // `assembleRelease` 阶段直接报 "Could not get unknown property 'flutter'"。
  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['pdf'],
    withData: true,
  );
  if (picked == null || picked.files.isEmpty) return null;
  final bytes = picked.files.first.bytes;
  if (bytes == null || bytes.isEmpty) return null;
  return bytes;
}
