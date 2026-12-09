import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';
import 'package:xiyuan_pocket/services/campus_navigation/route_geometry.dart';

import 'campus_nav_test_support.dart';

/// 从任意坐标起算：偏航重算和「从道路中间开始步行」都走这条路径。
///
/// 要点是起点变成临时插入的节点，但几何必须仍贴在真实步道上，
/// 不能出现「从楼中间直接飞过去」的连线。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CampusGraphData graph;
  late CampusRouter router;
  late CampusRoute full;

  setUpAll(() async {
    final raw = await loadSyntheticCampusGraph();
    graph = CampusGraphData.parse(raw);
    router = CampusRouter(graph);
    full = router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue').route!;
  });

  test('路中间起算：起点是当前位置，剩余距离按已走里程扣减', () {
    final mid = RouteGeometry(full.polyline).pointAt(120);

    final result = router.routeFromPoint(point: mid, toNodeId: 'e_minxue');

    expect(result.isOk, isTrue, reason: result.message);
    final route = result.route!;
    expect(route.from.name, '当前位置');
    expect(route.steps.first.instruction, contains('当前位置'));
    // 起点几何贴在原路线上，不是从 GPS 点拉一条直线过去。
    expect(distanceMeters(route.polyline.first, mid), lessThan(1.5));
    expect(route.distanceMeters, closeTo(full.distanceMeters - 120, 10));
    expect(route.polyline.last, full.polyline.last);
  });

  test('贴着入口起算：几乎等于原路线全程', () {
    final nearDoor = LatLng(
      graph.nodes['e_lib']!.point.latitude,
      graph.nodes['e_lib']!.point.longitude + 0.00002,
    );

    final result = router.routeFromPoint(point: nearDoor, toNodeId: 'e_minxue');

    expect(result.isOk, isTrue, reason: result.message);
    expect(result.route!.distanceMeters, closeTo(full.distanceMeters, 8));
  });

  test('离所有步道都超过吸附上限：说清原因，不硬算', () {
    final nowhere =
        LatLng(graph.nodes['e_lib']!.point.latitude + 0.002, 120.458);

    final result = router.routeFromPoint(point: nowhere, toNodeId: 'e_minxue');

    expect(result.isOk, isFalse);
    expect(result.message, contains('附近'));
  });

  test('终点已经在旁边：仍返回一条可走的路，由到达判定处理', () {
    final nearExit =
        RouteGeometry(full.polyline).pointAt(full.distanceMeters - 6);

    final result = router.routeFromPoint(point: nearExit, toNodeId: 'e_minxue');

    expect(result.isOk, isTrue, reason: result.message);
    expect(result.route!.distanceMeters, lessThan(12));
  });
}
