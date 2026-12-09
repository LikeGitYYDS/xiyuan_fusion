import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'pages/home_page.dart';
import 'pages/mobile_layout_settings_page.dart';
import 'pages/notification_page.dart';
import 'pages/toolbox_page.dart';
import 'pages/user_page.dart';
import 'pages/course_table_home_page.dart';
import 'services/storage_service.dart';
import 'services/mobile_ui_prefs.dart';
import 'services/tool_navigator.dart';
import 'theme/app_theme.dart';
import 'widgets/desktop_sidebar.dart';

class MainApp extends StatefulWidget {
  const MainApp({super.key});

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> with TickerProviderStateMixin {
  int _currentIndex = 0;
  final _homeKey = GlobalKey<HomePageState>();
  late final List<Widget> _pages;
  late final List<AnimationController> _controllers;
  StreamSubscription<Uri?>? _widgetClicks;
  bool _initialDialogsFinished = false;
  bool _androidWelcomeComplete = false;
  Uri? _pendingWidget;
  final _mobilePrefs = MobileUiPrefs.instance;

  /// 已经访问过的 Tab（懒加载）：未访问的页保持空占位，避免启动瞬间把所有页
  /// 一起初始化（各自的网络请求 / 弹窗会挤在同一时刻）。
  /// 访问过一次后永久保活，切 Tab 不再销毁重建 State。
  final Set<int> _visited = {0};

  @override
  void initState() {
    super.initState();
    _pages = [
      HomePage(key: _homeKey),
      const NotificationPage(),
      const CourseTableHomePage(), // 底部中间：课表（主页样式）
      const ToolboxPage(),
      UserPage(onLoggedOut: _discardAccountPages),
    ];
    _controllers = List.generate(
      _pages.length,
      (index) => AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 300),
      ),
    );
    _controllers[_currentIndex].value = 1.0;
    if (!kIsWeb && Platform.isAndroid) {
      _mobilePrefs.addListener(_applyMobilePrefs);
      unawaited(_mobilePrefs.ensureLoaded());
      _widgetClicks = HomeWidget.widgetClicked.listen(_openFromWidget,
        onError: (Object _) {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _showDisclaimerIfNeeded();
      if (!mounted || kIsWeb || !Platform.isAndroid) return;
      final accepted = await StorageService.loadDisclaimerDismissed();
      if (!mounted || !accepted) return;
      setState(() => _androidWelcomeComplete = true);
      Uri? launch;
      try {
        launch = await HomeWidget.initiallyLaunchedFromHomeWidget();
      } catch (_) {
        // Opening through the app launcher still works if the widget plugin is unavailable.
      }
      if (!mounted) return;
      _initialDialogsFinished = true;
      final request = _pendingWidget ?? launch;
      _pendingWidget = null;
      _openFromWidget(request);
    });
  }

  List<int> get _navigationOrder => !kIsWeb && Platform.isAndroid
      ? _mobilePrefs.navigation.where((index) => !_mobilePrefs.minimal || index != 1).toList()
      : const [0, 1, 2, 3, 4];

  void _applyMobilePrefs() {
    if (!mounted) return;
    if (!_navigationOrder.contains(_currentIndex)) _onTap(0);
    setState(() {});
  }

  void _openFromWidget(Uri? uri) {
    if (!mounted || uri?.scheme != 'xiyuan-widget') return;
    if (!_initialDialogsFinished) {
      _pendingWidget = uri;
      return;
    }
    final destination = uri!.host;
    if (!const {'schedule', 'exam', 'card', 'countdown'}.contains(destination)) {
      return;
    }
    Navigator.of(context).popUntil((route) => route.isFirst);
    switch (destination) {
      case 'schedule':
        _onTap(2);
      case 'exam':
        _onTap(3);
        unawaited(ToolNavigator.open(context, 'exam_query'));
      case 'countdown':
        unawaited(ToolNavigator.open(context, 'countdown'));
      case 'card':
        _onTap(3);
        unawaited(ToolNavigator.open(context, 'campus_wallet'));
    }
  }

  Future<void> _showDisclaimerIfNeeded() async {
    final dismissed = await StorageService.loadDisclaimerDismissed();
    if (!mounted || dismissed) return;
    if (!kIsWeb && Platform.isAndroid) {
      await _showAndroidWelcome();
      return;
    }
    await _showDisclaimer();
  }

  Future<void> _showAndroidWelcome() async {
    var accepted = false;
    await showDialog<void>(context: context, barrierDismissible: false, builder: (dialog) =>
      PopScope(canPop: false, child: StatefulBuilder(builder: (dialog, update) => AlertDialog(
        title: const Text('快速开始'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('可在服务页打开校园网、教务查询和校园地图。课表与待办可以在本机查看。'),
          TextButton(onPressed: () => showMobileLegal(dialog, '隐私说明', 'privacy_policy.md'), child: const Text('阅读隐私说明')),
          TextButton(onPressed: () => showMobileLegal(dialog, '使用说明', 'user_agreement.md'), child: const Text('阅读使用说明')),
          CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('我已阅读并同意'),
            value: accepted, onChanged: (value) => update(() => accepted = value ?? false)),
        ])),
        actions: [TextButton(onPressed: SystemNavigator.pop, child: const Text('退出')),
          FilledButton(onPressed: !accepted ? null : () async {
          await StorageService.saveDisclaimerDismissed(true);
          if (dialog.mounted) Navigator.pop(dialog);
        }, child: const Text('进入掌上锡院'))],
      ))),
    );
  }

  Future<void> _showDisclaimer() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Text('免责声明', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: const SingleChildScrollView(
          child: Text(
            '1. 本工具由个人开发者与 AI 辅助设计，并非无锡学院官方产品，与学校无隶属或合作关系。\n\n'
            '2. 通过非官方客户端访问教务系统可能违反学校相关规定；若学校禁止第三方工具，请立即停止使用。\n\n'
            '3. 本app数据已进行加密，因使用本工具导致的任何账号、数据风险及后果，由使用者自行承担，开发者不承担责任。',
            style: TextStyle(fontSize: 12.5, height: 1.6),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await StorageService.saveDisclaimerDismissed(true);
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('不再提醒', style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('我已知晓并继续使用', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _mobilePrefs.removeListener(_applyMobilePrefs);
    unawaited(_widgetClicks?.cancel());
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _onTap(int index) {
    if (index == _currentIndex) return;
    if (!kIsWeb && Platform.isAndroid && _mobilePrefs.haptics) {
      unawaited(HapticFeedback.selectionClick());
    }
    _controllers[_currentIndex].reverse();
    setState(() {
      _currentIndex = index;
      _visited.add(index);
    });
    _controllers[_currentIndex].forward();
  }

  void _discardAccountPages() {
    setState(() {
      _visited
        ..clear()
        ..add(_currentIndex);
    });
  }

  /// 桌面宽屏形态：Windows / macOS / Linux 且窗口宽度足够时，用「左侧固定
  /// 侧栏 + 右侧内容区」双栏布局；手机与窄窗口保持原底部导航。
  bool _useDesktopShell(BuildContext context) {
    if (kIsWeb) return false;
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    return isDesktop && MediaQuery.sizeOf(context).width >= 900;
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb && Platform.isAndroid && !_androidWelcomeComplete) {
      return const Scaffold();
    }
    // v2.4.0：改用 IndexedStack 保活各 Tab —— 此前 AnimatedSwitcher 会在切换时
    // 销毁旧页 State，导致切回首页/消息页时全部重建（重复请求、滚动位置丢失、
    // 列表闪一下）。IndexedStack 保留每个页面的 State，仅切换可见性。
    // 注意：切页不加任何位移 / 缩放 / 淡入过渡，直接硬切 —— 整页位移会让人
    // 产生「页面在滑动漂移」的错觉，v2.4.0 已移除该过渡。
    final content = IndexedStack(
      index: _currentIndex,
      // 未访问过的 Tab 用空占位（懒加载），访问过的一直保活（不重建 State）。
      children: List<Widget>.generate(
        _pages.length,
        (i) => _visited.contains(i) ? _pages[i] : const SizedBox.shrink(),
      ),
    );

    if (_useDesktopShell(context)) {
      return Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DesktopSidebar(
              currentIndex: _currentIndex,
              controllers: _controllers,
              onTap: _onTap,
            ),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: Theme.of(context)
                  .dividerColor
                  .withOpacity(0.35),
            ),
            Expanded(child: content),
          ],
        ),
      );
    }

    return Scaffold(
      body: content,
      bottomNavigationBar: Container(
        // 窄屏（手机）形态的导航条。DesktopSidebar 有类型可定位，这里是一排
        // 自定义 _NavButton，测试没法按类型找，所以给个稳定的 Key。
        key: const ValueKey('bottomNav'),
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF1E1E1E) : Colors.white,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 20,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          child: SizedBox(
            height: 72,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [for (final index in _navigationOrder) _mobileNavButton(index)],
            ),
          ),
        ),
      ),
    );
  }

  Widget _mobileNavButton(int index) {
    if (index == 2) {
      return _CenterCourseButton(key: const ValueKey('nav-2'),
        isSelected: _currentIndex == 2, onTap: () => _onTap(2));
    }
    const icons = [Icons.home_rounded, Icons.inbox_outlined, Icons.calendar_today,
      Icons.apps_rounded, Icons.person_outline_rounded];
    return _NavButton(key: ValueKey('nav-$index'), index: index, currentIndex: _currentIndex,
      icon: icons[index], activeIcon: index == 4 ? Icons.person_rounded : icons[index],
      label: MobileUiPrefs.navigationLabels[index], controller: _controllers[index], onTap: _onTap);
  }
}

class _NavButton extends StatelessWidget {
  final int index;
  final int currentIndex;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final AnimationController controller;
  final ValueChanged<int> onTap;

  const _NavButton({
    super.key,
    required this.index,
    required this.currentIndex,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.controller,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isSelected = index == currentIndex;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final scale = 1.0 + (controller.value * 0.12);
        return GestureDetector(
          onTap: () => onTap(index),
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            width: 70,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Transform.scale(
                  scale: scale,
                  child: Icon(
                    isSelected ? activeIcon : icon,
                    color: isSelected
                        ? AppTheme.primaryColor
                        : (isDark ? Colors.grey.shade600 : const Color(0xFF9CA3AF)),
                    size: 24,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    color: isSelected
                        ? AppTheme.primaryColor
                        : (isDark ? Colors.grey.shade600 : const Color(0xFF9CA3AF)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CenterCourseButton extends StatelessWidget {
  final bool isSelected;
  final VoidCallback onTap;
  const _CenterCourseButton(
      {super.key, required this.isSelected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 52,
            height: 52,
            margin: const EdgeInsets.only(bottom: 2),
            decoration: BoxDecoration(
              border: Border.all(color: context.borderColor),
              color: isSelected ? AppTheme.primaryColor : const Color(0xFF374151),
              borderRadius: BorderRadius.circular(52),
              // v2.4.2：去掉原来 16px 模糊 + 40% 主题色的投影（用户反馈
              // 「课表图标周围一圈光晕」）。52×52 的圆钮配这么大的 blur，
              // 在浅色底上会糊出一圈明显光斑，与其余导航项（纯图标）风格不一。
              // 保留一层极淡、极小的阴影维持轻微浮起感即可。
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.08),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Icon(
              isSelected ? Icons.calendar_month_rounded : Icons.calendar_today_rounded,
              color: Colors.white,
              size: 28,
            ),
          ),
          Text(
            '课表',
            style: TextStyle(
              fontSize: 11,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
              color: isSelected
                  ? AppTheme.primaryColor
                  : (Theme.of(context).brightness == Brightness.dark ? Colors.grey.shade600 : const Color(0xFF9CA3AF)),
            ),
          ),
        ],
      ),
    );
  }
}
