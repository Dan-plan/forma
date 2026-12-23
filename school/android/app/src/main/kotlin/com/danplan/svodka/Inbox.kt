package com.danplan.svodka

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Папка, через которую сообщения попадают в приложение: одно сообщение = один файл. */
object Inbox {
    fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences("svodka", Context.MODE_PRIVATE)

    private fun dir(context: Context) = File(context.filesDir, "inbox").apply { mkdirs() }

    /** Копирует картинку к нам, уменьшая до размера, удобного нейросети. */
    fun saveImage(context: Context, uri: Uri): String? = try {
        val bitmap = if (Build.VERSION.SDK_INT >= 28) {
            // Этот способ сам учитывает поворот снимка.
            ImageDecoder.decodeBitmap(
                ImageDecoder.createSource(context.contentResolver, uri)
            ) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val side = maxOf(info.size.width, info.size.height)
                if (side > MAX_SIDE) decoder.setTargetSize(
                    maxOf(1, info.size.width * MAX_SIDE / side),
                    maxOf(1, info.size.height * MAX_SIDE / side),
                )
            }
        } else {
            val options = BitmapFactory.Options().apply { inSampleSize = 2 }
            context.contentResolver.openInputStream(uri)
                .use { BitmapFactory.decodeStream(it, null, options) }
        }
        bitmap?.let { saveImage(context, it) }
    } catch (e: Exception) {
        null
    }

    fun saveImage(context: Context, bitmap: Bitmap): String {
        val name = "${UUID.randomUUID()}.jpg"
        File(dir(context), name).outputStream()
            .use { bitmap.compress(Bitmap.CompressFormat.JPEG, 88, it) }
        return name
    }

    private const val MAX_SIDE = 2000

    fun put(
        context: Context,
        source: String,
        chat: String,
        sender: String,
        text: String,
        time: Long,
        exact: Boolean,
        image: String? = null,
    ) {
        if (text.isBlank() && image == null) return
        val dir = dir(context)
        val name = "%015d-%s".format(time, UUID.randomUUID())
        val json = JSONObject()
            .put("source", source).put("chat", chat).put("sender", sender)
            .put("text", text).put("time", time).put("exact", exact)
            .put("image", image.orEmpty())
        // Сначала пишем во временный файл, чтобы приложение не прочло половину.
        val tmp = File(dir, "$name.tmp")
        tmp.writeText(json.toString())
        tmp.renameTo(File(dir, "$name.json"))
    }
}
