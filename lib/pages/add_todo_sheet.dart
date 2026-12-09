import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/todo.dart';
import '../repositories/todo_repository.dart';
import '../services/todo_natural_parser.dart';
import '../theme/app_theme.dart';

class AddTodoSheet extends StatefulWidget {
  final DateTime initialDate;
  final Todo? editTodo; // 非 null 时进入编辑模式
  const AddTodoSheet({super.key, required this.initialDate, this.editTodo});

  @override
  State<AddTodoSheet> createState() => _AddTodoSheetState();
}

class _AddTodoSheetState extends State<AddTodoSheet> {
  final _titleCtl = TextEditingController();
  final _descCtl = TextEditingController();
  late DateTime _date;
  TimeOfDay? _reminderTime;
  bool _enableReminder = false;
  bool _saving = false;
  bool _success = false;

  /// 优先级：0 普通 / 1 重要 / 2 紧急（决定通知渠道与振动强度）。
  int _priority = 0;

  /// 重复规则：null 不重复；`daily` 每天；`weekly` 每周 N 天。
  String? _repeatType;

  /// 每周重复的星期集合（1=周一 … 7=周日）。
  final Set<int> _repeatDays = <int>{};

  /// 最近一次从标题里解析出的日期/时间，用于「已识别」提示与保存时清洗标题。
  ({DateTime? day, int? hour, int? minute, String clean})? _nlHint;

  /// 用户是否手动选过日期/时间。
  ///
  /// 手动选过之后自然语言就不再覆盖它 —— 否则用户先点日历选了 12 月 3 日、
  /// 回头把标题末尾补成「…交作业 明天3点」，日期会被悄悄改回明天。
  bool _dateManual = false;
  bool _timeManual = false;

  bool get _isEdit => widget.editTodo != null;

  bool get _isRepeating => _repeatType == 'daily' || _repeatType == 'weekly';

  @override
  void initState() {
    super.initState();
    // 编辑模式：预填已有数据
    if (widget.editTodo != null) {
      final t = widget.editTodo!;
      _titleCtl.text = t.title;
      _descCtl.text = t.description ?? '';
      _date = t.date;
      _priority = t.priority;
      _repeatType = t.repeatType;
      _repeatDays.addAll(t.repeatDays);
      if (t.reminderTime != null) {
        _enableReminder = true;
        _reminderTime = TimeOfDay(hour: t.reminderTime!.hour, minute: t.reminderTime!.minute);
      }
    } else {
      _date = widget.initialDate;
    }
    // 编辑既有待办：已有的日期/时间是用户当初定的，不能被标题里的
    // 文字悄悄改写（改标题不该顺手改日期）。
    if (_isEdit) {
      _dateManual = true;
      _timeManual = widget.editTodo!.reminderTime != null;
    }
  }

  /// 标题变化时顺带解析自然语言：日期、时分直接落到表单。
  ///
  /// 只在标题框里做，不拦「描述」 —— 描述里写「下周再说」不该改日期。
  void _onTitleChanged(String value) {
    final r = TodoNaturalParser.parse(value);
    final hasDay = r.day != null;
    final hasTime = r.hour != null;
    if (!hasDay && !hasTime) {
      if (_nlHint != null) setState(() => _nlHint = null);
      return;
    }
    setState(() {
      _nlHint = r;
      if (hasDay && !_dateManual) _date = r.day!;
      if (hasTime && !_timeManual) {
        // 说到点通常就是要提醒，顺手把开关打开（用户随时能关）。
        _enableReminder = true;
        _reminderTime = TimeOfDay(hour: r.hour!, minute: r.minute ?? 0);
      }
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now.add(const Duration(days: 365 * 5)),
    );
    if (picked != null) {
      setState(() {
        _date = picked;
        _dateManual = true;
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _reminderTime ?? TimeOfDay.now(),
    );
    if (picked != null) {
      setState(() {
        _reminderTime = picked;
        _timeManual = true;
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    // 标题里已经说过的「明天下午3点」已被提取成日期/提醒时间，
    // 保存时从标题里摘掉，否则待办列表会同时显示「明天 15:00」和
    // 标题里重复的「明天下午3点」。解析不出内容或摘空了就用原文。
    final raw = _titleCtl.text.trim();
    final cleaned = _nlHint?.clean.trim() ?? '';
    final title = cleaned.isEmpty ? raw : cleaned;
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写待办标题')),
      );
      return;
    }
    if (_enableReminder && _reminderTime == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请选择提醒时间')),
      );
      return;
    }

    DateTime? reminder;
    if (_enableReminder && _reminderTime != null) {
      reminder = DateTime(_date.year, _date.month, _date.day, _reminderTime!.hour, _reminderTime!.minute);
      // 🔴 重复待办不校验「已过」：一条「每天 8:00」是下午建的完全正常，
      //    它的下一次是明天 8:00。只有一次性待办才有「时间已过」这回事。
      if (!_isRepeating && !reminder.isAfter(DateTime.now())) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('提醒时间已过，请选择将来的时间')),
        );
        return;
      }
    }

    // 🔴 「每周」却没勾任何星期是脏数据：occursOn 永远 false → 列表里看不见、
    //    提醒也排不出来。默认落到所选日期那一周几，至少是用户能理解的。
    if (_repeatType == 'weekly' && _repeatDays.isEmpty) {
      _repeatDays.add(_date.weekday);
    }

    bool permissionDenied = false;
    if (reminder != null) {
      // v2.4.0：权限被拒时给出引导（此前完全静默，用户会误以为提醒已生效）。
      // 提醒仍会入库与尝试排程，只是明确告知「可能不响」。
      final granted = await TodoRepository.instance.ensureNotificationPermission();
      permissionDenied = !granted;
    }

    final desc = _descCtl.text.trim().isEmpty ? null : _descCtl.text.trim();
    // id 用微秒时间戳，唯一且无随机；notifyId 由 id 确定性推导（见 Todo 模型）。
    final todo = _isEdit
        ? widget.editTodo!.copyWith(
            title: title,
            description: desc,
            date: _date,
            reminderTime: reminder,
            clearReminder: reminder == null, // 关闭提醒时显式清空
            priority: _priority,
            repeatType: _repeatType,
            // 从「重复」改成「不重复」时必须显式清空，否则 rules 还留着，
            // 那条待办会继续每天冒出来（copyWith 的 `??` 语义无法置空）。
            clearRepeat: _repeatType == null,
            repeatDays: _repeatDays.toList()..sort(),
          )
        : Todo(
            id: '${DateTime.now().microsecondsSinceEpoch}',
            title: title,
            description: desc,
            date: _date,
            reminderTime: reminder,
            priority: _priority,
            repeatType: _repeatType,
            repeatDays: _repeatDays.toList()..sort(),
          );

    setState(() => _saving = true);
    try {
      // 落库 + 通知调度全部交由仓库编排（新增即排、编辑先取消旧通知再重排）。
      if (_isEdit) {
        await TodoRepository.instance.update(todo);
      } else {
        await TodoRepository.instance.add(todo);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
      return;
    }

    if (!mounted) return;
    setState(() => _success = true);
    // 通知权限被拒：先给出引导（可一键去系统设置），再收起面板。
    if (permissionDenied) {
      await _showPermissionGuide(context);
      if (!mounted) return;
    }
    await Future.delayed(const Duration(milliseconds: 520));
    if (!mounted) return;
    Navigator.of(context).pop(_date);
  }

  /// 权限未授予时的引导弹窗：解释为何需要权限，并提供「去设置」入口。
  Future<void> _showPermissionGuide(BuildContext context) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.notifications_active_outlined,
                color: AppTheme.primaryColor),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('提醒可能无法响铃',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        content: const Text(
          '待办提醒需要「通知权限」和「闹钟/精确闹钟权限」才能正常响铃与震动。'
          '若未授予，提醒可能静音或延迟。请在设置中开启后重试。',
          style: TextStyle(fontSize: 12.5, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('稍后'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryColor,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('去设置'),
          ),
        ],
      ),
    );
    if (go == true && mounted) {
      await openAppSettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF1E1E1E) : Colors.white;
    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: child),
        child: _success
            ? _buildSuccess(isDark)
            : SingleChildScrollView(
                key: const ValueKey('form'),
                child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _isEdit ? '编辑待办' : '新增待办',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: context.textPrimary,
              ),
            ),
            const SizedBox(height: 16),
            _field('标题', Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _titleCtl,
                  onChanged: _onTitleChanged,
                  decoration: InputDecoration(
                    hintText: _isEdit ? '修改待办标题' : '如：交作业',
                  ),
                ),
                if (_nlHint != null) _nlHintRow(isDark),
              ],
            ), isDark),
            const SizedBox(height: 12),
            _field('描述（可选）', TextField(
              controller: _descCtl,
              decoration: const InputDecoration(hintText: '补充说明'),
            ), isDark),
            const SizedBox(height: 12),
            _field('日期', InkWell(
              onTap: _pickDate,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                decoration: BoxDecoration(
                  border: Border.all(color: context.borderColor),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}'),
                     Icon(Icons.calendar_today_rounded, size: 18, color: AppTheme.primaryColor),
                  ],
                ),
              ),
            ), isDark),
            const SizedBox(height: 12),
            _field('优先级', Wrap(
              spacing: 8,
              children: [
                _choiceChip('普通', 0, isDark),
                _choiceChip('重要', 1, isDark),
                _choiceChip('紧急', 2, isDark),
              ],
            ), isDark),
            const SizedBox(height: 12),
            _field('重复', Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    _repeatChip('不重复', null, isDark),
                    _repeatChip('每天', 'daily', isDark),
                    _repeatChip('每周', 'weekly', isDark),
                  ],
                ),
                if (_repeatType == 'weekly') ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var w = 1; w <= 7; w++) _weekdayChip(w, isDark),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '勾选的星期都会出现这条待办；完成状态按天分别记录。',
                    style: TextStyle(
                        fontSize: 11,
                        color: isDark ? Colors.grey.shade600 : const Color(0xFF9CA3AF)),
                  ),
                ],
              ],
            ), isDark),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text('开启提醒', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: isDark ? Colors.grey.shade400 : const Color(0xFF374151))),
                ),
                Switch(
                  value: _enableReminder,
                  onChanged: (v) => setState(() => _enableReminder = v),
                  activeColor: AppTheme.primaryColor,
                ),
              ],
            ),
            if (_enableReminder)
              _field('提醒时间', InkWell(
                onTap: _pickTime,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                  decoration: BoxDecoration(
                    border: Border.all(color: context.borderColor),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_reminderTime == null
                          ? '选择时间'
                          : '${_reminderTime!.hour.toString().padLeft(2, '0')}:${_reminderTime!.minute.toString().padLeft(2, '0')}'),
                       Icon(Icons.access_time_rounded, size: 18, color: AppTheme.primaryColor),
                    ],
                  ),
                ),
              ), isDark),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: _saving ? null : _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryColor,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: AppTheme.primaryColor.withAlpha(150),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 24, height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                      )
                    : Text(_isEdit ? '保存修改' : '保存', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  /// 保存成功后的过渡视图：绿色对勾 + 文案，给用户明确的「已添加」反馈。
  Widget _buildSuccess(bool isDark) {
    final dateStr =
        '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}';
    return Container(
      height: 320,
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.6, end: 1.0),
            duration: const Duration(milliseconds: 360),
            curve: Curves.elasticOut,
            builder: (_, v, child) => Transform.scale(scale: v, child: child),
            child: const Icon(
              Icons.check_circle_rounded,
              color: Color(0xFF10B981),
              size: 76,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '已添加',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: context.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '待办已保存到 $dateStr',
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade500),
          ),
        ],
      ),
    );
  }

  /// 优先级选项（普通 / 重要 / 紧急）。
  Widget _choiceChip(String label, int value, bool isDark) {
    final selected = _priority == value;
    final color = value == 2
        ? const Color(0xFFE24B4A)
        : (value == 1 ? const Color(0xFFF59E0B) : AppTheme.primaryColor);
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      labelStyle: TextStyle(
        fontSize: 12.5,
        fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
        color: selected
            ? Colors.white
            : (isDark ? Colors.grey.shade300 : const Color(0xFF374151)),
      ),
      selectedColor: color,
      backgroundColor: isDark ? const Color(0xFF2A2A2A) : const Color(0xFFF3F4F6),
      side: BorderSide(
        color: selected ? color : (isDark ? Colors.grey.shade700 : const Color(0xFFE5E7EB)),
      ),
      onSelected: (_) => setState(() => _priority = value),
    );
  }

  /// 重复规则选项（不重复 / 每天 / 每周）。
  Widget _repeatChip(String label, String? value, bool isDark) {
    final selected = _repeatType == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      labelStyle: TextStyle(
        fontSize: 12.5,
        fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
        color: selected
            ? Colors.white
            : (isDark ? Colors.grey.shade300 : const Color(0xFF374151)),
      ),
      selectedColor: AppTheme.primaryColor,
      backgroundColor: isDark ? const Color(0xFF2A2A2A) : const Color(0xFFF3F4F6),
      side: BorderSide(
        color: selected
            ? AppTheme.primaryColor
            : (isDark ? Colors.grey.shade700 : const Color(0xFFE5E7EB)),
      ),
      onSelected: (_) => setState(() => _repeatType = value),
    );
  }

  /// 单个星期（1=周一 … 7=周日）。
  Widget _weekdayChip(int weekday, bool isDark) {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final selected = _repeatDays.contains(weekday);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => setState(() {
        if (!_repeatDays.remove(weekday)) _repeatDays.add(weekday);
      }),
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected
              ? AppTheme.primaryColor
              : (isDark ? const Color(0xFF2A2A2A) : const Color(0xFFF3F4F6)),
          border: Border.all(
            color: selected
                ? AppTheme.primaryColor
                : (isDark ? Colors.grey.shade700 : const Color(0xFFE5E7EB)),
          ),
        ),
        child: Text(
          names[weekday - 1],
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            color: selected
                ? Colors.white
                : (isDark ? Colors.grey.shade300 : const Color(0xFF374151)),
          ),
        ),
      ),
    );
  }

  Widget _field(String label, Widget child, bool isDark) => Column(        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: isDark ? Colors.grey.shade400 : const Color(0xFF374151))),
          ),
          child,
        ],
      );

  /// 「已识别：明天 15:00 · 标题存为「交作业」」提示行。
  ///
  /// 必须把**最终会保存成什么标题**显示出来：用户打了「明天下午3点交作业」，
  /// 保存后标题只剩「交作业」，事先不说明就是偷偷改内容。
  Widget _nlHintRow(bool isDark) {
    final r = _nlHint!;
    final parts = <String>[];
    if (r.day != null) {
      final d = r.day!;
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final diff = DateTime(d.year, d.month, d.day).difference(today).inDays;
      final label = switch (diff) {
        0 => '今天',
        1 => '明天',
        2 => '后天',
        _ => '${d.month}月${d.day}日',
      };
      parts.add(label);
    }
    if (r.hour != null) {
      parts.add('${r.hour!.toString().padLeft(2, '0')}:'
          '${(r.minute ?? 0).toString().padLeft(2, '0')}');
    }
    final clean = r.clean.trim();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.auto_awesome, size: 13, color: AppTheme.primaryColor),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              '已识别 ${parts.join(' ')}'
              '${clean.isEmpty ? '' : ' · 标题存为「$clean」'}',
              style: TextStyle(
                fontSize: 11.5,
                color: isDark ? Colors.grey.shade400 : const Color(0xFF6B7280),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _titleCtl.dispose();
    _descCtl.dispose();
    super.dispose();
  }
}
