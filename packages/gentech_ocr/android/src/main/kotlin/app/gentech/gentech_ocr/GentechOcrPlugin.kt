package app.gentech.gentech_ocr

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.FloatBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Локальный OCR сканов PDF: PaddleOCR PP-OCRv5 через ONNX Runtime.
 *
 * Нативная часть только рендерит страницы (PdfRenderer, ~200 dpi) и
 * гоняет модели: детектор DBNet mobile отдаёт карту вероятностей,
 * распознаватель eslav по кропам строк отдаёт argmax-индексы CTC и их
 * вероятности. Постобработка, порядок чтения и CTC-декодирование —
 * в Dart (lib/gentech_ocr.dart), там же юнит-тесты.
 *
 * Модели — официальные веса PaddlePaddle, сконвертированные в ONNX
 * paddle2onnx; URL, размеры и sha256 зафиксированы в README пакета.
 * Кроп строки axis-aligned с паддингом из Dart, без перспективной
 * коррекции и без OpenCV.
 */
class GentechOcrPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    // Один поток: OCR тяжёлый, параллельные документы только съедят
    // память и CPU. Отмена обрабатывается вне очереди, иначе она
    // встала бы за длинным recognize и не сработала.
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val sessions = HashMap<Int, PdfSession>()
    private val nextSessionId = AtomicInteger(1)

    private var ortEnv: OrtEnvironment? = null
    private var detSession: OrtSession? = null
    private var recSession: OrtSession? = null

    private class PdfSession(
        val path: String,
        val fd: ParcelFileDescriptor,
        val renderer: PdfRenderer,
    ) {
        val cancelled = AtomicBoolean(false)
        var cachedPage: Int = -1
        var cachedBitmap: Bitmap? = null

        fun close() {
            cachedBitmap?.recycle()
            cachedBitmap = null
            try {
                renderer.close()
            } catch (_: Exception) {
            }
            try {
                fd.close()
            } catch (_: Exception) {
            }
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "gentech_ocr")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        executor.execute {
            synchronized(sessions) {
                sessions.values.forEach { it.close() }
                sessions.clear()
            }
            try {
                detSession?.close()
                recSession?.close()
            } catch (_: Exception) {
            }
            detSession = null
            recSession = null
        }
        executor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancelPdf") {
            val path = call.argument<String>("path")
            synchronized(sessions) {
                sessions.values
                    .filter { it.path == path }
                    .forEach { it.cancelled.set(true) }
            }
            result.success(null)
            return
        }
        executor.execute {
            try {
                val value: Any? = when (call.method) {
                    "openPdf" -> openPdf(call.argument<String>("path")!!)
                    "detectPage" -> detectPage(
                        call.argument<Int>("session")!!,
                        call.argument<Int>("page")!!,
                    )
                    "recognize" -> recognize(
                        call.argument<Int>("session")!!,
                        call.argument<Int>("page")!!,
                        call.argument<DoubleArray>("boxes")!!,
                    )
                    "closePdf" -> {
                        closePdf(call.argument<Int>("session")!!)
                        null
                    }
                    else -> {
                        mainHandler.post { result.notImplemented() }
                        return@execute
                    }
                }
                mainHandler.post { result.success(value) }
            } catch (e: OcrException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("ocr_failed", e.message ?: e.toString(), null)
                }
            }
        }
    }

    private class OcrException(val code: String, message: String) :
        Exception(message)

    // ------------------------------------------------------------------
    // Сессии PDF и рендер.
    // ------------------------------------------------------------------

    private fun openPdf(path: String): Map<String, Any> {
        val file = File(path)
        if (!file.exists()) {
            throw OcrException("pdf_open", "файл не найден")
        }
        val fd = try {
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        } catch (e: Exception) {
            throw OcrException("pdf_open", "не удалось открыть PDF: ${e.message}")
        }
        val renderer = try {
            PdfRenderer(fd)
        } catch (e: Exception) {
            // Парольный и битый PDF PdfRenderer не открывает. Сюда OCR
            // по замыслу не попадает (пароль отсекается раньше по
            // /Encrypt), но отказ всё равно честный, не пустой текст.
            try {
                fd.close()
            } catch (_: Exception) {
            }
            throw OcrException(
                "pdf_open",
                "PDF не открывается для рендера (пароль или повреждение)",
            )
        }
        val id = nextSessionId.getAndIncrement()
        synchronized(sessions) {
            sessions[id] = PdfSession(path, fd, renderer)
        }
        return mapOf("session" to id, "totalPages" to renderer.pageCount)
    }

    private fun session(id: Int): PdfSession =
        synchronized(sessions) { sessions[id] }
            ?: throw OcrException("pdf_session", "сессия OCR закрыта")

    private fun closePdf(id: Int) {
        val removed = synchronized(sessions) { sessions.remove(id) }
        removed?.close()
    }

    /**
     * Рендер страницы ~200 dpi с капом длинной стороны 2400 px:
     * A4 даёт примерно 1654x2339, этого детектору и распознавателю
     * хватает, а битмап не раздувает память. Одна страница в кэше.
     */
    private fun renderPage(session: PdfSession, pageIndex: Int): Bitmap {
        if (session.cachedPage == pageIndex && session.cachedBitmap != null) {
            return session.cachedBitmap!!
        }
        session.cachedBitmap?.recycle()
        session.cachedBitmap = null
        session.cachedPage = -1
        val page = session.renderer.openPage(pageIndex)
        try {
            val scale = min(
                200.0 / 72.0,
                2400.0 / max(page.width, page.height).toDouble(),
            )
            val width = max(1, (page.width * scale).roundToInt())
            val height = max(1, (page.height * scale).roundToInt())
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            Canvas(bitmap).drawColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            session.cachedPage = pageIndex
            session.cachedBitmap = bitmap
            return bitmap
        } finally {
            page.close()
        }
    }

    // ------------------------------------------------------------------
    // ONNX-модели.
    // ------------------------------------------------------------------

    @Synchronized
    private fun env(): OrtEnvironment {
        if (ortEnv == null) ortEnv = OrtEnvironment.getEnvironment()
        return ortEnv!!
    }

    @Synchronized
    private fun loadSession(assetPath: String): OrtSession {
        val bytes = context.assets.open(assetPath).use { it.readBytes() }
        val options = OrtSession.SessionOptions()
        options.setIntraOpNumThreads(
            min(4, Runtime.getRuntime().availableProcessors()),
        )
        options.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
        return env().createSession(bytes, options)
    }

    @Synchronized
    private fun det(): OrtSession {
        if (detSession == null) detSession = loadSession("ocr/det.onnx")
        return detSession!!
    }

    @Synchronized
    private fun rec(): OrtSession {
        if (recSession == null) recSession = loadSession("ocr/rec_eslav.onnx")
        return recSession!!
    }

    // ------------------------------------------------------------------
    // Детектор: карта вероятностей страницы.
    // ------------------------------------------------------------------

    private fun detectPage(sessionId: Int, pageIndex: Int): Map<String, Any> {
        val session = session(sessionId)
        if (session.cancelled.get()) {
            throw OcrException("cancelled", "OCR отменён")
        }
        val bitmap = renderPage(session, pageIndex)
        // DetResizeForTest из inference.yml: длинная сторона 960,
        // размеры кратны 32.
        val scale = 960.0 / max(bitmap.width, bitmap.height).toDouble()
        val detWidth = max(32, (bitmap.width * scale / 32).roundToInt() * 32)
        val detHeight = max(32, (bitmap.height * scale / 32).roundToInt() * 32)
        val scaled = Bitmap.createScaledBitmap(bitmap, detWidth, detHeight, true)
        val pixels = IntArray(detWidth * detHeight)
        scaled.getPixels(pixels, 0, detWidth, 0, 0, detWidth, detHeight)
        if (scaled !== bitmap) scaled.recycle()

        // NormalizeImage из inference.yml: BGR, mean/std ImageNet.
        val mean = floatArrayOf(0.485f, 0.456f, 0.406f)
        val std = floatArrayOf(0.229f, 0.224f, 0.225f)
        val input = FloatBuffer.allocate(3 * detWidth * detHeight)
        val plane = detWidth * detHeight
        for (i in pixels.indices) {
            val px = pixels[i]
            val b = (px and 0xFF) / 255f
            val g = ((px shr 8) and 0xFF) / 255f
            val r = ((px shr 16) and 0xFF) / 255f
            input.put(i, (b - mean[0]) / std[0])
            input.put(plane + i, (g - mean[1]) / std[1])
            input.put(2 * plane + i, (r - mean[2]) / std[2])
        }
        val tensor = OnnxTensor.createTensor(
            env(),
            input,
            longArrayOf(1, 3, detHeight.toLong(), detWidth.toLong()),
        )
        val prob: FloatArray
        tensor.use {
            det().run(mapOf(det().inputNames.first() to it)).use { output ->
                val outTensor = output.get(0) as OnnxTensor
                val buffer = outTensor.floatBuffer
                prob = FloatArray(buffer.remaining())
                buffer.get(prob)
            }
        }
        return mapOf(
            "bitmapWidth" to bitmap.width,
            "bitmapHeight" to bitmap.height,
            "detWidth" to detWidth,
            "detHeight" to detHeight,
            "prob" to prob,
        )
    }

    // ------------------------------------------------------------------
    // Распознаватель: argmax CTC по кропам строк.
    // ------------------------------------------------------------------

    private fun recognize(
        sessionId: Int,
        pageIndex: Int,
        boxes: DoubleArray,
    ): List<Map<String, Any>> {
        val session = session(sessionId)
        val bitmap = renderPage(session, pageIndex)
        val results = ArrayList<Map<String, Any>>(boxes.size / 4)
        var i = 0
        while (i + 3 < boxes.size) {
            if (session.cancelled.get()) {
                throw OcrException("cancelled", "OCR отменён")
            }
            val left = boxes[i].roundToInt().coerceIn(0, bitmap.width - 1)
            val top = boxes[i + 1].roundToInt().coerceIn(0, bitmap.height - 1)
            val right = boxes[i + 2].roundToInt().coerceIn(left + 1, bitmap.width)
            val bottom = boxes[i + 3].roundToInt().coerceIn(top + 1, bitmap.height)
            i += 4
            results.add(recognizeCrop(bitmap, left, top, right - left, bottom - top))
        }
        return results
    }

    private fun recognizeCrop(
        bitmap: Bitmap,
        left: Int,
        top: Int,
        width: Int,
        height: Int,
    ): Map<String, Any> {
        if (width < 4 || height < 4) {
            return mapOf("indices" to IntArray(0), "probs" to FloatArray(0))
        }
        var crop = Bitmap.createBitmap(bitmap, left, top, width, height)
        // Вертикальная строка (повёрнутый текст сбоку страницы):
        // поворачиваем кроп, иначе распознаватель увидит столб.
        if (height > width * 1.6) {
            val matrix = Matrix().apply { postRotate(90f) }
            val rotated = Bitmap.createBitmap(crop, 0, 0, width, height, matrix, true)
            crop.recycle()
            crop = rotated
        }
        // RecResizeImg PP-OCRv5: высота 48, ширина по пропорции.
        val targetHeight = 48
        val targetWidth = ceil(targetHeight.toDouble() * crop.width / crop.height)
            .toInt()
            .coerceIn(16, 2400)
        val scaled = Bitmap.createScaledBitmap(crop, targetWidth, targetHeight, true)
        val pixels = IntArray(targetWidth * targetHeight)
        scaled.getPixels(pixels, 0, targetWidth, 0, 0, targetWidth, targetHeight)
        if (scaled !== crop) scaled.recycle()
        crop.recycle()

        val plane = targetWidth * targetHeight
        val input = FloatBuffer.allocate(3 * plane)
        for (idx in pixels.indices) {
            val px = pixels[idx]
            val b = (px and 0xFF) / 255f
            val g = ((px shr 8) and 0xFF) / 255f
            val r = ((px shr 16) and 0xFF) / 255f
            input.put(idx, (b - 0.5f) / 0.5f)
            input.put(plane + idx, (g - 0.5f) / 0.5f)
            input.put(2 * plane + idx, (r - 0.5f) / 0.5f)
        }
        val tensor = OnnxTensor.createTensor(
            env(),
            input,
            longArrayOf(1, 3, targetHeight.toLong(), targetWidth.toLong()),
        )
        lateinit var indices: IntArray
        lateinit var probs: FloatArray
        tensor.use {
            rec().run(mapOf(rec().inputNames.first() to it)).use { output ->
                val outTensor = output.get(0) as OnnxTensor
                val shape = outTensor.info.shape // [1, T, classes]
                val steps = shape[1].toInt()
                val classes = shape[2].toInt()
                val buffer = outTensor.floatBuffer
                val data = FloatArray(buffer.remaining())
                buffer.get(data)
                indices = IntArray(steps)
                probs = FloatArray(steps)
                for (t in 0 until steps) {
                    val base = t * classes
                    var best = 0
                    var bestValue = data[base]
                    var sum = 0.0
                    for (c in 0 until classes) {
                        val v = data[base + c]
                        sum += v
                        if (v > bestValue) {
                            bestValue = v
                            best = c
                        }
                    }
                    indices[t] = best
                    // Выход PP-OCRv5 rec — уже вероятности (сумма строки
                    // ~1); если модель отдала логиты, честно softmax'им.
                    probs[t] = if (bestValue <= 1.0f && sum in 0.9..1.1) {
                        bestValue
                    } else {
                        var denom = 0.0
                        for (c in 0 until classes) {
                            denom += kotlin.math.exp((data[base + c] - bestValue).toDouble())
                        }
                        (1.0 / denom).toFloat()
                    }
                }
            }
        }
        return mapOf("indices" to indices, "probs" to probs)
    }
}
