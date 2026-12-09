import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MobileUiPrefs extends ChangeNotifier {
  MobileUiPrefs._();
  static final instance = MobileUiPrefs._();
  static const _key = 'android_mobile_ui_v1';
  static const navigationLabels = ['首页', '消息', '课表', '服务', '用户'];
  static const homeLabels = ['今日概览', '倒数日'];

  List<int> navigation =
      List.generate(navigationLabels.length, (index) => index);
  List<int> homeSections = List.generate(homeLabels.length, (index) => index);
  Set<int> hiddenHome = {};
  Set<String> favorites = {};
  bool minimal = false;
  bool haptics = false;

  Future<void>? _loading;
  Future<void> ensureLoaded() => _loading ??= _load();

  static List<int> _order(Object? value, int length) {
    final items = value is List ? value.whereType<int>() : const <int>[];
    return <int>{
      ...items.where((index) => index >= 0 && index < length),
      for (var i = 0; i < length; i++) i
    }.toList();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return;
      final value = jsonDecode(raw);
      if (value is! Map) return;
      navigation = _order(value['navigation'], navigationLabels.length);
      homeSections = _order(value['homeSections'], homeLabels.length);
      final hidden = value['hiddenHome'];
      final favoriteIds = value['favorites'];
      hiddenHome = hidden is List
          ? hidden
              .whereType<int>()
              .where((id) => id >= 0 && id < homeLabels.length)
              .toSet()
          : {};
      favorites =
          favoriteIds is List ? favoriteIds.whereType<String>().toSet() : {};
      minimal = value['minimal'] == true;
      haptics = value['haptics'] == true;
      notifyListeners();
    } catch (_) {
      // Keep the built-in layout if the saved preference cannot be read.
    }
  }

  Future<void> save() async {
    final value = jsonEncode({
      'navigation': navigation,
      'homeSections': homeSections,
      'hiddenHome': hiddenHome.toList(),
      'favorites': favorites.toList(),
      'minimal': minimal,
      'haptics': haptics,
    });
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, value);
  }
}
