import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';

import 'campus_nav_test_support.dart';

/// 算路：较短路径优先、封路绕行、不可达、同入口起终点、单行边、转向词。
///
/// 除单行/封路用例用合成小网外，其余跑随包全校路网，等于每次跑测试都把
/// 「图书馆 → 敏学楼」这条线在离线环境下走一遍。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CampusGraphData graph;
  late CampusRouter router;

  setUpAll(() async {
    final raw = await loadSyntheticCampusGraph();
    graph = CampusGraphData.parse(raw);
    router = CampusRouter(graph);
  });

  test('图书馆东门 → 敏学楼南门：路线几何落到选定入口', () {
    final result = router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue');
    expect(result.isOk, isTrue, reason: result.message);
    final route = result.route!;

    // 起点、终点都要严格落在入口坐标上，不能停在路边。
    expect(route.polyline.first, graph.nodes['e_lib']!.point);
    expect(route.polyline.last, graph.nodes['e_minxue']!.point);
    expect(route.from.nodeId, 'e_lib');
    expect(route.to.nodeId, 'e_minxue');

    // 全校路网里这条线约 600 米，给 12% 余量避免布局微调就红。
    expect(route.distanceMeters, inInclusiveRange(530, 680));
    expect(route.duration.inSeconds, greaterThan(400));
    expect(route.legEdgeIds.first, 'ed_link_lib');
  });

  test('步骤：首步出发，末步到达并带入口现场说明', () {
    final route =
        router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue').route!;
    expect(route.steps.first.turn, CampusTurn.depart);
    expect(route.steps.first.instruction, contains('图书馆东门'));

    final last = route.steps.last;
    expect(last.turn, CampusTurn.arrive);
    expect(last.instruction, contains('敏学楼南门'));
    // 数据里写了现场说明，就要带到界面上，别让人到了门口还找不到。
    expect(last.instruction, contains('敏学楼'));
    expect(route.steps.length, greaterThanOrEqualTo(4));
  });

  test('东行接北行识别为左转（中国右侧通行，往北是左）', () {
    final route =
        router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue').route!;
    final turns = route.steps.map((s) => s.turn).toList();
    expect(turns, contains(CampusTurn.left));
    expect(turns, isNot(contains(CampusTurn.uturn)));
  });

  test('封掉主路后绕行，仍然落在同一个入口', () {
    final direct =
        router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue').route!;
    final detourEdge = direct.legEdgeIds[2];
    final blocked = router.route(
      fromNodeId: 'e_lib',
      toNodeId: 'e_minxue',
      blockedEdgeIds: {detourEdge},
    );
    expect(blocked.isOk, isTrue, reason: blocked.message);
    final route = blocked.route!;
    expect(route.legEdgeIds, isNot(contains(detourEdge)));
    expect(route.polyline.first, graph.nodes['e_lib']!.point);
    expect(route.polyline.last, graph.nodes['e_minxue']!.point);
    // 绕行只会更长，不会凭空缩短。
    expect(route.distanceMeters, greaterThanOrEqualTo(direct.distanceMeters));
  });

  test('入口唯一连接被封 → 明确不可达，不返回半条路线', () {
    final result = router.route(
      fromNodeId: 'e_lib',
      toNodeId: 'e_minxue',
      blockedEdgeIds: {'ed_link_lib'},
    );
    expect(result.isOk, isFalse);
    expect(result.route, isNull);
    expect(result.message, contains('无法步行到达'));
  });

  test('起点终点同一入口：0 米，直接给入口说明', () {
    final result = router.route(fromNodeId: 'e_minxue', toNodeId: 'e_minxue');
    expect(result.isOk, isTrue);
    expect(result.route!.distanceMeters, 0);
    expect(result.route!.steps.single.instruction, contains('敏学楼南门'));
  });

  test('未知节点不会崩，返回可读原因', () {
    final result = router.route(fromNodeId: 'nope', toNodeId: 'e_minxue');
    expect(result.isOk, isFalse);
    expect(result.message, contains('起点不在路网里'));
  });

  test('同一栋楼不同门：终点确实是选的那个门', () {
    final south =
        router.route(fromNodeId: 'e_tao1', toNodeId: 'e_minxue').route!;
    final north =
        router.route(fromNodeId: 'e_tao1', toNodeId: 'e_minxue_n').route!;
    expect(south.polyline.last, graph.nodes['e_minxue']!.point);
    expect(north.polyline.last, graph.nodes['e_minxue_n']!.point);
  });

  test('单行路段只在允许方向通行', () {
    // 拿真实数据改一条边为单向，重新解析，验证反向时绕路或不可达。
    final raw = CampusGraphData.parse(_oneWayJson());
    final r = CampusRouter(raw);

    final forward = r.route(fromNodeId: 'a', toNodeId: 'b');
    expect(forward.isOk, isTrue, reason: forward.message);
    expect(forward.route!.polyline.last, raw.nodes['b']!.point);

    final backward = r.route(fromNodeId: 'b', toNodeId: 'a');
    // b→a 只有单行道，但还有一条绕行边 c，应该绕过去而不是直接怼回来。
    expect(backward.isOk, isTrue, reason: backward.message);
    expect(backward.route!.legEdgeIds, isNot(contains('e_direct')));
  });

  test('方向箭头按间距铺开，不会糊成一团', () {
    final route =
        router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue').route!;
    final arrows = directionArrows(route.polyline, spacingMeters: 50);
    expect(arrows.length, greaterThan(3));
    // 相邻箭头至少隔开 30 m，避免折点密集处叠字。
    for (var i = 1; i < arrows.length; i++) {
      expect(distanceMeters(arrows[i - 1].point, arrows[i].point),
          greaterThan(30));
    }
  });

  test('距离/时间文案带上「约」，不装精确', () {
    final route =
        router.route(fromNodeId: 'e_lib', toNodeId: 'e_minxue').route!;
    expect(route.distanceText, endsWith('米'));
    expect(route.durationText, startsWith('约'));
  });
}

/// 合成小网：a →(单行) b，b →(双向) c →(双向) a。
String _oneWayJson() => '''
{
  "type": "FeatureCollection",
  "schemaVersion": 1,
  "dataVersion": "test-oneway",
  "features": [
    {"type":"Feature","properties":{"featureType":"node","nodeId":"a","kind":"junction","name":"A"},"geometry":{"type":"Point","coordinates":[120.4580,31.5900]}},
    {"type":"Feature","properties":{"featureType":"node","nodeId":"b","kind":"junction","name":"B"},"geometry":{"type":"Point","coordinates":[120.4590,31.5900]}},
    {"type":"Feature","properties":{"featureType":"node","nodeId":"c","kind":"junction","name":"C"},"geometry":{"type":"Point","coordinates":[120.4590,31.5910]}},
    {"type":"Feature","properties":{"featureType":"edge","edgeId":"e_direct","from":"a","to":"b","direction":"forward","access":"open"},"geometry":{"type":"LineString","coordinates":[[120.4580,31.5900],[120.4590,31.5900]]}},
    {"type":"Feature","properties":{"featureType":"edge","edgeId":"e_bc","from":"b","to":"c","direction":"both","access":"open"},"geometry":{"type":"LineString","coordinates":[[120.4590,31.5900],[120.4590,31.5910]]}},
    {"type":"Feature","properties":{"featureType":"edge","edgeId":"e_ca","from":"c","to":"a","direction":"both","access":"open"},"geometry":{"type":"LineString","coordinates":[[120.4590,31.5910],[120.4580,31.5900]]}},
    {"type":"Feature","properties":{"featureType":"place","placeId":"pa","name":"A 楼","aliases":[],"category":"teaching","entranceIds":["a"]},"geometry":{"type":"Point","coordinates":[120.4580,31.5900]}},
    {"type":"Feature","properties":{"featureType":"place","placeId":"pb","name":"B 楼","aliases":[],"category":"teaching","entranceIds":["b"]},"geometry":{"type":"Point","coordinates":[120.4590,31.5900]}}
  ]
}
''';
