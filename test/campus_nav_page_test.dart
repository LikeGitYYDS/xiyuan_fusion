import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/pages/tools/campus_nav_page.dart';
import 'package:xiyuan_pocket/pages/tools/campus_scene.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph_store.dart';
import 'package:xiyuan_pocket/services/campus_navigation/location_source.dart';

import 'campus_nav_test_support.dart';

/// 导航页的冒烟测试：真机之外唯一能自动跑「页面能不能立起来」的地方。
///
/// 钉住三件事：
///   1. 随包路网能在页面里读出来并画出地图（不靠在线瓦片）；
///   2. 课表「带我去」传进来的「敏学楼 301」自动选中楼栋入口，房间号不丢；
///   3. 没选起终点时给的是操作提示，不是空白；
///   4. 「开始步行」进入跟走态、结束即停止订阅、权限被永久拒绝时不硬闯。
void main() {
  final campusData = jsonDecode(
    File(CampusGraphStore.bundleAssetPath).readAsStringSync(),
  ) as Map<String, dynamic>;
  final needsCampusData =
      (campusData['features'] as List).isEmpty ? '需要本地校园路网数据' : null;

  Future<void> pumpPage(
    WidgetTester tester, {
    String? query,
    CampusLocationSource? source,
    bool actualMap = false,
  }) async {
    // 手机形态：默认 800×600 的画布会让地图与底部卡片挤在一起，
    // 布局断言就失真了。
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    // 读随包资源是真实异步，pump 的假时钟推进不了它；
    // 先用 runAsync 把数据读进内存，页面首帧就能直接拿到路网。
    await tester.runAsync(() async {
      final String raw = actualMap
          ? await CampusGraphStore.readRaw()
          : await loadSyntheticCampusGraph();
      CampusGraphStore.debugSetCache(CampusGraphData.parse(raw));
    });
    addTearDown(() => CampusGraphStore.debugSetCache(null));

    await tester.pumpWidget(MaterialApp(
      home: CampusNavPage(initialQuery: query, locationSource: source),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('缺少实地路网时说明数据来源要求', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CampusNavPage()));
    await tester.pumpAndSettle();
    expect(find.text('请先添加可使用的校园路网数据。'), findsOneWidget);
  }, skip: needsCampusData == null);

  testWidgets('实际路网从南门规划到敏学楼外，开始步行后更新地图路线', (tester) async {
    final source = FakeLocationSource(CampusLocationState.granted);
    await pumpPage(tester, query: '敏学楼 301', source: source, actualMap: true);
    final scene = find.byType(CampusScene);
    final preview = tester.widget<CampusScene>(scene).route!;
    expect(preview.from.name, '南门');
    expect(preview.to.kind, CampusNodeKind.approach);
    expect(find.textContaining('按门牌找 301'), findsOneWidget);
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);

    await tester.tap(find.text('从当前位置导航'));
    await tester.pumpAndSettle();
    final westGate = CampusGraphStore.cached!.nodes['west_gate']!;
    source.push(CampusFix(
      point: westGate.point,
      accuracy: 5,
      timestamp: DateTime.now(),
    ));
    await tester.pumpAndSettle();
    final route = tester.widget<CampusScene>(scene).route!;
    expect(
        route.from.point.latitude, closeTo(westGate.point.latitude, 0.00002));
    expect(
        route.from.point.longitude, closeTo(westGate.point.longitude, 0.00002));
    expect(route.to.nodeId, preview.to.nodeId);
    expect(find.text('当前位置'), findsOneWidget);
    expect(route.steps.map((step) => step.instruction).join(),
        isNot(contains('west_fork')));
  }, skip: needsCampusData != null);

  testWidgets('打开导航页：地图、起终点卡、操作提示都在', (tester) async {
    await pumpPage(tester);

    expect(find.text('校园步行导航'), findsOneWidget);
    expect(find.text('起点'), findsOneWidget);
    expect(find.text('终点'), findsOneWidget);
    expect(find.textContaining('选择终点后可从当前位置出发'), findsOneWidget);
  });

  testWidgets('只选科教中心也能导航，定位超时后可重试', (tester) async {
    final source = FakeLocationSource(CampusLocationState.granted);
    await pumpPage(tester, source: source, actualMap: true);
    await tester.tap(find.textContaining('搜索建筑名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'C5科教中心');
    await tester.pumpAndSettle();
    await tester.tap(find.text('科教中心').first);
    await tester.pumpAndSettle();

    final scene = find.byType(CampusScene);
    expect(tester.widget<CampusScene>(scene).route, isNull);
    expect(find.text('选择起点'), findsOneWidget);
    await tester.tap(find.text('从当前位置导航'));
    await tester.pumpAndSettle();
    expect(source.activeListeners, 1);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法定位导航'), findsOneWidget);
    expect(find.text('手选起点'), findsOneWidget);
    expect(source.activeListeners, 0);

    await tester.tap(find.text('重试定位'));
    await tester.pumpAndSettle();
    final gate = CampusGraphStore.cached!.nodes['south_gate']!;
    source.push(
        CampusFix(point: gate.point, accuracy: 5, timestamp: DateTime.now()));
    await tester.pumpAndSettle();
    final route = tester.widget<CampusScene>(scene).route!;
    expect(route.from.name, '当前位置');
    expect(route.to.placeId, 'science_education');
  }, skip: needsCampusData != null);

  testWidgets('浏览楼栋列表时可展开并选择多个入口中的一个', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('选择起点'));
    await tester.pumpAndSettle();

    expect(find.text('图书馆南门'), findsNothing);
    await tester.tap(find.text('图书馆'));
    await tester.pumpAndSettle();

    expect(find.text('图书馆东门'), findsOneWidget);
    expect(find.text('图书馆南门'), findsOneWidget);
    await tester.tap(find.text('图书馆南门'));
    await tester.pumpAndSettle();

    expect(find.text('选择起点'), findsNothing);
    expect(find.text('图书馆南门'), findsOneWidget);
  });

  testWidgets('课表「带我去 敏学楼 301」：自动选楼栋入口并保留房间号', (tester) async {
    await pumpPage(tester, query: '敏学楼 301');

    // 终点落到「敏学楼 · 敏学楼南门」，房间号以提示形式留着。
    expect(find.textContaining('敏学楼'), findsWidgets);
    expect(find.text('进楼后按门牌找 301'), findsOneWidget);
    // 算出距离了，说明链路（解析 → 建图 → Dijkstra → 渲染）是通的。
    expect(find.textContaining('米'), findsWidgets);
    expect(find.text('逐段路线'), findsOneWidget);
  });

  testWidgets('展开逐段路线能看到转弯提示', (tester) async {
    await pumpPage(tester, query: '敏学楼 301');
    await tester.tap(find.text('逐段路线'));
    await tester.pumpAndSettle();

    // 起点应当是数据指定的试点出发地（图书馆东门），不是随便挑一个门。
    expect(find.textContaining('从图书馆东门出发'), findsWidgets);

    // 逐段列表懒加载，最后一条「到达」要滚到底才建出来。
    await tester.drag(find.byType(ListView).last, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.textContaining('到达敏学楼南门'), findsWidgets);
  });

  testWidgets('开始步行：定位后显示下一步，结束即停止订阅', (tester) async {
    final source = FakeLocationSource(CampusLocationState.granted);
    await pumpPage(tester, query: '敏学楼 301', source: source);

    await tester.tap(find.text('从当前位置导航'));
    await tester.pumpAndSettle();

    expect(find.text('正在定位…'), findsOneWidget);
    expect(source.activeListeners, 1);

    // 喂一帧「就站在图书馆东门」的定位。控制器用真实时钟判断新旧，
    // 所以时间戳取当前时间。
    final graph = await CampusGraphStore.load();
    source.push(CampusFix(
      point: graph.nodes['e_lib']!.point,
      accuracy: 6,
      timestamp: DateTime.now(),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('剩余'), findsOneWidget);
    expect(find.text('结束'), findsOneWidget);

    await tester.tap(find.text('结束'));
    await tester.pumpAndSettle();

    expect(source.activeListeners, 0, reason: '结束步行必须停掉定位订阅');
    expect(find.text('从当前位置导航'), findsOneWidget);
  });

  testWidgets('定位被永久拒绝：弹出去设置，不硬闯，回到预览', (tester) async {
    final source = FakeLocationSource(CampusLocationState.deniedForever);
    await pumpPage(tester, query: '敏学楼 301', source: source);

    await tester.tap(find.text('从当前位置导航'));
    await tester.pumpAndSettle();

    expect(find.text('定位权限被永久拒绝'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(source.activeListeners, 0);

    await tester.tap(find.text('先算了'));
    await tester.pumpAndSettle();

    expect(find.text('从当前位置导航'), findsOneWidget);
    expect(find.textContaining('进楼后按门牌找 301'), findsOneWidget);
  });
}
