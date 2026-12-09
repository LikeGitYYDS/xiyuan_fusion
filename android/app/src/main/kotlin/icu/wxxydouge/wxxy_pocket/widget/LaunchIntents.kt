package icu.wxxydouge.wxxy_pocket.widget

import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import icu.wxxydouge.wxxy_pocket.MainActivity

internal enum class WidgetDestination(val requestCode: Int, val host: String) {
    SCHEDULE(1001, "schedule"),
    EXAM(1002, "exam"),
    CARD(1003, "card"),
    COUNTDOWN(1004, "countdown"),
    COUNTDOWN_WIDE(1005, "countdown");

    val link: String
        get() = if (this == COUNTDOWN_WIDE) "xiyuan-widget://$host?slot=wide"
            else "xiyuan-widget://$host"
}

internal object LaunchIntents {
    const val ACTION = "es.antonborri.home_widget.action.LAUNCH"

    fun open(context: Context, destination: WidgetDestination): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = ACTION
            data = Uri.parse(destination.link)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        if (Build.VERSION.SDK_INT < 35) {
            return PendingIntent.getActivity(context, destination.requestCode, intent, flags)
        }
        val options = ActivityOptions.makeBasic().apply {
            setPendingIntentCreatorBackgroundActivityStartMode(
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED,
            )
        }
        return PendingIntent.getActivity(context, destination.requestCode, intent, flags, options.toBundle())
    }
}
