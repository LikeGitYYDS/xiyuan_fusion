import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/place_query.dart';

import 'campus_nav_test_support.dart';

/// 地点搜索：全半角、空格、别名，以及「敏学楼 301」里的房间号必须留下来。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CampusGraphData graph;

  setUpAll(() async {
    final raw = await loadSyntheticCampusGraph();
    graph = CampusGraphData.parse(raw);
  });

  group('归一化', () {
    test('去空格、全角转半角、转小写', () {
      expect(normalizeCampusText('敏 学 楼'), '敏学楼');
      expect(normalizeCampusText('ＭＸ'), 'mx');
      expect(normalizeCampusText('Ｍｉｎｇｄｅ　楼'), 'mingde楼');
    });
  });

  group('拆房间号', () {
    test('楼名 + 房间号', () {
      final q = parsePlaceQuery('敏学楼 301');
      expect(q.keyword, '敏学楼');
      expect(q.room, '301');
      expect(q.roomOnly, isFalse);
    });

    test('没有空格也能拆', () {
      final q = parsePlaceQuery('敏学楼301');
      expect(q.keyword, '敏学楼');
      expect(q.room, '301');
    });

    test('全角数字', () {
      final q = parsePlaceQuery('敏学楼　３０１');
      expect(q.keyword, '敏学楼');
      expect(q.room, '301');
    });

    test('只有房间号 → 需要先选楼', () {
      final q = parsePlaceQuery('301');
      expect(q.roomOnly, isTrue);
      expect(q.keyword, isEmpty);
      expect(q.room, '301');
    });

    test('普通楼名不误伤', () {
      expect(parsePlaceQuery('明德楼').room, isNull);
      expect(parsePlaceQuery('一食堂').room, isNull);
      // 「教1」是楼号的一部分，1 位数字不当作房间号
      expect(parsePlaceQuery('教1').keyword, '教1');
    });

    test('原文保留', () {
      expect(parsePlaceQuery(' 敏学楼 301 ').raw, '敏学楼 301');
    });
  });

  group('搜索', () {
    test('全名精确命中排第一', () {
      final r = searchCampus(graph, '敏学楼');
      expect(r.places.first.place.placeId, 'minxue');
    });

    test('简称/别名命中', () {
      expect(searchCampus(graph, '敏学').places.first.place.placeId, 'minxue');
      expect(searchCampus(graph, '图书信息中心').places.first.place.placeId, 'lib');
    });

    test('带房间号搜也能选到楼，且房间号留在结果里', () {
      final r = searchCampus(graph, '敏学楼 301');
      expect(r.places.first.place.placeId, 'minxue');
      expect(r.query.room, '301');
    });

    test('夹空格、大小写都不影响', () {
      expect(searchCampus(graph, '敏 学 楼').places.first.place.placeId, 'minxue');
    });

    test('搜门名能直接拿到入口', () {
      final r = searchCampus(graph, '南门');
      expect(r.entrances.map((n) => n.nodeId), contains('e_minxue'));
    });

    test('只有房间号时列出全部地点供选择', () {
      final r = searchCampus(graph, '301');
      expect(r.query.roomOnly, isTrue);
      expect(r.places.length, graph.places.length);
    });

    test('搜不到就返回空，不硬凑', () {
      expect(searchCampus(graph, '不存在的楼').isEmpty, isTrue);
    });
  });
}
