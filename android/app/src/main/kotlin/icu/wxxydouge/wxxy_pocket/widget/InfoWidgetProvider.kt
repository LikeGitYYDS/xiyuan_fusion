package icu.wxxydouge.wxxy_pocket.widget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.widget.RemoteViews
import icu.wxxydouge.wxxy_pocket.R
import java.time.LocalDate
import java.time.temporal.ChronoUnit
import org.json.JSONObject

internal data class InfoWidgetPayload(val title: String, val detail: String, val date: LocalDate?) {
    fun displayDetail(today: LocalDate): String {
        val target = date ?: return detail
        val days = ChronoUnit.DAYS.between(today, target)
        val relative = when {
            days == 0L -> "今天"
            days > 0L -> "还有 $days 天"
            else -> "已过 ${-days} 天"
        }
        return listOf(relative, detail).filter { it.isNotBlank() }.joinToString(" · ")
    }

    companion object {
        fun parse(raw: String?): InfoWidgetPayload? = raw?.let {
            runCatching {
                val json = JSONObject(it)
                check(json.optInt("version") == 1)
                val title = json.getString("title").trim()
                check(title.isNotEmpty())
                val date = json.optString("date").takeIf(String::isNotBlank)?.let(LocalDate::parse)
                InfoWidgetPayload(title, json.optString("detail"), date)
            }.getOrNull()
        }
    }
}

abstract class InfoWidgetProvider : AppWidgetProvider() {
    internal abstract val kind: WidgetKind

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context, manager, ids)
        WidgetBootReceiver.schedule(context)
    }

    override fun onDisabled(context: Context) {
        WidgetBootReceiver.schedule(context)
    }

    internal fun render(context: Context, manager: AppWidgetManager, ids: IntArray) {
        WidgetDiagnostics.render(context, manager, ids, kind) {
            val payload = InfoWidgetPayload.parse(kind.readInfo(context))
            val views = RemoteViews(context.packageName, R.layout.widget_info)
            views.setTextViewText(R.id.widget_next, payload?.title ?: context.getString(kind.label))
            views.setTextViewText(
                R.id.widget_next_sub,
                payload?.displayDetail(LocalDate.now()) ?: context.getString(R.string.widget_open_app),
            )
            views.setOnClickPendingIntent(R.id.widget_root, LaunchIntents.open(context, kind.destination))
            views
        }
    }
}

class ExamWidgetProvider : InfoWidgetProvider() {
    override val kind = WidgetKind.EXAM
}

class CardWidgetProvider : InfoWidgetProvider() {
    override val kind = WidgetKind.CARD
}

class CountdownWidgetProvider : InfoWidgetProvider() {
    override val kind = WidgetKind.COUNTDOWN
}

class CountdownWidget2Provider : InfoWidgetProvider() {
    override val kind = WidgetKind.COUNTDOWN_WIDE
}
