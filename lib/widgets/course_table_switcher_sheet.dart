import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../models/course_table.dart';
import '../services/course_storage.dart';
import '../services/course_transfer_service.dart';
import '../theme/app_theme.dart';

/// 「课表方案」管理面板：切换 / 新建 / 改名 / 删除多份课表。
///
/// 设计约定：
///   · 面板只负责**存储层操作**（[CourseStorage]），不碰页面状态；
///   · 有任何改动返回 `true`，由调用方统一做「重载本页 + 通知小组件/提醒/首页」；
///   · 最后一份不许删（存储层也会拒绝），界面上直接不显示删除按钮。
Future<bool> showCourseTableSwitcher(BuildContext context) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _CourseTableSwitcherSheet(),
  );
  return changed == true;
}

class _CourseTableSwitcherSheet extends StatefulWidget {
  const _CourseTableSwitcherSheet();

  @override
  State<_CourseTableSwitcherSheet> createState() =>
      _CourseTableSwitcherSheetState();
}

class _CourseTableSwitcherSheetState extends State<_CourseTableSwitcherSheet> {
  List<CourseTable> _tables = const [];
  String _activeId = '';
  bool _loading = true;
  bool _transferring = false;

  /// 本次面板里是否发生过写入（切/建/改/删）——决定关闭时返回 true。
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final tables = await CourseStorage.loadTables();
    final activeId = await CourseStorage.activeTableId();
    if (!mounted) return;
    setState(() {
      _tables = tables;
      _activeId = activeId;
      _loading = false;
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _transfer({required bool importing}) async {
    if (_transferring) return;
    setState(() => _transferring = true);
    try {
      if (importing) {
        final added = await CourseTransferService.importTables();
        if (added == null || !mounted) return;
        if (added > 0) {
          _changed = true;
          await _reload();
        }
        _toast(added == 0 ? '没有需要新增的课表' : '已导入 $added 份新课表');
      } else {
        await CourseTransferService.shareTables();
      }
    } on FormatException catch (error) {
      _toast(error.message);
    } catch (_) {
      _toast(importing ? '导入失败，请重新选择文件' : '无法分享课表，请重试');
    } finally {
      if (mounted) setState(() => _transferring = false);
    }
  }

  Future<void> _switchTo(CourseTable t) async {
    if (t.id == _activeId) {
      // 点的就是当前这份：当作「选好了」，收起面板，不做无谓的读写。
      if (mounted) Navigator.of(context).pop(_changed);
      return;
    }
    final ok = await CourseStorage.switchTable(t.id);
    if (!ok) {
      _toast('切换失败，请重试');
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _rename(CourseTable t) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(
        title: '重命名课表',
        hint: '例如 我的课表',
        confirmLabel: '确定',
        initial: t.name,
      ),
    );
    if (name == null || !mounted) return;
    final ok = await CourseStorage.renameTable(t.id, name);
    if (!mounted) return;
    if (!ok) {
      _toast('改名失败，请重试');
      return;
    }
    _changed = true;
    await _reload();
  }

  Future<void> _delete(CourseTable t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title:
            const Text('删除课表', style: TextStyle(fontSize: AppTheme.fontTitle)),
        content: Text('「${t.name}」的 ${t.courses.length} 门课将被删除，无法恢复。',
            style: const TextStyle(fontSize: AppTheme.fontBody)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消', style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('删除',
                style: TextStyle(
                    fontWeight: FontWeight.w600, color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final wasActive = t.id == _activeId;
    final deleted = await CourseStorage.deleteTable(t.id);
    if (!mounted) return;
    if (!deleted) {
      _toast('至少要保留一份课表');
      return;
    }
    _changed = true;
    await _reload();
    if (!mounted) return;
    _toast(wasActive ? '已删除，已切换到「${_activeName()}」' : '已删除「${t.name}」');
  }

  String _activeName() {
    for (final t in _tables) {
      if (t.id == _activeId) return t.name;
    }
    return '未命名课表';
  }

  Future<void> _createBlank() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(
        title: '新建空白课表',
        hint: '例如 下学期',
        confirmLabel: '创建',
        initial: '课表 ${_tables.length + 1}',
      ),
    );
    if (name == null || !mounted) return;
    // createTable 会立刻切到新表（与「导入新课表」同一个状态）
    await CourseStorage.createTable(name: name);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final sub = isDark ? Colors.grey.shade400 : AppTheme.textSecondaryLight;
    return Container(
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 12,
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: isDark ? Colors.grey.shade700 : AppTheme.borderLight,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('课表方案',
                            style: TextStyle(
                                fontSize: AppTheme.fontTitle,
                                fontWeight: FontWeight.w600,
                                color: context.textPrimary)),
                        const SizedBox(height: 2),
                        Text('切换只影响显示，「我的课表」才会被教务同步更新',
                            style: TextStyle(
                                fontSize: AppTheme.fontCaption, color: sub)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, size: 20, color: sub),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(_changed),
                  ),
                ],
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: _tables.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    color: context.borderColor.withOpacity(0.6),
                  ),
                  itemBuilder: (_, i) =>
                      _buildRow(_tables[i], isDark, sub),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Wrap(
                children: [
                  TextButton.icon(
                    onPressed: _createBlank,
                    icon: Icon(Icons.add_rounded,
                        size: 18, color: AppTheme.primaryColor),
                    label: Text('新建空白课表',
                        style: TextStyle(
                            fontSize: AppTheme.fontBody,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.primaryColor)),
                  ),
                  if (Platform.isAndroid) ...[
                    TextButton(onPressed: _transferring ? null : () => _transfer(importing: true), child: const Text('导入 JSON')),
                    TextButton(onPressed: _transferring ? null : () => _transfer(importing: false), child: const Text('分享课表')),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(CourseTable t, bool isDark, Color sub) {
    final isActive = t.id == _activeId;
    return InkWell(
      onTap: () => _switchTo(t),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: isActive
                  ? Icon(Icons.check_rounded,
                      size: 18, color: AppTheme.primaryColor)
                  : null,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          t.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTheme.fontBody,
                            fontWeight:
                                isActive ? FontWeight.w600 : FontWeight.w400,
                            color: isActive
                                ? AppTheme.primaryColor
                                : context.textPrimary,
                          ),
                        ),
                      ),
                      if (!t.syncableByMyCampus) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: sub.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            t.kind == CourseTable.kindImported ? '导入' : '手动',
                            style:
                                TextStyle(fontSize: 10, color: sub, height: 1.3),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Text('${t.courses.length} 门课',
                      style: TextStyle(
                          fontSize: AppTheme.fontCaption, color: sub)),
                ],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              icon: Icon(Icons.edit_outlined, size: 17, color: sub),
              tooltip: '重命名',
              onPressed: () => _rename(t),
            ),
            // 只有一份时不显示删除（存储层也不允许删最后一份）
            if (_tables.length > 1)
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: Icon(Icons.delete_outline_rounded, size: 18, color: sub),
                tooltip: '删除这份课表',
                onPressed: () => _delete(t),
              ),
          ],
        ),
      ),
    );
  }
}

/// 单行名字输入对话框（改课表名 / 新建课表共用）。
///
/// 🔴 控制器由本 widget 自己持有并在 `dispose()` 里释放。
///    早前在 `showDialog` 返回后立刻 dispose：对话框退场动画还在重建
///    `TextField`，直接炸 `A TextEditingController was used after being disposed`。
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.hint,
    required this.confirmLabel,
    this.initial = '',
  });

  final String title;
  final String hint;
  final String confirmLabel;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _ctl =
      TextEditingController(text: widget.initial);
  bool _canSubmit = true;

  @override
  void initState() {
    super.initState();
    _canSubmit = _ctl.text.trim().isNotEmpty;
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctl.text.trim();
    if (v.isEmpty) return;
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title, style: const TextStyle(fontSize: AppTheme.fontTitle)),
      content: TextField(
        controller: _ctl,
        autofocus: true,
        maxLength: 16,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          hintText: widget.hint,
          counterText: '',
          isDense: true,
        ),
        onChanged: (v) {
          final can = v.trim().isNotEmpty;
          if (can != _canSubmit) setState(() => _canSubmit = can);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消', style: TextStyle(color: Colors.grey)),
        ),
        TextButton(
          onPressed: _canSubmit ? _submit : null,
          child: Text(widget.confirmLabel,
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }
}
