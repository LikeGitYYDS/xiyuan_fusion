import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// 桌面宽屏形态下的左侧固定导航栏（Windows / macOS / Linux）。
///
/// 与移动端底部导航（lib/app.dart 的 _NavButton）共用同一套 [currentIndex] /
/// [onTap] 语义与同一组页面，只是形态从「底部横排」变成「左侧竖排」，
/// 因此切换 Tab 的懒加载 / 保活逻辑（_visited + IndexedStack）完全不变。
class DesktopSidebar extends StatelessWidget {
  const DesktopSidebar({
    super.key,
    required this.currentIndex,
    required this.controllers,
    required this.onTap,
  });

  final int currentIndex;

  /// 与移动端一致的每个 Tab 一个动画控制器（切换时播放图标放大回弹）。
  final List<AnimationController> controllers;

  final ValueChanged<int> onTap;

  static const List<(String, IconData, IconData)> _items = [
    ('首页', Icons.home_outlined, Icons.home_rounded),
    ('消息', Icons.inbox_outlined, Icons.inbox_rounded),
    ('课表', Icons.calendar_today_rounded, Icons.calendar_month_rounded),
    ('服务', Icons.apps_rounded, Icons.apps_rounded),
    ('我的', Icons.person_outline_rounded, Icons.person_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // 桌面侧栏用比页面底色略深一档的中性色，形成「侧栏 / 内容」两栏层次。
    final background = isDark ? const Color(0xFF18181A) : const Color(0xFFF5F5F7);
    final selectedBackground = AppTheme.primaryColor
        .withOpacity(isDark ? 0.20 : 0.10);
    final idleColor =
        isDark ? Colors.grey.shade500 : const Color(0xFF6B7280);

    return Container(
      width: 216,
      color: background,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部品牌区
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: AppTheme.primaryColor,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.school_rounded,
                        color: Colors.white, size: 21),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '掌上锡院',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: isDark ? Colors.white : const Color(0xFF111827),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '无锡学院',
                        style: TextStyle(fontSize: 11, color: idleColor),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            // 导航项
            for (var i = 0; i < _items.length; i++)
              _SidebarItem(
                key: ValueKey('nav-$i'),
                label: _items[i].$1,
                icon: _items[i].$2,
                activeIcon: _items[i].$3,
                selected: i == currentIndex,
                controller: controllers[i],
                selectedBackground: selectedBackground,
                idleColor: idleColor,
                onTap: () => onTap(i),
              ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
              child: Text(
                '校园生活 · 校园网',
                style: TextStyle(fontSize: 11, color: idleColor.withOpacity(0.8)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.selected,
    required this.controller,
    required this.selectedBackground,
    required this.idleColor,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final bool selected;
  final AnimationController controller;
  final Color selectedBackground;
  final Color idleColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppTheme.primaryColor : idleColor;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Material(
        color: selected ? selectedBackground : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                AnimatedBuilder(
                  animation: controller,
                  builder: (context, _) => Transform.scale(
                    scale: 1.0 + controller.value * 0.10,
                    child: Icon(selected ? activeIcon : icon,
                        size: 20, color: color),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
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
