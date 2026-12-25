package app.gentech.gentech_downloads

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import java.io.ByteArrayOutputStream
import java.io.File
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result

/**
 * Сохранение экспорта в публичную папку Download/GenTech через
 * MediaStore Downloads и рендер страниц PDF системным PdfRenderer
 * для встроенного просмотрщика (L36). Android 10+ (API 29) для
 * MediaStore: разрешений не нужно, файл виден в файловом
 * менеджере и папке Download. Ниже API 29 возвращаем null —
 * Dart-сторона уходит в фолбэк в папку приложения,
 * WRITE_EXTERNAL_STORAGE ради этого не запрашиваем.
 */
class GentechDownloadsPlugin : FlutterPlugin, MethodCallHandler {
    private lateinit var channel: MethodChannel
    private var context: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.gentech/downloads")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        if (call.method == "pdfPageCount" || call.method == "pdfRenderPage") {
            handlePdf(call, result)
            return
        }
        if (call.method != "saveToDownloads") {
            result.notImplemented()
            return
        }
        val ctx = context
        if (ctx == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(null)
            return
        }
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val bytes = call.argument<ByteArray>("bytes")
        if (fileName.isNullOrBlank() || bytes == null) {
            result.error("bad_args", "fileName and bytes are required", null)
            return
        }
        // MediaStore IO — не на главном потоке.
        Thread {
            val main = Handler(Looper.getMainLooper())
            try {
                val path = save(ctx, fileName, mimeType, bytes)
                main.post { result.success(mapOf("path" to path)) }
            } catch (e: Exception) {
                main.post { result.error("save_failed", e.message, null) }
            }
        }.start()
    }

    /**
     * PdfRenderer: число страниц и PNG одной страницы. Каждый вызов
     * открывает свой рендерер в фоновом потоке и закрывает его:
     * состояние между вызовами не держим, конкурентные страницы из
     * списка просмотрщика друг другу не мешают. Защита от огромных
     * файлов и битмапов — лимиты ниже, ошибка честно уходит в Dart.
     */
    private fun handlePdf(call: MethodCall, result: Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.error("bad_args", "path is required", null)
            return
        }
        val pageIndex = call.argument<Int>("page") ?: 0
        val wantedWidth = (call.argument<Int>("width") ?: 1080)
            .coerceIn(240, 2600)
        Thread {
            val main = Handler(Looper.getMainLooper())
            try {
                val file = File(path)
                if (!file.isFile) {
                    throw IllegalStateException("PDF file not found")
                }
                if (file.length() > 64L * 1024 * 1024) {
                    throw IllegalStateException("PDF file is too large")
                }
                ParcelFileDescriptor.open(
                    file,
                    ParcelFileDescriptor.MODE_READ_ONLY,
                ).use { fd ->
                    PdfRenderer(fd).use { renderer ->
                        val pageCount = renderer.pageCount
                        if (call.method == "pdfPageCount") {
                            main.post {
                                result.success(mapOf("pageCount" to pageCount))
                            }
                        } else if (pageIndex < 0 || pageIndex >= pageCount) {
                            throw IllegalStateException("PDF page out of range")
                        } else renderer.openPage(pageIndex).use { page ->
                            val scale = wantedWidth.toFloat() /
                                page.width.coerceAtLeast(1)
                            var bitmapWidth = wantedWidth
                            var bitmapHeight =
                                (page.height * scale).toInt().coerceAtLeast(1)
                            // Потолок высоты битмапа: длинная страница
                            // ужимается целиком, а не режется.
                            if (bitmapHeight > 4096) {
                                val shrink = 4096f / bitmapHeight
                                bitmapHeight = 4096
                                bitmapWidth =
                                    (bitmapWidth * shrink).toInt()
                                        .coerceAtLeast(1)
                            }
                            val bitmap = Bitmap.createBitmap(
                                bitmapWidth,
                                bitmapHeight,
                                Bitmap.Config.ARGB_8888,
                            )
                            try {
                                Canvas(bitmap).drawColor(Color.WHITE)
                                page.render(
                                    bitmap,
                                    null,
                                    null,
                                    PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                                )
                                val out = ByteArrayOutputStream()
                                bitmap.compress(
                                    Bitmap.CompressFormat.PNG,
                                    100,
                                    out,
                                )
                                val bytes = out.toByteArray()
                                main.post {
                                    result.success(
                                        mapOf(
                                            "bytes" to bytes,
                                            "width" to bitmapWidth,
                                            "height" to bitmapHeight,
                                            "pageCount" to pageCount,
                                        ),
                                    )
                                }
                            } finally {
                                bitmap.recycle()
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                main.post { result.error("pdf_failed", e.message, null) }
            }
        }.start()
    }

    private fun save(
        ctx: Context,
        fileName: String,
        mimeType: String,
        bytes: ByteArray,
    ): String {
        val resolver = ctx.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(
                MediaStore.Downloads.RELATIVE_PATH,
                Environment.DIRECTORY_DOWNLOADS + "/GenTech",
            )
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri: Uri = resolver.insert(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            values,
        ) ?: throw IllegalStateException("MediaStore insert returned null")
        try {
            resolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("MediaStore stream is null")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            // Не оставляем висячий pending-файл в Download.
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            throw e
        }
        // MediaStore мог переименовать дубль («имя (1).pdf») — в снек
        // должно попасть фактическое имя, а не запрошенное.
        var actualName = fileName
        resolver.query(
            uri,
            arrayOf(MediaStore.Downloads.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(MediaStore.Downloads.DISPLAY_NAME)
                if (idx >= 0) {
                    cursor.getString(idx)?.let { actualName = it }
                }
            }
        }
        return "Download/GenTech/$actualName"
    }
}
