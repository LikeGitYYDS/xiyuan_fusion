import 'package:flutter/material.dart';
import '../services/desktop_shell_service.dart';
import '../theme/app_theme.dart';
import 'diagnostics_page.dart';
import 'mobile_layout_settings_page.dart';
import 'android_update_page.dart';

/// 设置页：外观（明暗模式 + 主题色）+ 账户。
///
/// 上课提醒设置已迁移至：课表页顶部 → 提醒按钮（v2.3.0）。
///
/// v1.9.1 两个修复：
///  · 改为 StatefulWidget —— 原为 StatelessWidget，`themeMode` 是构造时传入的快照，
///    点击切换后**本页实例的 themeMode 不会更新**，导致「对勾停在上一个选项」。
///    现在本地维护一份状态，点击立即更新勾选，再回调父级持久化。
///  · 勾选位改为**固定宽度**占位 —— 无勾选时不再是 null，避免标题因 trailing
///    宽度变化而左右跳动。
class SettingsPage extends StatefulWidget {
  final Future<void> Function() onLogout;
  final ThemeMode themeMode;
  final Future<void> Function(ThemeMode) onThemeChanged;

  /// 当前主题色（外部 ValueNotifier，便于本页与全局同步）。
  final ValueNotifier<Color> primaryColor;
  final Future<void> Function(Color) onPrimaryChanged;

  const SettingsPage({
    super.key,
    required this.onLogout,
    required this.themeMode,
    required this.onThemeChanged,
    required this.primaryColor,
    required this.onPrimaryChanged,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late ThemeMode _mode;

  /// Windows 桌面外壳设置（托盘 / 关窗后台 / 开机自启）。
  DesktopShellSettings _desktop = DesktopShellService.fallback;
  bool _desktopBusy = false;
  bool _loggingOut = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.themeMode;
    _loadDesktopSettings();
  }

  Future<void> _loadDesktopSettings() async {
    if (!DesktopShellService.supported) return;
    final settings = await DesktopShellService.load();
    if (!mounted) return;
    setState(() => _desktop = settings);
  }

  Future<void> _setCloseToTray(bool enabled) async {
    setState(() => _desktopBusy = true);
    final actual = await DesktopShellService.setCloseToTray(enabled);
    if (!mounted) return;
    setState(() {
      _desktop = _desktop.copyWith(closeToTray: actual);
      _desktopBusy = false;
    });
    if (!actual && mounted) {
      _showSnack('开关未生效：托盘创建失败，当前仍是关闭窗口即退出');
    }
  }

  Future<void> _setAutoStart(bool enabled) async {
    setState(() => _desktopBusy = true);
    final actual = await DesktopShellService.setAutoStart(enabled);
    if (!mounted) return;
    setState(() {
      _desktop = _desktop.copyWith(autoStart: actual);
      _desktopBusy = false;
    });
    if (mounted) {
      _showSnack(actual ? '已设置为开机自动启动' : '已关闭开机自动启动');
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _pickMode(ThemeMode m) async {
    if (_mode == m) return;
    setState(() => _mode = m);      // 立刻反映勾选，不等父级回调
    await widget.onThemeChanged(m);
  }

  Future<void> _confirmLogout() async {
    if (_loggingOut) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出账户',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        content: const Text(
            '退出会删除本机保存的教务账号、所有课表（含手动添加的课程）、学业记录、待办及提醒，'
            '并关闭内置 OCS Desktop、删除该账号空间里的浏览器环境、脚本与登录状态。'
            '校园网账号单独管理。',
            style: TextStyle(fontSize: 14, height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE24B4A),
              foregroundColor: Colors.white,
            ),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _loggingOut = true);
    try {
      await widget.onLogout();
    } catch (_) {
      if (mounted) _showSnack('账户清理未完成，请重试退出。');
      return;
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    if (_loggingOut) {
      return const PopScope(canPop: false,
          child: Scaffold(body: Center(child: CircularProgressIndicator())));
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final titleColor = context.textPrimary;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : AppTheme.backgroundColor,
      appBar: AppBar(
        title: const Text('设置',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
        children: [
          _sectionTitle(isDark, '外观'),
          _card(
            isDark,
            children: [
              _modeOption(titleColor, '浅色', ThemeMode.light),
              const Divider(height: 1),
              _modeOption(titleColor, '深色', ThemeMode.dark),
              const Divider(height: 1),
              _primaryEntry(isDark, titleColor),
            ],
          ),
          const SizedBox(height: 16),
          if (DesktopShellService.supported) ...[
            _sectionTitle(isDark, '桌面'),
            _card(
              isDark,
              children: [
                _desktopSwitch(
                  title: '关闭窗口后继续后台运行',
                  subtitle: _desktop.traySupported
                      ? '窗口隐藏到系统托盘；右键托盘图标可快捷登录校园网或退出'
                      : '原生托盘不可用，当前开关不会生效',
                  value: _desktop.closeToTray,
                  enabled: _desktop.traySupported,
                  onChanged: _setCloseToTray,
                ),
                const Divider(height: 1),
                _desktopSwitch(
                  title: '开机自动启动',
                  subtitle: '登录 Windows 后自动在托盘运行（不弹出主窗口）',
                  value: _desktop.autoStart,
                  onChanged: _setAutoStart,
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          if (Theme.of(context).platform == TargetPlatform.android) ...[
            _card(isDark, children: [ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.dashboard_customize_outlined),
              title: const Text('手机版布局'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const MobileLayoutSettingsPage(),
              )),
            ), ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.system_update_outlined),
              title: const Text('检查手机版更新'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const AndroidUpdatePage(),
              )),
            )]),
            const SizedBox(height: 16),
          ],
          _sectionTitle(isDark, '诊断'),
          _card(
            isDark,
            children: [
              ListTile(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const DiagnosticsPage()),
                ),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.bug_report_outlined,
                    color: Color(0xFF6B7280)),
                title: Text('日志与诊断',
                    style: TextStyle(fontSize: 14, color: titleColor)),
                subtitle: Text('状态诊断、日志筛选与诊断包导出',
                    style: TextStyle(
                        fontSize: 11.5, color: Colors.grey.shade500)),
                trailing: const Icon(Icons.chevron_right,
                    color: Color(0xFF9CA3AF)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _sectionTitle(isDark, '账户'),
          _card(
            isDark,
            children: [
              ListTile(
                onTap: _confirmLogout,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.logout_rounded, color: Color(0xFFE24B4A)),
                title: Text('退出账户', style: TextStyle(fontSize: 14, color: titleColor)),
                trailing: const Icon(Icons.chevron_right, color: Color(0xFF9CA3AF)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '上课提醒请到：课表页右上角 · 铃铛按钮',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade500),
          ),
        ],
      ),
    );
  }

  /// 明暗模式选项。勾选位固定 24px 宽，避免标题左右跳动。
  Widget _modeOption(Color titleColor, String label, ThemeMode mode) {
    final selected = _mode == mode;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: () => _pickMode(mode),
      title: Text(
        label,
        style: TextStyle(
          fontSize: 14,
          color: titleColor,
          fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
      trailing: SizedBox(
        width: 24,
        child: selected
            ? Icon(Icons.check_rounded, color: AppTheme.primaryColor, size: 20)
            : null,
      ),
    );
  }

  /// 「主题色」入口：右侧色点预览（v2.5.1：去掉「实验性」标签，与在线版一致）。
  Widget _primaryEntry(bool isDark, Color titleColor) {
    return ValueListenableBuilder<Color>(
      valueListenable: widget.primaryColor,
      builder: (ctx, current, __) => ListTile(
        contentPadding: EdgeInsets.zero,
        onTap: () => _pickPrimaryColor(current),
        title: Text('主题色', style: TextStyle(fontSize: 14, color: titleColor)),
        trailing: SizedBox(
          width: 24,
          child: Center(
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: current,
                shape: BoxShape.circle,
                border: Border.all(
                    color: isDark ? Colors.grey.shade700 : context.borderColor),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickPrimaryColor(Color current) async {
    final picked = await showModalBottomSheet<Color>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        return Container(
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF1E1E1E) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.radiusLg)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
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
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('主题色',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: context.textPrimary)),
              const SizedBox(height: 4),
              Text('影响按钮、选中态与强调色；个别页面适配中，若发现异常请反馈',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
              const SizedBox(height: 18),
              // 固定列宽（每行 4 个），避免 Wrap 因数量/宽度不同导致对齐不齐
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: AppTheme.primaryPresets.take(4).map((e) {
                  return _swatch(ctx, e.$1, e.$2, current);
                }).toList(),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: AppTheme.primaryPresets.skip(4).map((e) {
                  return _swatch(ctx, e.$1, e.$2, current);
                }).toList(),
              ),
            ],
          ),
        );
      },
    );
    if (picked != null) await widget.onPrimaryChanged(picked);
  }

  /// 单个色点。选中时**外圈加环 + 内嵌对勾**，不改变色块尺寸
  /// （避免选中/未选中尺寸不同造成的错位感）。
  Widget _swatch(BuildContext ctx, String label, Color color, Color current) {
    final dark = Theme.of(ctx).brightness == Brightness.dark;
    final selected = color.value == current.value;
    return GestureDetector(
      onTap: () => Navigator.of(ctx).pop(color),
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 62,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? color : Colors.transparent,
                  width: 0, // 尺寸稳定：选中效果用外环而非改尺寸
                ),
              ),
              child: Center(
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: selected
                        ? Border.all(
                            color: context.textPrimary,
                            width: 2)
                        : null,
                  ),
                  child: selected
                      ? const Icon(Icons.check_rounded, color: Colors.white, size: 20)
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: dark ? Colors.grey.shade400 : Colors.grey.shade600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 桌面设置开关（托盘 / 自启）。
  Widget _desktopSwitch({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool enabled = true,
  }) {
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(
        title,
        style: TextStyle(fontSize: 14, color: context.textPrimary),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.35,
          color: Colors.grey.shade500,
        ),
      ),
      value: value,
      onChanged: enabled && !_desktopBusy
          ? (next) => onChanged(next)
          : null,
    );
  }

  Widget _sectionTitle(bool isDark, String text) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.grey.shade500 : Colors.grey.shade500,
          ),
        ),
      );

  Widget _card(bool isDark, {required List<Widget> children}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          boxShadow: AppTheme.cardShadow,
        ),
        child: Column(children: children),
      );
}
