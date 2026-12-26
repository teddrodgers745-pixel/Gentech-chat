package app.gentech.gentech_downloads

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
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
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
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
class GentechDownloadsPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    private lateinit var channel: MethodChannel
    private var context: Context? = null
    private var activity: Activity? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.gentech/downloads")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        registerPermissionListener(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(
        binding: ActivityPluginBinding,
    ) {
        activity = binding.activity
        registerPermissionListener(binding)
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        if (call.method == "htmlToPdf") {
            handleHtmlToPdf(call, result)
            return
        }
        if (call.method == "generationService" ||
            call.method == "notificationPermission"
        ) {
            handleGenerationService(call, result)
            return
        }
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

    // -----------------------------------------------------------------
    // L42: печать HTML в настоящий PDF локальным WebView.
    //
    // Решение Tedd: HTML от модели не вырезать, а дать перевод в PDF
    // одним кликом с сохранением дизайна. Печать идёт через
    // PrintDocumentAdapter WebView напрямую в файл (без системного
    // диалога печати): A4, поля задаёт печатный CSS документа
    // (нормализация на Dart-стороне), здесь minMargins = NO_MARGINS,
    // чтобы адаптер не добавлял вторые поля поверх CSS.
    // Изоляция та же, что у превью Canvas: JavaScript выключен,
    // внешние загрузки (http/https/file/content) режутся в
    // shouldInterceptRequest, доступа к файлам устройства нет.
    // Ссылки в готовом PDF кликабельны настолько, насколько это
    // делает Chromium-адаптер печати; отдельно мы их не рисуем.
    // Одно задание за раз: WebView печатает одно задание, очередь
    // честно ждёт, а не плодит параллельные WebView.
    // -----------------------------------------------------------------

    private data class HtmlPrintJob(
        val html: String,
        val title: String,
        val result: Result,
    )

    private val printQueue = ArrayDeque<HtmlPrintJob>()
    private var printBusy = false

    private fun handleHtmlToPdf(call: MethodCall, result: Result) {
        val html = call.argument<String>("html")
        if (html.isNullOrBlank()) {
            result.error("bad_args", "html is required", null)
            return
        }
        val title = call.argument<String>("title")?.trim().orEmpty()
        printQueue.addLast(HtmlPrintJob(html, title, result))
        pumpPrintQueue()
    }

    private fun pumpPrintQueue() {
        if (printBusy) return
        val job = printQueue.removeFirstOrNull() ?: return
        printBusy = true
        val ctx: Context? = activity ?: context
        if (ctx == null) {
            printBusy = false
            job.result.error("print_failed", "Нет контекста для печати", null)
            pumpPrintQueue()
            return
        }
        val main = Handler(Looper.getMainLooper())
        var finished = false
        var webView: WebView? = null
        var timeout: Runnable? = null

        fun cleanup() {
            timeout?.let { main.removeCallbacks(it) }
            try {
                webView?.stopLoading()
                webView?.destroy()
            } catch (_: Exception) {
            }
            webView = null
        }

        fun fail(message: String?) {
            if (finished) return
            finished = true
            cleanup()
            printBusy = false
            job.result.error(
                "print_failed",
                message ?: "Печать HTML в PDF не удалась",
                null,
            )
            pumpPrintQueue()
        }

        fun succeed(bytes: ByteArray, pageCount: Int?) {
            if (finished) return
            finished = true
            cleanup()
            printBusy = false
            job.result.success(
                mapOf("bytes" to bytes, "pageCount" to pageCount),
            )
            pumpPrintQueue()
        }

        try {
            val view = WebView(ctx)
            webView = view
            view.settings.apply {
                javaScriptEnabled = false
                domStorageEnabled = false
                allowFileAccess = false
                allowContentAccess = false
                blockNetworkLoads = true
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                loadsImagesAutomatically = true
            }
            var printStarted = false
            view.webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): WebResourceResponse? {
                    val scheme = request?.url?.scheme?.lowercase()
                    return if (scheme == "http" || scheme == "https" ||
                        scheme == "file" || scheme == "content"
                    ) {
                        WebResourceResponse(
                            "text/plain",
                            "utf-8",
                            ByteArrayInputStream(ByteArray(0)),
                        )
                    } else {
                        null
                    }
                }

                override fun onReceivedError(
                    view: WebView?,
                    request: WebResourceRequest?,
                    error: WebResourceError?,
                ) {
                    // Ошибки подресурсов не валят печать: внешние
                    // загрузки и так запрещены, документ автономен.
                    if (request?.isForMainFrame == true) {
                        fail(error?.description?.toString())
                    }
                }

                override fun onPageFinished(view: WebView?, url: String?) {
                    if (printStarted || finished) return
                    printStarted = true
                    // Даём вёрстке и SVG устояться перед печатью.
                    main.postDelayed({
                        if (!finished) startPrint(view, job, ::fail, ::succeed)
                    }, 350)
                }
            }
            timeout = Runnable { fail("Печать HTML заняла слишком долго") }
            main.postDelayed(timeout, 30_000)
            view.loadDataWithBaseURL(null, job.html, "text/html", "UTF-8", null)
        } catch (e: Exception) {
            fail(e.message)
        }
    }

    private fun startPrint(
        view: WebView?,
        job: HtmlPrintJob,
        fail: (String?) -> Unit,
        succeed: (ByteArray, Int?) -> Unit,
    ) {
        val ctx: Context? = activity ?: context
        if (view == null || ctx == null) {
            fail("Нет WebView для печати")
            return
        }
        try {
            val adapter = view.createPrintDocumentAdapter(
                job.title.ifBlank { "document" },
            )
            val attrs = PrintAttributes.Builder()
                .setMediaSize(PrintAttributes.MediaSize.ISO_A4)
                .setMinMargins(PrintAttributes.Margins.NO_MARGINS)
                .setColorMode(PrintAttributes.COLOR_MODE_COLOR)
                .setResolution(
                    PrintAttributes.Resolution("gentech", "300 dpi", 300, 300),
                )
                .build()
            adapter.onLayout(
                null,
                attrs,
                null,
                object : PrintDocumentAdapter.LayoutResultCallback() {
                    override fun onLayoutFinished(
                        info: PrintDocumentInfo,
                        changed: Boolean,
                    ) {
                        writePrint(adapter, ctx, fail, succeed)
                    }

                    override fun onLayoutFailed(error: CharSequence?) {
                        fail(error?.toString())
                    }

                    override fun onLayoutCancelled() {
                        fail("Печать отменена")
                    }
                },
                null,
            )
        } catch (e: Exception) {
            fail(e.message)
        }
    }

    private fun writePrint(
        adapter: PrintDocumentAdapter,
        ctx: Context,
        fail: (String?) -> Unit,
        succeed: (ByteArray, Int?) -> Unit,
    ) {
        var fd: ParcelFileDescriptor? = null
        var temp: File? = null
        try {
            temp = File.createTempFile("gentech-html-", ".pdf", ctx.cacheDir)
            fd = ParcelFileDescriptor.open(
                temp,
                ParcelFileDescriptor.MODE_WRITE_ONLY or
                    ParcelFileDescriptor.MODE_CREATE or
                    ParcelFileDescriptor.MODE_TRUNCATE,
            )
            val outFile = temp
            val outFd = fd
            adapter.onWrite(
                arrayOf(PageRange.ALL_PAGES),
                outFd,
                null,
                object : PrintDocumentAdapter.WriteResultCallback() {
                    override fun onWriteFinished(pages: Array<out PageRange>) {
                        try {
                            outFd.close()
                            val bytes = outFile.readBytes()
                            if (bytes.isEmpty()) {
                                fail("Печать HTML дала пустой PDF")
                                return
                            }
                            var pageCount: Int? = null
                            try {
                                ParcelFileDescriptor.open(
                                    outFile,
                                    ParcelFileDescriptor.MODE_READ_ONLY,
                                ).use { readFd ->
                                    PdfRenderer(readFd).use { renderer ->
                                        pageCount = renderer.pageCount
                                    }
                                }
                            } catch (_: Exception) {
                                pageCount = null
                            }
                            succeed(bytes, pageCount)
                        } catch (e: Exception) {
                            fail(e.message)
                        } finally {
                            try {
                                outFile.delete()
                            } catch (_: Exception) {
                            }
                        }
                    }

                    override fun onWriteFailed(error: CharSequence?) {
                        try {
                            outFd.close()
                        } catch (_: Exception) {
                        }
                        try {
                            outFile.delete()
                        } catch (_: Exception) {
                        }
                        fail(error?.toString())
                    }

                    override fun onWriteCancelled() {
                        try {
                            outFd.close()
                        } catch (_: Exception) {
                        }
                        try {
                            outFile.delete()
                        } catch (_: Exception) {
                        }
                        fail("Печать отменена")
                    }
                },
            )
        } catch (e: Exception) {
            try {
                fd?.close()
            } catch (_: Exception) {
            }
            try {
                temp?.delete()
            } catch (_: Exception) {
            }
            fail(e.message)
        }
    }

    // -----------------------------------------------------------------
    // L42: foreground service генерации и разрешение уведомлений.
    // Служба стартует при начале генерации (приложение на экране,
    // старт из фона не нужен и Android его запрещает) и
    // останавливается при завершении последней. Отказ в уведомлении
    // на Android 13+ службу не запускает: генерация в активном
    // приложении работает как раньше, в фоне честно деградирует до
    // прерванного ответа с «Продолжить» из L41.
    // -----------------------------------------------------------------

    private var permissionResult: Result? = null

    private fun registerPermissionListener(binding: ActivityPluginBinding) {
        binding.addRequestPermissionsResultListener { code, _, grantResults ->
            if (code != NOTIFICATION_PERMISSION_CODE) {
                false
            } else {
                val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
                permissionResult?.success(granted)
                permissionResult = null
                true
            }
        }
    }

    private fun handleGenerationService(call: MethodCall, result: Result) {
        val ctx: Context? = activity ?: context
        if (ctx == null) {
            result.success(false)
            return
        }
        try {
            if (call.method == "notificationPermission") {
                if (Build.VERSION.SDK_INT < 33) {
                    result.success(true)
                    return
                }
                val granted = ctx.checkSelfPermission(
                    Manifest.permission.POST_NOTIFICATIONS,
                ) == PackageManager.PERMISSION_GRANTED
                if (granted) {
                    result.success(true)
                    return
                }
                val act = activity
                if (act == null) {
                    result.success(false)
                    return
                }
                // Один запрос за раз: повторный вызов во время
                // системного диалога честно отвечает отказом, а не
                // плодит диалоги поверх генерации.
                if (permissionResult != null) {
                    result.success(false)
                    return
                }
                permissionResult = result
                act.requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    NOTIFICATION_PERMISSION_CODE,
                )
                return
            }
            val count = call.argument<Int>("count") ?: 0
            if (count > 0) {
                GenerationForegroundService.start(ctx, count)
            } else {
                GenerationForegroundService.stop(ctx)
            }
            result.success(true)
        } catch (_: Exception) {
            // Ограничения системы не должны ломать генерацию:
            // честный false, Dart-сторона деградирует до L41.
            result.success(false)
        }
    }

    private companion object {
        const val NOTIFICATION_PERMISSION_CODE = 42043
    }
}
