import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';
import '../services/diagnostics_service.dart';
import '../theme/app_theme.dart';

/// 日志与诊断页：状态诊断报告、日志筛选、导出诊断包、清空日志。
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  static const _widgetDiagnostics = MethodChannel('xiyuan_pocket/widget_diagnostics');
  DiagnosticsSnapshot? _snapshot;
  Map<String, Object?>? _widgetStatus;
  bool _loading = true;
  bool _exporting = false;
  String _keyword = '';
  String? _exportPath;
  final TextEditingController _keywordCtl = TextEditingController();
  final Set<AppLogLevel> _levels = AppLogLevel.values.toSet();
  final Set<AppLogCategory> _categories = AppLogCategory.values.toSet();
  List<AppLogEntry> _entries = const <AppLogEntry>[];

  @override
  void initState() {
    super.initState();
    AppLog.revisionNotifier.addListener(_onLogRevision);
    _refreshLogs();
    _refreshSnapshot();
  }

  @override
  void dispose() {
    AppLog.revisionNotifier.removeListener(_onLogRevision);
    _keywordCtl.dispose();
    super.dispose();
  }

  void _onLogRevision() {
    if (!mounted) return;
    _refreshLogs();
  }

  void _refreshLogs() {
    setState(() {
      _entries = AppLog.filter(
        levels: _levels,
        categories: _categories,
        keyword: _keyword,
      );
    });
  }

  Future<void> _refreshSnapshot() async {
    setState(() => _loading = true);
    final snapshot = await DiagnosticsService.collect();
    Map<String, Object?>? widgetStatus;
    if (Platform.isAndroid) {
      try {
        widgetStatus = await _widgetDiagnostics.invokeMapMethod<String, Object?>('status');
      } on PlatformException {
        // The other diagnostics remain available if the launcher service fails.
      } on MissingPluginException {
        // Older native builds can still open this page.
      }
    }
    if (!mounted) return;
    setState(() {
      _snapshot = snapshot;
      _widgetStatus = widgetStatus;
      _loading = false;
    });
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    final path = await DiagnosticsService.export();
    if (!mounted) return;
    setState(() {
      _exporting = false;
      _exportPath = path;
    });
    _showSnack(path == null ? '导出失败：无法写入文件' : '已导出：$path');
  }

  Future<void> _clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空日志'),
        content: const Text('将删除内存中的日志与本地日志文件，诊断报告不受影响。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清空')),
        ],
      ),
    );
    if (confirmed != true) return;
    await DiagnosticsService.clearLogs();
    if (!mounted) return;
    _refreshLogs();
    _showSnack('日志已清空');
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : AppTheme.backgroundColor,
      appBar: AppBar(
        title: const Text('日志与诊断',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            onPressed: _entries.isEmpty ? null : _clearLogs,
            tooltip: '清空日志',
            icon: const Icon(Icons.delete_sweep_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          _buildSnapshotCard(isDark),
          if (Platform.isAndroid) ...[
            const SizedBox(height: 16),
            _buildWidgetCard(isDark),
          ],
          const SizedBox(height: 16),
          _buildFilterCard(isDark),
          const SizedBox(height: 16),
          _buildLogCard(isDark),
        ],
      ),
    );
  }

  Widget _card(bool isDark, List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }

  Widget _buildSnapshotCard(bool isDark) {
    final snapshot = _snapshot;
    return _card(isDark, [
      Row(
        children: [
          Icon(Icons.monitor_heart_outlined, size: 18, color: AppTheme.primaryColor),
          const SizedBox(width: 8),
          Text('状态诊断',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: context.textPrimary)),
          const Spacer(),
          TextButton.icon(
            onPressed: _loading ? null : _refreshSnapshot,
            icon: _loading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('刷新'),
          ),
        ],
      ),
      const SizedBox(height: 6),
      if (snapshot == null)
        Text('正在收集诊断信息…', style: TextStyle(fontSize: 12.5, color: context.textTertiary))
      else ...[
        _snapshotRow('应用版本', snapshot.appVersion),
        _snapshotRow('运行平台', snapshot.platformText),
        _snapshotRow('原生核心', snapshot.nativeText),
        _snapshotRow('Portal 地址', snapshot.portalUrl),
        _snapshotRow('校园网状态', snapshot.campusStatusText),
        _snapshotRow('自动重连', snapshot.autoReconnectEnabled
            ? '开启（间隔 ${snapshot.autoReconnectInterval ~/ 60} 分钟）'
            : '关闭'),
        _snapshotRow('定时任务', '${snapshot.scheduleCount} 条规则'),
        _snapshotRow('网络质量', snapshot.qualitySummary),
        _snapshotRow('本地数据', '课程 ${snapshot.courseCount} 门 · 待办 ${snapshot.todoCount} 条'),
        _snapshotRow('日志', '${AppLog.entries.length} 条（保留 ${AppLog.retentionDays} 天）'),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _exporting ? null : _export,
            icon: _exporting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.save_alt_rounded, size: 18),
            label: Text(_exporting ? '正在导出…' : '导出诊断包'),
          ),
        ),
        if (_exportPath != null) ...[
          const SizedBox(height: 8),
          Text('最近导出：$_exportPath',
              style: TextStyle(fontSize: 11.5, color: context.textTertiary)),
        ],
        const SizedBox(height: 4),
        Text('诊断包不包含密码、Cookie 与令牌；日志仅保存在本机。',
            style: TextStyle(fontSize: 11.5, color: context.textTertiary)),
      ],
    ]);
  }

  Widget _buildWidgetCard(bool isDark) {
    final rows = _widgetStatus?['rows'];
    return _card(isDark, [
      Text('桌面小组件', style: Theme.of(context).textTheme.titleSmall),
      if (rows is List) ...[
        const SizedBox(height: 8),
        Text(_widgetStatus?['exactAlarm'] == true ? '准时刷新可用' : '时间点刷新由系统调度'),
        const SizedBox(height: 8),
        for (final row in rows.whereType<Map>()) ...[
          Text(row['label'].toString(), style: Theme.of(context).textTheme.labelLarge),
          Text(_widgetSummary(row)),
          const SizedBox(height: 8),
        ],
      ] else
        Text(_loading ? '正在读取小组件状态…' : '无法读取小组件状态'),
    ]);
  }

  String _widgetSummary(Map row) {
    final count = row['installed'];
    if (count == 0) return '尚未添加';
    if (row['error'] is String) return '已添加 $count 个 · 最近更新失败';
    final cache = switch (row['data']) {
      'ready' => '数据就绪',
      'stale' => '课表缓存已过期',
      'invalid' => '数据格式无效',
      _ => '暂无数据',
    };
    final suffix = row['submitted'] == 0 ? '尚未提交更新' : '已向桌面提交更新';
    return '已添加 $count 个 · $cache · $suffix';
  }

  Widget _snapshotRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 86,
            child: Text(label,
                style: TextStyle(fontSize: 12, color: context.textTertiary)),
          ),
          Expanded(
            child: Text(value,
                style: TextStyle(fontSize: 12.5, color: context.textSecondary)),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterCard(bool isDark) {
    return _card(isDark, [
      Text('筛选',
          style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: context.textPrimary)),
      const SizedBox(height: 8),
      Text('级别', style: TextStyle(fontSize: 11.5, color: context.textTertiary)),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: AppLogLevel.values.map((level) {
          final selected = _levels.contains(level);
          return FilterChip(
            label: Text(level.label, style: const TextStyle(fontSize: 12)),
            selected: selected,
            onSelected: (value) {
              setState(() {
                if (value) {
                  _levels.add(level);
                } else {
                  _levels.remove(level);
                }
              });
              _refreshLogs();
            },
          );
        }).toList(),
      ),
      const SizedBox(height: 8),
      Text('分类', style: TextStyle(fontSize: 11.5, color: context.textTertiary)),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: AppLogCategory.values.map((category) {
          final selected = _categories.contains(category);
          return FilterChip(
            label: Text(category.label, style: const TextStyle(fontSize: 12)),
            selected: selected,
            onSelected: (value) {
              setState(() {
                if (value) {
                  _categories.add(category);
                } else {
                  _categories.remove(category);
                }
              });
              _refreshLogs();
            },
          );
        }).toList(),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _keywordCtl,
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜索日志关键词',
          hintStyle: TextStyle(fontSize: 13, color: context.textTertiary),
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _keyword.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () {
                    _keywordCtl.clear();
                    setState(() => _keyword = '');
                    _refreshLogs();
                  },
                ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
        style: const TextStyle(fontSize: 13),
        onChanged: (value) {
          setState(() => _keyword = value);
          _refreshLogs();
        },
      ),
    ]);
  }

  Widget _buildLogCard(bool isDark) {
    final entries = _entries;
    final display = entries.length > 300 ? entries.sublist(entries.length - 300) : entries;
    return _card(isDark, [
      Row(
        children: [
          Text('运行日志',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: context.textPrimary)),
          const Spacer(),
          Text('${entries.length} / ${AppLog.entries.length} 条',
              style: TextStyle(fontSize: 11.5, color: context.textTertiary)),
        ],
      ),
      const SizedBox(height: 8),
      if (display.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text('没有符合条件的日志。',
              style: TextStyle(fontSize: 12.5, color: context.textTertiary)),
        )
      else
        for (var i = display.length - 1; i >= 0; i--) ...[
          _buildLogRow(display[i]),
          if (i > 0) Divider(height: 1, color: context.borderColor),
        ],
    ]);
  }

  Widget _buildLogRow(AppLogEntry entry) {
    final detail = entry.detail;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 62,
            child: Text(entry.timeText,
                style: TextStyle(fontSize: 11, color: context.textTertiary)),
          ),
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _levelColor(entry.level).withOpacity(0.14),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(entry.level.shortLabel,
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: _levelColor(entry.level))),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(entry.message,
                    style: TextStyle(fontSize: 12.5, color: context.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  detail == null || detail.isEmpty
                      ? entry.category.label
                      : '${entry.category.label} · ${detail.replaceAll('\n', ' ')}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: context.textTertiary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Color _levelColor(AppLogLevel level) {
    switch (level) {
      case AppLogLevel.debug:
        return const Color(0xFF9CA3AF);
      case AppLogLevel.info:
        return const Color(0xFF3B82F6);
      case AppLogLevel.warn:
        return const Color(0xFFF59E0B);
      case AppLogLevel.error:
        return const Color(0xFFEF4444);
    }
  }
}
