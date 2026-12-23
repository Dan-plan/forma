package com.danplan.svodka

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat

/** Собирает уведомления только из приложений, которые выбрал пользователь. */
class NotificationCollector : NotificationListenerService() {
    // Мессенджер присылает всю переписку в каждом уведомлении: помним записанное.
    private val seen = object : LinkedHashMap<String, Unit>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Unit>?) = size > 500
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val allowed = Inbox.prefs(this).getStringSet("packages", emptySet()) ?: return
        if (sbn.packageName !in allowed || sbn.isOngoing) return
        val n = sbn.notification
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val extras = n.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()

        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        if (style != null && style.messages.isNotEmpty()) {
            val chat = style.conversationTitle?.toString() ?: title
            for (m in style.messages) {
                // Без автора приходят собственные ответы.
                val sender = m.person?.name?.toString() ?: continue
                put(sbn.packageName, chat, sender, m.text?.toString().orEmpty(), m.timestamp, true)
            }
            return
        }

        // Несколько сообщений списком: каждая строка отдельно.
        val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
        if (!lines.isNullOrEmpty()) {
            lines.forEach { put(sbn.packageName, title, "", it?.toString().orEmpty(), sbn.postTime, false) }
            return
        }
        val text = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_TEXT)
            ?: return
        put(sbn.packageName, title, "", text.toString(), sbn.postTime, false)
    }

    private fun put(pkg: String, chat: String, sender: String, text: String, time: Long, exact: Boolean) {
        val key = "$pkg|$chat|$sender|$text|${if (exact) time else 0}"
        if (seen.put(key, Unit) != null && exact) return
        Inbox.put(this, pkg, chat, sender, text, time, exact)
    }
}
