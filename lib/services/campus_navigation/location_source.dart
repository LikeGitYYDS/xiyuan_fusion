import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator_android/geolocator_android.dart';
import 'package:latlong2/latlong.dart';

/// 一帧定位。控制器只认这个结构，不认平台类型，
/// 所以同一套逻辑既能被真机驱动，也能被回放轨迹驱动。
class CampusFix {
  const CampusFix({
    required this.point,
    required this.accuracy,
    required this.timestamp,
    this.heading,
    this.speed,
    this.mocked = false,
  });

  final LatLng point;

  /// 水平精度半径（米）。数值越小越可信。
  final double accuracy;

  /// 卫星定位时间。用它算样本年龄，不是收到的时间。
  final DateTime timestamp;

  /// 行进方向（度，正北 0，顺时针）。系统没给时为 null。
  final double? heading;

  /// 速度（m/s）。系统没给时为 null。
  final double? speed;

  /// 模拟位置（开发者选项 / 模拟器）。只做记录，不改变导航行为。
  final bool mocked;
}

/// 定位可用状态。拒绝和「永久拒绝」要分开处理：
/// 前者还能再弹一次系统对话框，后者只能引导去设置。
enum CampusLocationState {
  granted,
  approximate,
  denied,
  deniedForever,
  serviceOff,
  unsupported,
}

/// 定位适配器。界面只跟它打交道，测试可以塞一个假实现。
abstract class CampusLocationSource {
  bool get supported;

  /// 检查（必要时申请）定位权限，并确认系统定位开关。
  Future<CampusLocationState> ensurePermission({bool request = true});

  Future<bool> openAppSettings();

  Future<bool> openLocationSettings();

  /// 位置流。取消订阅必须真正停掉底层监听（否则退出导航还在耗电）。
  Stream<CampusFix> watch();

  Future<void> dispose();
}

/// Android 前台定位实现。
///
/// 用 geolocator_android 的实例而不是 geolocator 门面：门包会把
/// apple/web/windows 实现也注册进来，而本项目的定位只用于前台 Android。
class AndroidLocationSource implements CampusLocationSource {
  AndroidLocationSource({GeolocatorAndroid? geolocator})
      : _geolocator = geolocator ?? GeolocatorAndroid();

  final GeolocatorAndroid _geolocator;

  StreamController<CampusFix>? _controller;
  StreamSubscription<Position>? _positionSub;

  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<CampusLocationState> ensurePermission({bool request = true}) async {
    if (!supported) return CampusLocationState.unsupported;
    try {
      if (!await _geolocator.isLocationServiceEnabled()) {
        return CampusLocationState.serviceOff;
      }
      var permission = await _geolocator.checkPermission();
      if (permission == LocationPermission.denied && request) {
        permission = await _geolocator.requestPermission();
      }
      switch (permission) {
        case LocationPermission.denied:
          return CampusLocationState.denied;
        case LocationPermission.deniedForever:
          return CampusLocationState.deniedForever;
        case LocationPermission.unableToDetermine:
          return CampusLocationState.denied;
        case LocationPermission.whileInUse:
        case LocationPermission.always:
          // Android 12+ 只给「大致位置」时权限同样是 whileInUse，
          // 要再查一次精度状态才知道该不该提示精度不够。
          return await _accuracyState();
      }
    } catch (_) {
      // 系统接口异常（缺 Play 服务、厂商裁剪）按不支持处理，
      // 界面会退回「手选起点看逐段路线」，不会卡在白屏。
      return CampusLocationState.unsupported;
    }
  }

  Future<CampusLocationState> _accuracyState() async {
    try {
      final status = await _geolocator.getLocationAccuracy();
      return status == LocationAccuracyStatus.reduced
          ? CampusLocationState.approximate
          : CampusLocationState.granted;
    } catch (_) {
      // 低版本 Android 没有这个查询，按精确处理。
      return CampusLocationState.granted;
    }
  }

  @override
  Stream<CampusFix> watch() {
    if (!supported) return const Stream<CampusFix>.empty();
    final existing = _controller;
    if (existing != null) return existing.stream;

    late final StreamController<CampusFix> controller;
    var hasLiveFix = false;
    controller = StreamController<CampusFix>.broadcast(
      onListen: () {
        _positionSub = _geolocator
            .getPositionStream(
          locationSettings: AndroidSettings(
            // 由 Android 系统选择可用的定位提供者。
            forceLocationManager: true,
            accuracy: LocationAccuracy.high,
            distanceFilter: 0,
            intervalDuration: const Duration(seconds: 1),
          ),
        )
            .listen((position) {
          hasLiveFix = true;
          controller.add(_toFix(position));
        }, onError: controller.addError, onDone: controller.close);
        unawaited(_geolocator
            .getLastKnownPosition(forceLocationManager: true)
            .then((position) {
          if (position != null &&
              !hasLiveFix &&
              identical(_controller, controller) &&
              !controller.isClosed) {
            controller.add(_toFix(position));
          }
        }).catchError((Object _) {
          // 缓存可能为空或不可用，实时定位仍在继续。
        }));
      },
      onCancel: () {
        if (!identical(_controller, controller)) return;
        _controller = null;
        unawaited(_stopPlatformStream());
        unawaited(controller.close());
      },
    );
    _controller = controller;
    return controller.stream;
  }

  CampusFix _toFix(Position p) => CampusFix(
        point: LatLng(p.latitude, p.longitude),
        // geolocator_android 4.6.2 的 AndroidPosition 保留精度数值，
        // 但未转发 hasAccuracy。缺少精度时数值默认为 0。
        accuracy: p.accuracy.isFinite && p.accuracy > 0 ? p.accuracy : 100,
        timestamp: p.timestamp,
        heading: p.heading >= 0 ? p.heading : null,
        speed: p.speed >= 0 ? p.speed : null,
        mocked: p.isMocked,
      );

  Future<void> _stopPlatformStream() async {
    final sub = _positionSub;
    _positionSub = null;
    await sub?.cancel();
  }

  @override
  Future<bool> openAppSettings() async {
    if (!supported) return false;
    try {
      return await _geolocator.openAppSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openLocationSettings() async {
    if (!supported) return false;
    try {
      return await _geolocator.openLocationSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    await _stopPlatformStream();
    final controller = _controller;
    _controller = null;
    await controller?.close();
  }
}

/// 不支持的平台（Windows 桌面）用它，界面据此隐藏「开始步行」。
class UnsupportedLocationSource implements CampusLocationSource {
  const UnsupportedLocationSource();

  @override
  bool get supported => false;

  @override
  Future<CampusLocationState> ensurePermission({bool request = true}) async =>
      CampusLocationState.unsupported;

  @override
  Future<bool> openAppSettings() async => false;

  @override
  Future<bool> openLocationSettings() async => false;

  @override
  Stream<CampusFix> watch() => const Stream<CampusFix>.empty();

  @override
  Future<void> dispose() async {}
}
