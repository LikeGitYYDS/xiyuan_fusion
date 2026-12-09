import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:more/graph.dart';

import 'campus_graph.dart';
import 'route_geometry.dart';

/// 算路：开放路段 → 带米数权重的有向图 → Dijkstra → 路口步骤。
///
/// 纯 Dart，可被单元测试直接驱动。权重取折线累计米数，
/// 双向步道插入两条有向边，单行/门禁路段按 direction + access 过滤。

/// 定位点吸附到某条开放路段的结果。偏航重算时用来决定「从哪条路出发」。
class CampusSnapCandidate {
  const CampusSnapCandidate({required this.edge, required this.projection});

  final CampusEdge edge;
  final RouteProjection projection;

  LatLng get point => projection.point;
  double get lateralMeters => projection.lateralMeters;
}

/// 路口动作。
enum CampusTurn {
  depart,
  straight,
  slightLeft,
  slightRight,
  left,
  right,
  uturn,
  arrive
}

/// 一段指引。`meters` 是这一段的沿路距离，不是累计值。
class CampusStep {
  const CampusStep({
    required this.turn,
    required this.instruction,
    required this.meters,
    required this.point,
    this.landmark,
  });

  final CampusTurn turn;
  final String instruction;
  final double meters;

  /// 本段起点坐标，列表里点一下可以把相机挪过去。
  final LatLng point;

  /// 本段尽头的地标（路口名或入口名），采集时核实过才填。
  final String? landmark;
}

/// 一条算好的路线。
class CampusRoute {
  CampusRoute({
    required this.from,
    required this.to,
    required this.steps,
    required this.polyline,
    required this.distanceMeters,
    required this.duration,
    required this.legEdgeIds,
  });

  final CampusNode from;
  final CampusNode to;
  final List<CampusStep> steps;

  /// 整条路线的折线（已按行进方向纠正）。
  final List<LatLng> polyline;

  final double distanceMeters;
  final Duration duration;

  /// 依次经过的路段编号，调试和偏航重算用得上。
  final List<String> legEdgeIds;

  /// 距离文本：10 米以内报整米，其余取整到 5 米，避免「328 米」这种假精确。
  String get distanceText {
    if (distanceMeters < 10) return '${distanceMeters.round()} 米';
    final rounded = (distanceMeters / 5).round() * 5;
    return '$rounded 米';
  }

  /// 时间一律标「约」，因为步速是估的。
  String get durationText {
    final minutes = duration.inSeconds / 60;
    if (minutes < 1) return '不到 1 分钟';
    if (minutes < 60) return '约 ${minutes.round()} 分钟';
    final h = minutes ~/ 60;
    final m = (minutes % 60).round();
    return m == 0 ? '约 $h 小时' : '约 $h 小时 $m 分钟';
  }
}

/// 算路结果。失败时 [message] 给用户看的原因，界面不需要自己拼文案。
class CampusRouteResult {
  const CampusRouteResult._({
    this.route,
    this.message,
    this.candidates = const [],
  });

  factory CampusRouteResult.ok(CampusRoute route) =>
      CampusRouteResult._(route: route);

  factory CampusRouteResult.failed(
    String message, {
    List<CampusSnapCandidate> candidates = const [],
  }) =>
      CampusRouteResult._(message: message, candidates: candidates);

  final CampusRoute? route;
  final String? message;

  /// 从当前位置算路失败时，附近吸附到的候选路段（供界面「选附近地标」）。
  final List<CampusSnapCandidate> candidates;

  bool get isOk => route != null;
}

class CampusRouter {
  CampusRouter(this.graph, {this.walkSpeedMetersPerSecond = 1.25});

  final CampusGraphData graph;

  /// 步速（m/s）。1.25 约等于 4.5 km/h，是校园里带包的正常速度。
  final double walkSpeedMetersPerSecond;

  /// 从 [fromNodeId] 走到 [toNodeId]。
  ///
  /// [blockedEdgeIds] 用于临时封路（施工、活动管控），不写回数据包。
  CampusRouteResult route({
    required String fromNodeId,
    required String toNodeId,
    Set<String> blockedEdgeIds = const {},
  }) {
    final from = graph.nodes[fromNodeId];
    final to = graph.nodes[toNodeId];
    if (from == null) return CampusRouteResult.failed('起点不在路网里：$fromNodeId');
    if (to == null) return CampusRouteResult.failed('终点不在路网里：$toNodeId');

    // 同一入口：直接展示入口说明，不进图。
    if (fromNodeId == toNodeId) {
      return CampusRouteResult.ok(CampusRoute(
        from: from,
        to: to,
        steps: [
          CampusStep(
            turn: CampusTurn.arrive,
            instruction: '你已经在${to.name}',
            meters: 0,
            point: to.point,
            landmark: to.name,
          ),
        ],
        polyline: [from.point],
        distanceMeters: 0,
        duration: Duration.zero,
        legEdgeIds: const [],
      ));
    }

    if (graph.openEdgesAt(toNodeId).isEmpty) {
      return CampusRouteResult.failed('${to.name}暂未收录可步行路线');
    }

    // 建图：节点全量加入（孤立节点不影响搜索），只插开放且未被封的有向边。
    final g = Graph<String, String>.directed();
    for (final id in graph.nodes.keys) {
      g.addVertex(id);
    }
    final edgeByHop = <String, CampusEdge>{};
    for (final edge in graph.edges.values) {
      if (edge.access != CampusAccess.open) continue;
      if (blockedEdgeIds.contains(edge.edgeId)) continue;
      if (!graph.nodes.containsKey(edge.from) ||
          !graph.nodes.containsKey(edge.to)) {
        continue;
      }
      if (edge.allowsForward) {
        g.addEdge(edge.from, edge.to, value: edge.edgeId);
        edgeByHop['${edge.from}>${edge.to}'] = edge;
      }
      if (edge.allowsBackward) {
        g.addEdge(edge.to, edge.from, value: edge.edgeId);
        edgeByHop['${edge.to}>${edge.from}'] = edge;
      }
    }

    final path = g.shortestPath(
      fromNodeId,
      toNodeId,
      edgeCost: (a, b) => edgeByHop['$a>$b']?.lengthMeters ?? double.infinity,
    );
    if (path == null || path.vertices.length < 2) {
      return CampusRouteResult.failed('当前起点无法步行到达${to.name}');
    }

    // 顶点序列 → 路段序列（含行进方向）。
    final legs = <({CampusEdge edge, bool forward})>[];
    for (var i = 0; i < path.vertices.length - 1; i++) {
      final a = path.vertices[i];
      final b = path.vertices[i + 1];
      final edge = edgeByHop['$a>$b'];
      if (edge == null) {
        return CampusRouteResult.failed('路线拼接失败：$a → $b 没有可用路段');
      }
      legs.add((edge: edge, forward: edge.from == a));
    }

    // 拼折线：相邻路段共享路口点，跳过重复点。
    final polyline = <LatLng>[];
    for (final leg in legs) {
      final pts = leg.edge.pointsAlong(forward: leg.forward);
      if (polyline.isEmpty) {
        polyline.addAll(pts);
      } else {
        polyline.addAll(pts.skip(1));
      }
    }

    var total = 0.0;
    for (final leg in legs) {
      total += leg.edge.lengthMeters;
    }

    final steps = _buildSteps(from: from, to: to, legs: legs);

    return CampusRouteResult.ok(CampusRoute(
      from: from,
      to: to,
      steps: steps,
      polyline: polyline,
      distanceMeters: total,
      duration: Duration(seconds: (total / walkSpeedMetersPerSecond).round()),
      legEdgeIds: legs.map((l) => l.edge.edgeId).toList(growable: false),
    ));
  }

  /// 从任意坐标出发算路：先吸附到最近的开放路段，在边中间临时插一个起点，
  /// 按到两端的沿路距离分配成本，并保留原路段的通行方向。
  ///
  /// 只在本次导航内有效，不写回数据包。偏航重算和「从道路中间开始步行」
  /// 都走这里，所以起点可能不是数据里登记过的入口。
  CampusRouteResult routeFromPoint({
    required LatLng point,
    required String toNodeId,
    Set<String> blockedEdgeIds = const {},
    double maxSnapMeters = 30,
    String? preferEdgeId,
    double? headingDegrees,
  }) {
    final to = graph.nodes[toNodeId];
    if (to == null) return CampusRouteResult.failed('终点不在路网里：$toNodeId');

    final candidates = <CampusSnapCandidate>[];
    for (final edge in graph.edges.values) {
      if (edge.access != CampusAccess.open) continue;
      if (blockedEdgeIds.contains(edge.edgeId)) continue;
      if (!graph.nodes.containsKey(edge.from) ||
          !graph.nodes.containsKey(edge.to)) {
        continue;
      }
      final projection = RouteGeometry(edge.points).project(point);
      if (projection.lateralMeters <= maxSnapMeters) {
        candidates.add(CampusSnapCandidate(edge: edge, projection: projection));
      }
    }
    if (candidates.isEmpty) {
      return CampusRouteResult.failed('当前位置附近没有已收录的步道，请用附近地标重新选起点');
    }
    candidates.sort((a, b) => a.lateralMeters.compareTo(b.lateralMeters));

    // 上次匹配的路段优先（滞回）。站在两条平行路之间时，
    // 最近点会随几米抖动来回跳，跳一次就重算一次，非常费电。
    final ordered = <CampusSnapCandidate>[];
    if (preferEdgeId != null) {
      for (final c in candidates) {
        if (c.edge.edgeId == preferEdgeId) ordered.add(c);
      }
    }
    for (final c in candidates) {
      if (!ordered.contains(c)) ordered.add(c);
    }

    CampusRouteResult? lastFailure;
    CampusRoute? best;
    var bestScore = double.infinity;

    for (final candidate in ordered) {
      // 有方向时，沿路段两头各算一次：先让人往前走，而不是回头。
      final options = headingDegrees == null
          ? const <String?>[null]
          : <String?>[
              if (candidate.edge.allowsForward) candidate.edge.to,
              if (candidate.edge.allowsBackward) candidate.edge.from,
            ];
      for (final toward in options) {
        final result = _routeFromCandidate(
          toNodeId: toNodeId,
          candidate: candidate,
          blockedEdgeIds: blockedEdgeIds,
          forcedNeighbor: toward,
        );
        if (!result.isOk) {
          lastFailure ??= result;
          continue;
        }
        if (headingDegrees == null) return result;
        final score = _headingScore(result.route!, headingDegrees);
        if (score < bestScore) {
          bestScore = score;
          best = result.route;
        }
        // 方向对得上就用它，不再挑更远但更顺的候选段。
        if (bestScore < kUphillPenaltyMeters) {
          return CampusRouteResult.ok(best!);
        }
      }
    }
    if (best != null) return CampusRouteResult.ok(best);
    return CampusRouteResult.failed(
      lastFailure?.message ?? '当前定位点无法步行到达${to.name}',
      candidates: ordered.take(3).toList(growable: false),
    );
  }

  /// 方向惩罚：调头超过 70° 的路线加一大笔虚拟距离，
  /// 只在「所有方向都不顺」时才退化成纯最短。
  static const double kUphillPenaltyMeters = 400;

  double _headingScore(CampusRoute route, double heading) {
    final initial = _bearingOf(route.polyline);
    if (initial.isNaN) return route.distanceMeters;
    var delta = (initial - heading) % 360;
    if (delta > 180) delta -= 360;
    if (delta < -180) delta += 360;
    return route.distanceMeters + (delta.abs() > 70 ? kUphillPenaltyMeters : 0);
  }

  /// 在候选路段上插入临时起点，再复用普通算路。
  CampusRouteResult _routeFromCandidate({
    required String toNodeId,
    required CampusSnapCandidate candidate,
    required Set<String> blockedEdgeIds,
    String? forcedNeighbor,
  }) {
    const virtualId = '__here__';
    final edge = candidate.edge;
    final geometry = RouteGeometry(edge.points);
    final along = candidate.projection.alongMeters;

    final nodes = Map<String, CampusNode>.of(graph.nodes)
      ..[virtualId] = CampusNode(
        nodeId: virtualId,
        kind: CampusNodeKind.other,
        name: '当前位置',
        point: candidate.projection.point,
      );
    final edges = Map<String, CampusEdge>.of(graph.edges);

    void addVirtual(String towards, List<LatLng> points) {
      // 长度为 0 的片段（正好站在端点）直接丢弃，通行由原路段承担。
      if (points.length < 2) return;
      final id = '$virtualId>$towards';
      edges[id] = CampusEdge(
        edgeId: id,
        from: virtualId,
        to: towards,
        direction: CampusDirection.forward,
        access: CampusAccess.open,
        points: points,
        source: 'virtual-start',
      );
    }

    if (edge.allowsForward &&
        (forcedNeighbor == null || forcedNeighbor == edge.to)) {
      addVirtual(edge.to, geometry.sliceFrom(along));
    }
    if (edge.allowsBackward &&
        (forcedNeighbor == null || forcedNeighbor == edge.from)) {
      addVirtual(
        edge.from,
        geometry.sliceTo(along).reversed.toList(growable: false),
      );
    }

    final temp = CampusGraphData(
      schemaVersion: graph.schemaVersion,
      dataVersion: graph.dataVersion,
      surveyedOn: graph.surveyedOn,
      note: graph.note,
      places: graph.places,
      nodes: nodes,
      edges: edges,
    );

    // 指定了出发方向时，把这条路段本身禁掉：否则在路段末端会原地折返，
    // 算出「先往前十米再掉头」的假最优。
    final innerBlocked = forcedNeighbor == null
        ? blockedEdgeIds
        : {...blockedEdgeIds, edge.edgeId};

    return CampusRouter(temp,
            walkSpeedMetersPerSecond: walkSpeedMetersPerSecond)
        .route(
      fromNodeId: virtualId,
      toNodeId: toNodeId,
      blockedEdgeIds: innerBlocked,
    );
  }

  /// 按相邻路段的进出方向生成左右转/直行提示。
  /// 同一条弯道上的形状折点只在路段内部消化，不单独成步。
  List<CampusStep> _buildSteps({
    required CampusNode from,
    required CampusNode to,
    required List<({CampusEdge edge, bool forward})> legs,
  }) {
    final steps = <CampusStep>[];
    var prevBearing = double.nan;

    for (var i = 0; i < legs.length; i++) {
      final leg = legs[i];
      final pts = leg.edge.pointsAlong(forward: leg.forward);
      final outBearing = _bearingOf(pts);
      final endNodeId = leg.forward ? leg.edge.to : leg.edge.from;
      final endNode = graph.nodes[endNodeId];
      final isLast = i == legs.length - 1;
      final landmark = isLast
          ? to.name
          : endNode?.name == endNodeId
              ? null
              : endNode?.name;

      final turn =
          i == 0 ? CampusTurn.depart : _classify(prevBearing, outBearing);
      final meters = leg.edge.lengthMeters;

      String instruction;
      if (i == 0) {
        instruction = '从${from.name}出发，沿路步行约 ${_metersText(meters)}';
      } else if (turn == CampusTurn.straight) {
        instruction = '继续直行约 ${_metersText(meters)}';
      } else {
        instruction = '${_actionText(turn)}，步行约 ${_metersText(meters)}';
      }
      if (!isLast && landmark != null && landmark.isNotEmpty) {
        instruction = '$instruction，经过$landmark';
      }

      steps.add(CampusStep(
        turn: turn,
        instruction: instruction,
        meters: meters,
        point: pts.first,
        landmark: landmark,
      ));
      prevBearing = _bearingOf(pts, last: true);
    }

    final note = (to.note ?? '').trim();
    steps.add(CampusStep(
      turn: CampusTurn.arrive,
      instruction: note.isEmpty ? '到达${to.name}' : '到达${to.name}。$note',
      meters: 0,
      point: to.point,
      landmark: to.name,
    ));
    return steps;
  }

  static String _actionText(CampusTurn turn) => switch (turn) {
        CampusTurn.depart => '向前',
        CampusTurn.straight => '继续直行',
        CampusTurn.slightLeft => '稍向左',
        CampusTurn.slightRight => '稍向右',
        CampusTurn.left => '左转',
        CampusTurn.right => '右转',
        CampusTurn.uturn => '掉头',
        CampusTurn.arrive => '到达',
      };

  static String _metersText(double meters) {
    if (meters < 10) return '${meters.round()} 米';
    return '${(meters / 5).round() * 5} 米';
  }

  /// 前后两段的方位差 → 动作。阈值集中在这里，方便按实走结果调。
  static CampusTurn _classify(double incoming, double outgoing) {
    if (incoming.isNaN) return CampusTurn.straight;
    var delta = (outgoing - incoming) % 360;
    if (delta > 180) delta -= 360;
    if (delta < -180) delta += 360;
    final d = delta.abs();
    if (d <= 22) return CampusTurn.straight;
    if (d <= 55) {
      return delta > 0 ? CampusTurn.slightRight : CampusTurn.slightLeft;
    }
    if (d <= 135) return delta > 0 ? CampusTurn.right : CampusTurn.left;
    return CampusTurn.uturn;
  }

  /// 取折线的首段或末段方位角。
  static double _bearingOf(List<LatLng> pts, {bool last = false}) {
    if (pts.length < 2) return double.nan;
    if (last) {
      // 末段可能只有很短一截，往前找第一个距离够的点，避免抖动。
      for (var i = pts.length - 2; i >= 0; i--) {
        if (distanceMeters(pts[i], pts.last) > 0.5) {
          return bearingDegrees(pts[i], pts.last);
        }
      }
      return double.nan;
    }
    for (var i = 1; i < pts.length; i++) {
      if (distanceMeters(pts.first, pts[i]) > 0.5) {
        return bearingDegrees(pts.first, pts[i]);
      }
    }
    return double.nan;
  }
}

/// 简化写法：把一条路线的折线拆成地图上的方向箭头位置。
/// 每 [spacingMeters] 取一点，避免箭头糊成一片。
List<({LatLng point, double bearing})> directionArrows(
  List<LatLng> polyline, {
  double spacingMeters = 55,
}) {
  final result = <({LatLng point, double bearing})>[];
  if (polyline.length < 2) return result;
  var accumulated = 0.0;
  var next = spacingMeters / 2;
  for (var i = 1; i < polyline.length; i++) {
    final a = polyline[i - 1];
    final b = polyline[i];
    final seg = distanceMeters(a, b);
    if (seg <= 0) continue;
    while (accumulated + seg >= next) {
      final t = (next - accumulated) / seg;
      result.add((
        point: LatLng(
          a.latitude + (b.latitude - a.latitude) * t,
          a.longitude + (b.longitude - a.longitude) * t,
        ),
        bearing: bearingDegrees(a, b),
      ));
      next += spacingMeters;
    }
    accumulated += seg;
  }
  return result;
}

/// 供 UI 用：把米数转成「约 N 分钟」。
String walkTimeText(double meters, {double speed = 1.25}) {
  final minutes = meters / speed / 60;
  if (minutes < 1) return '不到 1 分钟';
  return '约 ${math.max(1, minutes.round())} 分钟';
}
