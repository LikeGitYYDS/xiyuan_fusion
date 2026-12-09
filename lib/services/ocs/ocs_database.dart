import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart';

/// 掌上锡院 · OCS 工作台的 SQLite 打开与迁移。
///
/// 三条规矩：
///
/// 1. **不随包带 DLL**。Windows 10+ 系统目录自带 `winsqlite3.dll`（本机实测
///    3.51.1），直接 FFI 打开；找不到才回落到 `sqlite3.dll`。真机缺库时抛
///    [OcsDatabaseException]，由上层显示「修复运行环境」，不崩溃。
/// 2. **迁移只按 `user_version` 前进**，每步一个事务；失败整体回滚并把
///    `user_version` 留在原值，下次启动重试。
/// 3. **结构版本高于本程序**时不写库，抛 [OcsSchemaTooNewException]，界面提示
///    升级 App —— 否则旧版本会按老结构写入，新数据被读成脏数据。
class OcsDatabase {
  OcsDatabase._(this.db, this.path, this.schemaVersion);

  final Database db;
  final String path;
  final int schemaVersion;

  /// 本程序支持的最高结构版本。新版本加了表才往上加。
  static const int currentSchemaVersion = 1;

  static bool _libraryPrepared = false;

  /// 把 SQLite 动态库指向系统自带的 `winsqlite3.dll`。
  ///
  /// 只做一次；调用 `sqlite3.open` 之前必须完成，否则 package:sqlite3 会去找
  /// 不存在的 `sqlite3.dll`。非 Windows 平台交给包默认逻辑（Android 走
  /// libsqlite3，桌面测试在 CI 上各自有库）。
  static void prepareLibrary() {
    if (_libraryPrepared) return;
    _libraryPrepared = true;
    if (!Platform.isWindows) return;
    sqlite_open.open.overrideFor(sqlite_open.OperatingSystem.windows, () {
      for (final name in const ['winsqlite3.dll', 'sqlite3.dll']) {
        try {
          return DynamicLibrary.open(name);
        } on ArgumentError {
          // 换下一个候选；都失败时由最后一次抛出，交给上层转成可读错误。
        }
      }
      throw const OcsDatabaseException(
        '找不到系统 SQLite 动态库（winsqlite3.dll / sqlite3.dll），'
        '请修复掌上锡院的运行环境后重试。',
      );
    });
  }

  /// 打开（必要时创建）题库文件并跑迁移。
  static OcsDatabase open(String path) {
    prepareLibrary();
    final file = File(path);
    file.parent.createSync(recursive: true);
    final Database db;
    try {
      db = sqlite3.open(path);
    } on SqliteException catch (e) {
      throw OcsDatabaseException('打开本地题库失败：${e.message}');
    }
    try {
      db.execute('PRAGMA foreign_keys = ON');
      final version = _migrate(db);
      return OcsDatabase._(db, path, version);
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  /// 仅测试使用：内存库，不落盘。
  static OcsDatabase openInMemory() {
    prepareLibrary();
    final db = sqlite3.openInMemory();
    db.execute('PRAGMA foreign_keys = ON');
    final version = _migrate(db);
    return OcsDatabase._(db, ':memory:', version);
  }

  void dispose() {
    try {
      db.dispose();
    } on Object {
      // 已经关过就安静收场：退出清理流程可能被重试。
    }
  }

  static int _userVersion(Database db) {
    final rows = db.select('PRAGMA user_version');
    if (rows.isEmpty) return 0;
    return rows.first.values.first as int? ?? 0;
  }

  static int _migrate(Database db) {
    var version = _userVersion(db);
    if (version > currentSchemaVersion) {
      throw OcsSchemaTooNewException(version, currentSchemaVersion);
    }
    while (version < currentSchemaVersion) {
      final next = version + 1;
      db.execute('BEGIN IMMEDIATE');
      try {
        _applyV(next, db);
        // user_version 不接受参数绑定，只能拼字面量；next 来自常量表，安全。
        db.execute('PRAGMA user_version = $next');
        db.execute('COMMIT');
        version = next;
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    return version;
  }

  /// 各版本结构。**只允许追加，不允许改动已发布的分支** —— 用户库里已经跑过
  /// 低版本迁移，改旧分支会造成同版本不同结构。
  static void _applyV(int version, Database db) {
    switch (version) {
      case 1:
        db.execute('''
          CREATE TABLE cards (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            title       TEXT    NOT NULL,
            answer      TEXT    NOT NULL,
            search_text TEXT    NOT NULL,
            created_at  INTEGER NOT NULL,
            UNIQUE (title, answer)
          )
        ''');
        // 题面 + 答案严格相等才算同一张卡；来源单独成表，一卡多来源。
        db.execute('''
          CREATE TABLE card_sources (
            card_id     INTEGER NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
            source_name TEXT    NOT NULL DEFAULT '',
            source_url  TEXT    NOT NULL DEFAULT '',
            ai_state    TEXT    NOT NULL DEFAULT 'unknown',
            UNIQUE (card_id, source_name, source_url, ai_state)
          )
        ''');
        db.execute('''
          CREATE TABLE review_state (
            card_id          INTEGER PRIMARY KEY REFERENCES cards (id) ON DELETE CASCADE,
            state            TEXT    NOT NULL DEFAULT 'new',
            last_reviewed_at INTEGER
          )
        ''');
        // 每个学习空间只保留最近一组题；card_ids 是 JSON 数组文本。
        db.execute('''
          CREATE TABLE review_session (
            space_key       TEXT    PRIMARY KEY,
            card_ids        TEXT    NOT NULL,
            current_card_id INTEGER,
            updated_at      INTEGER NOT NULL
          )
        ''');
        db.execute('''
          CREATE TABLE course_bookmarks (
            platform_id    TEXT    NOT NULL,
            stable_url     TEXT    NOT NULL,
            title          TEXT    NOT NULL DEFAULT '',
            last_opened_at INTEGER NOT NULL,
            UNIQUE (platform_id, stable_url)
          )
        ''');
        db.execute(
          'CREATE INDEX idx_cards_search ON cards (search_text)',
        );
        db.execute(
          'CREATE INDEX idx_cards_created ON cards (created_at DESC)',
        );
        break;
      default:
        throw OcsDatabaseException('未知的题库结构版本：$version');
    }
  }
}

class OcsDatabaseException implements Exception {
  const OcsDatabaseException(this.message);
  final String message;
  @override
  String toString() => message;
}

class OcsSchemaTooNewException extends OcsDatabaseException {
  OcsSchemaTooNewException(int found, int supported)
      : super('本地题库结构版本（$found）高于当前掌上锡院支持的版本（$supported），'
            '请升级 App 后再打开 OCS 网课。');
}
