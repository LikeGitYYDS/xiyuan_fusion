package icu.wxxydouge.wxxy_pocket.widget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import icu.wxxydouge.wxxy_pocket.R

internal enum class WidgetKind(
    val provider: Class<out AppWidgetProvider>,
    val label: Int,
    val storageKey: String? = null,
    val destination: WidgetDestination = WidgetDestination.SCHEDULE,
) {
    SMALL(SmallWidgetProvider::class.java, R.string.widget_desc_small),
    MEDIUM(MediumWidgetProvider::class.java, R.string.widget_desc_medium),
    LARGE(LargeWidgetProvider::class.java, R.string.widget_desc_large),
    EXAM(ExamWidgetProvider::class.java, R.string.widget_name_exam, "widget_exam", WidgetDestination.EXAM),
    CARD(CardWidgetProvider::class.java, R.string.widget_name_card, "widget_card", WidgetDestination.CARD),
    COUNTDOWN(CountdownWidgetProvider::class.java, R.string.widget_name_countdown, "widget_countdown",
        WidgetDestination.COUNTDOWN),
    COUNTDOWN_WIDE(CountdownWidget2Provider::class.java, R.string.widget_name_countdown_wide,
        "widget_countdown_2", WidgetDestination.COUNTDOWN_WIDE);

    fun instances(context: Context, manager: AppWidgetManager): IntArray =
        manager.getAppWidgetIds(ComponentName(context, provider))

    fun readInfo(context: Context): String? = storageKey?.let {
        HomeWidgetPlugin.getData(context).all[it] as? String
    }
}

internal object WidgetDiagnostics {
    private fun prefs(context: Context) =
        context.getSharedPreferences("xiyuan_widget_diagnostics", Context.MODE_PRIVATE)

    fun render(
        context: Context,
        manager: AppWidgetManager,
        ids: IntArray,
        kind: WidgetKind,
        build: (Int) -> RemoteViews,
    ) {
        if (ids.isEmpty()) return
        var submitted = 0
        var error: String? = null
        for (id in ids) {
            try {
                manager.updateAppWidget(id, build(id))
                submitted++
            } catch (failure: RuntimeException) {
                error = failure.javaClass.simpleName
            }
        }
        prefs(context).edit()
            .putLong("${kind.name}_updated", System.currentTimeMillis())
            .putInt("${kind.name}_submitted", submitted)
            .putString("${kind.name}_error", error)
            .apply()
    }

    fun snapshot(context: Context): Map<String, Any> {
        val manager = AppWidgetManager.getInstance(context)
        val saved = prefs(context)
        val schedule = WidgetDataStore.read(context)
        val scheduleStatus = when {
            schedule == null -> "empty"
            WidgetDataStore.isStale(schedule) -> "stale"
            schedule.courses.isEmpty() -> "empty"
            else -> "ready"
        }
        val rows = WidgetKind.values().map { kind ->
            val raw = kind.readInfo(context)
            val data = when {
                kind.storageKey == null -> scheduleStatus
                raw == null -> "empty"
                InfoWidgetPayload.parse(raw) == null -> "invalid"
                else -> "ready"
            }
            mapOf(
                "label" to context.getString(kind.label),
                "installed" to kind.instances(context, manager).size,
                "data" to data,
                "submitted" to saved.getInt("${kind.name}_submitted", 0),
                "updatedAt" to saved.getLong("${kind.name}_updated", 0L),
                "error" to saved.getString("${kind.name}_error", null),
            )
        }
        return mapOf(
            "rows" to rows,
            "exactAlarm" to WidgetBootReceiver.canScheduleExact(context),
        )
    }
}
