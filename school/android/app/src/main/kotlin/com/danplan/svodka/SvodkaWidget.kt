package com.danplan.svodka

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONArray

/** Виджет показывает находки одного правила или всех сразу. */
class SvodkaWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) = appWidgetIds.forEach { draw(context, appWidgetManager, it) }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        val edit = Inbox.prefs(context).edit()
        appWidgetIds.forEach { edit.remove("widget_$it") }
        edit.apply()
    }

    companion object {
        /** Пары «id правила, название» для экрана настройки. */
        fun filters(context: Context): List<Pair<Int, String>> {
            val a = data(context)
            return (0 until a.length()).map {
                a.getJSONObject(it).getInt("id") to a.getJSONObject(it).getString("name")
            }
        }

        private fun data(context: Context) =
            JSONArray(HomeWidgetPlugin.getData(context).getString("filters", null) ?: "[]")

        fun draw(context: Context, manager: AppWidgetManager, id: Int) {
            val chosen = Inbox.prefs(context).getInt("widget_$id", 0)
            val all = data(context)
            var title = context.getString(R.string.app_name)
            val lines = mutableListOf<String>()
            for (i in 0 until all.length()) {
                val f = all.getJSONObject(i)
                if (chosen != 0 && f.getInt("id") != chosen) continue
                if (chosen != 0) title = f.getString("name")
                val a = f.getJSONArray("lines")
                for (k in 0 until a.length()) lines += "• " + a.getString(k)
            }
            val views = RemoteViews(context.packageName, R.layout.widget_svodka)
            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(
                R.id.widget_body,
                if (lines.isEmpty()) context.getString(R.string.widget_empty)
                else lines.joinToString("\n"),
            )
            views.setOnClickPendingIntent(
                R.id.widget_root,
                PendingIntent.getActivity(
                    context, 0, Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            manager.updateAppWidget(id, views)
        }
    }
}
