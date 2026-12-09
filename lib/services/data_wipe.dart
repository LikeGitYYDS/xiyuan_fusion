import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'academic_session.dart';
import 'campus/campus_store.dart';
import 'campus/campus_wallet.dart';
import 'campus/cloud_print.dart';
import 'campus_network/campus_webvpn.dart';
import 'info_widget_sync.dart';
import 'notification_service.dart';
import 'ocs/ocs_desktop_service.dart';
import 'ocs/ocs_review_store.dart';
import 'ocs/ocs_space_store.dart';
import 'widget_sync_service.dart';

/// Clears the academic account. Campus-network profiles and public news are separate.
class DataWipe {
  DataWipe._();

  static const _keys = {
    'user_showdoc_url',
    'user_password',
    'user_remember_password',
    'grade_push_showdoc_url',
    'grade_push_password',
    'grade_push_remember_password',
    'student_name',
    'grade_cache_v1',
    'card_balance_cache_v1',
    DormRoom.storageKey,
    'message_read_ids',
    'dropped_course_keys',
    'user_theme_mode',
    'user_primary_color',
    'disclaimer_dismissed',
    'jwgl_notice_dismissed',
  };
  static const _prefixes = [
    CampusWallet.electricityCachePrefix,
    'course_',
    'study_archive_',
    'exam_cache_',
    'textbook_cache_',
    'todo_',
  ];

  static Future<int> wipeAll() => AcademicSession.duringLogout(() async {
        // 内置 OCS 的浏览器环境、脚本、配置和登录状态都在当前学习空间目录里。
        // 先停掉客户端（含它启动的 Chrome），否则目录被占用、下一位还能打开旧环境。
        // 停不掉时 OcsStorageWipe 会保留 pending 标记并抛错，让 UI 提示重试，
        // 绝不静默解绑账户后留下可复用的旧会话。
        await OcsDesktopService.stop();
        await OcsStorageWipe.wipeSpace(
          await OcsSpace.currentKey(),
          openStore: OcsReviewStore.active,
        );

        LocalCampusService.clear();
        await CampusStore.clearSession();
        await CloudPrint.clear();
        await CampusWebVpnService.clearAcademicSession();

        final prefs = await SharedPreferences.getInstance();
        // remove() updates the in-memory cache even when the platform write fails.
        // Reload before retrying so a partial logout cannot mask a disk failure.
        await prefs.reload();
        final keys = prefs
            .getKeys()
            .where(
                (key) => _keys.contains(key) || _prefixes.any(key.startsWith))
            .toList();
        Future<void> remove(String key) async {
          if (!await prefs.remove(key)) throw StateError('账户数据清理失败');
        }

        for (final key in keys) {
          await remove(key);
        }
        DormRoom.current.value = null;

        await WidgetSyncService.clearTodayCourses();
        await InfoWidgetSync.clearAcademic();
        await NotificationService.cancelAll();
        NotificationService.pendingTodoId.value = null;
        const secure = FlutterSecureStorage();
        await secure.delete(key: 'secure_school_password');
        await secure.delete(key: 'secure_auth_token');

        // Unbind last so any failed step can be retried before another login.
        var removed = keys.length;
        for (final key in ['grade_push_username', 'user_username']) {
          if (prefs.containsKey(key)) {
            await remove(key);
            removed++;
          }
        }
        return removed;
      });
}
