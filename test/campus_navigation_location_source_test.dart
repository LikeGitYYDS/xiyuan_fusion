import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_android/geolocator_android.dart';
import 'package:xiyuan_pocket/services/campus_navigation/location_source.dart';

class _TestGeolocator extends GeolocatorAndroid {
  LocationSettings? settings;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    settings = locationSettings;
    const coordinates = {'latitude': 31.59, 'longitude': 120.4575254};
    return Stream.fromIterable([
      AndroidPosition.fromMap({...coordinates, 'accuracy': 5.0}),
      AndroidPosition.fromMap(coordinates),
    ]);
  }
}

void main() {
  test('系统定位流保留有效精度，并将缺失精度视为低质量', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final geolocator = _TestGeolocator();
    final source = AndroidLocationSource(geolocator: geolocator);
    addTearDown(source.dispose);

    final fixes = await source.watch().take(2).toList();

    final settings = geolocator.settings as AndroidSettings;
    expect(settings.forceLocationManager, isTrue);
    expect(settings.distanceFilter, 0);
    expect(fixes.map((fix) => fix.accuracy), [5.0, 100.0]);
  });
}
