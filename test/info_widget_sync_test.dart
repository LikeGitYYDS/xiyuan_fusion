import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/info_widget_sync.dart';

void main() {
  test('Flutter 小组件负载与 Kotlin JVM 共用样本完全一致', () {
    final fixture =
        File('android/app/src/test/resources/info_widget_payload.json')
            .readAsStringSync()
            .trim();
    expect(
        InfoWidgetSync.encode('大学物理考试',
            detail: '勤学楼 301', date: DateTime(2026, 12, 9)),
        fixture);
  });
}
