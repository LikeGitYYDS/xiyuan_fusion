import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/mobile_ui_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('布局偏好保留排序，并补上旧版本缺少的入口', () async {
    SharedPreferences.setMockInitialValues({
      'android_mobile_ui_v1': jsonEncode({
        'navigation': [3, 2, 3, 99, 0],
        'homeSections': [1],
        'hiddenHome': [0],
        'favorites': ['campus_map'],
        'minimal': true,
      })
    });
    final prefs = MobileUiPrefs.instance;
    await prefs.ensureLoaded();
    expect(prefs.navigation, [3, 2, 0, 1, 4]);
    expect(prefs.homeSections, [1, 0]);
    expect(prefs.hiddenHome, {0});
    expect(prefs.favorites, {'campus_map'});
    expect(prefs.minimal, isTrue);
    prefs.haptics = true;
    await prefs.save();
    final storage = await SharedPreferences.getInstance();
    expect(jsonDecode(storage.getString('android_mobile_ui_v1')!)['haptics'],
        isTrue);
  });
}
