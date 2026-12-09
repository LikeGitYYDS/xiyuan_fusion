import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest_all.dart' as tz_data;

/// 纯通知服务：只负责初始化、权限、调度、取消。
///
/// 边界约束：
/// - **不感知业务数据**（不读数据库、不认识 Todo 列表），业务编排交给 Repository；
/// - **不直接操作 UI**：用户点击通知后，仅把携带的 Todo id 写入 [pendingTodoId]，
///   由页面监听后自行导航定位，服务层与 UI 解耦。
class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;

  /// v2.1.0 曾按用户要求从 Manifest 移除权限并静默禁用；
  /// v2.2.21 恢复权限（POST_NOTIFICATIONS 回归 Manifest），本地提醒重新可用。
  /// 初始化失败时安全降级：所有 schedule/cancel 静默无操作，绝不影响 App 主体。
  static bool _available = true;

  /// 被点击的通知携带的 Todo id（payload）。页面监听此值以定位对应待办。
  /// 消费后应置回 null，避免重复触发。
  static final ValueNotifier<String?> pendingTodoId = ValueNotifier<String?>(null);

  static Future<void> init() async {
    if (_initialized) return;
    try {
      tz_data.initializeTimeZones();

      const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      // Windows 桌面：flutter_local_notifications 在 Windows 上初始化时必须提供
      // WindowsInitializationSettings，缺了会抛 ArgumentError → 被外层 catch 吞掉，
      // 整个通知服务降级为「不可用」，桌面端课表/待办提醒会静默失效。
      // appUserModelId 与 guid 固定不变（通知中心据此识别应用与激活回调）。
      const windowsSettings = WindowsInitializationSettings(
        appName: '掌上锡院',
        appUserModelId: 'WuxiUniversity.XiYuanPocket.Desktop',
        guid: 'a1b2c3d4-e5f6-4a1b-8c2d-3e4f5a6b7c8d',
      );
      final initSettings = InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
        windows: Platform.isWindows ? windowsSettings : null,
      );

      await _plugin.initialize(
        initSettings,
        onDidReceiveNotificationResponse: _onTap,
        onDidReceiveBackgroundNotificationResponse: _onTapBackground,
      );

      // 冷启动：若 App 是被点击通知拉起的，取出 payload 供页面定位。
      try {
        final launch = await _plugin.getNotificationAppLaunchDetails();
        if (launch?.didNotificationLaunchApp == true) {
          final payload = launch?.notificationResponse?.payload;
          if (payload != null && payload.isNotEmpty) {
            pendingTodoId.value = payload;
          }
        }
      } catch (_) {
        // 获取启动详情失败不影响初始化
      }
    } catch (e) {
      // 权限移除/初始化失败：标记不可用，后续操作全部静默
      debugPrint('通知初始化失败，本地提醒已禁用: $e');
      _available = false;
    }
    _initialized = true;
  }

  /// 前台/后台运行时点击通知的回调。
  static void _onTap(NotificationResponse response) {
    final payload = response.payload;
    if (payload != null && payload.isNotEmpty) {
      pendingTodoId.value = payload;
    }
  }

  /// 后台（进程被系统回收后）点击通知的顶层回调。
  @pragma('vm:entry-point')
  static void _onTapBackground(NotificationResponse response) {
    // 后台隔离区无法直接导航，此处仅占位；冷启动时由 init() 的
    // getNotificationAppLaunchDetails 再次读取 payload 完成定位。
  }

  /// 申请通知（Android 13+）+ 精确闹钟（Android 12+）权限。
  /// v2.2.21：权限已回归 Manifest，此处正常弹系统授权；异常仍安全降级返回 false。
  static Future<bool> requestPermission() async {
    if (!_available) return false;
    if (Platform.isAndroid) {
      try {
        final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final granted =
            await androidPlugin?.requestNotificationsPermission() ?? false;
        try {
          await androidPlugin?.requestExactAlarmsPermission();
        } catch (_) {
          // 部分系统无此权限概念，忽略。
        }
        return granted;
      } catch (e) {
        debugPrint('通知权限申请失败（权限已移除，安全降级）: $e');
        return false;
      }
    }
    return true;
  }

  /// 系统通知总开关是否已开启（Android 13+ 即 POST_NOTIFICATIONS 运行时权限）。
  /// 覆盖安装不会自动授予该权限——这是「提醒全都不响」的头号原因。
  static Future<bool> notificationsEnabled() async {
    await init();
    if (!_available) return false;
    if (!Platform.isAndroid) return true;
    try {
      final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      return await androidPlugin?.areNotificationsEnabled() ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 申请「闹钟和提醒」特殊权限（Android 12+ 出现；Android 14+ 默认关闭，
  /// 未授予时精确闹钟降级为非精确——有约 15 分钟最小窗口，短延时闹钟会"看起来没触发"）。
  /// 首次调用会跳转系统设置页，用户需打开「闹钟和提醒」开关。返回当前是否可用。
  static Future<bool> ensureExactAlarmPermission() async {
    await init();
    if (!_available) return false;
    if (!Platform.isAndroid) return true;
    try {
      final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final granted = await androidPlugin?.requestExactAlarmsPermission();
      return granted ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 系统队列中待触发的定时提醒条数（自检用：0=没排上，>0=已排上等系统触发）。
  static Future<int> pendingCount() async {
    await init();
    if (!_available) return 0;
    try {
      final list = await _plugin.pendingNotificationRequests();
      return list.length;
    } catch (_) {
      return -1;
    }
  }

  /// 「闹钟和提醒」精确闹钟权限是否已授予（纯查询，不会跳转系统页）。
  static Future<bool> exactAlarmsEnabled() async {
    if (!Platform.isAndroid) return true;
    try {
      final status = await Permission.scheduleExactAlarm.status;
      return status.isGranted;
    } catch (_) {
      return true;
    }
  }

  /// 震动模式：0ms 起 → 震500 → 停250 → 震500 → 停250 → 震500。
  static final Int64List _vibrationPattern =
      Int64List.fromList([0, 500, 250, 500, 250, 500]);

  // ------------------------- 待办优先级 → 通知渠道 -------------------------
  //
  // 🔴 为什么必须分渠道：Android 8.0+ 的**振动模式由「通知渠道」决定**，
  //    单条通知上的 vibrationPattern 只在渠道首次创建时生效，之后改不动。
  //    想要「普通轻震 / 重要双震 / 紧急长震」，只能给每档一个独立渠道 id。
  //    渠道建好后就锁死，所以**要改振动必须换新 id**（v1 → v2 …）。

  static const String channelTodoNormal = 'todo_reminder_normal_v1';
  static const String channelTodoImportant = 'todo_reminder_important_v1';
  static const String channelTodoUrgent = 'todo_reminder_urgent_v1';

  static final Int64List _vibrationNormal = Int64List.fromList([0, 120]);
  static final Int64List _vibrationImportant =
      Int64List.fromList([0, 220, 140, 220]);
  static final Int64List _vibrationUrgent =
      Int64List.fromList([0, 400, 120, 400, 120, 400]);

  /// 优先级（0 普通 / 1 重要 / 2 紧急）→ 振动模式。
  static Int64List vibrationForPriority(int priority) {
    if (priority >= 2) return _vibrationUrgent;
    if (priority == 1) return _vibrationImportant;
    return _vibrationNormal;
  }

  /// 优先级 → 渠道 id / 名称 / 描述。上课提醒不走这里（它有自己的渠道）。
  static ({String id, String name, String desc}) _channelForPriority(int p) {
    if (p >= 2) {
      return (
        id: channelTodoUrgent,
        name: '待办提醒 · 紧急',
        desc: '紧急优先级待办（强烈震动）'
      );
    }
    if (p == 1) {
      return (
        id: channelTodoImportant,
        name: '待办提醒 · 重要',
        desc: '重要优先级待办（双次震动）'
      );
    }
    return (
      id: channelTodoNormal,
      name: '待办提醒 · 普通',
      desc: '普通优先级待办（轻微震动）'
    );
  }

  /// 通知渠道详情（重要级 max、响铃、震动、锁屏可见、默认铃声）。
  /// 渠道创建后设置不可改，如需调整音频用途/震动须升新渠道 id。
  /// [bigText] 非空时用大文本样式（锁屏/展开显示完整信息）。
  /// [whenMs]+[usesChronometer]：系统原生计时器（v2.3.3 倒计时效果的基础，
  /// 由系统渲染，零耗电）；[chronometerCountDown]=true 时倒着数（API 24+，低版本自动退化）。
  /// [timeoutAfterMs]：通知发布该时长后由系统自动撤下（如上课瞬间自动消失）。
  static AndroidNotificationDetails _androidDetailsFor({
    required String channelId,
    required String channelName,
    required String channelDescription,
    String? bigText,
    int? whenMs,
    bool usesChronometer = false,
    bool chronometerCountDown = false,
    int? timeoutAfterMs,
    bool ongoing = false,
    Int64List? vibration,
  }) =>
      AndroidNotificationDetails(
        channelId,
        channelName,
        channelDescription: channelDescription,
        importance: Importance.max,
        priority: Priority.max,
        playSound: true, // 使用系统默认通知铃声
        enableVibration: true,
        vibrationPattern: vibration ?? _vibrationPattern,
        enableLights: true,
        ledColor: const Color(0xFF6C5CE7),
        ledOnMs: 1000,
        ledOffMs: 500,
        visibility: NotificationVisibility.public,
        fullScreenIntent: true,
        category: AndroidNotificationCategory.reminder,
        // v2.3.4 UI 精修：品牌紫 accent（部分 ROM 会给标题/按钮着色）
        color: const Color(0xFF6C5CE7),
        when: whenMs,
        usesChronometer: usesChronometer,
        chronometerCountDown: chronometerCountDown,
        timeoutAfter: timeoutAfterMs,
        ongoing: ongoing,
        // 走「通知/铃声音量」而非「闹钟音量」，避免用户没调闹钟音量时听不到。
        audioAttributesUsage: AudioAttributesUsage.notification,
        styleInformation: bigText == null
            ? null
            : BigTextStyleInformation(
                bigText,
                summaryText: '掌上锡院',
              ),
      );

  /// 统一构造：按 [course] 选渠道，可选 [bigText] 大文本样式（v2.3.0）；
  /// [countdownTarget] 非空时启用系统原生倒计时（v2.3.3）：通知由系统渲染
  /// 实时倒数到该时刻，[scheduledTime]（发布时刻）过后 timeoutAfter 自动撤下。
  static AndroidNotificationDetails _detailsFor({
    required bool course,
    String? bigText,
    DateTime? countdownTarget,
    DateTime? postedAt,
    bool ongoing = false,
    int? autoDismissSeconds,
    int priority = 0,
  }) {
    // 上课提醒走自己的渠道；待办按优先级分三档（振动强度不同）。
    final ch = course
        ? (
            id: 'course_reminder_channel_v1',
            name: '上课提醒',
            desc: '课前提醒：即将开始的课程（响铃 + 震动 + 锁屏显示）'
          )
        : _channelForPriority(priority);
    return _androidDetailsFor(
      channelId: ch.id,
      channelName: ch.name,
      channelDescription: ch.desc,
      bigText: bigText,
      whenMs: countdownTarget?.millisecondsSinceEpoch,
      usesChronometer: countdownTarget != null,
      chronometerCountDown: countdownTarget != null,
      timeoutAfterMs: (countdownTarget != null && postedAt != null)
          ? countdownTarget.difference(postedAt).inMilliseconds
          : (autoDismissSeconds == null ? null : autoDismissSeconds * 1000),
      ongoing: ongoing,
      // 只有待办按优先级变形；上课提醒保持原来的长震动。
      vibration: course ? null : vibrationForPriority(priority),
    );
  }

  static const DarwinNotificationDetails _iosDetails =
      DarwinNotificationDetails(
    presentAlert: true,
    presentBadge: true,
    presentSound: true,
    interruptionLevel: InterruptionLevel.timeSensitive,
  );

  /// 调度一条定时提醒。所有平台异常均被 try/catch 吞掉并记录，绝不导致崩溃。
  /// - 优先 [AndroidScheduleMode.exactAllowWhileIdle]；
  /// - 精确闹钟权限缺失时先试 [AndroidScheduleMode.alarmClock]（不需要该权限，
  ///   Doze/待机也能准时唤醒），再降级 [AndroidScheduleMode.inexactAllowWhileIdle]；
  /// - [course]=true 走「上课提醒」独立渠道（v2.2.21）；
  /// - [bigText] 非空用大文本样式，锁屏/展开显示完整信息（v2.3.0）；
  /// - [countdownTarget] 非空：通知内嵌系统实时倒计时到该时刻，到点自动消失
  ///   （v2.3.3，ongoing 常驻防误划，仅 Android 生效，iOS 忽略）；
  /// - [autoDismissSeconds] 非空且无 countdownTarget 时：通知展示 N 秒后自动撤下
  ///   （v2.3.7「不悬挂」模式，默认 5 秒，避免长期占用状态栏）；
  /// - [priority] 待办优先级（0/1/2）→ 通知渠道与振动强度；
  /// - [matchDateTimeComponents] 重复规则（每天 / 每周几），交给系统自己推进。
  ///
  /// 返回是否**真的排上**（false = 初始化失败或三级降级全部失败）。
  /// 原来返回 void，插件排程失败时无人知晓 —— 用户看到的是「列表里有提醒
  /// 时间但就是不响」，而我们连一句日志都没有。
  static Future<bool> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledTime,
    String? payload,
    bool course = false,
    String? bigText,
    DateTime? countdownTarget,
    bool ongoing = false,
    int? autoDismissSeconds,
    int priority = 0,
    DateTimeComponents? matchDateTimeComponents,
  }) async {
    await init();
    if (!_available) return false; // 初始化失败时静默返回

    final details = NotificationDetails(
      android: _detailsFor(
        course: course,
        bigText: bigText,
        countdownTarget: Platform.isAndroid ? countdownTarget : null,
        postedAt: Platform.isAndroid ? scheduledTime : null,
        ongoing: ongoing,
        autoDismissSeconds: autoDismissSeconds,
        priority: priority,
      ),
      iOS: _iosDetails,
      windows: Platform.isWindows ? const WindowsNotificationDetails() : null,
    );

    // 🔴 不能用 `tz.UTC` 建 TZDateTime。
    //    单次排程看不出问题（UTC 墙钟 + UTC zone = 正确 epoch），但**重复规则
    //    由插件 Java 侧按 `ZoneId.of(details.timeZoneName)` 推进** —— 也就是
    //    UTC 的墙钟和星期。本地 08:00 会变成 UTC 08:00（本地 16:00），跨 UTC
    //    日界的（本地周一 07:00 = UTC 周日 23:00）还会落到**周日**。
    //    改为「按设备当前偏移构造固定时区」，墙钟就是用户手机的本地墙钟。
    final when = _localWallClock(scheduledTime);

    Future<void> doSchedule(AndroidScheduleMode mode) =>
        _plugin.zonedSchedule(
          id,
          title,
          body,
          when,
          details,
          androidScheduleMode: mode,
          payload: payload,
          matchDateTimeComponents: matchDateTimeComponents,
        );

    // 排程降级链：① 精确 → ② 闹钟模式（无权限也能准时） → ③ 非精确。
    // 原来只有 ①→③：没「闹钟和提醒」权限时直接退到 inexact，Doze 下延迟
    // 可达数小时，用户感知就是「提醒不响」。
    try {
      await doSchedule(AndroidScheduleMode.exactAllowWhileIdle);
      return true;
    } on PlatformException catch (e) {
      // v2.2.23 修复：插件 v19 的异常码是 exact_alarms_not_permitted（复数），
      // 旧代码匹配 'exact_alarm_not_permitted'（单数）永不命中 → 降级从未生效。
      // 现在精确排程的任何异常都降级，确保提醒仍能触发。
      debugPrint('精确排程失败(${e.code})，改用闹钟模式: ${e.message}');
      try {
        await doSchedule(AndroidScheduleMode.alarmClock);
        return true;
      } catch (e2) {
        debugPrint('闹钟模式失败($e2)，降级为非精确');
        try {
          await doSchedule(AndroidScheduleMode.inexactAllowWhileIdle);
          return true;
        } catch (e3) {
          debugPrint('通知降级调度失败: $e3');
        }
      }
    } catch (e) {
      debugPrint('通知调度未知异常: $e');
    }
    return false;
  }

  /// 把「本地墙钟时刻」映射成带时区语义的 [tz.TZDateTime]。
  ///
  /// 为什么不用 `flutter_timezone` 取真 IANA 时区：只为拿一个偏移量多引一个
  /// 平台依赖不划算，而 `DateTime.now().timeZoneOffset` 直接就有。代价是不处理
  /// 夏令时切换（中国大陆 1991 年后无夏令时；真要切，用户下次进 App 触发重排
  /// 时会按新偏移重建）。
  static tz.TZDateTime _localWallClock(DateTime local) {
    final offset = local.timeZoneOffset;
    final utcInstant = local.toUtc();
    return tz.TZDateTime.from(utcInstant, _fixedOffsetLocation(offset));
  }

  static final Map<int, tz.Location> _fixedCache = <int, tz.Location>{};

  /// 构造一个「固定偏移、无过渡表」的 [tz.Location]。
  ///
  /// 名字写成 `UTC+08:00` 这种形式（不写城市名，免得误导），过渡表为空，
  /// 于是任何时刻查询都得到同一个偏移 —— 墙钟即本地墙钟。
  static tz.Location _fixedOffsetLocation(Duration offset) {
    final minutes = offset.inMinutes;
    return _fixedCache.putIfAbsent(minutes, () {
      final sign = minutes < 0 ? '-' : '+';
      final abs = minutes.abs();
      final name = 'UTC$sign${abs ~/ 60 >= 10 ? '' : '0'}${abs ~/ 60}:'
          '${(abs % 60).toString().padLeft(2, '0')}';
      return tz.Location(
        name,
        const <int>[], // 无过渡
        const <int>[], // 无过渡索引
        <tz.TimeZone>[
          tz.TimeZone(offset.inMilliseconds, isDst: false, abbreviation: name),
        ],
      );
    });
  }

  static Future<void> cancel(int id) async {
    await init();
    try {
      await _plugin.cancel(id);
    } catch (e) {
      debugPrint('取消通知失败: $e');
    }
  }

  static Future<void> cancelAll() async {
    await init();
    if (_available) await _plugin.cancelAll();
  }
}
