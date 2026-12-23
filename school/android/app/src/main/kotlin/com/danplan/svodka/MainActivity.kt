package com.danplan.svodka

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // При повороте экрана тот же intent приходит снова: второй раз не берём.
        if (savedInstanceState == null) takeShared(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        takeShared(intent)
    }

    private fun takeShared(intent: Intent?) {
        if (intent == null) return
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        // Открытие из списка недавних повторяет старый intent.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty()
        val now = System.currentTimeMillis()
        val images = sharedUris(intent).mapNotNull { Inbox.saveImage(this, it) }
        if (images.isEmpty()) {
            if (intent.type?.startsWith("image/") == true && text.isBlank()) {
                Toast.makeText(this, R.string.image_failed, Toast.LENGTH_LONG).show()
            }
            Inbox.put(this, "share", "", "", text, now, true)
        }
        images.forEachIndexed { i, image ->
            Inbox.put(this, "share", "", "", if (i == 0) text else "", now, true, image)
        }
    }

    @Suppress("DEPRECATION")
    private fun sharedUris(intent: Intent): List<Uri> {
        val uris = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        } else {
            listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }
        // Чужое приложение не должно подсунуть нам наши же файлы.
        return uris.filter {
            it.scheme == "content" && it.authority?.startsWith(packageName) != true
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "svodka/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAccess" -> result.success(
                        NotificationManagerCompat.getEnabledListenerPackages(this)
                            .contains(packageName)
                    )
                    "openAccess" -> {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(null)
                    }
                    "setSources" -> {
                        Inbox.prefs(this).edit()
                            .putString("sources", call.arguments<String>()).apply()
                        result.success(null)
                    }
                    "listApps" -> Thread {
                        val apps = launcherApps()
                        runOnUiThread { result.success(apps) }
                    }.start()
                    else -> result.notImplemented()
                }
            }
    }

    private fun launcherApps(): List<Map<String, String>> {
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return packageManager.queryIntentActivities(main, 0)
            .filter { it.activityInfo.packageName != packageName }
            .distinctBy { it.activityInfo.packageName }
            .map {
                mapOf(
                    "package" to it.activityInfo.packageName,
                    "label" to it.loadLabel(packageManager).toString(),
                )
            }
            .sortedBy { it["label"]!!.lowercase() }
    }
}
