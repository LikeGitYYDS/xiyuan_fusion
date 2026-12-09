import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph_store.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';

/// 路网解析与发布前校验。
///
/// 前半段拿**随包的真实文件**跑一遍，保证打进 APK 的数据本身是合法的；
/// 后半段故意构造坏数据，钉住每条校验规则——坏了要在开发期报出来，
/// 而不是让学生在现场走到一堵墙前面。

Map<String, dynamic> _feature(String type, Map<String, dynamic> props,
        Map<String, dynamic> geometry) =>
    {
      'type': 'Feature',
      'properties': {'featureType': type, ...props},
      'geometry': geometry
    };

Map<String, dynamic> _point(double lon, double lat) => {
      'type': 'Point',
      'coordinates': [lon, lat]
    };

Map<String, dynamic> _line(List<List<double>> coords) =>
    {'type': 'LineString', 'coordinates': coords};

Map<String, dynamic> _collection(List<Map<String, dynamic>> features,
        {int schema = 1}) =>
    {
      'type': 'FeatureCollection',
      'schemaVersion': schema,
      'dataVersion': 'test',
      'surveyedOn': '2026-11-22',
      'features': features,
    };

/// 点是否落在多边形内部（射线法）。
///
/// 校园尺度下直接拿经纬度当平面算，几米的误差对「路有没有穿楼」这个判断没影响。
bool _insidePolygon(LatLng p, List<LatLng> polygon) {
  var inside = false;
  for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
    final yi = polygon[i].latitude, xi = polygon[i].longitude;
    final yj = polygon[j].latitude, xj = polygon[j].longitude;
    if ((yi > p.latitude) != (yj > p.latitude) &&
        p.longitude < (xj - xi) * (p.latitude - yi) / (yj - yi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

/// 从某节点出发、沿开放路段能走到的所有节点（含自己）。
Set<String> _reachableFrom(CampusGraphData graph, String startId) {
  final seen = <String>{startId};
  final queue = <String>[startId];
  while (queue.isNotEmpty) {
    final id = queue.removeLast();
    for (final edge in graph.openEdgesAt(id)) {
      final next = edge.from == id ? edge.to : edge.from;
      if (seen.add(next)) queue.add(next);
    }
  }
  return seen;
}

/// 一条最短的合法路网：两个入口 + 一段 100 m 直路。
List<Map<String, dynamic>> _baseFeatures() => [
      _feature(
          'node',
          {'nodeId': 'a', 'kind': 'entrance', 'name': 'A 门', 'placeId': 'p1'},
          _point(120.4580, 31.5900)),
      _feature(
          'node',
          {'nodeId': 'b', 'kind': 'entrance', 'name': 'B 门', 'placeId': 'p2'},
          _point(120.4589, 31.5900)),
      _feature(
          'edge',
          {
            'edgeId': 'e1',
            'from': 'a',
            'to': 'b',
            'direction': 'both',
            'access': 'open',
            'verifiedOn': '2026-11-22',
            'source': 'test',
          },
          _line([
            [120.4580, 31.5900],
            [120.4589, 31.5900],
          ])),
      _feature(
          'place',
          {
            'placeId': 'p1',
            'name': '一号楼',
            'aliases': ['一号'],
            'category': 'teaching',
            'entranceIds': ['a'],
          },
          _point(120.4580, 31.5900)),
      _feature(
          'place',
          {
            'placeId': 'p2',
            'name': '二号楼',
            'aliases': <String>[],
            'category': 'teaching',
            'entranceIds': ['b'],
          },
          _point(120.4589, 31.5900)),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final campusData = jsonDecode(
    File(CampusGraphStore.bundleAssetPath).readAsStringSync(),
  ) as Map<String, dynamic>;
  final needsCampusData =
      (campusData['features'] as List).isEmpty ? '需要本地校园路网数据' : null;

  group('随包路网', () {
    test('能解析、无致命问题、版本字段齐全', () async {
      final raw = await rootBundle.loadString(CampusGraphStore.bundleAssetPath);
      final graph = CampusGraphData.parse(raw);

      expect(graph.schemaVersion, kCampusSchemaVersion);
      expect(graph.dataVersion, isNotEmpty);
      expect(graph.attribution, contains('OpenStreetMap'));
      expect(graph.surveyedOn, isNull);
      expect(graph.places, isNotEmpty);
      expect(graph.nodes, isNotEmpty);
      expect(graph.edges, isNotEmpty);
      expect(graph.issues.where((i) => i.fatal), isEmpty,
          reason: '随包数据不该有致命问题：${graph.issues}');
    });

    test('默认出发地在节点表里，且能走到试点终点', () async {
      final raw = await rootBundle.loadString(CampusGraphStore.bundleAssetPath);
      final graph = CampusGraphData.parse(raw);

      final start = graph.defaultStart;
      expect(start, isNotNull, reason: '数据里没写 defaultStartNodeId');
      expect(start!.name, '南门');
      expect(graph.openEdgesAt(start.nodeId), isNotEmpty);
    });

    test('每个地点的入口都能在节点表里找到，且至少有一条开放路段', () async {
      final raw = await rootBundle.loadString(CampusGraphStore.bundleAssetPath);
      final graph = CampusGraphData.parse(raw);

      for (final place in graph.places.values) {
        final entrances = graph.entrancesOfPlace(place.placeId);
        expect(entrances, isNotEmpty, reason: '${place.name} 没有入口');
        for (final node in entrances) {
          expect(graph.openEdgesAt(node.nodeId), isNotEmpty,
              reason: '${node.name} 没有可通行路段');
        }
      }
    });

    test('路段折线首尾与声明节点吻合', () async {
      final raw = await rootBundle.loadString(CampusGraphStore.bundleAssetPath);
      final graph = CampusGraphData.parse(raw);

      for (final edge in graph.edges.values) {
        final from = graph.nodes[edge.from]!;
        final to = graph.nodes[edge.to]!;
        expect(distanceMeters(edge.points.first, from.point),
            lessThan(kEdgeEndpointToleranceMeters),
            reason: '${edge.edgeId} 起点偏移');
        expect(distanceMeters(edge.points.last, to.point),
            lessThan(kEdgeEndpointToleranceMeters),
            reason: '${edge.edgeId} 终点偏移');
      }
    });
  }, skip: needsCampusData);

  group('全校布局', () {
    late CampusGraphData graph;

    setUpAll(() async {
      final raw = await rootBundle.loadString(CampusGraphStore.bundleAssetPath);
      graph = CampusGraphData.parse(raw);
    });

    test('地点铺满全校，四个主分区都有东西', () {
      expect(graph.places.length, greaterThanOrEqualTo(35),
          reason: '全校地图该有几十个地点；只有试点那两三栋说明数据没换');
      expect(graph.areas, isNotEmpty, reason: '没有湖、操场、绿地，3D 视图就是一片白地');

      for (final region in [
        CampusRegion.teaching,
        CampusRegion.living,
        CampusRegion.sports,
        CampusRegion.research,
      ]) {
        expect(graph.placesByRegion[region], isNotEmpty,
            reason: '${region.label} 一个地点都没有');
      }

      // 校园该是几百米见方的一块地，缩成一条街说明坐标算错了
      final bounds = graph.bounds;
      expect(bounds.south, inInclusiveRange(31.580, 31.582));
      expect(bounds.north, inInclusiveRange(31.589, 31.591));
      expect(bounds.west, inInclusiveRange(120.460, 120.462));
      expect(bounds.east, inInclusiveRange(120.470, 120.472));
      final width = distanceMeters(
          LatLng(bounds.south, bounds.west), LatLng(bounds.south, bounds.east));
      final height = distanceMeters(
          LatLng(bounds.south, bounds.west), LatLng(bounds.north, bounds.west));
      expect(width, greaterThan(300),
          reason: '东西向只有 ${width.toStringAsFixed(0)} 米');
      expect(height, greaterThan(300),
          reason: '南北向只有 ${height.toStringAsFixed(0)} 米');
    });

    test('地点名不重样，且都有轮廓和楼高', () {
      final names = graph.places.values.map((p) => p.name).toList();
      expect(names.toSet().length, names.length,
          reason: '重名的地点搜出来两个结果，学生只能瞎猜：$names');

      for (final place in graph.places.values.where((p) =>
          p.region != CampusRegion.gate && p.region != CampusRegion.sports)) {
        expect(place.hasOutline, isTrue,
            reason: '${place.name} 没有轮廓，3D 视图里立不起来');
        expect(place.heightMeters, greaterThan(0),
            reason: '${place.name} 的 height 不是正数');
      }
    });

    test('所有入口都能从默认起点走到', () {
      final start = graph.defaultStart;
      expect(start, isNotNull, reason: '数据里没写 defaultStartNodeId');
      final reached = _reachableFrom(graph, start!.nodeId);

      final orphans = [
        for (final node in graph.nodes.values)
          if (node.isDestination && !reached.contains(node.nodeId))
            '${node.name}（${node.nodeId}）',
      ];
      expect(orphans, isEmpty, reason: '这些门走不到：$orphans');
    });

    test('道路不穿楼、不穿湖，路口不落在楼里', () {
      // 楼和湖都是不能踩过去的实体。路网只要有节点掉进去，
      // 现场就会出现「导航让你穿墙」。
      final obstacles = <String, List<LatLng>>{
        for (final place in graph.places.values)
          if (place.hasOutline) place.name: place.outline,
        for (final area in graph.areas.values)
          if (area.kind == CampusAreaKind.water)
            (area.name ?? area.areaId): area.points,
      };

      for (final edge in graph.edges.values) {
        // 首尾是门口 / 路口，本来就贴在楼边上，跳过
        for (var i = 1; i < edge.points.length - 1; i++) {
          final p = edge.points[i];
          for (final entry in obstacles.entries) {
            expect(_insidePolygon(p, entry.value), isFalse,
                reason: '路段 ${edge.edgeId} 第 ${i + 1} 个点压在「${entry.key}」里');
          }
        }
      }

      for (final node in graph.nodes.values) {
        // 入口点就是门，落在轮廓边上属正常；只查路口
        if (node.isEntrance) continue;
        for (final entry in obstacles.entries) {
          expect(_insidePolygon(node.point, entry.value), isFalse,
              reason: '路口 ${node.nodeId} 落在「${entry.key}」里面');
        }
      }
    });

    test('从默认起点出发，每一栋楼都能算出一条路线', () {
      // 这是「全校地图」最实在的一条：楼摆上去了，但算不出路，等于没摆。
      final start = graph.defaultStart!;
      final router = CampusRouter(graph);
      final unreachable = <String>[];

      for (final place in graph.places.values) {
        final entrances = graph.entrancesOfPlace(place.placeId);
        if (entrances.isEmpty) {
          unreachable.add('${place.name}（没有入口）');
          continue;
        }
        final ok = entrances.any((n) =>
            router.route(fromNodeId: start.nodeId, toNodeId: n.nodeId).isOk);
        if (!ok) unreachable.add(place.name);
      }

      expect(unreachable, isEmpty, reason: '这些楼算不出路线：$unreachable');
    });
  }, skip: needsCampusData);

  group('校验规则', () {
    test('合法样例能通过', () {
      final graph =
          CampusGraphData.parse(jsonEncode(_collection(_baseFeatures())));
      expect(graph.edges['e1']!.lengthMeters, closeTo(85.5, 3));
      expect(graph.issues.where((i) => i.fatal), isEmpty);
    });

    test('schema 版本不匹配直接拒绝', () {
      expect(
        () => CampusGraphData.parse(
            jsonEncode(_collection(_baseFeatures(), schema: 99))),
        throwsA(isA<CampusGraphException>().having(
            (e) => e.issues.map((i) => i.code),
            'codes',
            contains('schema_unsupported'))),
      );
    });

    test('重复编号', () {
      final features = _baseFeatures();
      features.add(_feature(
          'node',
          {'nodeId': 'a', 'kind': 'junction', 'name': '重复'},
          _point(120.4581, 31.5901)));
      expect(
        () => CampusGraphData.parse(jsonEncode(_collection(features))),
        throwsA(isA<CampusGraphException>().having(
            (e) => e.issues.map((i) => i.code),
            'codes',
            contains('duplicate_id'))),
      );
    });

    test('路段引用不存在的节点', () {
      final features = _baseFeatures();
      (features[2]['properties'] as Map<String, dynamic>)['to'] = 'ghost';
      expect(
        () => CampusGraphData.parse(jsonEncode(_collection(features))),
        throwsA(isA<CampusGraphException>().having(
            (e) => e.issues.map((i) => i.code),
            'codes',
            contains('edge_endpoint_missing'))),
      );
    });

    test('零长度路段', () {
      final features = _baseFeatures();
      features[2]['geometry'] = _line([
        [120.4580, 31.5900],
        [120.4580, 31.5900],
      ]);
      expect(
        () => CampusGraphData.parse(jsonEncode(_collection(features))),
        throwsA(isA<CampusGraphException>().having(
            (e) => e.issues.map((i) => i.code),
            'codes',
            contains('edge_zero_length'))),
      );
    });

    test('折线首尾与节点对不上（> 8 m）', () {
      final features = _baseFeatures();
      features[2]['geometry'] = _line([
        [120.4585, 31.5900],
        [120.4589, 31.5900],
      ]);
      expect(
        () => CampusGraphData.parse(jsonEncode(_collection(features))),
        throwsA(isA<CampusGraphException>().having(
            (e) => e.issues.map((i) => i.code),
            'codes',
            contains('edge_endpoint_mismatch'))),
      );
    });

    test('坐标超出范围', () {
      final features = _baseFeatures();
      features[0]['geometry'] = _point(200.0, 31.59);
      expect(
        () => CampusGraphData.parse(jsonEncode(_collection(features))),
        throwsA(isA<CampusGraphException>().having(
            (e) => e.issues.map((i) => i.code),
            'codes',
            contains('bad_coordinate'))),
      );
    });

    test('入口没有开放路段 → 只提示，不拦发布', () {
      final features = _baseFeatures();
      features.add(_feature(
          'node',
          {'nodeId': 'c', 'kind': 'entrance', 'name': 'C 门', 'placeId': 'p2'},
          _point(120.4595, 31.5900)));
      final graph = CampusGraphData.parse(jsonEncode(_collection(features)));
      final codes = graph.issues.map((i) => i.code);
      expect(codes, contains('entrance_unreachable'));
      expect(graph.issues.where((i) => i.fatal), isEmpty);
    });

    test('非 FeatureCollection / 非 JSON 有明确错误', () {
      expect(() => CampusGraphData.parse('not json'),
          throwsA(isA<CampusGraphException>()));
      expect(() => CampusGraphData.parse('{"type":"Feature"}'),
          throwsA(isA<CampusGraphException>()));
    });
  });

  group('距离与方位', () {
    test('赤道附近 0.001° 纬度约 111 m', () {
      expect(distanceMeters(const LatLng(0, 0), const LatLng(0.001, 0)),
          closeTo(111.2, 1));
    });

    test('正东 = 90°，正北 = 0°', () {
      expect(
          bearingDegrees(
              const LatLng(31.59, 120.45), const LatLng(31.59, 120.46)),
          closeTo(90, 0.5));
      expect(
          bearingDegrees(
              const LatLng(31.59, 120.45), const LatLng(31.60, 120.45)),
          closeTo(0, 0.5));
    });
  });
}
