import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/tool_model.dart';

/// 服务页全部服务的**唯一数据源**（v1.9.0：原为 toolbox_page 内的私有常量）。
///
/// 服务页渲染 + 服务管理页开关都从这里取，避免两处各维护一份。
const List<ToolModel> mainServices = [
  ToolModel(
    id: 'campus_network',
    name: '校园网',
    icon: Icons.wifi_rounded,
    description: '校园网认证：状态检测、登录与注销',
    color: Color(0xFF1F2937),
    needsNetwork: true,
    isNew: true,
  ),
  ToolModel(
    id: 'grade_push',
    name: '成绩查询',
    icon: Icons.assessment_rounded,
    description: '查看各学期成绩与统计',
    color: Color(0xFF1F2937),
    needsNetwork: true,
  ),
  ToolModel(
    id: 'my_study',
    name: '我的学业',
    icon: Icons.school_rounded,
    description: '培养方案、学分进度与在读/未修/未过状态',
    color: Color(0xFF1F2937),
    needsNetwork: true,
    isNew: true,
  ),
  ToolModel(
    id: 'empty_classroom',
    name: '空教室查询',
    icon: Icons.meeting_room_outlined,
    description: '按周次、星期、节次和楼栋查空闲教室',
    color: Color(0xFF1F2937),
    isCloud: false,
    needsNetwork: true,
    androidOnly: true,
  ),
  ToolModel(
    id: 'student_handbook',
    name: '学生手册',
    icon: Icons.menu_book_outlined,
    description: '离线检索无锡学院 2026 版学生手册',
    color: Color(0xFF1F2937),
    isCloud: false,
    needsNetwork: false,
    androidOnly: true,
  ),
  ToolModel(
    id: 'campus_wallet',
    name: '一卡通与电费',
    icon: Icons.account_balance_wallet_outlined,
    description: '查看消费明细、宿舍电费和校方充值入口',
    color: Color(0xFF1F2937),
    isCloud: false,
    needsNetwork: true,
    androidOnly: true,
  ),
  ToolModel(
    id: 'cloud_print',
    name: '图书馆云打印',
    icon: Icons.print_outlined,
    description: '在应用内使用校方打印与扫描件服务',
    color: Color(0xFF1F2937),
    isCloud: false,
    needsNetwork: true,
    androidOnly: true,
  ),
  ToolModel(
    id: 'resource_center',
    name: '资源中心',
    icon: Icons.folder_copy_outlined,
    description: '浏览、下载和分享教材、试卷及答案',
    color: Color(0xFF1F2937),
    isCloud: true,
    needsNetwork: true,
    androidOnly: true,
  ),
  ToolModel(
    id: 'countdown',
    name: '倒数日',
    icon: Icons.event_available_outlined,
    description: '记录重要日期，可置顶到首页',
    color: Color(0xFF1F2937),
    isCloud: false,
    needsNetwork: false,
    androidOnly: true,
  ),
  ToolModel(
    id: 'exam_query',
    name: '考试安排',
    icon: Icons.event_note_rounded,
    description: '查询本学期考试时间与考场',
    color: Color(0xFF1F2937),
    needsNetwork: true,
  ),
  ToolModel(
    id: 'xyl_calendar',
    name: '无锡学院校历',
    icon: Icons.calendar_month_rounded,
    description: '2026-2027 学年校历：周次、假期与节假日安排',
    color: Color(0xFF1F2937),
    needsNetwork: false,
    isNew: true,
  ),
  ToolModel(
    id: 'textbook',
    name: '我的教材',
    icon: Icons.menu_book_rounded,
    description: '本学期教材清单',
    color: Color(0xFF1F2937),
    needsNetwork: false,
    isNew: true,
  ),
  ToolModel(
    id: 'campus_map',
    name: '校园地图',
    icon: Icons.map_rounded,
    description: '校园平面图，可双指缩放查看',
    color: Color(0xFF1F2937),
    needsNetwork: false,
    isNew: true,
  ),
  // 稳定 ID `ocs_study` 沿用上一版，避免服务管理里已有的隐藏设置失效。
  // 学生看到的是随包原版 OCS Desktop，不再是自写题库页。
  ToolModel(
    id: 'ocs_study',
    name: 'OCS Desktop',
    icon: Icons.ondemand_video_rounded,
    description: '随包原版 OCS：浏览器环境、脚本与课程管理',
    color: Color(0xFF1F2937),
    needsNetwork: true,
    isNew: true,
    windowsOnly: true,
  ),
];

/// 当前平台可见的服务。服务页与服务管理页**共用这一份**，数量也按它算 ——
/// 否则会出现「管理页有 9 项、服务页只有 8 项」的对不上。
List<ToolModel> servicesForCurrentPlatform() {
  final platform = defaultTargetPlatform;
  return mainServices.where((service) =>
      (!service.windowsOnly || platform == TargetPlatform.windows) &&
      (!service.androidOnly || platform == TargetPlatform.android))
      .toList(growable: false);
}
