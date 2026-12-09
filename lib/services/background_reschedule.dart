import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../repositories/todo_repository.dart';
import 'course_reminder_service.dart';

/// 通知 Android 后台任务本次排程的结果，以便系统释放 Flutter 引擎。
Future<void> rescheduleInBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('xiyuan_pocket/reminder_reschedule');
  var completed = false;
  try {
    final todos = await TodoRepository.instance.rescheduleAll();
    await CourseReminderService.rescheduleAll();
    completed = todos.failed == 0;
  } catch (error) {
    debugPrint('后台提醒重排失败（${error.runtimeType}）');
  } finally {
    try {
      await channel.invokeMethod<void>('finished', completed);
    } catch (error) {
      debugPrint('后台提醒重排结果发送失败（${error.runtimeType}）');
    }
  }
}
