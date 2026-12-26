package app.gentech.gentech_downloads

import android.content.Context
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionGoTo
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionURI
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationLink
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDNamedDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageDestination
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import java.io.File

/**
 * L46: настоящий разбор PDF через PDFBox-Android.
 *
 * Ссылки: аннотации Chromium/Skia лежат в сжатых объектных
 * потоках, текстовый разбор на Dart-стороне их не видел —
 * ссылки в PDF гистонов не нажимались. PDFBox читает файл
 * по-настоящему: страницы, аннотации /Link, прямоугольники,
 * URI и внутренние назначения (включая именованные).
 *
 * Поиск: координаты глифов из PDFTextStripper (TextPosition),
 * совпадения запроса с прямоугольниками подсветки. Раньше
 * поиск только прыгал на страницу, где слово, было непонятно.
 * Координаты совпадений — пункты PDF, начало слева сверху,
 * как рендер страницы; y глифа — базовая линия, верх
 * прямоугольника выше неё на высоту шрифта.
 */
object PdfInspect {
    private const val MAX_HITS = 500
    private const val MAX_LINES = 8000

    fun inspect(
        context: Context,
        path: String,
        query: String?,
    ): Map<String, Any?> {
        val file = File(path)
        if (!file.isFile) throw IllegalStateException("PDF file not found")
        if (file.length() > 64L * 1024 * 1024) {
            throw IllegalStateException("PDF file is too large")
        }
        PDFBoxResourceLoader.init(context.applicationContext)
        PDDocument.load(file).use { doc ->
            val links = extractLinks(doc)
            var hits: List<Map<String, Any?>> = emptyList()
            var hasText = false
            val glyphs = extractGlyphs(doc)
            hasText = glyphs.any { page -> page.any { it.text.isNotBlank() } }
            val q = query?.trim().orEmpty()
            if (q.isNotEmpty()) {
                hits = search(doc, glyphs, q)
            }
            return mapOf(
                "links" to links,
                "hits" to hits,
                "hasText" to hasText,
                // L48: строки текста с координатами — правка прямо
                // на странице PDF: нажатие находит строку, строка
                // сопоставляется блоку исходника на Dart-стороне.
                "lines" to extractLines(doc, glyphs),
            )
        }
    }

    private fun extractLinks(doc: PDDocument): List<Map<String, Any?>> {
        val links = ArrayList<Map<String, Any?>>()
        val pages = doc.pages
        for (pageIndex in 0 until pages.count) {
            val page = pages.get(pageIndex)
            val media = page.mediaBox
            val annotations = try {
                page.annotations
            } catch (_: Exception) {
                null
            } ?: continue
            for (annotation in annotations) {
                if (annotation !is PDAnnotationLink) continue
                val rect = annotation.rectangle ?: continue
                var uri: String? = null
                var destPage: Int? = null
                try {
                    when (val action = annotation.action) {
                        is PDActionURI -> uri = action.uri
                        is PDActionGoTo -> {
                            destPage = resolveDestination(doc, action.destination)
                        }
                    }
                } catch (_: Exception) {
                }
                if (uri == null && destPage == null) {
                    try {
                        destPage = resolveDestination(doc, annotation.destination)
                    } catch (_: Exception) {
                    }
                }
                if (uri.isNullOrEmpty() && destPage == null) continue
                links.add(
                    mapOf(
                        "page" to pageIndex,
                        "left" to minOf(rect.lowerLeftX, rect.upperRightX).toDouble(),
                        "bottom" to minOf(rect.lowerLeftY, rect.upperRightY).toDouble(),
                        "right" to maxOf(rect.lowerLeftX, rect.upperRightX).toDouble(),
                        "top" to maxOf(rect.lowerLeftY, rect.upperRightY).toDouble(),
                        "pageWidth" to media.width.toDouble(),
                        "pageHeight" to media.height.toDouble(),
                        "uri" to uri,
                        "destPage" to destPage,
                    ),
                )
            }
        }
        return links
    }

    private fun resolveDestination(
        doc: PDDocument,
        destination: PDDestination?,
    ): Int? {
        if (destination == null) return null
        if (destination is PDNamedDestination) {
            // Именованное назначение каталог разрешает сам
            // (дерево имён и словарь Dests внутри PDFBox).
            val page = try {
                doc.documentCatalog.findNamedDestinationPage(destination)
            } catch (_: Exception) {
                null
            } ?: return null
            val pages = doc.pages
            for (i in 0 until pages.count) {
                if (pages.get(i).cosObject === page.cosObject) return i
            }
            return null
        }
        val resolved: PDDestination = destination
        if (resolved !is PDPageDestination) return null
        val page = try {
            resolved.page
        } catch (_: Exception) {
            null
        }
        if (page != null) {
            val pages = doc.pages
            for (i in 0 until pages.count) {
                if (pages.get(i).cosObject === page.cosObject) return i
            }
        }
        val number = try {
            resolved.pageNumber
        } catch (_: Exception) {
            -1
        }
        return if (number in 0 until doc.numberOfPages) number else null
    }

    private data class Glyph(
        val text: String,
        val x: Float,
        val y: Float,
        val width: Float,
        val height: Float,
        val spaceWidth: Float,
    )

    private fun extractGlyphs(doc: PDDocument): List<List<Glyph>> {
        val perPage = ArrayList<MutableList<Glyph>>()
        repeat(doc.numberOfPages) { perPage.add(ArrayList()) }
        val stripper = object : PDFTextStripper() {
            override fun processTextPosition(text: TextPosition) {
                val pageIndex = currentPageNo - 1
                if (pageIndex in perPage.indices) {
                    val unicode = text.unicode ?: ""
                    if (unicode.isNotEmpty()) {
                        perPage[pageIndex].add(
                            Glyph(
                                text = unicode,
                                x = text.xDirAdj,
                                y = text.yDirAdj,
                                width = text.widthDirAdj,
                                height = text.heightDir,
                                spaceWidth = text.widthOfSpace,
                            ),
                        )
                    }
                }
                super.processTextPosition(text)
            }
        }
        stripper.sortByPosition = true
        // Текст результата не нужен, нужны глифы с координатами.
        stripper.getText(doc)
        return perPage
    }

    /**
     * Поиск по глифам страницы: нормализованная строка (пробелы
     * схлопнуты, перенос по слогам через дефис склеен) с картой
     * обратно в глифы, совпадения — прямоугольники по строкам.
     */
    private fun search(
        doc: PDDocument,
        glyphs: List<List<Glyph>>,
        query: String,
    ): List<Map<String, Any?>> {
        val needle = normalizeQuery(query)
        if (needle.isEmpty()) return emptyList()
        val hits = ArrayList<Map<String, Any?>>()
        for (pageIndex in glyphs.indices) {
            if (hits.size >= MAX_HITS) break
            val pageGlyphs = glyphs[pageIndex]
            if (pageGlyphs.isEmpty()) continue
            val normalized = StringBuilder()
            val map = ArrayList<Int>()
            var prev: Glyph? = null
            for ((index, glyph) in pageGlyphs.withIndex()) {
                val previous = prev
                if (previous != null) {
                    val newLine = kotlin.math.abs(glyph.y - previous.y) > 2f
                    if (newLine) {
                        // Перенос по слогам: «гисто-» + «нов» ищется
                        // как «гистонов», дефис в конце строки не
                        // мешает совпадению.
                        val lastChar = normalized.lastOrNull()
                        if (lastChar == '-' || lastChar == '‐') {
                            normalized.deleteCharAt(normalized.length - 1)
                            if (map.isNotEmpty()) map.removeAt(map.size - 1)
                        } else if (normalized.isNotEmpty() &&
                            normalized.last() != ' '
                        ) {
                            normalized.append(' ')
                            map.add(index)
                        }
                    } else {
                        val gap = glyph.x - (previous.x + previous.width)
                        val threshold = maxOf(
                            previous.spaceWidth * 0.4f,
                            previous.height * 0.25f,
                        )
                        if (gap > threshold &&
                            normalized.isNotEmpty() &&
                            normalized.last() != ' '
                        ) {
                            normalized.append(' ')
                            map.add(index)
                        }
                    }
                }
                for (ch in glyph.text.lowercase()) {
                    normalized.append(if (ch.isWhitespace()) ' ' else ch)
                    map.add(index)
                }
                prev = glyph
            }
            val haystack = normalized.toString()
            var from = 0
            while (hits.size < MAX_HITS) {
                val at = haystack.indexOf(needle, from)
                if (at < 0) break
                val end = at + needle.length
                val glyphIndexes = sortedSetOf<Int>()
                for (i in at until minOf(end, map.size)) {
                    glyphIndexes.add(map[i])
                }
                val rects = rectsFor(pageGlyphs, glyphIndexes)
                if (rects.isNotEmpty()) {
                    val media = doc.getPage(pageIndex).mediaBox
                    hits.add(
                        mapOf(
                            "page" to pageIndex,
                            "rects" to rects,
                            "pageWidth" to media.width.toDouble(),
                            "pageHeight" to media.height.toDouble(),
                        ),
                    )
                }
                from = at + 1
            }
        }
        return hits
    }

    private fun rectsFor(
        glyphs: List<Glyph>,
        indexes: Set<Int>,
    ): List<Map<String, Any?>> {
        val rects = ArrayList<Map<String, Any?>>()
        var line = ArrayList<Glyph>()
        fun flush() {
            if (line.isEmpty()) return
            val left = line.minOf { it.x }
            val right = line.maxOf { it.x + it.width }
            val top = line.minOf { it.y - it.height }
            val bottom = line.maxOf { it.y + it.height * 0.25f }
            rects.add(
                mapOf(
                    "left" to left.toDouble(),
                    "top" to top.toDouble(),
                    "right" to right.toDouble(),
                    "bottom" to bottom.toDouble(),
                ),
            )
            line = ArrayList()
        }
        for (index in indexes) {
            val glyph = glyphs[index]
            if (glyph.text.isBlank()) continue
            if (line.isNotEmpty() &&
                kotlin.math.abs(glyph.y - line.first().y) > 2f
            ) {
                flush()
            }
            line.add(glyph)
        }
        flush()
        return rects
    }

    /**
     * L48: строки страницы из глифов: группировка по базовой
     * линии, текст с пробелами по зазорам, прямоугольник строки
     * в пунктах PDF слева сверху, как рендер и подсветка.
     */
    private fun extractLines(
        doc: PDDocument,
        glyphs: List<List<Glyph>>,
    ): List<Map<String, Any?>> {
        val lines = ArrayList<Map<String, Any?>>()
        for (pageIndex in glyphs.indices) {
            if (lines.size >= MAX_LINES) break
            val pageGlyphs = glyphs[pageIndex]
                .filter { it.text.isNotBlank() }
                .sortedWith(compareBy({ it.y }, { it.x }))
            if (pageGlyphs.isEmpty()) continue
            val media = doc.getPage(pageIndex).mediaBox
            var line = ArrayList<Glyph>()
            fun flush() {
                if (line.isEmpty()) return
                val sorted = line.sortedBy { it.x }
                val text = StringBuilder()
                var prev: Glyph? = null
                for (glyph in sorted) {
                    val previous = prev
                    if (previous != null) {
                        val gap = glyph.x - (previous.x + previous.width)
                        val threshold = maxOf(
                            previous.spaceWidth * 0.4f,
                            previous.height * 0.25f,
                        )
                        if (gap > threshold &&
                            text.isNotEmpty() && text.last() != ' '
                        ) {
                            text.append(' ')
                        }
                    }
                    text.append(glyph.text)
                    prev = glyph
                }
                val clean = text.toString()
                    .replace(Regex("\\s+"), " ").trim()
                if (clean.isNotEmpty() && lines.size < MAX_LINES) {
                    lines.add(
                        mapOf(
                            "page" to pageIndex,
                            "text" to clean,
                            "left" to sorted.minOf { it.x }.toDouble(),
                            "top" to sorted.minOf { it.y - it.height }
                                .toDouble(),
                            "right" to sorted.maxOf { it.x + it.width }
                                .toDouble(),
                            "bottom" to sorted.maxOf {
                                it.y + it.height * 0.25f
                            }.toDouble(),
                            "pageWidth" to media.width.toDouble(),
                            "pageHeight" to media.height.toDouble(),
                        ),
                    )
                }
                line = ArrayList()
            }
            for (glyph in pageGlyphs) {
                if (line.isNotEmpty() &&
                    kotlin.math.abs(glyph.y - line.first().y) > 2f
                ) {
                    flush()
                }
                line.add(glyph)
            }
            flush()
        }
        return lines
    }

    private fun normalizeQuery(query: String): String {
        return query.lowercase()
            .replace(Regex("\\s+"), " ")
            .trim()
    }
}
