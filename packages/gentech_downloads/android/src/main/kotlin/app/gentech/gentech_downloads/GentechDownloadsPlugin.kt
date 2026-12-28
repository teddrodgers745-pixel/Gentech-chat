package app.gentech.gentech_downloads

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.GentechLayoutResultCallback
import android.print.GentechWriteResultCallback
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentInfo
import android.provider.MediaStore
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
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
        if (call.method == "secretRead" || call.method == "secretWrite" ||
            call.method == "secretDelete"
        ) {
            handleSecret(call, result)
            return
        }
        if (call.method == "htmlToPdf") {
            handleHtmlToPdf(call, result)
            return
        }
        if (call.method == "cancelHtmlToPdf") {
            val jobId = call.argument<String>("jobId")
            result.success(jobId != null && cancelPrintJob(jobId))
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
        if (call.method == "pdfInspect") {
            handlePdfInspect(call, result)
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


    // L49-A: секреты, зашифрованные ключом Android Keystore.
    // Ключ AES-256-GCM генерируется внутри Keystore и не покидает
    // его; в приватном SharedPreferences-файле gentech_secure_secrets
    // лежат только Base64(IV || шифртекст). Файл исключён из Android
    // Backup правилами в tools/android_patch.py: без ключа Keystore
    // шифртекст бесполезен, а с ним — не должен уезжать с устройства.
    private fun handleSecret(call: MethodCall, result: Result) {
        val ctx = context
        if (ctx == null) {
            result.error("no_context", "plugin is not attached", null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            result.error("keystore_unavailable", "Android Keystore AES requires API 23+", null)
            return
        }
        val name = call.argument<String>("name")
        if (name.isNullOrBlank() || name.length > 200) {
            result.error("bad_args", "secret name is required", null)
            return
        }
        // Криптография и диск — не на главном потоке.
        Thread {
            val main = Handler(Looper.getMainLooper())
            // Сериализация: параллельная первая генерация ключа
            // Keystore не должна перезаписать ключ под уже
            // зашифрованными секретами.
            synchronized(SECRET_LOCK) {
            try {
                val prefs = ctx.getSharedPreferences(
                    SECRET_PREFS, Context.MODE_PRIVATE,
                )
                when (call.method) {
                    "secretRead" -> {
                        val stored = prefs.getString(name, null)
                        val value = if (stored == null) null else decryptSecret(stored)
                        main.post { result.success(value) }
                    }
                    "secretWrite" -> {
                        val value = call.argument<String>("value")
                        if (value == null) {
                            main.post {
                                result.error("bad_args", "secret value is required", null)
                            }
                        } else {
                            val ok = prefs.edit()
                                .putString(name, encryptSecret(value))
                                .commit()
                            main.post { result.success(ok) }
                        }
                    }
                    else -> { // secretDelete
                        val ok = prefs.edit().remove(name).commit()
                        main.post { result.success(ok) }
                    }
                }
            } catch (e: Exception) {
                // Текст исключения может содержать только служебные
                // детали Keystore, не значение секрета.
                main.post {
                    result.error("secret_failed", e.javaClass.simpleName, null)
                }
            }
            }
        }.start()
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore")
        keyStore.load(null)
        (keyStore.getEntry(SECRET_KEY_ALIAS, null)
            as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore",
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                SECRET_KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build(),
        )
        return generator.generateKey()
    }

    private fun encryptSecret(value: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val packed = ByteArray(1 + iv.size + ciphertext.size)
        packed[0] = iv.size.toByte()
        System.arraycopy(iv, 0, packed, 1, iv.size)
        System.arraycopy(ciphertext, 0, packed, 1 + iv.size, ciphertext.size)
        return Base64.encodeToString(packed, Base64.NO_WRAP)
    }

    private fun decryptSecret(stored: String): String {
        val packed = Base64.decode(stored, Base64.NO_WRAP)
        require(packed.isNotEmpty()) { "empty secret record" }
        val ivSize = packed[0].toInt() and 0xFF
        require(ivSize in 12..16 && packed.size > 1 + ivSize) {
            "broken secret record"
        }
        val iv = packed.copyOfRange(1, 1 + ivSize)
        val ciphertext = packed.copyOfRange(1 + ivSize, packed.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv),
        )
        return String(cipher.doFinal(ciphertext), Charsets.UTF_8)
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

    /**
     * L46: разбор PDF через PDFBox (ссылки-аннотации Chromium и
     * координаты поиска) в фоновом потоке.
     */
    private fun handlePdfInspect(call: MethodCall, result: Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.error("bad_args", "path is required", null)
            return
        }
        val query = call.argument<String>("query")
        val ctx = context
        if (ctx == null) {
            result.error("pdf_failed", "Нет контекста", null)
            return
        }
        Thread {
            val main = Handler(Looper.getMainLooper())
            try {
                val inspected = PdfInspect.inspect(ctx, path, query)
                main.post { result.success(inspected) }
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
    // L42+L44: печать HTML/markdown в настоящий PDF печатным
    // адаптером Chromium (WebView.createPrintDocumentAdapter).
    //
    // Решение Tedd: HTML от модели не вырезать, а дать перевод в
    // PDF одним кликом с сохранением дизайна; markdown идёт тем же
    // движком через печатный шаблон на Dart-стороне. Без
    // системного диалога печати: адаптер пишет PDF в файл
    // приложения, колбэки — подклассы в пакете android.print
    // (конструкторы package-private, сборка #1033). Постраничный
    // захват WebView в PdfDocument выброшен в L44: живой тест дал
    // 38 страниц узкой полоской в одну-две буквы. Адаптер сам
    // знает ширину A4, раскладывает текст/таблицы и режет
    // страницы; текстовый слой и кликабельные ссылки даёт
    // Chromium.
    // Поля задаёт CSS @page на Dart-стороне, адаптер получает
    // NO_MARGINS, чтобы не задваивать. Изоляция: JavaScript
    // выключен, внешние загрузки (http/https/file/content)
    // режутся в shouldInterceptRequest, доступа к файлам нет.
    // Одно задание за раз: очередь честно ждёт.
    // -----------------------------------------------------------------

    private class HtmlPrintJob(
        val id: String,
        val html: String,
        val title: String,
        val result: Result,
        val group: String? = null,
        // L61: альбомный A4 презентации; документ — книжный.
        val landscape: Boolean = false,
    ) {
        // L54: сигналы отмены layout/write и флаг отмены активного
        // задания; завершение ровно одно (finished в pumpPrintQueue).
        val layoutSignal = CancellationSignal()
        val writeSignal = CancellationSignal()
        @Volatile var cancelled = false
        var cancelActive: (() -> Unit)? = null
    }

    private val printQueue = ArrayDeque<HtmlPrintJob>()
    private var printBusy = false
    private var activePrintJob: HtmlPrintJob? = null

    private fun handleHtmlToPdf(call: MethodCall, result: Result) {
        val html = call.argument<String>("html")
        if (html.isNullOrBlank()) {
            result.error("bad_args", "html is required", null)
            return
        }
        val title = call.argument<String>("title")?.trim().orEmpty()
        val jobId = call.argument<String>("jobId")?.trim()
            ?.takeIf { it.isNotEmpty() } ?: "print-${System.nanoTime()}"
        val group = call.argument<String>("jobGroup")?.trim()
            ?.takeIf { it.isNotEmpty() }
        val landscape = call.argument<Boolean>("landscape") == true
        // L56: новое задание того же документа отменяет
        // устаревшие: ждущие в очереди снимаются, активное
        // прерывается сигналами. Иначе правка блока ждала за
        // полной перепечаткой прежней версии документа.
        if (group != null) {
            val stale = printQueue.filter { it.group == group }
            for (job in stale) {
                printQueue.remove(job)
                job.result.error(
                    "print_cancelled",
                    "Печать PDF отменена: документ обновлён",
                    null,
                )
            }
            val active = activePrintJob
            if (active != null && active.group == group) {
                active.cancelled = true
                try { active.layoutSignal.cancel() } catch (_: Exception) {}
                try { active.writeSignal.cancel() } catch (_: Exception) {}
                active.cancelActive?.invoke()
            }
        }
        printQueue.addLast(HtmlPrintJob(jobId, html, title, result, group, landscape))
        pumpPrintQueue()
    }

    // L54: отмена доходит до нативной очереди: ждущее задание
    // снимается с честной ошибкой, активное — через сигналы
    // layout/write и завершение ровно один раз.
    private fun cancelPrintJob(jobId: String): Boolean {
        val queued = printQueue.firstOrNull { it.id == jobId }
        if (queued != null) {
            printQueue.remove(queued)
            queued.result.error("print_cancelled", "Печать PDF отменена", null)
            return true
        }
        val active = activePrintJob
        if (active != null && active.id == jobId) {
            active.cancelled = true
            try { active.layoutSignal.cancel() } catch (_: Exception) {}
            try { active.writeSignal.cancel() } catch (_: Exception) {}
            active.cancelActive?.invoke()
            return true
        }
        return false
    }

    private fun pumpPrintQueue() {
        if (printBusy) return
        val job = printQueue.removeFirstOrNull() ?: return
        printBusy = true
        activePrintJob = job
        val ctx: Context? = activity ?: context
        if (ctx == null) {
            printBusy = false
            activePrintJob = null
            job.result.error("print_failed", "Нет контекста для печати", null)
            pumpPrintQueue()
            return
        }
        val main = Handler(Looper.getMainLooper())
        var finished = false
        var webView: WebView? = null
        var timeout: Runnable? = null
        var tempFile: File? = null

        fun cleanup() {
            timeout?.let { main.removeCallbacks(it) }
            try {
                webView?.stopLoading()
                webView?.destroy()
            } catch (_: Exception) {
            }
            webView = null
            try {
                tempFile?.delete()
            } catch (_: Exception) {
            }
            tempFile = null
        }

        fun fail(message: String?) {
            if (finished) return
            finished = true
            cleanup()
            printBusy = false
            activePrintJob = null
            job.result.error(
                "print_failed",
                message ?: "Печать в PDF не удалась",
                null,
            )
            pumpPrintQueue()
        }

        fun succeed(bytes: ByteArray, pageCount: Int?) {
            if (finished) return
            finished = true
            cleanup()
            printBusy = false
            activePrintJob = null
            job.result.success(
                mapOf("bytes" to bytes, "pageCount" to pageCount),
            )
            pumpPrintQueue()
        }

        job.cancelActive = { fail("Печать PDF отменена") }

        var adapterStarted = false

        fun startAdapter(view: WebView) {
            if (finished || adapterStarted) return
            adapterStarted = true
            try {
                val adapter = view.createPrintDocumentAdapter(
                    job.title.ifBlank { "GenTech document" },
                )
                val mediaSize = if (job.landscape) {
                    PrintAttributes.MediaSize.ISO_A4.asLandscape()
                } else {
                    PrintAttributes.MediaSize.ISO_A4
                }
                val attrs = PrintAttributes.Builder()
                    .setMediaSize(mediaSize)
                    .setResolution(
                        PrintAttributes.Resolution("gentech", "300dpi", 300, 300),
                    )
                    .setMinMargins(PrintAttributes.Margins.NO_MARGINS)
                    .setColorMode(PrintAttributes.COLOR_MODE_COLOR)
                    .build()
                adapter.onLayout(
                    null,
                    attrs,
                    job.layoutSignal,
                    GentechLayoutResultCallback(
                        object : GentechLayoutResultCallback.Callback {
                            override fun onLayoutFinished(
                                info: PrintDocumentInfo,
                                changed: Boolean,
                            ) {
                                if (finished) return
                                val pages = info.pageCount
                                if (pages > 200) {
                                    adapter.onFinish()
                                    fail(
                                        "Документ слишком длинный для PDF: " +
                                            "больше 200 страниц",
                                    )
                                    return
                                }
                                try {
                                    val file = File.createTempFile(
                                        "gentech-print-",
                                        ".pdf",
                                        ctx.cacheDir,
                                    )
                                    tempFile = file
                                    val pfd = ParcelFileDescriptor.open(
                                        file,
                                        ParcelFileDescriptor.MODE_READ_WRITE or
                                            ParcelFileDescriptor.MODE_CREATE or
                                            ParcelFileDescriptor.MODE_TRUNCATE,
                                    )
                                    adapter.onWrite(
                                        arrayOf(PageRange.ALL_PAGES),
                                        pfd,
                                        job.writeSignal,
                                        GentechWriteResultCallback(
                                            object :
                                                GentechWriteResultCallback.Callback {
                                                override fun onWriteFinished(
                                                    written: Array<PageRange>,
                                                ) {
                                                    try {
                                                        pfd.close()
                                                    } catch (_: Exception) {
                                                    }
                                                    adapter.onFinish()
                                                    val bytes = try {
                                                        file.readBytes()
                                                    } catch (e: Exception) {
                                                        fail(e.message)
                                                        return
                                                    }
                                                    if (bytes.isEmpty()) {
                                                        fail(
                                                            "Печатный движок " +
                                                                "дал пустой PDF",
                                                        )
                                                    } else {
                                                        succeed(
                                                            bytes,
                                                            if (pages > 0) {
                                                                pages
                                                            } else {
                                                                null
                                                            },
                                                        )
                                                    }
                                                }

                                                override fun onWriteFailed(
                                                    error: CharSequence?,
                                                ) {
                                                    try {
                                                        pfd.close()
                                                    } catch (_: Exception) {
                                                    }
                                                    adapter.onFinish()
                                                    fail(error?.toString())
                                                }

                                                override fun onWriteCancelled() {
                                                    try {
                                                        pfd.close()
                                                    } catch (_: Exception) {
                                                    }
                                                    adapter.onFinish()
                                                    fail("Печать PDF отменена")
                                                }
                                            },
                                        ),
                                    )
                                } catch (e: Exception) {
                                    adapter.onFinish()
                                    fail(e.message)
                                }
                            }

                            override fun onLayoutFailed(error: CharSequence?) {
                                adapter.onFinish()
                                fail(error?.toString())
                            }

                            override fun onLayoutCancelled() {
                                adapter.onFinish()
                                fail("Печать PDF отменена")
                            }
                        },
                    ),
                    null,
                )
            } catch (e: Exception) {
                fail(e.message)
            }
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
                    if (request?.isForMainFrame == true) {
                        fail(error?.description?.toString())
                    }
                }

                override fun onRenderProcessGone(
                    view: WebView?,
                    detail: RenderProcessGoneDetail?,
                ): Boolean {
                    // Рендер-процесс WebView умер: честная ошибка
                    // вместо зависания, очередь идёт дальше.
                    fail("Рендер HTML для PDF прервался, документ не изменён")
                    return true
                }

                override fun onPageFinished(view: WebView?, url: String?) {
                    if (printStarted || finished || view == null) return
                    printStarted = true
                    // Ждём фактическую отрисовку кадра, затем
                    // небольшая пауза на SVG/шрифты, и только потом
                    // адаптер: печать до layout давала пустые
                    // страницы в прежнем захвате.
                    val start = Runnable {
                        main.postDelayed({
                            if (!finished) startAdapter(view)
                        }, 400)
                    }
                    if (Build.VERSION.SDK_INT >= 23) {
                        view.postVisualStateCallback(
                            1L,
                            object : WebView.VisualStateCallback() {
                                override fun onComplete(requestId: Long) {
                                    if (!finished) start.run()
                                }
                            },
                        )
                        // Страховка: колбэк не пришёл за 4 с —
                        // печатаем по таймеру, адаптер сам
                        // раскладывает документ.
                        main.postDelayed({
                            if (!finished && printStarted) start.run()
                        }, 4000)
                    } else {
                        start.run()
                    }
                }
            }
            timeout = Runnable { fail("Печать в PDF заняла слишком долго") }
            main.postDelayed(timeout, 60_000)
            view.loadDataWithBaseURL(null, job.html, "text/html", "UTF-8", null)
        } catch (e: Exception) {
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
        val SECRET_LOCK = Any()
        const val SECRET_PREFS = "gentech_secure_secrets"
        const val SECRET_KEY_ALIAS = "gentech_secrets_v1"
    }
}
