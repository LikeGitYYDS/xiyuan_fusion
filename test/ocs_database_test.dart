import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:xiyuan_pocket/services/ocs/ocs_database.dart';

/// 冒烟：系统 winsqlite3.dll 能不能真的开库、建表、事务回滚。
///
/// 这条测试的价值不在业务逻辑，而在「本轮不随包带 DLL」这个决定是否成立。
void main() {
  test('系统 SQLite 可用且能开内存库', () {
    OcsDatabase.prepareLibrary();
    final ocs = OcsDatabase.openInMemory();
    addTearDown(ocs.dispose);
    final rows = ocs.db.select('SELECT sqlite_version() AS v');
    // ignore: avoid_print
    print('SQLite version = ${rows.first['v']}');
    expect(rows.first['v'], isNotEmpty);
    expect(ocs.schemaVersion, OcsDatabase.currentSchemaVersion);
  });

  test('事务回滚不留下半张卡', () {
    final ocs = OcsDatabase.openInMemory();
    addTearDown(ocs.dispose);
    final db = ocs.db;
    db.execute('BEGIN IMMEDIATE');
    db.execute(
      "INSERT INTO cards (title, answer, search_text, created_at) VALUES ('t','a','t',1)",
    );
    db.execute('ROLLBACK');
    expect(db.select('SELECT COUNT(*) AS c FROM cards').first['c'], 0);
  });

  test('UNIQUE(title, answer) 同题同答只进一条，同题异答进两条', () {
    final ocs = OcsDatabase.openInMemory();
    addTearDown(ocs.dispose);
    final db = ocs.db;
    void add(String title, String answer) {
      db.execute(
        'INSERT OR IGNORE INTO cards (title, answer, search_text, created_at) '
        'VALUES (?, ?, ?, ?)',
        [title, answer, title, DateTime.now().millisecondsSinceEpoch],
      );
    }

    add('串联电路中各元件的电流有什么关系？', '各处电流相等。');
    add('串联电路中各元件的电流有什么关系？', '各处电流相等。');
    add('串联电路中各元件的电流有什么关系？', '干路等于各支路之和。');
    expect(db.select('SELECT COUNT(*) AS c FROM cards').first['c'], 2);
  });

  test('删卡级联清掉来源与掌握状态', () {
    final ocs = OcsDatabase.openInMemory();
    addTearDown(ocs.dispose);
    final db = ocs.db;
    db.execute(
      "INSERT INTO cards (id, title, answer, search_text, created_at) VALUES (1,'t','a','t',1)",
    );
    db.execute(
      "INSERT INTO card_sources (card_id, source_name, source_url, ai_state) VALUES (1,'s','','unknown')",
    );
    db.execute(
      "INSERT INTO review_state (card_id, state) VALUES (1,'mastered')",
    );
    db.execute('DELETE FROM cards WHERE id = 1');
    expect(db.select('SELECT COUNT(*) AS c FROM card_sources').first['c'], 0);
    expect(db.select('SELECT COUNT(*) AS c FROM review_state').first['c'], 0);
  });

  test('结构版本高于本程序时拒绝打开，并留下原库不动', () {
    OcsDatabase.prepareLibrary();
    final dir = Directory.systemTemp.createTempSync('ocs_db_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}questions.db';

    final seed = sqlite3.open(path);
    seed.execute('PRAGMA user_version = 99');
    seed.dispose();

    expect(
      () => OcsDatabase.open(path),
      throwsA(isA<OcsSchemaTooNewException>()),
    );

    // 原库还在，版本没被改回去。
    final check = sqlite3.open(path);
    addTearDown(check.dispose);
    expect(check.select('PRAGMA user_version').first.values.first, 99);
  });

  test('重复打开同一文件：迁移只跑一次', () {
    final dir = Directory.systemTemp.createTempSync('ocs_db_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}questions.db';

    final first = OcsDatabase.open(path);
    expect(first.schemaVersion, OcsDatabase.currentSchemaVersion);
    first.db.execute(
      "INSERT INTO cards (title, answer, search_text, created_at) VALUES ('t','a','t',1)",
    );
    first.dispose();

    final second = OcsDatabase.open(path);
    addTearDown(second.dispose);
    expect(second.schemaVersion, OcsDatabase.currentSchemaVersion);
    expect(second.db.select('SELECT COUNT(*) AS c FROM cards').first['c'], 1);
  });
}
