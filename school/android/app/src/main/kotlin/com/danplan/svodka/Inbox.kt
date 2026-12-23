package com.danplan.svodka

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Папка, через которую сообщения попадают в приложение: одно сообщение = один файл. */
object Inbox {
    fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences("svodka", Context.MODE_PRIVATE)

    fun put(
        context: Context,
        source: String,
        chat: String,
        sender: String,
        text: String,
        time: Long,
        exact: Boolean,
    ) {
        if (text.isBlank()) return
        val dir = File(context.filesDir, "inbox").apply { mkdirs() }
        val name = "%015d-%s".format(time, UUID.randomUUID())
        val json = JSONObject()
            .put("source", source).put("chat", chat).put("sender", sender)
            .put("text", text).put("time", time).put("exact", exact)
        // Сначала пишем во временный файл, чтобы приложение не прочло половину.
        val tmp = File(dir, "$name.tmp")
        tmp.writeText(json.toString())
        tmp.renameTo(File(dir, "$name.json"))
    }
}
