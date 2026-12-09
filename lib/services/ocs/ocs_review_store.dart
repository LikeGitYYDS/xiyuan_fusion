import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'ocs_database.dart';
import 'question_records.dart';

/// 卡片上挂的一条来源声明。
class OcsSourceRef {
  const OcsSourceRef({
    required this.name,
    required this.url,
    required this.ai,
  });

  final String name;
  final String url;
  final OcsAiState ai;

  String get displayName => name.isEmpty ? '未标注来源' : name;
}

/// 一张卡 = 一个（原始题面, 原始答案）组合，可挂多条来源。
class OcsCard {
  const OcsCard({
    required this.id,
    required this.title,
    required this.answer,
    required this.createdAt,
    required this.sources,
    required this.state,
    this.lastReviewedAt,
  });

  final int id;
  final String title;
  final String answer;
  final DateTime createdAt;
  final List<OcsSourceRef> sources;
  final OcsReviewState state;
  final DateTime? lastReviewedAt;

  /// 同一来源名出现多次（AI 标记不同）时给界面提示用。
  bool get hasAiConflict {
    final seen = <String, OcsAiState>{};
    for (final s in sources) {
      final previous = seen[s.name];
      if (previous != null && previous != s.ai) return true;
      seen[s.name] = s.ai;
    }
    return false;
  }
}

enum OcsReviewState {
  fresh('new', '未练'),
  mastered('mastered', '已掌握'),
  again('again', '再练一次');

  const OcsReviewState(this.code, this.label);

  final String code;
  final String label;

  static OcsReviewState fromCode(String? code) {
    for (final s in values) {
      if (s.code == code) return s;
    }
    return OcsReviewState.fresh;
  }
}

/// 当前题组：有序卡片 ID + 停在哪一张。
class OcsReviewSession {
  const OcsReviewSession({
    required this.cardIds,
    required this.currentCardId,
    required this.updatedAt,
  });

  final List<int> cardIds;
  final int? currentCardId;
  final DateTime updatedAt;
}

class OcsBookmark {
  const OcsBookmark({
    required this.platformId,
    required this.stableUrl,
    required this.title,
    required this.lastOpenedAt,
  });

  final String platformId;
  final String stableUrl;
  final String title;
  final DateTime lastOpenedAt;
}

/// 单条导入记录的分类。
enum OcsImportKind {
  newCard('新卡'),
  newSource('已有卡新增来源'),
  duplicate('完全重复');

  const OcsImportKind(this.label);
  final String label;
}

class OcsImportItem {
  const OcsImportItem({
    required this.record,
    required this.kind,
    this.cardId,
    this.aiConflict = false,
  });

  final OcsQuestionRecord record;
  final OcsImportKind kind;

  /// 命中已有卡时的卡片 ID（新卡为 null）。
  final int? cardId;

  /// 已有同来源但 AI 标记不同 —— 保留原声明，详情里提示。
  final bool aiConflict;
}

class OcsImportPreview {
  const OcsImportPreview({required this.items, required this.invalidCount});

  final List<OcsImportItem> items;

  /// 解析阶段就判无效的条数（由调用方从 [OcsParseResult.issues] 传进来）。
  final int invalidCount;

  int get newCards => items.where((i) => i.kind == OcsImportKind.newCard).length;
  int get newSources =>
      items.where((i) => i.kind == OcsImportKind.newSource).length;
  int get duplicates =>
      items.where((i) => i.kind == OcsImportKind.duplicate).length;
  int get validCount => items.length;
  bool get isEmpty => items.isEmpty && invalidCount == 0;
}

class OcsImportResult {
  const OcsImportResult({
    required this.addedCards,
    required this.addedSources,
    required this.skipped,
  });

  final int addedCards;
  final int addedSources;
  final int skipped;
}

/// 本地题库 + 复习状态 + 书签，一个学习空间一个库。
///
/// 所有写操作要么在自己事务里，要么由调用方的 [transaction] 包住；解析阶段
/// 一律不写盘。
class OcsReviewStore {
  OcsReviewStore(this._ocs, {this.spaceKey = 'guest'});

  final OcsDatabase _ocs;
  final String spaceKey;

  /// 退出账号时库会被强制关闭（见 `OcsStorageWipe.wipeSpace`）。所有公开方法都
  /// 经过 `_db`，所以在这里统一拦截：关闭后的任何读写都会立刻失败，而不是
  /// 把新账号的数据写进一个已经待清理的旧空间。
  Database get _db {
    if (_closed) {
      throw StateError('OCS 学习空间已关闭（账号已退出），请重新打开工作台');
    }
    return _ocs.db;
  }

  bool _closed = false;

  /// 页面据此显示「空间已清理」而不是继续操作一个已关闭的库。
  bool get isClosed => _closed;

  /// 打开某个学习空间的库。目录按空间分，文件夹名只含 `[A-Za-z0-9_-]`，
  /// 账号和课程名不参与路径（见方案「账号和课程名均不直接用作文件夹名称」）。
  /// 当前打开着的库（工作台只有一个）。退出账号时 `DataWipe` 靠它先停写、
  /// 再释放文件句柄，否则题库文件还被占着，目录删不掉。
  static OcsReviewStore? active;

  static Future<OcsReviewStore> openForSpace(String spaceKey) async {
    final base = await getApplicationSupportDirectory();
    final safeKey = sanitizeSpaceKey(spaceKey);
    final path = '${base.path}${Platform.pathSeparator}ocs'
        '${Platform.pathSeparator}$safeKey${Platform.pathSeparator}questions.db';
    final store = OcsReviewStore(OcsDatabase.open(path), spaceKey: spaceKey);
    active = store;
    return store;
  }

  static String sanitizeSpaceKey(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    return cleaned.isEmpty ? 'guest' : cleaned;
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    if (identical(active, this)) active = null;
    _ocs.dispose();
  }

  T transaction<T>(T Function() body) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // ── 读 ────────────────────────────────────────────────────────────────────

  int get cardCount =>
      _db.select('SELECT COUNT(*) AS c FROM cards').first['c'] as int;

  /// 搜题：命中 `search_text`（空白已折叠）或来源名。空查询返回最近创建的。
  List<OcsCard> searchCards(String query, {int limit = 200}) {
    final q = normalizeForSearch(query);
    final ResultSet rows;
    if (q.isEmpty) {
      rows = _db.select(
        'SELECT * FROM cards ORDER BY created_at DESC, id DESC LIMIT ?',
        [limit],
      );
    } else {
      final pattern = '%${_escapeLike(q)}%';
      rows = _db.select(
        '''
        SELECT DISTINCT c.* FROM cards c
        LEFT JOIN card_sources s ON s.card_id = c.id
        WHERE c.search_text LIKE ? ESCAPE '\\'
           OR s.source_name LIKE ? ESCAPE '\\'
        ORDER BY c.created_at DESC, c.id DESC
        LIMIT ?
        ''',
        [pattern, pattern, limit],
      );
    }
    return _hydrate(rows);
  }

  OcsCard? cardById(int id) {
    final rows = _db.select('SELECT * FROM cards WHERE id = ?', [id]);
    if (rows.isEmpty) return null;
    final cards = _hydrate(rows);
    return cards.isEmpty ? null : cards.first;
  }

  List<OcsCard> cardsByIds(List<int> ids) {
    if (ids.isEmpty) return const [];
    final placeholders = List.filled(ids.length, '?').join(',');
    final rows = _db.select(
      'SELECT * FROM cards WHERE id IN ($placeholders)',
      ids,
    );
    final byId = {for (final c in _hydrate(rows)) c.id: c};
    return [for (final id in ids) if (byId[id] != null) byId[id]!];
  }

  List<OcsCard> _hydrate(ResultSet rows) {
    if (rows.isEmpty) return const [];
    final ids = rows.map((r) => r['id'] as int).toList(growable: false);
    final sources = _sourcesFor(ids);
    final states = _statesFor(ids);
    return [
      for (final row in rows)
        _cardFromRow(
          row,
          sources[row['id'] as int] ?? const [],
          states[row['id'] as int],
        ),
    ];
  }

  Map<int, List<OcsSourceRef>> _sourcesFor(List<int> ids) {
    final placeholders = List.filled(ids.length, '?').join(',');
    final rows = _db.select(
      'SELECT card_id, source_name, source_url, ai_state FROM card_sources '
      'WHERE card_id IN ($placeholders) ORDER BY rowid',
      ids,
    );
    final map = <int, List<OcsSourceRef>>{};
    for (final row in rows) {
      map.putIfAbsent(row['card_id'] as int, () => []).add(OcsSourceRef(
            name: row['source_name'] as String,
            url: row['source_url'] as String,
            ai: OcsAiState.fromCode(row['ai_state'] as String),
          ));
    }
    return map;
  }

  Map<int, ({OcsReviewState state, DateTime? at})> _statesFor(List<int> ids) {
    final placeholders = List.filled(ids.length, '?').join(',');
    final rows = _db.select(
      'SELECT card_id, state, last_reviewed_at FROM review_state '
      'WHERE card_id IN ($placeholders)',
      ids,
    );
    final map = <int, ({OcsReviewState state, DateTime? at})>{};
    for (final row in rows) {
      final at = row['last_reviewed_at'] as int?;
      map[row['card_id'] as int] = (
        state: OcsReviewState.fromCode(row['state'] as String),
        at: at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
      );
    }
    return map;
  }

  OcsCard _cardFromRow(
    Row row,
    List<OcsSourceRef> sources,
    ({OcsReviewState state, DateTime? at})? state,
  ) {
    return OcsCard(
      id: row['id'] as int,
      title: row['title'] as String,
      answer: row['answer'] as String,
      createdAt:
          DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      sources: sources,
      state: state?.state ?? OcsReviewState.fresh,
      lastReviewedAt: state?.at,
    );
  }

  // ── 写：记一题 ────────────────────────────────────────────────────────────

  /// 手动记一题。同题同答不重复建卡，只补来源。
  ({int cardId, bool created}) addCard(
    OcsQuestionRecord record, {
    bool createSessionEntry = false,
  }) {
    return transaction(() {
      final existing = _findCardId(record.title, record.answer);
      final cardId = existing ??
          _insertCard(
            record.title,
            record.answer,
            DateTime.now().millisecondsSinceEpoch,
          );
      _insertSource(cardId, record);
      if (existing == null) {
        _db.execute(
          "INSERT OR IGNORE INTO review_state (card_id, state) VALUES (?, 'new')",
          [cardId],
        );
        if (createSessionEntry) _appendToSession(cardId);
      }
      return (cardId: cardId, created: existing == null);
    });
  }

  // ── 写：导入 ──────────────────────────────────────────────────────────────

  /// 只读预览：按当前库内容分类，不写盘。
  OcsImportPreview previewImport(
    List<OcsQuestionRecord> records, {
    int invalidCount = 0,
  }) {
    final items = <OcsImportItem>[];
    // 批内去重按**整条记录**（题面+答案+来源+AI 标记）算：同一份文件里重复贴了
    // 两遍同一条，第二条就是完全重复；但「同题同答、来源不同」是两张不同的声明，
    // 不能因为卡片相同就吞掉。
    final seenInBatch = <String>{};
    for (final record in records) {
      final recordKey = [
        record.title,
        record.answer,
        record.from,
        record.homepage,
        record.ai.code,
      ].join('\u0000');
      final repeatedInBatch = seenInBatch.contains(recordKey);
      final cardId = _findCardId(record.title, record.answer);

      if (cardId == null) {
        items.add(OcsImportItem(
          record: record,
          kind: repeatedInBatch
              ? OcsImportKind.duplicate
              : OcsImportKind.newCard,
        ));
        seenInBatch.add(recordKey);
        continue;
      }

      if (repeatedInBatch) {
        items.add(OcsImportItem(
          record: record,
          kind: OcsImportKind.duplicate,
          cardId: cardId,
        ));
        continue;
      }

      final sourceRows = _db.select(
        'SELECT ai_state FROM card_sources WHERE card_id = ? '
        'AND source_name = ? AND source_url = ?',
        [cardId, record.from, record.homepage],
      );
      if (sourceRows.isEmpty) {
        items.add(OcsImportItem(
          record: record,
          kind: OcsImportKind.newSource,
          cardId: cardId,
        ));
      } else {
        final aiConflict =
            !sourceRows.any((r) => r['ai_state'] == record.ai.code);
        items.add(OcsImportItem(
          record: record,
          kind: OcsImportKind.duplicate,
          cardId: cardId,
          aiConflict: aiConflict,
        ));
      }
      seenInBatch.add(recordKey);
    }
    return OcsImportPreview(items: items, invalidCount: invalidCount);
  }

  /// 确认导入：一个事务写卡片、来源、初始状态。重复调用不会重复写。
  OcsImportResult commitImport(List<OcsQuestionRecord> records) {
    return transaction(() {
      var addedCards = 0;
      var addedSources = 0;
      var skipped = 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final record in records) {
        final existing = _findCardId(record.title, record.answer);
        final cardId =
            existing ?? _insertCard(record.title, record.answer, now);
        if (existing == null) {
          addedCards++;
          _db.execute(
            "INSERT OR IGNORE INTO review_state (card_id, state) VALUES (?, 'new')",
            [cardId],
          );
        }
        if (_insertSource(cardId, record)) {
          addedSources++;
        } else {
          skipped++;
        }
      }
      return OcsImportResult(
        addedCards: addedCards,
        addedSources: addedSources,
        skipped: skipped,
      );
    });
  }

  int? _findCardId(String title, String answer) {
    final rows = _db.select(
      'SELECT id FROM cards WHERE title = ? AND answer = ?',
      [title, answer],
    );
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  int _insertCard(String title, String answer, int createdAt) {
    _db.execute(
      'INSERT OR IGNORE INTO cards (title, answer, search_text, created_at) '
      'VALUES (?, ?, ?, ?)',
      [title, answer, normalizeForSearch('$title $answer'), createdAt],
    );
    // OR IGNORE 命中冲突时 lastInsertRowId 还是**上一条**插入的 ID，不能直接用。
    if (_db.updatedRows > 0) return _db.lastInsertRowId;
    final existing = _findCardId(title, answer);
    if (existing == null) {
      throw StateError('卡片写入失败：$title');
    }
    return existing;
  }

  /// 返回 true 表示真的插入了新声明。
  bool _insertSource(int cardId, OcsQuestionRecord record) {
    _db.execute(
      'INSERT OR IGNORE INTO card_sources '
      '(card_id, source_name, source_url, ai_state) VALUES (?, ?, ?, ?)',
      [cardId, record.from, record.homepage, record.ai.code],
    );
    return _db.updatedRows > 0;
  }

  void deleteCard(int id) {
    transaction(() {
      _db.execute('DELETE FROM cards WHERE id = ?', [id]);
      final session = loadSession();
      if (session == null) return;
      if (!session.cardIds.contains(id) && session.currentCardId != id) return;
      final removedIndex = session.cardIds.indexOf(id);
      final remaining = session.cardIds.where((c) => c != id).toList();
      if (remaining.isEmpty) {
        clearSession();
        return;
      }
      // 删掉的正好是当前题 → 落到**原顺序里的下一道**；删的是最后一道则回退到前一道。
      var current = session.currentCardId;
      if (current == id) {
        final nextIndex = removedIndex.clamp(0, remaining.length - 1);
        current = remaining[nextIndex];
      }
      saveSession(remaining, current);
    });
  }

  // ── 复习状态与题组 ────────────────────────────────────────────────────────

  void setReviewState(int cardId, OcsReviewState state) {
    _db.execute(
      'INSERT INTO review_state (card_id, state, last_reviewed_at) '
      'VALUES (?, ?, ?) '
      'ON CONFLICT (card_id) DO UPDATE SET '
      'state = excluded.state, last_reviewed_at = excluded.last_reviewed_at',
      [cardId, state.code, DateTime.now().millisecondsSinceEpoch],
    );
  }

  OcsReviewSession? loadSession() {
    final rows = _db.select(
      'SELECT card_ids, current_card_id, updated_at FROM review_session '
      'WHERE space_key = ?',
      [spaceKey],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    final decoded = jsonDecode(row['card_ids'] as String);
    final ids = <int>[
      if (decoded is List)
        for (final v in decoded)
          if (v is int) v,
    ];
    return OcsReviewSession(
      cardIds: ids,
      currentCardId: row['current_card_id'] as int?,
      updatedAt:
          DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
    );
  }

  /// 保存题组与位置。调用方可把它和 [setReviewState] 一起放进 [transaction]，
  /// 做到「标记一道题 + 移动进度」原子提交。
  void saveSession(List<int> cardIds, int? currentCardId) {
    _db.execute(
      'INSERT INTO review_session (space_key, card_ids, current_card_id, updated_at) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT (space_key) DO UPDATE SET '
      'card_ids = excluded.card_ids, '
      'current_card_id = excluded.current_card_id, '
      'updated_at = excluded.updated_at',
      [
        spaceKey,
        jsonEncode(cardIds),
        currentCardId,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  void clearSession() {
    _db.execute('DELETE FROM review_session WHERE space_key = ?', [spaceKey]);
  }

  void _appendToSession(int cardId) {
    final session = loadSession();
    final ids = [...?session?.cardIds, cardId];
    saveSession(ids, session?.currentCardId ?? cardId);
  }

  // ── 书签 ──────────────────────────────────────────────────────────────────

  List<OcsBookmark> bookmarks({String? platformId}) {
    final rows = platformId == null
        ? _db.select(
            'SELECT * FROM course_bookmarks ORDER BY last_opened_at DESC')
        : _db.select(
            'SELECT * FROM course_bookmarks WHERE platform_id = ? '
            'ORDER BY last_opened_at DESC',
            [platformId],
          );
    return [
      for (final row in rows)
        OcsBookmark(
          platformId: row['platform_id'] as String,
          stableUrl: row['stable_url'] as String,
          title: row['title'] as String,
          lastOpenedAt: DateTime.fromMillisecondsSinceEpoch(
            row['last_opened_at'] as int,
          ),
        ),
    ];
  }

  void saveBookmark({
    required String platformId,
    required String stableUrl,
    required String title,
  }) {
    _db.execute(
      'INSERT INTO course_bookmarks (platform_id, stable_url, title, last_opened_at) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT (platform_id, stable_url) DO UPDATE SET '
      'title = excluded.title, last_opened_at = excluded.last_opened_at',
      [
        platformId,
        stableUrl,
        title,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  void removeBookmark(String platformId, String stableUrl) {
    _db.execute(
      'DELETE FROM course_bookmarks WHERE platform_id = ? AND stable_url = ?',
      [platformId, stableUrl],
    );
  }

  // ── 导出 ──────────────────────────────────────────────────────────────────

  /// 「导出 OCS 题目 JSON」：按来源展开，供交换题目。
  String exportUpstreamJson({String? query}) {
    final cards = searchCards(query ?? '', limit: 100000);
    final records = <OcsQuestionRecord>[
      for (final card in cards)
        if (card.sources.isEmpty)
          OcsQuestionRecord(title: card.title, answer: card.answer)
        else
          for (final source in card.sources)
            OcsQuestionRecord(
              title: card.title,
              answer: card.answer,
              from: source.name,
              homepage: source.url,
              ai: source.ai,
            ),
    ];
    return encodeOcsRecordsJson(records);
  }

  /// 「备份我的复习」：带格式版本、卡 ID 关联、掌握状态和练习位置。
  Map<String, Object?> exportBackup() {
    final cards = searchCards('', limit: 100000);
    final session = loadSession();
    return {
      'format': 'xiyuan.ocs.review_backup',
      'version': 1,
      'exported_at': DateTime.now().toIso8601String(),
      'space_key': spaceKey,
      'cards': [
        for (final card in cards)
          {
            'id': card.id,
            'title': card.title,
            'answer': card.answer,
            'created_at': card.createdAt.toIso8601String(),
            'state': card.state.code,
            'last_reviewed_at': card.lastReviewedAt?.toIso8601String(),
            'sources': [
              for (final s in card.sources)
                {'name': s.name, 'url': s.url, 'ai': s.ai.code},
            ],
          },
      ],
      'session': session == null
          ? null
          : {
              'card_ids': session.cardIds,
              'current_card_id': session.currentCardId,
            },
    };
  }

  static String _escapeLike(String text) => text
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');
}
