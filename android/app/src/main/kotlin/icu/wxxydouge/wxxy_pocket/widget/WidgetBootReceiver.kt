package icu.wxxydouge.wxxy_pocket.widget

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import java.time.LocalDate
import java.time.ZoneId

class WidgetBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val manager = AppWidgetManager.getInstance(context)
        for (provider in listOf(
            ExamWidgetProvider(), CardWidgetProvider(), CountdownWidgetProvider(), CountdownWidget2Provider(),
        )) {
            provider.render(context, manager, provider.kind.instances(context, manager))
        }
        TodayWidgetRenderer.updateAll(context)
        schedule(context)
    }

    companion object {
        private const val ACTION = "icu.wxxydouge.wxxy_pocket.WIDGET_DAILY_REFRESH"

        internal fun canScheduleExact(context: Context): Boolean {
            val alarm = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return false
            return Build.VERSION.SDK_INT < 31 || alarm.canScheduleExactAlarms()
        }

        internal fun nextMidnight(today: LocalDate, zone: ZoneId): Long =
            today.plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli()

        internal fun schedule(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val alarm = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val action = Intent(context, WidgetBootReceiver::class.java).setAction(ACTION)
            val pending = PendingIntent.getBroadcast(context, 0, action,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            if (WidgetKind.values().none { it.instances(context, manager).isNotEmpty() }) {
                alarm.cancel(pending)
                return
            }
            val zone = ZoneId.systemDefault()
            val next = nextMidnight(LocalDate.now(zone), zone)
            if (canScheduleExact(context)) {
                try {
                    if (Build.VERSION.SDK_INT >= 23) alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, pending)
                    else alarm.setExact(AlarmManager.RTC_WAKEUP, next, pending)
                    return
                } catch (_: SecurityException) {
                    // The permission can change after the check.
                }
            }
            if (Build.VERSION.SDK_INT >= 23) alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, pending)
            else alarm.set(AlarmManager.RTC_WAKEUP, next, pending)
        }
    }
}
