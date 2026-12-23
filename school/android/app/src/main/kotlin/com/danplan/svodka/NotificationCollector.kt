package com.danplan.svodka

import android.app.Notification
import android.graphics.Bitmap
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat
import org.json.JSONArray

/** Собирает уведомления только из приложений, которые выбрал пользователь. */
class NotificationCollector : NotificationListenerService() {
    // Мессенджер присылает всю переписку в каждом уведомлении: помним записанное.
    private val seen = object : LinkedHashMap<String, Unit>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Unit>?) = size > 500
    }

    /** Настройка одного приложения: какие чаты брать и скрывать ли уведомления. */
    private class Source(val words: List<String>, val hide: Boolean) {
        fun accepts(chat: String) =
            words.isEmpty() || words.any { chat.lowercase().contains(it) }
    }

    private fun source(pkg: String): Source? {
        val list = JSONArray(Inbox.prefs(this).getString("sources", null) ?: "[]")
        for (i in 0 until list.length()) {
            val o = list.getJSONObject(i)
            if (o.getString("p") != pkg) continue
            val words = o.getString("c").lowercase().split(",").map { it.trim() }
            return Source(words.filter { it.isNotEmpty() }, o.optBoolean("h"))
        }
        return null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val source = source(sbn.packageName) ?: return
        if (sbn.isOngoing) return
        val n = sbn.notification
        // Общая шапка группы: сообщений в ней нет.
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        // Звонки не трогаем, чтобы их не пропустить.
        if (n.category == Notification.CATEGORY_CALL) return

        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        val title = n.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val chat = style?.conversationTitle?.toString() ?: title
        if (!source.accepts(chat)) return

        val stored = if (style != null && style.messages.isNotEmpty()) {
            style.messages.count { putMessage(sbn.packageName, chat, it) } > 0
        } else {
            putPlain(sbn, chat)
        }
        // Скрываем, только если содержимое точно сохранено.
        if (source.hide && stored) cancelNotification(sbn.key)
    }

    private fun putMessage(
        pkg: String, chat: String, m: NotificationCompat.MessagingStyle.Message,
    ): Boolean {
        // Без автора приходят собственные ответы.
        val sender = m.person?.name?.toString() ?: return false
        val text = m.text?.toString().orEmpty()
        val key = "$pkg|$chat|$sender|$text|${m.timestamp}"
        if (key in seen) return true
        val image = m.dataUri
            ?.takeIf { m.dataMimeType?.startsWith("image/") == true }
            ?.let { Inbox.saveImage(this, it) }
        if (text.isBlank() && image == null) return false
        Inbox.put(this, pkg, chat, sender, text, m.timestamp, true, image)
        seen[key] = Unit
        return true
    }

    @Suppress("DEPRECATION")
    private fun putPlain(sbn: StatusBarNotification, chat: String): Boolean {
        val extras = sbn.notification.extras
        val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.map { it?.toString().orEmpty() }?.filter { it.isNotBlank() }
        if (!lines.isNullOrEmpty()) {
            lines.forEach { Inbox.put(this, sbn.packageName, chat, "", it, sbn.postTime, false) }
            return true
        }
        val text = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_TEXT))?.toString().orEmpty()
        val picture = extras.getParcelable<Bitmap>(Notification.EXTRA_PICTURE)
        val image = picture?.let { Inbox.saveImage(this, it) }
        if (text.isBlank() && image == null) return false
        Inbox.put(this, sbn.packageName, chat, "", text, sbn.postTime, image != null, image)
        return true
    }
}
