import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/ocs/ocs_database.dart';
import 'package:xiyuan_pocket/services/ocs/ocs_review_store.dart';
import 'package:xiyuan_pocket/services/ocs/question_records.dart';

/// 上游验收样例（方案第二节给的输入）。
const String _sampleJson = '''
[
  {
    "title": "串联电路中各元件的电流有什么关系？",
    "answer": "各处电流相等。",
    "from": "电路基础 · 我的笔记",
    "homepage": "",
    "ai": false
  }
]
''';

OcsReviewStore _newStore(String spaceKey) =>
    OcsReviewStore(OcsDatabase.openInMemory(), spaceKey: spaceKey);

List<OcsQuestionRecord> _parse(String raw) {
  final result = parseOcsRecords(raw);
  expect(result.issues, isEmpty, reason: '样例不该有格式问题');
  return result.records;
}

void main() {
  group('记一题与导入', () {
    test('同一份记录导入两次只得到一张卡，来源也只一条', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      final records = _parse(_sampleJson);

      final first = store.commitImport(records);
      expect(first.addedCards, 1);
      expect(first.addedSources, 1);
      expect(first.skipped, 0);

      final second = store.commitImport(records);
      expect(second.addedCards, 0);
      expect(second.addedSources, 0);
      expect(second.skipped, 1);
      expect(store.cardCount, 1);

      final card = store.searchCards('').single;
      expect(card.sources, hasLength(1));
      expect(card.sources.single.name, '电路基础 · 我的笔记');
      expect(card.sources.single.ai, OcsAiState.no);
      expect(card.state, OcsReviewState.fresh);
    });

    test('同题异答各保留一条', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': '串联电路电流关系', 'answer': '各处电流相等。'},
        {'title': '串联电路电流关系', 'answer': '干路电流等于各支路之和。'},
      ])));
      expect(store.cardCount, 2);
    });

    test('同题同答来自两个来源：一张卡、两条来源、搜索结果只出现一次', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': 't', 'answer': 'a', 'from': 'A 题库'},
        {'title': 't', 'answer': 'a', 'from': 'B 题库'},
      ])));
      expect(store.cardCount, 1);
      final cards = store.searchCards('t');
      expect(cards, hasLength(1));
      expect(cards.single.sources.map((s) => s.name), ['A 题库', 'B 题库']);
    });

    test('同来源不同 AI 标记各留一条，并提示标记不一致', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': 't', 'answer': 'a', 'from': 'A', 'ai': true},
        {'title': 't', 'answer': 'a', 'from': 'A', 'ai': false},
      ])));
      final card = store.searchCards('').single;
      expect(card.sources, hasLength(2));
      expect(card.hasAiConflict, isTrue);
    });

    test('预览不写盘：分类正确且库里仍为空', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(_sampleJson));

      final preview = store.previewImport(_parse(jsonEncode([
        {'title': '串联电路中各元件的电流有什么关系？', 'answer': '各处电流相等。',
          'from': '电路基础 · 我的笔记'}, // 完全重复
        {'title': '串联电路中各元件的电流有什么关系？', 'answer': '各处电流相等。',
          'from': '另一个来源'}, // 已有卡新增来源
        {'title': '全新的题', 'answer': '新答案'}, // 新卡
      ])));
      expect(preview.newCards, 1);
      expect(preview.newSources, 1);
      expect(preview.duplicates, 1);
      expect(store.cardCount, 1, reason: '预览阶段不允许写库');
    });

    test('同一份文件里自己重复的记录：第二次算完全重复', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      final preview = store.previewImport(_parse(jsonEncode([
        {'title': 't', 'answer': 'a'},
        {'title': 't', 'answer': 'a'},
      ])));
      expect(preview.newCards, 1);
      expect(preview.duplicates, 1);
    });

    test('记一题命中已有卡时只补来源', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(_sampleJson));
      final outcome = store.addCard(
        _parse(jsonEncode([
          {'title': '串联电路中各元件的电流有什么关系？', 'answer': '各处电流相等。',
            'from': '课堂板书'},
        ])).single,
      );
      expect(outcome.created, isFalse);
      expect(store.cardCount, 1);
      expect(store.searchCards('').single.sources, hasLength(2));
    });
  });

  group('搜索', () {
    test('空白差异不影响命中，原文不动', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': '串联电路  中\n各元件\t的电流关系', 'answer': '相等'},
      ])));
      expect(store.searchCards('串联电路 中 各元件 的电流关系'), hasLength(1));
      expect(store.searchCards('电流'), hasLength(1));
      expect(store.searchCards('不存在的词'), isEmpty);
      final card = store.searchCards('').single;
      expect(card.title, '串联电路  中\n各元件\t的电流关系');
    });

    test('可以按来源名搜', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': '甲', 'answer': 'a', 'from': '电路基础'},
        {'title': '乙', 'answer': 'a', 'from': '高数真题'},
      ])));
      final hits = store.searchCards('电路基础');
      expect(hits, hasLength(1));
      expect(hits.single.title, '甲');
    });

    test('LIKE 通配符按字面处理，不会把整库搜出来', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': '100% 掌握', 'answer': 'a'},
        {'title': '完全无关', 'answer': 'b'},
      ])));
      expect(store.searchCards('%'), hasLength(1));
    });
  });

  group('复习状态与题组', () {
    test('标记与位置一起提交，重开库后能接着练', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': '第一题', 'answer': 'a'},
        {'title': '第二题', 'answer': 'b'},
      ])));
      final ids = store.searchCards('').map((c) => c.id).toList();

      store.transaction(() {
        store.setReviewState(ids.first, OcsReviewState.mastered);
        store.saveSession(ids, ids[1]);
      });

      final session = store.loadSession();
      expect(session, isNotNull);
      expect(session!.cardIds, ids);
      expect(session.currentCardId, ids[1]);
      expect(store.cardById(ids.first)!.state, OcsReviewState.mastered);
    });

    test('事务里抛异常则状态与位置都不落库', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([{'title': 't', 'answer': 'a'}])));
      final id = store.searchCards('').single.id;

      expect(
        () => store.transaction(() {
          store.setReviewState(id, OcsReviewState.mastered);
          store.saveSession([id], id);
          throw StateError('模拟写入中断');
        }),
        throwsStateError,
      );

      expect(store.cardById(id)!.state, OcsReviewState.fresh);
      expect(store.loadSession(), isNull);
    });

    test('删掉当前题：题组剔除它，并落到下一道', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': 'a', 'answer': '1'},
        {'title': 'b', 'answer': '2'},
        {'title': 'c', 'answer': '3'},
      ])));
      final ids = store.searchCards('').map((c) => c.id).toList();
      store.saveSession(ids, ids[1]);

      store.deleteCard(ids[1]);
      final session = store.loadSession()!;
      expect(session.cardIds, [ids[0], ids[2]]);
      expect(session.currentCardId, ids[2]);
      expect(store.cardCount, 2);
    });

    test('删光题组里的题时清掉会话', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([{'title': 'only', 'answer': 'a'}])));
      final id = store.searchCards('').single.id;
      store.saveSession([id], id);
      store.deleteCard(id);
      expect(store.loadSession(), isNull);
    });

    test('不同学习空间互不可见', () {
      final a = _newStore('spaceA');
      final b = _newStore('spaceB');
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      a.commitImport(_parse(jsonEncode([{'title': 'A 的题', 'answer': 'a'}])));
      a.saveSession([1], 1);
      expect(a.cardCount, 1);
      expect(b.cardCount, 0);
      expect(b.loadSession(), isNull);
    });
  });

  group('书签', () {
    test('平台 + 稳定地址联合唯一，重复收藏只更新时间', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.saveBookmark(
        platformId: 'chaoxing',
        stableUrl: 'https://mooc1.chaoxing.com/mycourse/studentcourse?courseid=1',
        title: '电路基础',
      );
      store.saveBookmark(
        platformId: 'chaoxing',
        stableUrl: 'https://mooc1.chaoxing.com/mycourse/studentcourse?courseid=1',
        title: '电路基础（改名）',
      );
      final list = store.bookmarks(platformId: 'chaoxing');
      expect(list, hasLength(1));
      expect(list.single.title, '电路基础（改名）');

      store.removeBookmark(list.single.platformId, list.single.stableUrl);
      expect(store.bookmarks(), isEmpty);
    });
  });

  group('导出', () {
    test('OCS 题目 JSON 按来源展开，能再导入且不增卡', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(jsonEncode([
        {'title': 't', 'answer': 'a', 'from': 'A'},
        {'title': 't', 'answer': 'a', 'from': 'B'},
      ])));

      final exported = store.exportUpstreamJson();
      final reparsed = parseOcsRecords(exported);
      expect(reparsed.issues, isEmpty);
      expect(reparsed.records, hasLength(2));

      final again = store.commitImport(reparsed.records);
      expect(again.addedCards, 0);
      expect(again.addedSources, 0);
      expect(store.cardCount, 1);
    });

    test('备份带格式版本、状态、来源与练习位置', () {
      final store = _newStore('guest');
      addTearDown(store.dispose);
      store.commitImport(_parse(_sampleJson));
      final id = store.searchCards('').single.id;
      store.transaction(() {
        store.setReviewState(id, OcsReviewState.mastered);
        store.saveSession([id], id);
      });

      final backup = store.exportBackup();
      expect(backup['format'], 'xiyuan.ocs.review_backup');
      expect(backup['version'], 1);
      final cards = backup['cards'] as List;
      expect(cards, hasLength(1));
      final card = cards.single as Map;
      expect(card['state'], 'mastered');
      expect((card['sources'] as List).single['name'], '电路基础 · 我的笔记');
      expect((backup['session'] as Map)['current_card_id'], id);
    });
  });
}
