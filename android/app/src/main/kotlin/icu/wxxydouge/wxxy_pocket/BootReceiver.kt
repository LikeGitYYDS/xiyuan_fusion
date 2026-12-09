package icu.wxxydouge.wxxy_pocket

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import icu.wxxydouge.wxxy_pocket.campusnet.CampusMonitorService
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/// 开机、应用覆盖安装或系统时钟变化后，安排后台任务重建未来提醒。
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val policy = when (intent?.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED,
            "android.intent.action.QUICKBOOT_POWERON" -> ExistingWorkPolicy.KEEP
            // 时钟变化若发生在重排途中，等当前任务结束后按新时间再排一次。
            Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED ->
                ExistingWorkPolicy.APPEND_OR_REPLACE
            else -> return
        }
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) {
            CampusMonitorService.resumeAfterBoot(context)
        }
        WorkManager.getInstance(context).enqueueUniqueWork(
            "reschedule-reminders", policy,
            OneTimeWorkRequestBuilder<RescheduleRemindersWorker>().build()
        )
    }
}

class RescheduleRemindersWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = withContext(Dispatchers.Main) {
        val engine = FlutterEngine(applicationContext)
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "xiyuan_pocket/reminder_reschedule")
        try {
            val finished = CompletableDeferred<Boolean>()
            channel.setMethodCallHandler { call, reply ->
                if (call.method == "finished") {
                    reply.success(null)
                    finished.complete(call.arguments == true)
                } else {
                    reply.notImplemented()
                }
            }
            val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(bundle, "notificationRescheduleEntrypoint")
            )
            when (withTimeoutOrNull(45_000L) { finished.await() }) {
                true -> Result.success()
                false -> Result.failure()
                null -> {
                    Log.w("ReminderReschedule", "Timed out waiting for Dart reminders")
                    Result.retry()
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            Log.e("ReminderReschedule", "Could not restore reminders: ${error.javaClass.simpleName}")
            Result.failure()
        } finally {
            channel.setMethodCallHandler(null)
            engine.destroy()
        }
    }
}
