import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'auth_gate.dart';
import 'tool_usage_storage.dart';
import '../pages/tools/grade_query_page.dart';
import '../pages/tools/my_study_page.dart';
import '../pages/tools/exam_query_page.dart';
import '../pages/tools/empty_classroom_page.dart';
import '../pages/tools/handbook_page.dart';
import '../pages/countdown_page.dart';
import '../pages/tools/xyl_calendar_page.dart';
import '../pages/tools/textbook_page.dart';
import '../pages/tools/campus_map_page.dart';
import '../pages/tools/campus_nav_page.dart';
import '../pages/tools/campus_network_page.dart';
import '../pages/tools/campus_wallet_page.dart';
import '../pages/tools/cloud_print_entry.dart';
import '../pages/tools/ocs_desktop_page.dart';
import '../pages/tools/resource_center_page.dart';

/// 全 App 共用的工具跳转逻辑（服务页复用）。
class ToolNavigator {
  /// **需要登录**（本机已存统一认证账号）才能使用的工具。
  ///
  /// 校历与地图不在此列 —— 前者是纯离线数据，后者只有内置图片和随包路网，
  /// 游客也能用。
  static const Set<String> loginRequired = {
    'grade_push',
    'my_study',
    'exam_query',
    'empty_classroom',
    'textbook',
    'campus_wallet',
    'resource_center',
  };

  static Future<void> open(
    BuildContext context,
    String toolId, {
    bool isCloud = false,
    String? query,
  }) async {
    // ① 需要登录的先过闸门：未登录 → 下方弹横条「请登录后才能使用」，**不跳转**
    if (loginRequired.contains(toolId)) {
      final ok = await AuthGate.ensureLoggedIn(context);
      if (!ok) return;
    }
    if (!context.mounted) return;

    if (toolId == 'ocs_study') {
      final mode = await OcsDesktopPage.chooseWindowMode(context);
      if (!context.mounted || mode == null) return;
      ToolUsageStorage.increment(toolId, isCloud: isCloud);
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => OcsDesktopPage(mode: mode)),
      );
      return;
    }

    // ② 记一次使用（只统计真正打开了的）
    ToolUsageStorage.increment(toolId, isCloud: isCloud);

    switch (toolId) {
      case 'grade_push':
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const GradeQueryPage()));
        break;
      case 'my_study':
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const MyStudyPage()));
        break;
      case 'exam_query':
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const ExamQueryPage()));
        break;
      case 'empty_classroom' when Platform.isAndroid:
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const EmptyClassroomPage()));
        break;
      case 'campus_wallet' when defaultTargetPlatform == TargetPlatform.android:
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => CampusWalletPage(showElectricity: query == 'electricity'),
        ));
        break;
      case 'cloud_print' when Platform.isAndroid:
        await CloudPrintEntry.open(context);
        break;
      case 'resource_center' when defaultTargetPlatform == TargetPlatform.android:
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => const ResourceCenterPage(),
        ));
        break;
      case 'student_handbook' when Platform.isAndroid:
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const HandbookPage()));
        break;
      case 'countdown' when Platform.isAndroid:
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const CountdownPage()));
        break;
      case 'xyl_calendar':
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const XylCalendarPage()));
        break;
      // 地图不需要登录（纯内置图片）；教材已在上面过闸门
      case 'textbook':
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const TextbookPage()));
        break;
      case 'campus_map':
        // Android 上有随包矢量路网，直接进步行导航；其他平台（Windows 桌面）
        // 仍是那张内置鸟瞰图。`query` 来自课程详情的「带我去」，原样传进去。
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => Platform.isAndroid
              ? CampusNavPage(initialQuery: query)
              : const CampusMapPage(),
        ));
        break;
      case 'campus_network':
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const CampusNetworkPage()));
        break;
      default:
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('该工具正在开发中')),
        );
    }
  }
}
