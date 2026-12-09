import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../models/course_model.dart';
import '../../services/api_service.dart';
import '../../services/campus/sygl_client.dart';
import '../../services/pdf/course_pdf_parser.dart';
import '../../services/pdf/mini_pdf.dart';
import '../../services/pdf/pdf_picker.dart';
import '../../theme/app_theme.dart';

// 课程导入弹窗（v1.0.0 从 course_table_home_page.dart 剥离）。
//
// 开源版历史（2026-09-22）：曾只保留「教务系统一键导入」，把 PDF / 粘贴文本 /
// 表格文件三种方式连同 `course_pdf_parser` / `text_decode_service` 一起删掉。
//
// 本版（融合仓）**恢复 PDF 导入**：Pocket 侧的 `MiniPdf` 是纯 Dart 实现，
// 不依赖 pdfrx 那套 PDFium 原生库（也是当初删掉它的原因），可以原样搬过来。
// 粘贴文本 / 表格文件仍不恢复 —— 教务导出的 PDF 已覆盖同一场景，且更准。
//
// 文件分工：
//   · 本文件：导入方式面板（教务 / PDF）+ 共享的图标项、字段组件；
//   · `services/pdf/*`：选文件、抽文字、按版面解析；
//   · 页面 `_confirmParsedImport`：确认弹窗 + 落库 + 重排提醒（要碰 Riverpod）。

/// 面板里选了什么。
class _ImportOutcome {
  const _ImportOutcome.jwc()
      : fromJwc = true,
        courses = null,
        labs = null,
        title = null;

  const _ImportOutcome.pdf(List<Course> parsed, this.title)
      : fromJwc = false,
        courses = parsed,
        labs = null;

  const _ImportOutcome.lab(List<SyglLab> fetched)
      : fromJwc = false,
        courses = null,
        labs = fetched,
        title = null;

  /// 走「教务系统一键导入」（由页面实现，与 Riverpod 耦合）。
  final bool fromJwc;

  /// 仅 PDF 有效：解析出的课程。
  final List<Course>? courses;

  /// 仅实验课有效：站点返回的可排课实验。
  final List<SyglLab>? labs;

  /// 仅 PDF 有效：页面上的「XXX课表」，用作新方案默认表名。
  final String? title;
}

/// 拉实验课的注入点（测试用；默认走 [ApiService.fetchLabs]）。
typedef LabFetcher = Future<SyglLabFetchResult> Function();

/// 导入方式选择面板（底部弹出）。
///
/// [onConfirmParsed] 收到解析结果后由页面确认并落库；
/// [pdfPicker] / [labFetcher] 仅供测试注入（默认走系统选择器与真实接口）。
Future<void> showImportSheet(
  BuildContext context, {
  required void Function() onOpenJwcImport,
  required void Function(
    List<Course> parsed, {
    required String sourceLabel,
    String? suggestedName,
  }) onConfirmParsed,
  required void Function(List<SyglLab> labs) onImportLabs,
  PdfBytesPicker? pdfPicker,
  LabFetcher? labFetcher,
}) async {
  final outcome = await showModalBottomSheet<_ImportOutcome>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _ImportSheet(
      picker: pdfPicker ?? pickPdfBytes,
      labFetcher: labFetcher,
    ),
  );
  if (outcome == null || !context.mounted) return;
  if (outcome.fromJwc) {
    onOpenJwcImport();
    return;
  }
  final labs = outcome.labs;
  if (labs != null) {
    onImportLabs(labs);
    return;
  }
  final parsed = outcome.courses;
  if (parsed == null || parsed.isEmpty) return;
  onConfirmParsed(parsed, sourceLabel: 'PDF 课表', suggestedName: outcome.title);
}

/// 导入面板本体。
///
/// 选 PDF 这一步放在面板内部（而不是关掉面板再选）：解析失败时要能就地提示，
/// 关掉再弹一个错误条，用户会以为是自己点错了。
/// 实验课同理 —— 它的失败原因（没登录 / 站点结构变了 / 一条都没读到）
/// 必须就地摊开，否则用户只知道「没导进来」。
class _ImportSheet extends StatefulWidget {
  const _ImportSheet({required this.picker, this.labFetcher});

  final PdfBytesPicker picker;
  final LabFetcher? labFetcher;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  bool _parsing = false;
  bool _fetchingLabs = false;

  Future<void> _pickPdf() async {
    if (_parsing) return;
    setState(() => _parsing = true);
    try {
      final Uint8List? bytes;
      try {
        bytes = await widget.picker();
      } catch (e) {
        _fail('打开文件失败：$e');
        return;
      }
      // 用户取消 / 空文件：静默回到面板，这不是错误。
      if (bytes == null || bytes.isEmpty) {
        if (mounted) setState(() => _parsing = false);
        return;
      }
      CoursePdfResult result;
      try {
        result = CoursePdfParser.parse(bytes);
      } on PdfUnsupportedException catch (e) {
        _fail(e.message);
        return;
      } on PdfParseException catch (e) {
        _fail(e.message);
        return;
      } catch (e) {
        _fail('读取 PDF 失败：$e');
        return;
      }
      if (!mounted) return;
      if (result.courses.isEmpty) {
        _fail('这份 PDF 里没解析出课程，可能不是教务系统导出的课表');
        return;
      }
      Navigator.of(context).pop(_ImportOutcome.pdf(result.courses, result.title));
    } finally {
      // pop 之后 State 已经不在树上，setState 会抛 —— 只在还活着时复位。
      if (mounted && _parsing) setState(() => _parsing = false);
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() => _parsing = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// 拉实验课。
  ///
  /// 站点结构一变就可能「登录成功但一条都读不到」，这时只说「没有实验课」
  /// 会让人以为是自己没选课。所以把站点实际回了什么（`note` + 栏目名）
  /// 原样摊出来 —— 这是整条链路唯一能定位问题的地方。
  Future<void> _fetchLabs() async {
    if (_fetchingLabs || _parsing) return;
    final fetcher = widget.labFetcher;
    setState(() => _fetchingLabs = true);
    try {
      final result = fetcher == null
          ? await ApiService.fetchLabs()
          : await fetcher();
      if (!mounted) return;
      final scheduled = [for (final l in result.labs) if (l.hasSchedule) l];
      if (scheduled.isEmpty) {
        setState(() => _fetchingLabs = false);
        await _showLabEmpty(result);
        return;
      }
      Navigator.of(context).pop(_ImportOutcome.lab(scheduled));
    } catch (e) {
      if (!mounted) return;
      setState(() => _fetchingLabs = false);
      _fail('读取实验安排失败：${_readableError(e)}');
    }
  }

  Future<void> _showLabEmpty(SyglLabFetchResult result) async {
    if (!mounted) return;
    final dump = result.menuDump
        .split('\n')
        .where((s) => s.trim().isNotEmpty)
        .take(8)
        .join('\n');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('没有读到可排课的实验',
            style: TextStyle(fontSize: AppTheme.fontTitle)),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(result.note.isEmpty ? '站点没有返回实验安排。' : result.note,
                  style: const TextStyle(fontSize: AppTheme.fontSmall)),
              if (dump.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('站点返回的栏目：',
                    style: TextStyle(
                        fontSize: AppTheme.fontCaption,
                        color: ctx.textTertiary)),
                const SizedBox(height: 4),
                Text(dump,
                    style: TextStyle(
                        fontSize: AppTheme.fontCaption,
                        color: ctx.textSecondary)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 异常 → 人话。
  ///
  /// `CampusException.message` 本身就是中文可读文案（「未登录」「网络不可达」），
  /// 但其它异常直接 `toString()` 会带 `Exception: ` 前缀，读起来像报错堆栈。
  String _readableError(Object e) {
    final s = e.toString();
    return s.startsWith('Exception: ') ? s.substring(11) : s;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 12),
            Text('导入课程',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : AppTheme.textPrimaryLight)),
            const SizedBox(height: 4),
            Text('教务导入会替换上次教务课程、保留你手动添加的课；PDF 导入的课单独标记，不会被同步覆盖。',
                style: TextStyle(
                    fontSize: 12.5,
                    color: isDark ? Colors.grey.shade500 : const Color(0xFF6B7280))),
            const SizedBox(height: 16),
            _importOption(
              context,
              isDark,
              icon: Icons.account_balance_rounded,
              color: AppTheme.primaryColor,
              title: '教务系统一键导入',
              subtitle: '用统一认证账号同步本学期课程（自动）',
              onTap: _parsing
                  ? null
                  : () => Navigator.of(context).pop(const _ImportOutcome.jwc()),
            ),
            const SizedBox(height: 8),
            _importOption(
              context,
              isDark,
              icon: Icons.picture_as_pdf_rounded,
              color: const Color(0xFFE24B4A),
              title: _parsing ? '正在识别课表…' : '从 PDF 课表导入',
              subtitle: '教务系统「导出/打印」存下的 PDF，可在本机解析',
              trailing: _parsing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _parsing ? null : _pickPdf,
            ),
            const SizedBox(height: 8),
            _importOption(
              context,
              isDark,
              icon: Icons.science_rounded,
              color: const Color(0xFF8B5CF6),
              title: _fetchingLabs ? '正在读取实验安排…' : '从实验管理系统导入',
              subtitle: '实验课是补充，不会覆盖现有课程',
              trailing: _fetchingLabs
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: (_parsing || _fetchingLabs) ? null : _fetchLabs,
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }
}

Widget _importOption(
  BuildContext ctx,
  bool isDark, {
  required IconData icon,
  required Color color,
  required String title,
  required String subtitle,
  required VoidCallback? onTap,
  Widget? trailing,
}) {
  return Material(
    color: isDark ? const Color(0xFF2A2A2A) : const Color(0xFFF3F4F6),
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : AppTheme.textPrimaryLight)), // 顶层函数无 context
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: TextStyle(
                          fontSize: 11,
                          color: isDark
                              ? Colors.grey.shade500
                              : const Color(0xFF6B7280))),
                ],
              ),
            ),
            trailing ??
                Icon(Icons.chevron_right_rounded,
                    color: isDark ? Colors.grey.shade600 : const Color(0xFF9CA3AF)),
          ],
        ),
      ),
    ),
  );
}

/// 表单字段容器（标签 + 子控件）。课程表单与教务导入面板共用，故设为公开。
Widget courseField(String label, Widget child, bool isDark) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.grey.shade400 : const Color(0xFF374151))),
        ),
        child,
      ],
    );
