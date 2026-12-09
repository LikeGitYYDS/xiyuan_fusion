import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/ocs/question_records.dart';

void main() {
  group('解析：上游格式', () {
    test('单个对象与数组都能读', () {
      const raw = '{"title":"题","answer":"答"}';
      final one = parseOcsRecords(raw);
      expect(one.isFatal, isFalse);
      expect(one.records, hasLength(1));

      const list = '[{"title":"题","answer":"答"},{"title":"题2","answer":"答2"}]';
      final two = parseOcsRecords(list);
      expect(two.records.map((r) => r.title), ['题', '题2']);
    });

    test('from / homepage / ai 可省略，ai 缺省是未知而不是 false', () {
      final r = parseOcsRecords('[{"title":"t","answer":"a"}]').records.single;
      expect(r.from, '');
      expect(r.homepage, '');
      expect(r.ai, OcsAiState.unknown);
      expect(r.toUpstreamJson().containsKey('ai'), isFalse);
    });

    test('ai 三态分别保留', () {
      final list = parseOcsRecords(jsonEncode([
        {'title': 't1', 'answer': 'a', 'ai': true},
        {'title': 't2', 'answer': 'a', 'ai': false},
        {'title': 't3', 'answer': 'a'},
      ])).records;
      expect(list[0].ai, OcsAiState.yes);
      expect(list[1].ai, OcsAiState.no);
      expect(list[2].ai, OcsAiState.unknown);
      expect(list[0].toUpstreamJson()['ai'], isTrue);
      expect(list[1].toUpstreamJson()['ai'], isFalse);
    });

    test('原文保真：公式、代码、多行文本一个字都不动', () {
      const title = '求下列积分：\n\\int_0^1 x^2 dx\n（保留换行）';
      const answer = '  ```dart\n  final a = 1;\n  ```\n  ';
      final r = parseOcsRecords(jsonEncode([
        {'title': title, 'answer': answer},
      ])).records.single;
      expect(r.title, title);
      expect(r.answer, answer);
    });

    test('检索文本折叠空白，但原文不受影响', () {
      const title = '串联电路   中\n各元件\t的电流有什么关系？';
      final r = parseOcsRecords(jsonEncode([
        {'title': title, 'answer': '各处电流相等。'},
      ])).records.single;
      expect(r.title, title);
      expect(r.searchText.contains('串联电路 中 各元件 的电流有什么关系？'), isTrue);
      expect(r.searchText.contains('\n'), isFalse);
    });

    test('全角空格也折叠', () {
      expect(normalizeForSearch('甲\u3000\u3000乙'), '甲 乙');
      expect(normalizeForSearch('  甲  '), '甲');
      expect(normalizeForSearch('\n\t'), '');
    });
  });

  group('解析：错误定位', () {
    test('逐条报错，序号从 1 开始，有效条目照常返回', () {
      final result = parseOcsRecords(jsonEncode([
        {'title': '好的', 'answer': '答'},
        {'title': '', 'answer': '答'},
        {'title': '缺答案'},
        {'answer': '缺题面'},
        {'title': 1, 'answer': '答'},
        {'title': 't', 'answer': 'a', 'homepage': 'javascript:alert(1)'},
        {'title': 't2', 'answer': 'a', 'ai': 'yes'},
        'not-an-object',
      ]));
      expect(result.isFatal, isFalse);
      expect(result.records, hasLength(1));
      expect(result.issues, hasLength(7));
      expect(result.issues.first.index, 2);
      expect(result.issues.first.message, contains('title 为空'));
      expect(result.issues.map((i) => i.index), [2, 3, 4, 5, 6, 7, 8]);
    });

    test('homepage 只认 http(s)', () {
      final ok = parseOcsRecords(jsonEncode([
        {'title': 't', 'answer': 'a', 'homepage': 'https://mooc1.chaoxing.com/course/1'},
      ]));
      expect(ok.issues, isEmpty);
      for (final bad in ['file:///c:/x', 'javascript:1', 'mooc1.chaoxing.com', 'ftp://a.b']) {
        final r = parseOcsRecords(jsonEncode([
          {'title': 't', 'answer': 'a', 'homepage': bad},
        ]));
        expect(r.records, isEmpty, reason: bad);
        expect(r.issues.single.message, contains('http(s)'), reason: bad);
      }
    });

    test('整份读不了时给 fatal，不给半截结果', () {
      expect(parseOcsRecords('').isFatal, isTrue);
      expect(parseOcsRecords('{oops').isFatal, isTrue);
      expect(parseOcsRecords('[]').isFatal, isTrue);
      expect(parseOcsRecords('"just a string"').fatal, contains('顶层'));
      expect(parseOcsRecords('123').fatal, contains('顶层'));
    });
  });

  group('导出', () {
    test('导出再读回，字段一致', () {
      final original = parseOcsRecords(jsonEncode([
        {
          'title': '串联电路中各元件的电流有什么关系？',
          'answer': '各处电流相等。',
          'from': '电路基础 · 我的笔记',
          'homepage': 'https://mooc1.chaoxing.com/course/123',
          'ai': false,
        },
      ])).records;

      final text = encodeOcsRecordsJson(original);
      final round = parseOcsRecords(text);
      expect(round.issues, isEmpty);
      final back = round.records.single;
      expect(back.title, original.single.title);
      expect(back.answer, original.single.answer);
      expect(back.from, original.single.from);
      expect(back.homepage, original.single.homepage);
      expect(back.ai, OcsAiState.no);
    });
  });
}
