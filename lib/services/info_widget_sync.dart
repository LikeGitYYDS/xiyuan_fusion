import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';

import '../models/course_table.dart';
import 'academic_session.dart';
import 'countdown_store.dart';
import 'exam_storage.dart';
import 'storage_service.dart';

class InfoWidgetSync {
  static const _prefix = 'icu.wxxydouge.wxxy_pocket.widget';
  static const _exam = 'ExamWidgetProvider';
  static const _card = 'CardWidgetProvider';
  static const _countdown = 'CountdownWidgetProvider';
  static const _countdown2 = 'CountdownWidget2Provider';

  static String encode(String title, {String detail = '', DateTime? date}) =>
      jsonEncode({
        'version': 1,
        'title': title,
        'detail': detail,
        if (date != null) 'date': CourseTable.ymd(date),
      });

  static Future<void> _publish(
      String key, String provider, String? json) async {
    if (await HomeWidget.saveWidgetData<String>(key, json) != true) {
      throw StateError('小组件数据保存失败');
    }
    await HomeWidget.updateWidget(qualifiedAndroidName: '$_prefix.$provider');
  }

  static Future<void> _loggedSync(Future<void> Function() run) async {
    if (!Platform.isAndroid) return;
    try {
      await run();
    } catch (error) {
      debugPrint('桌面小组件同步失败（${error.runtimeType}）');
    }
  }

  static Future<void> refreshFromCache() async {
    if (!Platform.isAndroid) return;
    await Future.wait([exam(), card(), countdown()]);
  }

  static Future<void> exam() => _loggedSync(() async {
        final account = AcademicSession();
        final next = await ExamStorage.nextExam();
        account.check();
        await AcademicSession.write(() => _publish(
            'widget_exam',
            _exam,
            next == null
                ? null
                : encode(next.name, detail: next.classroom, date: next.date)));
      });

  static Future<void> card() => _loggedSync(() async {
        final account = AcademicSession();
        final cache = await StorageService.loadCardBalanceCache();
        account.check();
        await AcademicSession.write(() => _publish(
            'widget_card',
            _card,
            cache == null
                ? null
                : encode('一卡通余额',
                    detail: '¥ ${cache.balance.toStringAsFixed(2)}')));
      });

  static Future<void> countdown() => _loggedSync(() async {
        final store = CountdownStore.instance;
        await store.ensureLoaded();
        final items = store.forWidget(DateTime.now(), limit: 2);
        String? payload(int index) => index >= items.length
            ? null
            : encode(items[index].title,
                detail: items[index].note, date: items[index].date);
        await _publish('widget_countdown', _countdown, payload(0));
        await _publish('widget_countdown_2', _countdown2, payload(1));
      });

  static Future<void> clearAcademic() async {
    if (!Platform.isAndroid) return;
    await _publish('widget_exam', _exam, null);
    await _publish('widget_card', _card, null);
  }
}
