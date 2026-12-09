import 'package:flutter/material.dart';

import '../services/campus/sygl_client.dart';
import '../theme/app_theme.dart';

/// 实验课导入确认面板。
///
/// 按「实验课程」合并展示（一门课的多次实验收成一张卡），并提供
/// 「实验室 → 真实教室」的一次性批量替换：教务给的 `place` 往往是
/// 「天气预报综合实验室」这种楼名，用户在课表里想看到的是「勤学楼 301」。
/// 让他一个个改就等于没做，所以这里做成点一下整批换掉。
///
/// 返回 `List<SyglLab>?`：null = 取消；空列表 = 一门都没勾（调用方按取消处理）。
class LabImportDialog extends StatefulWidget {
  const LabImportDialog({super.key, required this.labs});

  final List<SyglLab> labs;

  @override
  State<LabImportDialog> createState() => _LabImportDialogState();
}

class _LabImportDialogState extends State<LabImportDialog> {
  static const List<String> _weekdays = [
    '', '一', '二', '三', '四', '五', '六', '日', //
  ];

  /// 可变副本：批量改教室会改写 place。
  late List<SyglLab> _labs;

  /// 按课程分组勾选，由用户确认要导入的课程。
  final _picked = <String>{};

  @override
  void initState() {
    super.initState();
    _labs = List<SyglLab>.of(widget.labs);
  }

  /// 课程名 → 该组所有条目的下标。
  Map<String, List<int>> get _groups {
    final map = <String, List<int>>{};
    for (var i = 0; i < _labs.length; i++) {
      map.putIfAbsent(_labs[i].name, () => <int>[]).add(i);
    }
    return map;
  }

  /// 当前所有不同的实验室值（去空），按出现顺序。
  List<String> get _places {
    final seen = <String>{};
    final out = <String>[];
    for (final l in _labs) {
      if (l.place.isNotEmpty && seen.add(l.place)) out.add(l.place);
    }
    return out;
  }

  int _placeCount(String place) =>
      _labs.where((l) => l.place == place).length;

  void _applyClassroom(String from, String to) {
    final value = to.trim();
    if (value.isEmpty) return;
    setState(() {
      _labs = [
        for (final l in _labs)
          if (l.place == from) l.withPlace(value)
          else
            l,
      ];
    });
  }

  Future<void> _editClassroom(String from) async {
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) =>
          _ClassroomEditDialog(from: from, count: _placeCount(from)),
    );
    if (value != null) _applyClassroom(from, value);
  }

  String _sessionLine(SyglLab l) {
    final when = l.weekday >= 1 && l.weekday <= 7
        ? '周${_weekdays[l.weekday]} 第${l.startSlot}-${l.safeEndSlot}节'
        : '第${l.startSlot}-${l.safeEndSlot}节';
    final wk = l.weeks.isNotEmpty ? l.weeks : '全部周';
    return '$when · $wk';
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groups;
    final places = _places;
    final allCourses = groups.length;
    final pickedCourses = _picked.length;
    final width = (MediaQuery.of(context).size.width - 96).clamp(280.0, 420.0);
    return AlertDialog(
      backgroundColor: context.surfaceColor,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        side: BorderSide(color: context.borderColor),
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 12, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      title: Row(
        children: [
          Icon(Icons.science_rounded, size: 20, color: AppTheme.primaryColor),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('导入实验课',
                style: TextStyle(
                    fontSize: AppTheme.fontTitle,
                    fontWeight: FontWeight.w600)),
          ),
          Text('$pickedCourses / $allCourses 门',
              style: TextStyle(
                  fontSize: AppTheme.fontSmall, color: context.textTertiary)),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('实验系统的时间和地点可能与实际安排不同。请核对星期、节次、周次和教室，再勾选要导入的课程。',
                  style: TextStyle(
                      fontSize: AppTheme.fontSmall,
                      color: context.textSecondary)),
              if (places.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text('统一更改教室',
                    style: TextStyle(
                        fontSize: AppTheme.fontSmall,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary)),
                const SizedBox(height: 6),
                Text('点一个实验室，把它在所有实验里一次性改成真实教室。',
                    style: TextStyle(
                        fontSize: AppTheme.fontCaption,
                        color: context.textTertiary)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final p in places) _placeChip(p)],
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: context.borderColor),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Text('实验课程',
                      style: TextStyle(
                          fontSize: AppTheme.fontSmall,
                          fontWeight: FontWeight.w600,
                          color: context.textPrimary)),
                  const Spacer(),
                  TextButton(
                    onPressed: () => setState(() => _picked.addAll(groups.keys)),
                    child: const Text('全选'),
                  ),
                  TextButton(
                    onPressed: () => setState(_picked.clear),
                    child: const Text('清空'),
                  ),
                ],
              ),
              for (final entry in groups.entries) _courseCard(context, entry),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消',
              style: TextStyle(fontSize: AppTheme.fontBody, color: Colors.grey)),
        ),
        FilledButton(
          onPressed: pickedCourses == 0
              ? null
              : () {
                  final picked = <SyglLab>[];
                  for (var i = 0; i < _labs.length; i++) {
                    if (_picked.contains(_labs[i].name)) picked.add(_labs[i]);
                  }
                  Navigator.of(context).pop(picked);
                },
          child: const Text('导入'),
        ),
      ],
    );
  }

  Widget _placeChip(String place) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        onTap: () => _editClassroom(place),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: context.isDark ? const Color(0xFF242424) : AppTheme.fillLight,
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            border: Border.all(color: context.borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.edit_rounded, size: 13, color: AppTheme.primaryColor),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(place,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: AppTheme.fontSmall,
                        color: context.textPrimary)),
              ),
              const SizedBox(width: 4),
              Text('${_placeCount(place)} 条',
                  style: TextStyle(
                      fontSize: AppTheme.fontCaption,
                      color: context.textTertiary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _courseCard(BuildContext context, MapEntry<String, List<int>> entry) {
    final on = _picked.contains(entry.key);
    final labs = [for (final i in entry.value) _labs[i]];
    final placeSet = <String>{
      for (final l in labs)
        if (l.place.isNotEmpty) l.place,
    };
    final teacherSet = <String>{
      for (final l in labs)
        if (l.teacher.isNotEmpty) l.teacher,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: () => setState(() {
            if (on) {
              _picked.remove(entry.key);
            } else {
              _picked.add(entry.key);
            }
          }),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            decoration: BoxDecoration(
              color: on
                  ? AppTheme.primaryColor.withOpacity(0.08)
                  : (context.isDark
                      ? const Color(0xFF242424)
                      : AppTheme.fillLight),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(
                color: on ? AppTheme.primaryColor : context.borderColor,
                width: on ? 1.4 : 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  on
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: on ? AppTheme.primaryColor : context.textTertiary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.key,
                          style: TextStyle(
                              fontSize: AppTheme.fontBody,
                              fontWeight: FontWeight.w600,
                              color: context.textPrimary)),
                      const SizedBox(height: 4),
                      Text('${labs.length} 次实验 · ${_sessionLine(labs.first)}',
                          style: TextStyle(
                              fontSize: AppTheme.fontCaption,
                              color: context.textSecondary)),
                      if (placeSet.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text('教室：${placeSet.join('、')}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: AppTheme.fontCaption,
                                  color: context.textTertiary)),
                        ),
                      if (teacherSet.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text('教师：${teacherSet.join('、')}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: AppTheme.fontCaption,
                                  color: context.textTertiary)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 教室批量改名输入框。
///
/// 控制器由**对话框自己**持有并在 dispose 释放：沿用
/// `showDialog` 返回后立刻 `ctl.dispose()` 的写法会在退场动画期间
/// 触发「TextEditingController used after being disposed」。
class _ClassroomEditDialog extends StatefulWidget {
  const _ClassroomEditDialog({required this.from, required this.count});

  final String from;
  final int count;

  @override
  State<_ClassroomEditDialog> createState() => _ClassroomEditDialogState();
}

class _ClassroomEditDialogState extends State<_ClassroomEditDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.from);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: context.surfaceColor,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        side: BorderSide(color: context.borderColor),
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 12, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      title: Row(
        children: [
          const Expanded(
            child: Text('统一更改教室',
                style: TextStyle(
                    fontSize: AppTheme.fontTitle,
                    fontWeight: FontWeight.w600)),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('把「${widget.from}」在 ${widget.count} 条实验里全部改成：',
              style: TextStyle(
                  fontSize: AppTheme.fontSmall,
                  color: context.textSecondary)),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            autofocus: true,
            maxLength: 24,
            decoration: InputDecoration(
              labelText: '真实教室',
              hintText: '例如：勤学楼 301',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              ),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消',
              style: TextStyle(fontSize: AppTheme.fontBody, color: Colors.grey)),
        ),
        FilledButton(
          onPressed: () {
            final v = _ctrl.text.trim();
            if (v.isEmpty) return;
            Navigator.of(context).pop(v);
          },
          child: const Text('应用到全部'),
        ),
      ],
    );
  }
}
