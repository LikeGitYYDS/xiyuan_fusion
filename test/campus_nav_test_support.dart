import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:latlong2/latlong.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_graph.dart';
import 'package:xiyuan_pocket/services/campus_navigation/campus_router.dart';
import 'package:xiyuan_pocket/services/campus_navigation/location_source.dart';
import 'package:xiyuan_pocket/services/campus_navigation/nav_controller.dart';

Future<String> loadSyntheticCampusGraph() =>
    File('test/fixtures/campus_graph_synthetic.geojson').readAsString();

/// 测试用定位源：不碰平台通道，能数清「有几个订阅还活着」。
class FakeLocationSource implements CampusLocationSource {
  FakeLocationSource(this.state);

  CampusLocationState state;

  /// `watch()` 被调用几次（每次开始/恢复导航应加 1）。
  int watchCalls = 0;

  /// 当前活着的监听者数量。退出导航、切后台后必须是 0。
  int activeListeners = 0;

  int disposes = 0;
  bool openedAppSettings = false;

  late final StreamController<CampusFix> _controller =
      StreamController<CampusFix>.broadcast(
    onListen: () => activeListeners++,
    onCancel: () => activeListeners--,
  );

  @override
  bool get supported => state != CampusLocationState.unsupported;

  @override
  Future<CampusLocationState> ensurePermission({bool request = true}) async =>
      state;

  @override
  Future<bool> openAppSettings() async {
    openedAppSettings = true;
    return true;
  }

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Stream<CampusFix> watch() {
    watchCalls++;
    return _controller.stream;
  }

  void push(CampusFix fix) => _controller.add(fix);

  @override
  Future<void> dispose() async {
    disposes++;
    await _controller.close();
  }
}

/// 一条走测轨迹（`tools/walk_tracks/*.json`）。
///
/// 与模拟器回放用的是同一份轨迹：同一条数据既能人工回放，
/// 也能进 CI，避免「测试里是一条路、手机上又是另一条路」。
class WalkTrack {
  WalkTrack._(this.name, this.note, this.startedAt, this.fixes);

  final String name;
  final String note;
  final DateTime startedAt;
  final List<CampusFix> fixes;

  static WalkTrack load(String name) {
    final file = File('tools/walk_tracks/$name.json');
    if (!file.existsSync()) {
      throw StateError('缺少轨迹 $name，先跑 python tools/gen_walk_tracks.py');
    }
    final map = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final startedAt = DateTime.parse(map['startedAt'] as String);
    final points = (map['points'] as List).cast<Map<String, dynamic>>();
    return WalkTrack._(
      name,
      '${map['note'] ?? ''}',
      startedAt,
      [
        for (final p in points)
          CampusFix(
            point: LatLng(
              (p['lat'] as num).toDouble(),
              (p['lon'] as num).toDouble(),
            ),
            accuracy: (p['accuracy'] as num).toDouble(),
            timestamp:
                startedAt.add(Duration(seconds: (p['t'] as num).toInt())),
            heading: (p['heading'] as num?)?.toDouble(),
            speed: (p['speed'] as num?)?.toDouble(),
          ),
      ],
    );
  }
}

/// 把「图 + 路线 + 假定位源 + 可拨的钟」拼在一起，测试里只说场景。
class NavHarness {
  NavHarness(
    this.graph,
    this.route, {
    CampusLocationState state = CampusLocationState.granted,
  }) {
    source = FakeLocationSource(state);
    nav = CampusNavController(
      graph: graph,
      route: route,
      source: source,
      clock: () => now,
    );
  }

  final CampusGraphData graph;
  final CampusRoute route;
  late final FakeLocationSource source;
  late final CampusNavController nav;

  /// 虚拟时钟。喂轨迹时跟着样本时间走，这样「过期样本」才有意义。
  DateTime now = DateTime(2026, 11, 22, 8);

  Future<void> feed(WalkTrack track) async {
    for (final fix in track.fixes) {
      now = fix.timestamp;
      await nav.handleFix(fix);
      if (nav.phase == NavPhase.arrived || nav.phase == NavPhase.ended) break;
    }
  }

  void dispose() => nav.dispose();
}
