import 'package:flutter/material.dart';

import '../../services/campus_network/campus_monitor_windows.dart';

class CampusMonitorWindowsPage extends StatefulWidget {
  const CampusMonitorWindowsPage({super.key});

  @override
  State<CampusMonitorWindowsPage> createState() =>
      _CampusMonitorWindowsPageState();
}

class _CampusMonitorWindowsPageState extends State<CampusMonitorWindowsPage> {
  static const _days = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  List<CampusMonitorWindow>? _windows;
  bool _saving = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final windows = await CampusMonitorWindows.load();
      if (mounted) setState(() => _windows = windows);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  static String _time(int minutes) =>
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

  Future<void> _edit([int? index]) async {
    final original = index == null ? null : _windows![index];
    final days = {...?original?.weekdays};
    var start = original?.start ?? 8 * 60;
    var end = original?.end ?? 23 * 60;
    final edit = await showDialog<CampusMonitorWindow>(
      context: context,
      builder: (route) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('巡检时段'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  for (var day = 0; day < _days.length; day++)
                    FilterChip(
                      label: Text(_days[day]),
                      selected: days.contains(day),
                      onSelected: (selected) => setDialogState(() {
                        if (selected) {
                          days.add(day);
                        } else {
                          days.remove(day);
                        }
                      }),
                    ),
                ],
              ),
              for (final from in [true, false])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(from ? '开始' : '结束'),
                  subtitle: Text(_time(from ? start : end)),
                  onTap: () async {
                    final at = from ? start : end % 1440;
                    final picked = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay(hour: at ~/ 60, minute: at % 60),
                    );
                    if (picked == null || !context.mounted) return;
                    final minutes = picked.hour * 60 + picked.minute;
                    setDialogState(() {
                      if (from) {
                        start = minutes;
                      } else {
                        end = minutes == 0 ? 1440 : minutes;
                      }
                    });
                  },
                ),
              if (end <= start) const Text('结束时间必须晚于开始时间'),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(route), child: const Text('取消')),
            FilledButton(
              onPressed: days.isEmpty || end <= start
                  ? null
                  : () => Navigator.pop(
                      route, CampusMonitorWindow(days, start, end)),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || edit == null) return;
    final next = [..._windows!];
    if (index == null) {
      next.add(edit);
    } else {
      next[index] = edit;
    }
    await _save(next);
  }

  Future<void> _save(List<CampusMonitorWindow> windows) async {
    setState(() => _saving = true);
    try {
      await CampusMonitorWindows.save(windows);
      if (mounted) setState(() => _windows = windows);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存时段失败')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final windows = _windows;
    return Scaffold(
      appBar: AppBar(title: const Text('后台巡检时段')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_failed)
            const Text('无法读取巡检时段')
          else if (windows == null)
            const LinearProgressIndicator()
          else ...[
            Text(windows.isEmpty ? '未设置时段，全天巡检。' : '未选中的星期暂停巡检。同一天以首条时段为准。'),
            for (final (index, window) in windows.indexed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${_time(window.start)}–${_time(window.end)}'),
                subtitle: Text((window.weekdays.toList()..sort())
                    .map((day) => _days[day])
                    .join('、')),
                onTap: _saving ? null : () => _edit(index),
                trailing: IconButton(
                  tooltip: '删除时段',
                  onPressed: _saving
                      ? null
                      : () => _save([...windows]..removeAt(index)),
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            if (windows.length < CampusMonitorWindows.maxGroups)
              TextButton.icon(
                onPressed: _saving ? null : _edit,
                icon: const Icon(Icons.add),
                label: const Text('添加时段'),
              ),
          ],
        ],
      ),
    );
  }
}
