import 'package:flutter/material.dart';

import '../models/todo.dart';
import '../repositories/todo_repository.dart';
import '../theme/app_theme.dart';

/// 某一天的待办概况。
class _DayStat {
  const _DayStat(this.total, this.done);
  final int total;
  final int done;

  bool get isEmpty => total == 0;
  double get ratio => total == 0 ? 0 : done / total;
}

/// 待办月历：一个月里哪天有几件事、完成到什么程度。
///
/// 为什么需要它（首页只有一个 7 天条）：**重复待办**是这一版才有的，
/// 「每周一三五」排下去之后，光看今天这一天根本判断不出「这周还有哪天忙」。
/// 月历把整月的压力一次摊开，点某天直接跳回首页那一天。
///
/// 数据判定与首页完全同一口径（[Todo.occursOn] / [Todo.isDoneOn]），
/// 不在这里另写一套「哪天算有这一条」的规则 —— 两处一旦分叉，
/// 用户会看到「月历说有 3 件，点进去只有 1 件」。
class TodoCalendarPage extends StatefulWidget {
  const TodoCalendarPage({super.key, required this.initialDate});

  /// 打开时停在哪个月、选中哪天。
  final DateTime initialDate;

  @override
  State<TodoCalendarPage> createState() => _TodoCalendarPageState();
}

class _TodoCalendarPageState extends State<TodoCalendarPage> {
  late DateTime _month; // 当月 1 号
  late DateTime _selected;
  Map<int, _DayStat> _stats = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final d = widget.initialDate;
    _month = DateTime(d.year, d.month, 1);
    _selected = DateTime(d.year, d.month, d.day);
    _load();
  }

  Future<void> _load() async {
    final all = await TodoRepository.instance.getAll();
    final days = DateTime(_month.year, _month.month + 1, 0).day;
    final out = <int, _DayStat>{};
    for (var day = 1; day <= days; day++) {
      final d = DateTime(_month.year, _month.month, day);
      var total = 0;
      var done = 0;
      for (final t in all) {
        if (!t.occursOn(d)) continue;
        total++;
        if (t.isDoneOn(d)) done++;
      }
      out[day] = _DayStat(total, done);
    }
    if (!mounted) return;
    setState(() {
      _stats = out;
      _loading = false;
    });
  }

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta, 1);
      _loading = true;
      // 切月后选中日落到该月 1 号（避免停在 31 号而新月没有 31 号）
      _selected = _month;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final today = DateTime.now();
    final days = DateTime(_month.year, _month.month + 1, 0).day;
    final leading = _month.weekday - 1; // 1 号前面要空几格（周一为 0）

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        title: Text('待办月历',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: context.textPrimary)),
        actions: [
          IconButton(
            icon: Icon(Icons.today_rounded,
                size: 20,
                color: isDark ? Colors.grey.shade400 : const Color(0xFF6B7280)),
            tooltip: '回到今天',
            onPressed: () {
              setState(() {
                _month = DateTime(today.year, today.month, 1);
                _selected = DateTime(today.year, today.month, today.day);
                _loading = true;
              });
              _load();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _monthHeader(isDark),
          _weekdayHeader(isDark),
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 40),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            // 🔴 必须可伸缩且可滚动：格子高度由 childAspectRatio 从**宽度**
            //    反推，屏幕一宽（平板 / 横屏 / 大字号）6 行就会顶出可视区，
            //    直接 Column 会报 RenderFlex overflow 并在底部压掉图例与按钮。
            Expanded(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: leading + days,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 7,
                      childAspectRatio: 0.86,
                      crossAxisSpacing: 4,
                      mainAxisSpacing: 6,
                    ),
                    itemBuilder: (ctx, i) {
                      if (i < leading) return const SizedBox.shrink();
                      final day = i - leading + 1;
                      final date = DateTime(_month.year, _month.month, day);
                      return _dayCell(
                        date: date,
                        stat: _stats[day] ?? const _DayStat(0, 0),
                        isToday: date.year == today.year &&
                            date.month == today.month &&
                            date.day == today.day,
                        isSelected: date.year == _selected.year &&
                            date.month == _selected.month &&
                            date.day == _selected.day,
                        isDark: isDark,
                      );
                    },
                  ),
                ),
              ),
            ),
          const SizedBox(height: 12),
          _legend(isDark),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primaryColor,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => Navigator.of(context).pop(_selected),
                  child: Text(
                    '查看 ${_selected.month} 月 ${_selected.day} 日',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _monthHeader(bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left_rounded),
            onPressed: () => _shiftMonth(-1),
          ),
          Expanded(
            child: Center(
              child: Text(
                '${_month.year} 年 ${_month.month} 月',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right_rounded),
            onPressed: () => _shiftMonth(1),
          ),
        ],
      ),
    );
  }

  Widget _weekdayHeader(bool isDark) {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (final n in names)
            Expanded(
              child: Center(
                child: Text(n,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: isDark
                            ? Colors.grey.shade500
                            : const Color(0xFF9CA3AF))),
              ),
            ),
        ],
      ),
    );
  }

  /// 一天格子：日期 + 完成热力条。
  ///
  /// 热力用「完成比例」而不是「事件数量」：全做完是绿色实心，
  /// 一件没做是浅色 —— 一眼能看出「哪天堆着没做完」。
  Widget _dayCell({
    required DateTime date,
    required _DayStat stat,
    required bool isToday,
    required bool isSelected,
    required bool isDark,
  }) {
    final heat = stat.isEmpty
        ? null
        : (stat.ratio >= 1
            ? const Color(0xFF10B981)
            : AppTheme.primaryColor.withOpacity(0.35 + 0.5 * stat.ratio));
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _selected = date),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: isSelected
              ? AppTheme.primaryColor.withOpacity(0.10)
              : Colors.transparent,
          border: Border.all(
            color: isSelected
                ? AppTheme.primaryColor
                : (isToday
                    ? AppTheme.primaryColor.withOpacity(0.45)
                    : Colors.transparent),
            width: isSelected ? 1.4 : 1,
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            Text(
              '${date.day}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: isToday || isSelected
                    ? FontWeight.bold
                    : FontWeight.normal,
                color: isToday
                    ? AppTheme.primaryColor
                    : context.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            if (heat != null)
              Container(
                height: 5,
                width: 18,
                decoration: BoxDecoration(
                  color: heat,
                  borderRadius: BorderRadius.circular(3),
                ),
              )
            else
              const SizedBox(height: 5),
            if (stat.total > 1)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  '${stat.done}/${stat.total}',
                  style: TextStyle(
                    fontSize: 9,
                    color: isDark
                        ? Colors.grey.shade600
                        : const Color(0xFFB0B7C3),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _legend(bool isDark) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text('完成度',
              style: TextStyle(
                  fontSize: 11,
                  color: isDark
                      ? Colors.grey.shade600
                      : const Color(0xFF9CA3AF))),
          const SizedBox(width: 8),
          for (final c in [
            AppTheme.primaryColor.withOpacity(0.35),
            AppTheme.primaryColor.withOpacity(0.75),
            const Color(0xFF10B981),
          ])
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              width: 14,
              height: 5,
              decoration: BoxDecoration(
                color: c,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}
