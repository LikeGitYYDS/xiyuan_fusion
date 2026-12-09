import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/handbook_repository.dart';

void main() {
  test('公开源码的空手册资源可以加载', () {
    final raw = File(HandbookRepository.asset).readAsStringSync();
    final data = HandbookRepository.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    expect(data.chapters, isEmpty);
    expect(data.search('示例'), isEmpty);
  });
}
