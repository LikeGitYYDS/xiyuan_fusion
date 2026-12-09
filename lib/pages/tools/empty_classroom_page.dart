import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/course_provider.dart';
import '../../services/api_service.dart';
import '../../services/campus/empty_classroom_fetcher.dart';
import '../../services/campus/jwgl_client.dart' show CampusException;

class EmptyClassroomPage extends ConsumerStatefulWidget {
  const EmptyClassroomPage({super.key});

  @override
  ConsumerState<EmptyClassroomPage> createState() => _EmptyClassroomPageState();
}

class _EmptyClassroomPageState extends ConsumerState<EmptyClassroomPage> {
  EmptyClassroomOptions? _options;
  EmptyClassroomResult? _result;
  String? _error;
  bool _busy = false;
  int _week = 1;
  int _weekday = DateTime.now().weekday;
  int? _slot;
  String _building = '';

  @override
  void initState() {
    super.initState();
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final options = await ApiService.fetchEmptyClassroomOptions();
      if (!mounted) return;
      setState(() {
        _options = options;
        _week = ref
            .read(courseProvider)
            .currentWeek
            .clamp(1, options.weekMax.clamp(1, 53));
        _slot = options.sections.firstOrNull?.index;
      });
    } on CampusException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取教务查询选项，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search() async {
    final options = _options;
    final slot = _slot;
    if (options == null || slot == null || _busy) return;
    setState(() {
      _busy = true;
      _result = null;
      _error = null;
    });
    try {
      final result = await ApiService.queryEmptyClassrooms(EmptyClassroomQuery(
        xnm: options.xnm,
        xqm: options.xqm,
        campusId: options.campusId,
        weeks: [_week],
        weekdays: [_weekday],
        slots: [slot],
        buildingValue: _building,
      ));
      if (mounted) setState(() => _result = result);
    } on CampusException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '暂时无法查询空教室，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _filter<T>(
      String label, T? value, Map<T, String> choices, ValueChanged<T> change) {
    return DropdownButtonFormField<T>(
      value: value,
      decoration: InputDecoration(labelText: label),
      isExpanded: true,
      items: [
        for (final entry in choices.entries)
          DropdownMenuItem(value: entry.key, child: Text(entry.value))
      ],
      onChanged: _busy
          ? null
          : (selected) {
              if (selected == null) return;
              setState(() {
                change(selected);
                _result = null;
                _error = null;
              });
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final options = _options;
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('空教室查询')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(error,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        if (options == null && !_busy)
          OutlinedButton(onPressed: _loadOptions, child: const Text('重新加载')),
        if (options != null) ...[
          Text([options.semesterLabel, options.campusLabel]
              .where((s) => s.isNotEmpty)
              .join(' · ')),
          _filter(
              '周次',
              _week,
              {
                for (var n = 1; n <= options.weekMax.clamp(1, 53); n++)
                  n: '第 $n 周'
              },
              (v) => _week = v),
          _filter(
              '星期',
              _weekday,
              {
                1: '星期一',
                2: '星期二',
                3: '星期三',
                4: '星期四',
                5: '星期五',
                6: '星期六',
                7: '星期日'
              },
              (v) => _weekday = v),
          _filter(
              '节次',
              _slot,
              {for (final s in options.sections) s.index: s.label},
              (v) => _slot = v),
          _filter(
              '楼栋',
              _building,
              {
                '': '全部楼栋',
                for (final b in options.buildings)
                  if (!b.isAll) b.value: b.label
              },
              (v) => _building = v),
          const SizedBox(height: 16),
          FilledButton(
              onPressed: !_busy && _slot != null ? _search : null,
              child: const Text('查询空教室')),
        ],
        if (result != null) ...[
          const Divider(height: 32),
          Text(result.message ??
              (result.rooms.isEmpty
                  ? '当前条件下没有找到空教室'
                  : '找到 ${result.total} 间空教室')),
          for (final room in result.rooms)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(room.name),
              subtitle: Text([room.building, room.category]
                  .where((s) => s.isNotEmpty)
                  .join(' · ')),
              trailing: room.seats == null ? null : Text('${room.seats} 座'),
            ),
        ],
      ]),
    );
  }
}
