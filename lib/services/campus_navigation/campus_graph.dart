import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// 校园步行路网：模型、GeoJSON 解析与发布前校验。
///
/// 数据约定见 `docs/ANDROID_CAMPUS_NAVIGATION.md`：
/// 坐标一律 `[经度, 纬度]`（RFC 7946），进模型时统一构造 `LatLng(纬度, 经度)`。
/// 本文件是纯 Dart，不依赖 Flutter，可被单元测试直接驱动。

/// 当前支持的 schema 版本。数据结构一改就要加 1，旧包解新数据时直接拒绝。
const int kCampusSchemaVersion = 1;

/// 路段通行状态。
enum CampusAccess {
  /// 路网中可用于步行规划的路段。
  open,

  /// 施工封闭 / 已废弃。
  closed,

  /// 门禁、限时开放等无法确定的情况——一律按不可通行处理，
  /// 避免把学生导航到进不去的路上。
  restricted;

  static CampusAccess parse(Object? raw) {
    switch (raw) {
      case 'open':
        return CampusAccess.open;
      case 'closed':
        return CampusAccess.closed;
      case 'restricted':
        return CampusAccess.restricted;
      default:
        throw FormatException('未知的 access 取值：$raw');
    }
  }
}

/// 步行方向。`forward` 表示仅 from→to，`backward` 表示仅 to→from。
enum CampusDirection {
  both,
  forward,
  backward;

  static CampusDirection parse(Object? raw) {
    switch (raw) {
      case 'both':
        return CampusDirection.both;
      case 'forward':
        return CampusDirection.forward;
      case 'backward':
        return CampusDirection.backward;
      default:
        throw FormatException('未知的 direction 取值：$raw');
    }
  }
}

/// 节点类型。入口节点额外带 `placeId` 与现场说明。
enum CampusNodeKind {
  junction,
  entrance,
  approach,
  other;

  static CampusNodeKind parse(Object? raw) {
    switch (raw) {
      case 'junction':
        return CampusNodeKind.junction;
      case 'entrance':
        return CampusNodeKind.entrance;
      case 'approach':
        return CampusNodeKind.approach;
      default:
        // 将来可能出现「台阶口」「桥上/桥下」，不认识的按普通节点处理，
        // 不影响算路，只在数据校验里给一条提示。
        return CampusNodeKind.other;
    }
  }
}

/// 路口或入口。
class CampusNode {
  const CampusNode({
    required this.nodeId,
    required this.kind,
    required this.name,
    required this.point,
    this.placeId,
    this.note,
  });

  final String nodeId;
  final CampusNodeKind kind;
  final String name;
  final LatLng point;

  /// 入口所属建筑；路口为 null。
  final String? placeId;

  /// 入口的现场说明（门牌、朝向、显眼地标、开放时间）。
  final String? note;

  bool get isEntrance => kind == CampusNodeKind.entrance;

  bool get isDestination => isEntrance || kind == CampusNodeKind.approach;
}

/// 步行路段。
class CampusEdge {
  CampusEdge({
    required this.edgeId,
    required this.from,
    required this.to,
    required this.direction,
    required this.access,
    required this.points,
    this.verifiedOn,
    this.source,
  }) : _lengthMeters = _polylineLength(points);

  final String edgeId;
  final String from;
  final String to;
  final CampusDirection direction;
  final CampusAccess access;

  /// 沿路折线，首尾与 [from] / [to] 节点吻合。
  final List<LatLng> points;

  final String? verifiedOn;
  final String? source;

  final double _lengthMeters;

  /// 路径成本：折线累计米数。
  double get lengthMeters => _lengthMeters;

  bool get allowsForward =>
      access == CampusAccess.open &&
      (direction == CampusDirection.both ||
          direction == CampusDirection.forward);

  bool get allowsBackward =>
      access == CampusAccess.open &&
      (direction == CampusDirection.both ||
          direction == CampusDirection.backward);

  /// 按行进方向取折线，反向时翻转，保证几何与走的方向一致。
  List<LatLng> pointsAlong({required bool forward}) =>
      forward ? points : points.reversed.toList(growable: false);
}

/// 地点分区。全校地图按这个给建筑上色、给搜索分组。
///
/// 数据里写 code（teaching/living/...），界面用 label 显示；
/// 认不出的 code 归到 [other]，不拦发布。
enum CampusRegion {
  teaching('teaching', '教学区'),
  research('research', '科研区'),
  living('living', '生活区'),
  sports('sports', '运动区'),
  service('service', '服务设施'),
  gate('gate', '校门'),
  other('other', '其他');

  const CampusRegion(this.code, this.label);

  final String code;
  final String label;

  static CampusRegion parse(Object? raw) {
    final code = raw is String ? raw.trim() : '';
    for (final r in values) {
      if (r.code == code) return r;
    }
    return other;
  }
}

/// 地面上不需要导航的要素：水体、绿地、运动场、广场。
/// 只参与绘制，不参与算路。
enum CampusAreaKind {
  campus('campus'),
  water('water'),
  green('green'),
  sports('sports'),
  plaza('plaza');

  const CampusAreaKind(this.code);

  final String code;

  static CampusAreaKind parse(Object? raw) {
    final code = raw is String ? raw.trim() : '';
    for (final k in values) {
      if (k.code == code) return k;
    }
    return green;
  }
}

/// 地物面（湖、草坪、操场、广场）。绘制用，不参与导航。
class CampusArea {
  const CampusArea({
    required this.areaId,
    required this.kind,
    required this.name,
    required this.points,
  });

  final String areaId;
  final CampusAreaKind kind;
  final String? name;

  /// 多边形顶点（不闭合，首尾不重复）。
  final List<LatLng> points;
}

/// 地点（建筑）。一个建筑可对应多个入口。
class CampusPlace {
  const CampusPlace({
    required this.placeId,
    required this.name,
    required this.aliases,
    required this.category,
    required this.entranceIds,
    required this.outline,
    this.region = CampusRegion.other,
    this.heightMeters = 12,
  });

  final String placeId;
  final String name;
  final List<String> aliases;
  final String category;
  final List<String> entranceIds;

  /// 建筑轮廓（闭合多边形）。没有轮廓时为空表，只靠入口点显示。
  final List<LatLng> outline;

  /// 分区，决定配色与搜索分组。
  final CampusRegion region;

  /// 楼高（米）。3D 视图按它拉伸；数据里没写就按 12 米（约 4 层）估。
  final double heightMeters;

  bool get hasOutline => outline.length >= 3;

  /// 轮廓质心，没有轮廓时返回 null。只用于放建筑名标签。
  LatLng? get center {
    if (!hasOutline) return null;
    var lat = 0.0;
    var lon = 0.0;
    for (final p in outline) {
      lat += p.latitude;
      lon += p.longitude;
    }
    return LatLng(lat / outline.length, lon / outline.length);
  }
}

/// 一条校验结果。`fatal` 为 true 时该数据包不允许发布。
class CampusGraphIssue {
  const CampusGraphIssue({
    required this.code,
    required this.message,
    this.fatal = true,
  });

  final String code;
  final String message;
  final bool fatal;

  @override
  String toString() => '[${fatal ? '错误' : '提示'}] $code: $message';
}

/// 数据包结构不合法（存在 fatal 问题），解析即失败。
class CampusGraphException implements Exception {
  CampusGraphException(this.issues);

  final List<CampusGraphIssue> issues;

  String get summary => issues.map((e) => e.message).join('；');

  @override
  String toString() => 'CampusGraphException($summary)';
}

/// 一份完整的路网数据包。
class CampusGraphData {
  CampusGraphData({
    required this.schemaVersion,
    required this.dataVersion,
    required this.surveyedOn,
    required this.places,
    required this.nodes,
    required this.edges,
    this.areas = const {},
    this.note,
    this.attribution,
    this.attributionUrl,
    this.defaultStartNodeId,
    this.issues = const [],
  });

  final int schemaVersion;
  final String dataVersion;
  final String? surveyedOn;
  final String? note;
  final String? attribution;
  final String? attributionUrl;

  /// 试点默认出发地（通常是最容易被找到的那个门，比如图书馆东门）。
  /// 课表「带我去」只给了终点，起点就用它，用户随时可改。
  /// 数据里不写就退回「第一个可通行入口」，不猜楼名。
  final String? defaultStartNodeId;

  final Map<String, CampusPlace> places;
  final Map<String, CampusNode> nodes;
  final Map<String, CampusEdge> edges;

  /// 水体、绿地、操场等面要素。只用于绘制，不参与算路。
  final Map<String, CampusArea> areas;

  /// 按分区归类的地点（只含有轮廓的），界面列表直接用。
  Map<CampusRegion, List<CampusPlace>> get placesByRegion {
    final map = <CampusRegion, List<CampusPlace>>{};
    for (final p in places.values) {
      map.putIfAbsent(p.region, () => <CampusPlace>[]).add(p);
    }
    for (final list in map.values) {
      list.sort((a, b) => a.name.compareTo(b.name));
    }
    return map;
  }

  /// 非致命提示（入口暂不可达、未知节点类型等），界面上可折叠展示。
  final List<CampusGraphIssue> issues;

  /// 可选校门和楼外到达点，按名称排序。
  List<CampusNode> get entrances {
    final list = nodes.values.where((n) => n.isDestination).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return list;
  }

  CampusPlace? placeOf(CampusNode node) =>
      node.placeId == null ? null : places[node.placeId];

  /// 数据里指定的默认出发地；没指定或节点不存在时为 null。
  CampusNode? get defaultStart =>
      defaultStartNodeId == null ? null : nodes[defaultStartNodeId];

  /// 建筑的可用入口；未收录或入口缺失时返回空表。
  List<CampusNode> entrancesOfPlace(String placeId) =>
      places[placeId]
          ?.entranceIds
          .map((id) => nodes[id])
          .whereType<CampusNode>()
          .toList(growable: false) ??
      const [];

  /// 与某节点相连的开放路段（双向遍历）。
  Iterable<CampusEdge> openEdgesAt(String nodeId) => edges.values.where(
        (e) =>
            (e.from == nodeId && e.allowsForward) ||
            (e.to == nodeId && e.allowsBackward),
      );

  /// 数据包的地理包围盒，用于首次进入时定位相机。
  /// 不直接返回 flutter_map 的 LatLngBounds，保持本文件与渲染层解耦。
  CampusBounds get bounds {
    final pts = <LatLng>[
      ...nodes.values.map((n) => n.point),
      ...places.values.where((p) => p.hasOutline).expand((p) => p.outline),
      ...areas.values.expand((a) => a.points),
    ];
    if (pts.isEmpty) return const CampusBounds(0, 0, 0, 0);
    var minLat = pts.first.latitude, maxLat = pts.first.latitude;
    var minLon = pts.first.longitude, maxLon = pts.first.longitude;
    for (final p in pts) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLon = math.min(minLon, p.longitude);
      maxLon = math.max(maxLon, p.longitude);
    }
    return CampusBounds(minLat, maxLat, minLon, maxLon);
  }

  /// 解析 GeoJSON。存在 fatal 问题时抛 [CampusGraphException]。
  static CampusGraphData parse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (e) {
      throw CampusGraphException([
        CampusGraphIssue(
            code: 'bad_json', message: '路网文件不是合法 JSON：${e.message}'),
      ]);
    }
    if (decoded is! Map<String, dynamic>) {
      throw CampusGraphException(const [
        CampusGraphIssue(
            code: 'bad_root', message: '路网文件根节点必须是 FeatureCollection'),
      ]);
    }
    return parseMap(decoded);
  }

  static CampusGraphData parseMap(Map<String, dynamic> root) {
    final issues = <CampusGraphIssue>[];

    if (root['type'] != 'FeatureCollection') {
      issues.add(const CampusGraphIssue(
          code: 'bad_root', message: '根节点 type 必须是 FeatureCollection'));
    }
    final schema = root['schemaVersion'];
    if (schema is! int) {
      issues.add(const CampusGraphIssue(
          code: 'schema_missing', message: '缺少 schemaVersion'));
    } else if (schema != kCampusSchemaVersion) {
      issues.add(CampusGraphIssue(
        code: 'schema_unsupported',
        message: '路网 schemaVersion=$schema，当前版本只支持 $kCampusSchemaVersion',
      ));
    }

    final places = <String, CampusPlace>{};
    final nodes = <String, CampusNode>{};
    final edges = <String, CampusEdge>{};
    final areas = <String, CampusArea>{};

    final features = root['features'];
    if (features is! List) {
      issues.add(const CampusGraphIssue(
          code: 'features_missing', message: 'features 必须是数组'));
      throw CampusGraphException(issues);
    }

    for (var i = 0; i < features.length; i++) {
      final feature = features[i];
      if (feature is! Map<String, dynamic>) {
        issues.add(CampusGraphIssue(
            code: 'feature_invalid', message: '第 ${i + 1} 个要素不是对象'));
        continue;
      }
      final props = feature['properties'];
      final geometry = feature['geometry'];
      if (props is! Map<String, dynamic> || geometry is! Map<String, dynamic>) {
        issues.add(CampusGraphIssue(
            code: 'feature_invalid',
            message: '第 ${i + 1} 个要素缺少 properties / geometry'));
        continue;
      }
      final type = props['featureType'];
      try {
        switch (type) {
          case 'place':
            final place = _parsePlace(props, geometry);
            if (places.containsKey(place.placeId)) {
              issues.add(CampusGraphIssue(
                  code: 'duplicate_id', message: '地点编号重复：${place.placeId}'));
            } else {
              places[place.placeId] = place;
            }
            break;
          case 'node':
            final node = _parseNode(props, geometry);
            if (nodes.containsKey(node.nodeId)) {
              issues.add(CampusGraphIssue(
                  code: 'duplicate_id', message: '节点编号重复：${node.nodeId}'));
            } else {
              nodes[node.nodeId] = node;
              if (node.kind == CampusNodeKind.other) {
                issues.add(CampusGraphIssue(
                  code: 'node_kind_unknown',
                  message: '节点 ${node.nodeId} 的类型无法识别，按普通路口处理',
                  fatal: false,
                ));
              }
            }
            break;
          case 'area':
            final area = _parseArea(props, geometry);
            if (areas.containsKey(area.areaId)) {
              issues.add(CampusGraphIssue(
                  code: 'duplicate_id', message: '地物编号重复：${area.areaId}'));
            } else {
              areas[area.areaId] = area;
            }
            break;
          case 'edge':
            final edge = _parseEdge(props, geometry);
            if (edges.containsKey(edge.edgeId)) {
              issues.add(CampusGraphIssue(
                  code: 'duplicate_id', message: '路段编号重复：${edge.edgeId}'));
            } else {
              edges[edge.edgeId] = edge;
            }
            break;
          default:
            issues.add(CampusGraphIssue(
              code: 'feature_type_unknown',
              message: '第 ${i + 1} 个要素的 featureType=$type 无法识别，已跳过',
              fatal: false,
            ));
        }
      } on FormatException catch (e) {
        issues.add(CampusGraphIssue(
            code: 'feature_malformed',
            message: '第 ${i + 1} 个要素字段不完整：${e.message}'));
      }
    }

    issues.addAll(_validateTopology(places, nodes, edges));

    final defaultStart = root['defaultStartNodeId'] as String?;
    if (defaultStart != null && !nodes.containsKey(defaultStart)) {
      issues.add(CampusGraphIssue(
        code: 'default_start_missing',
        message: '默认出发地 $defaultStart 不在节点表里，已忽略',
        fatal: false,
      ));
    }

    if (issues.any((e) => e.fatal)) {
      throw CampusGraphException(issues);
    }

    return CampusGraphData(
      schemaVersion: schema as int,
      dataVersion: '${root['dataVersion'] ?? '未知版本'}',
      surveyedOn: root['surveyedOn'] as String?,
      note: root['note'] as String?,
      attribution: root['attribution'] as String?,
      attributionUrl: root['attributionUrl'] as String?,
      defaultStartNodeId:
          defaultStart != null && nodes.containsKey(defaultStart)
              ? defaultStart
              : null,
      places: places,
      nodes: nodes,
      edges: edges,
      areas: areas,
      issues: List.unmodifiable(issues),
    );
  }

  /// 跨要素的一致性检查：端点、零长度、坐标范围、入口可达性。
  static List<CampusGraphIssue> _validateTopology(
    Map<String, CampusPlace> places,
    Map<String, CampusNode> nodes,
    Map<String, CampusEdge> edges,
  ) {
    final issues = <CampusGraphIssue>[];

    // 1. 路段的两个端点必须存在，且几何首尾要落到声明的节点上。
    for (final edge in edges.values) {
      final from = nodes[edge.from];
      final to = nodes[edge.to];
      if (from == null || to == null) {
        issues.add(CampusGraphIssue(
          code: 'edge_endpoint_missing',
          message: '路段 ${edge.edgeId} 引用了不存在的节点：'
              '${from == null ? edge.from : ''}${to == null ? ' ${edge.to}' : ''}',
        ));
        continue;
      }
      if (edge.points.length < 2 || edge.lengthMeters < 0.5) {
        issues.add(CampusGraphIssue(
          code: 'edge_zero_length',
          message: '路段 ${edge.edgeId} 长度为零或折点不足',
        ));
        continue;
      }
      final headErr = distanceMeters(edge.points.first, from.point);
      final tailErr = distanceMeters(edge.points.last, to.point);
      if (headErr > kEdgeEndpointToleranceMeters ||
          tailErr > kEdgeEndpointToleranceMeters) {
        issues.add(CampusGraphIssue(
          code: 'edge_endpoint_mismatch',
          message: '路段 ${edge.edgeId} 的折线首尾与节点 ${edge.from}/${edge.to} '
              '相差 ${headErr.toStringAsFixed(1)}m / ${tailErr.toStringAsFixed(1)}m，'
              '超过 ${kEdgeEndpointToleranceMeters.toStringAsFixed(0)}m',
        ));
      }
    }

    // 2. 坐标范围：能落到经纬度合法区间，且不是明显的坑（0,0）。
    for (final node in nodes.values) {
      if (!_isPlausible(node.point)) {
        issues.add(CampusGraphIssue(
          code: 'bad_coordinate',
          message:
              '节点 ${node.nodeId} 坐标超出范围：${node.point.latitude}, ${node.point.longitude}',
        ));
      }
    }
    for (final place in places.values) {
      for (final p in place.outline) {
        if (!_isPlausible(p)) {
          issues.add(CampusGraphIssue(
            code: 'bad_coordinate',
            message:
                '地点 ${place.placeId} 轮廓坐标超出范围：${p.latitude}, ${p.longitude}',
          ));
          break;
        }
      }
    }

    // 3. 建筑的入口编号必须能对上节点。
    for (final place in places.values) {
      if (place.entranceIds.isEmpty) {
        issues.add(CampusGraphIssue(
          code: 'place_without_entrance',
          message: '地点 ${place.name} 没有登记入口，无法导航',
          fatal: false,
        ));
      }
      for (final id in place.entranceIds) {
        if (!nodes.containsKey(id)) {
          issues.add(CampusGraphIssue(
            code: 'place_entrance_missing',
            message: '地点 ${place.name} 的入口 $id 在节点表中不存在',
          ));
        }
      }
    }

    // 4. 入口可达性：没有任何开放路段的入口，发布时要能说清「暂未收录」。
    for (final node in nodes.values.where((n) => n.isDestination)) {
      final hasOpenEdge = edges.values.any((e) =>
          (e.from == node.nodeId && e.allowsForward) ||
          (e.to == node.nodeId && e.allowsBackward));
      if (!hasOpenEdge) {
        issues.add(CampusGraphIssue(
          code: 'entrance_unreachable',
          message: '入口 ${node.name}（${node.nodeId}）没有可通行路段',
          fatal: false,
        ));
      }
    }

    return issues;
  }

  static bool _isPlausible(LatLng p) {
    if (p.latitude.abs() > 90 || p.longitude.abs() > 180) return false;
    if (p.latitude == 0 && p.longitude == 0) return false;
    return true;
  }

  static CampusPlace _parsePlace(
      Map<String, dynamic> p, Map<String, dynamic> geometry) {
    final outline = switch (geometry['type']) {
      'Polygon' => _ringToPoints(geometry['coordinates']),
      'Point' => <LatLng>[],
      _ => <LatLng>[],
    };
    final height = p['height'];
    return CampusPlace(
      placeId: _reqString(p, 'placeId'),
      name: _reqString(p, 'name'),
      aliases: _stringList(p['aliases']),
      category: '${p['category'] ?? 'unknown'}',
      entranceIds: _stringList(p['entranceIds']),
      outline: outline,
      region: CampusRegion.parse(p['region']),
      heightMeters: height is num ? height.toDouble() : 12,
    );
  }

  static CampusArea _parseArea(
      Map<String, dynamic> p, Map<String, dynamic> geometry) {
    if (geometry['type'] != 'Polygon') {
      throw const FormatException('地物 geometry 必须是 Polygon');
    }
    final points = _ringToPoints(geometry['coordinates']);
    if (points.length < 3) {
      throw const FormatException('地物至少需要三个顶点');
    }
    return CampusArea(
      areaId: _reqString(p, 'areaId'),
      kind: CampusAreaKind.parse(p['kind']),
      name: p['name'] as String?,
      points: points,
    );
  }

  static CampusNode _parseNode(
      Map<String, dynamic> p, Map<String, dynamic> geometry) {
    final coords = _pointCoords(geometry);
    return CampusNode(
      nodeId: _reqString(p, 'nodeId'),
      kind: CampusNodeKind.parse(p['kind']),
      name: '${p['name'] ?? _reqString(p, 'nodeId')}',
      point: coords,
      placeId: p['placeId'] as String?,
      note: p['note'] as String?,
    );
  }

  static CampusEdge _parseEdge(
      Map<String, dynamic> p, Map<String, dynamic> geometry) {
    if (geometry['type'] != 'LineString') {
      throw const FormatException('步行路段的 geometry 必须是 LineString');
    }
    final points = _lineToPoints(geometry['coordinates']);
    if (points.length < 2) {
      throw const FormatException('步行路段至少需要两个折点');
    }
    return CampusEdge(
      edgeId: _reqString(p, 'edgeId'),
      from: _reqString(p, 'from'),
      to: _reqString(p, 'to'),
      direction: CampusDirection.parse(p['direction']),
      access: CampusAccess.parse(p['access']),
      points: points,
      verifiedOn: p['verifiedOn'] as String?,
      source: p['source'] as String?,
    );
  }

  static String _reqString(Map<String, dynamic> p, String key) {
    final v = p[key];
    if (v is! String || v.isEmpty) {
      throw FormatException('缺少 $key');
    }
    return v;
  }

  static List<String> _stringList(Object? raw) {
    if (raw is! List) return const [];
    return raw.whereType<String>().toList(growable: false);
  }

  /// GeoJSON 坐标 → LatLng，注意顺序是 [经度, 纬度]。
  static LatLng _pointCoords(Map<String, dynamic> geometry) {
    if (geometry['type'] != 'Point') {
      throw const FormatException('节点 geometry 必须是 Point');
    }
    final c = geometry['coordinates'];
    if (c is! List || c.length < 2) {
      throw const FormatException('节点坐标必须是 [经度, 纬度]');
    }
    final lon = (c[0] as num).toDouble();
    final lat = (c[1] as num).toDouble();
    return LatLng(lat, lon);
  }

  static List<LatLng> _lineToPoints(Object? coords) {
    if (coords is! List) throw const FormatException('LineString 坐标不是数组');
    return [
      for (final c in coords)
        if (c is List && c.length >= 2)
          LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
    ];
  }

  static List<LatLng> _ringToPoints(Object? coords) {
    if (coords is! List || coords.isEmpty) return const [];
    final ring = coords.first;
    return _lineToPoints(ring);
  }
}

/// 经纬度包围盒（纯数据，渲染层自行转成地图库的类型）。
class CampusBounds {
  const CampusBounds(this.south, this.north, this.west, this.east);

  final double south;
  final double north;
  final double west;
  final double east;

  LatLng get southWest => LatLng(south, west);
  LatLng get northEast => LatLng(north, east);
  bool get isEmpty => south == north && west == east;
}

/// 路段折线首尾与声明节点的允许误差。GPS 采集点抖动通常 < 5 m。
const double kEdgeEndpointToleranceMeters = 8.0;

const Distance _distance = Distance();

/// 两点间球面距离（米）。
double distanceMeters(LatLng a, LatLng b) =>
    _distance.as(LengthUnit.Meter, a, b);

/// 折线累计长度（米）。
double _polylineLength(List<LatLng> points) {
  var sum = 0.0;
  for (var i = 1; i < points.length; i++) {
    sum += distanceMeters(points[i - 1], points[i]);
  }
  return sum;
}

/// 折线累计长度，供界面显示总长使用。
double polylineLengthMeters(List<LatLng> points) => _polylineLength(points);

/// 方位角（度，正北为 0，顺时针）。用于判断左右转。
double bearingDegrees(LatLng from, LatLng to) {
  final lat1 = from.latitude * math.pi / 180;
  final lat2 = to.latitude * math.pi / 180;
  final dLon = (to.longitude - from.longitude) * math.pi / 180;
  final y = math.sin(dLon) * math.cos(lat2);
  final x = math.cos(lat1) * math.sin(lat2) -
      math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
  final deg = math.atan2(y, x) * 180 / math.pi;
  return (deg + 360) % 360;
}
