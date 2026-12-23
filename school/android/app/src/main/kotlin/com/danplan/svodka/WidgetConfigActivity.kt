package com.danplan.svodka

import android.app.Activity
import android.app.AlertDialog
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle

/** Спрашивает при установке виджета, какое правило в нём показывать. */
class WidgetConfigActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val id = intent.getIntExtra(
            AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID,
        )
        val answer = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        setResult(RESULT_CANCELED, answer)
        if (id == AppWidgetManager.INVALID_APPWIDGET_ID) return finish()

        val options = listOf(0 to getString(R.string.widget_all)) + SvodkaWidget.filters(this)
        AlertDialog.Builder(this)
            .setTitle(R.string.widget_choose)
            .setItems(options.map { it.second }.toTypedArray()) { _, i ->
                Inbox.prefs(this).edit().putInt("widget_$id", options[i].first).apply()
                SvodkaWidget.draw(this, AppWidgetManager.getInstance(this), id)
                setResult(RESULT_OK, answer)
                finish()
            }
            .setOnCancelListener { finish() }
            .show()
    }
}
