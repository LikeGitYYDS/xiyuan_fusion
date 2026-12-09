import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'pages/splash_page.dart';
import 'services/app_log.dart';
import 'services/background_reschedule.dart';
import 'services/campus_network/campus_network_quality.dart';
import 'services/campus_network/campus_schedule.dart';
import 'services/course_reminder_service.dart';
import 'services/desktop_shell_service.dart';
import 'services/info_widget_sync.dart';
import 'services/notification_service.dart';
import 'services/ocs/ocs_space_store.dart';
import 'services/storage_service.dart';
import 'services/seed_data.dart';
import 'services/widget_sync_service.dart';
import 'theme/app_theme.dart';

/// 全局路由观察者，用于页面恢复时刷新数据
final RouteObserver<ModalRoute> routeObserver = RouteObserver<ModalRoute>();

/// Android also starts this entry point without an Activity after an update or reboot.
@pragma('vm:entry-point')
Future<void> notificationRescheduleEntrypoint() => rescheduleInBackground();

/// 桌面平台（Windows / macOS / Linux）：没有屏幕方向与系统状态栏概念。
bool get _isDesktopPlatform {
  if (kIsWeb) return false;
  return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
}

void main() async {
  // 下面几处 `[boot]` debugPrint 是启动阶段诊断：Android 首次运行要在
  // `SeedData.ensureApplied()` 里写内置快照，实测模拟器上要 3~9 秒，而它发生在
  // `runApp()` 之前 —— 这段时间屏幕完全不动，看起来就像卡死。排查「启动白屏」
  // 时看这几行就知道卡在哪一步，不用再回来改代码。
  WidgetsFlutterBinding.ensureInitialized();
  // 阶段 3：日志与诊断。安装全局异常捕获并写入内存环形缓冲 + 本地日志文件。
  await AppLog.init();
  if (kDebugMode) debugPrint('[boot] applog ok');
  // v1.4.0 全局错误上报：必须在 runApp 之前安装，才能捕获启动期异常。
  await NotificationService.init();
  if (kDebugMode) debugPrint('[boot] notification ok');
  // 开源版：首次启动把**内置的爬取快照**写进本地缓存 → 消息页首次打开秒出内容。
  // 只在首次运行写一次，之后照常走「缓存 + 刷新」流程。
  await SeedData.ensureApplied();
  if (kDebugMode) debugPrint('[boot] seed ok');
  // v2.2.13 桌面小组件：启动时同步一次「今日课程」到桌面
  WidgetSyncService.syncTodayCourses();
  unawaited(InfoWidgetSync.refreshFromCache());
  // v2.2.14 外部打开 App（冷启动）使用次数 +1（静默，失败不影响）
  // v2.2.21 上课提醒：启动时重排未来 7 天课程提醒（后台执行，不阻塞启动）
  CourseReminderService.rescheduleAll();
  // 阶段 3：校园网定时任务（定时登录/注销）。规则异步读取，读完后开始轮询。
  CampusScheduleService.load().then((_) => CampusScheduleService.start());
  // 阶段 3：网络质量周期采样（仅在设置里开启后才会真正启动定时器）。
  CampusNetworkQualityService.load().then((settings) {
    if (settings.enabled) CampusNetworkQualityService.start();
  });
  // 阶段 3：Windows 托盘动作回调（托盘菜单「快捷登录校园网」）。
  DesktopShellService.init();
  // 桌面端没有屏幕方向与状态栏：跳过移动端专属的系统 UI 设置，
  // 避免向不存在的平台能力发消息（无害但无意义）。
  if (!_isDesktopPlatform) {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    _setSystemUI(AppTheme.modeNotifier.value);
    AppTheme.modeNotifier
        .addListener(() => _setSystemUI(AppTheme.modeNotifier.value));
  }
  if (kDebugMode) debugPrint('[boot] pre-runApp');
  runApp(const ProviderScope(child: XiYuanToolboxApp()));
  // 上次退出账号时 OCS 目录可能还被 msedge/Chrome 占用，启动后补清一次。
  // 不阻塞首屏，失败会留待下次启动继续重试。
  if (!kIsWeb && Platform.isWindows) {
    unawaited(OcsStorageWipe.resumePending());
  }
  if (kDebugMode) debugPrint('[boot] runApp done');
}

void _setSystemUI(ThemeMode mode) {
  // 主题只有「浅色 / 深色」两种（「跟随系统」已取消）
  final isDark = mode == ThemeMode.dark;
  SystemChrome.setSystemUIOverlayStyle(
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      // 状态栏图标亮度跟随主题：深色模式用浅色图标，浅色模式用深色图标。
      // 原实现恒为 Brightness.light，导致浅色页面（如服务页 F5F6F8）图标看不清
      // （代码审查报告前端第 8 项）。
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: isDark ? const Color(0xFF121212) : Colors.white,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    ),
  );
}

class XiYuanToolboxApp extends StatefulWidget {
  const XiYuanToolboxApp({super.key});

  @override
  State<XiYuanToolboxApp> createState() => _XiYuanToolboxAppState();
}

class _XiYuanToolboxAppState extends State<XiYuanToolboxApp>
    with WidgetsBindingObserver {
  ThemeMode _mode = ThemeMode.light;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadMode();
    AppTheme.modeNotifier.addListener(() {
      if (mounted) setState(() => _mode = AppTheme.modeNotifier.value);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // v2.2.13：从后台回到前台时刷新桌面小组件（跨天/课程变更场景）
    if (state == AppLifecycleState.resumed) {
      WidgetSyncService.syncTodayCourses();
      // v1.4.0：回到前台时补报离线期间积压的错误
    }
  }

  Future<void> _loadMode() async {
    final config = await StorageService.loadUserConfig();
    AppTheme.setMode(config.themeMode);
    // v1.8.0：恢复自定义主题色（0 = 未设置，保持默认墨黑）
    if (config.primaryColor != 0) {
      AppTheme.setPrimary(Color(config.primaryColor));
    }
    if (mounted) setState(() => _mode = config.themeMode);
  }

  @override
  Widget build(BuildContext context) {
    // 主题色可在设置页改动，用 ValueListenableBuilder 驱动 MaterialApp 重建，
    // 使全局（按钮 / 选中态 / 强调色）立即跟随。
    return ValueListenableBuilder<Color>(
      valueListenable: AppTheme.primaryNotifier,
      builder: (context, _, __) => MaterialApp(
        title: '掌上锡院',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: _mode,
        navigatorObservers: [routeObserver],
        home: const SplashPage(),
      ),
    );
  }
}
