// Copyright (c) 2026 Minkail. All rights reserved.

// L40-viewer-links: разбор ссылок-аннотаций из байтов PDF для
// встроенного просмотрщика. PdfRenderer отдаёт только картинку
// страницы, координаты ссылок берём из самих объектов PDF:
// страницы по порядку, их /Annots, у аннотации /Subtype /Link
// прямоугольник /Rect и либо /URI, либо именованное назначение
// /Dest (оглавление нашего генератора). Объекты аннотаций в
// файлах пакета pdf не сжаты в потоки, поэтому разбор текстовый;
// сжатые чужие PDF могут ссылок не отдать — тогда просмотрщик
// честно показывает страницы без нажимаемых ссылок, а во
// внешнем просмотрщике ссылки работают как обычно.

import 'dart:convert';
import 'dart:typed_data';

import 'package:gentech_downloads/gentech_downloads.dart';

class PdfLinkAnnotation {
  /// Страница с нуля.
  final int page;

  /// Прямоугольник в пунктах PDF, начало координат слева внизу.
  final double left;
  final double bottom;
  final double right;
  final double top;

  /// Размер страницы в пунктах (MediaBox), для пересчёта тапа.
  final double pageWidth;
  final double pageHeight;

  /// Внешняя ссылка; null у внутренней.
  final String? uri;

  /// Страница назначения внутренней ссылки с нуля; null у внешней.
  final int? destPage;

  const PdfLinkAnnotation({
    required this.page,
    required this.left,
    required this.bottom,
    required this.right,
    required this.top,
    required this.pageWidth,
    required this.pageHeight,
    this.uri,
    this.destPage,
  });

  bool containsPdfPoint(double x, double y) =>
      x >= left && x <= right && y >= bottom && y <= top;
}

List<double>? _numbers(String body, String key) {
  final m = RegExp('/$key\\s*\\[([^\\]]+)\\]').firstMatch(body);
  if (m == null) return null;
  final nums = RegExp(r'-?\d+(?:\.\d+)?')
      .allMatches(m.group(1)!)
      .map((e) => double.parse(e.group(0)!))
      .toList();
  return nums.isEmpty ? null : nums;
}

String? _pdfString(String raw) {
  // Строка PDF в скобках с экранированием \( \) \\ и восьмеричными
  // последовательностями; для URI этого достаточно.
  final buf = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == r'\' && i + 1 < raw.length) {
      final next = raw[++i];
      if (RegExp(r'[0-7]').hasMatch(next)) {
        var oct = next;
        while (oct.length < 3 &&
            i + 1 < raw.length &&
            RegExp(r'[0-7]').hasMatch(raw[i + 1])) {
          oct += raw[++i];
        }
        buf.writeCharCode(int.parse(oct, radix: 8));
      } else {
        buf.write(next);
      }
    } else {
      buf.write(ch);
    }
  }
  return buf.toString();
}

/// Ссылки-аннотации PDF по страницам. Пустой список — ссылок нет
/// или файл устроен сложнее текстового разбора (объектные потоки).
List<PdfLinkAnnotation> parsePdfLinkAnnotations(Uint8List bytes) {
  final raw = latin1.decode(bytes, allowInvalid: true);
  final objects = <int, String>{};
  final objectOrder = <int>[];
  for (final m
      in RegExp(r'(\d+)\s+0\s+obj\b([\s\S]*?)\bendobj').allMatches(raw)) {
    final id = int.parse(m.group(1)!);
    objects[id] = m.group(2)!;
    objectOrder.add(id);
  }
  if (objects.isEmpty) return const [];

  // Страницы в порядке следования объектов /Type /Page.
  final pageIds = <int>[];
  for (final id in objectOrder) {
    final body = objects[id]!;
    if (RegExp(r'/Type\s*/Page(?![a-zA-Z])').hasMatch(body)) {
      pageIds.add(id);
    }
  }
  if (pageIds.isEmpty) return const [];
  final pageIndexById = <int, int>{
    for (var i = 0; i < pageIds.length; i++) pageIds[i]: i,
  };

  // Именованные назначения: (имя) [страница 0 R /XYZ ...] и
  // /имя [страница 0 R ...] в словарях Dests/Names.
  final namedDestPage = <String, int>{};
  for (final m in RegExp(
          r'\(([^)]+)\)\s*(?:<<\s*/D\s*)?\[\s*(\d+)\s+0\s+R')
      .allMatches(raw)) {
    final page = pageIndexById[int.parse(m.group(2)!)];
    if (page != null) namedDestPage[m.group(1)!] = page;
  }
  for (final m
      in RegExp(r'/([A-Za-z0-9_\-]+)\s*\[\s*(\d+)\s+0\s+R').allMatches(raw)) {
    final page = pageIndexById[int.parse(m.group(2)!)];
    if (page != null) namedDestPage.putIfAbsent(m.group(1)!, () => page);
  }

  final links = <PdfLinkAnnotation>[];
  for (var page = 0; page < pageIds.length; page++) {
    final body = objects[pageIds[page]]!;
    final media = _numbers(body, 'MediaBox');
    final pageWidth =
        media != null && media.length >= 4 ? media[2] - media[0] : 595.28;
    final pageHeight =
        media != null && media.length >= 4 ? media[3] - media[1] : 841.89;
    final annots = RegExp(r'/Annots\s*\[([^\]]+)\]').firstMatch(body);
    if (annots == null) continue;
    for (final ref in RegExp(r'(\d+)\s+0\s+R').allMatches(annots.group(1)!)) {
      final annot = objects[int.parse(ref.group(1)!)];
      if (annot == null) continue;
      if (!RegExp(r'/Subtype\s*/Link\b').hasMatch(annot)) continue;
      final rect = _numbers(annot, 'Rect');
      if (rect == null || rect.length < 4) continue;
      String? uri;
      int? destPage;
      final uriMatch =
          RegExp(r'/URI\s*\(((?:\\.|[^()\\])*)\)').firstMatch(annot);
      if (uriMatch != null) {
        uri = _pdfString(uriMatch.group(1)!);
      } else {
        // Пакет pdf пишет действие /A << /S /GoTo /D (имя) >>,
        // другие генераторы — /Dest (имя), /Dest /имя или
        // /Dest [страница 0 R ...].
        final destName =
            RegExp(r'/(?:Dest|D)\s*(?:\(([^)]+)\)|/([A-Za-z0-9_\-]+))')
                .firstMatch(annot);
        final destRef =
            RegExp(r'/(?:Dest|D)\s*\[\s*(\d+)\s+0\s+R').firstMatch(annot);
        if (destRef != null) {
          destPage = pageIndexById[int.parse(destRef.group(1)!)];
        } else if (destName != null) {
          destPage =
              namedDestPage[destName.group(1) ?? destName.group(2) ?? ''];
        }
      }
      if (uri == null && destPage == null) continue;
      links.add(PdfLinkAnnotation(
        page: page,
        left: rect[0] < rect[2] ? rect[0] : rect[2],
        bottom: rect[1] < rect[3] ? rect[1] : rect[3],
        right: rect[0] < rect[2] ? rect[2] : rect[0],
        top: rect[1] < rect[3] ? rect[3] : rect[1],
        pageWidth: pageWidth,
        pageHeight: pageHeight,
        uri: uri,
        destPage: destPage,
      ));
    }
  }
  return links;
}

// ---------------------------------------------------------------------------
// L46: настоящий разбор PDF через PDFBox в локальном плагине.
// Текстовый парсер выше не видит аннотации Chromium/Skia: объекты
// лежат в сжатых объектных потоках, поэтому ссылки в PDF гистонов
// (9 аннотаций в файле) в просмотрщике не нажимались. PDFBox
// читает файл по-настоящему, включая сжатые потоки, и заодно даёт
// координаты найденного текста для подсветки поиска — раньше
// поиск только прыгал на страницу, где слово, было непонятно.
// ---------------------------------------------------------------------------


/// Прямоугольник на странице PDF в пунктах, начало координат
/// слева сверху (как рендер страницы), для подсветки поиска.
class PdfPageRect {
  final double left;
  final double top;
  final double right;
  final double bottom;

  const PdfPageRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });
}

/// Одно совпадение поиска: страница с нуля, прямоугольники
/// подсветки (слово на двух строках — два прямоугольника) и
/// размер страницы в пунктах для пересчёта под масштаб рендера.
class PdfSearchHit {
  final int page;
  final List<PdfPageRect> rects;
  final double pageWidth;
  final double pageHeight;

  const PdfSearchHit({
    required this.page,
    required this.rects,
    required this.pageWidth,
    required this.pageHeight,
  });
}

double _num(Object? v, double fallback) =>
    v is num ? v.toDouble() : fallback;

/// Ссылки из нативного разбора PDFBox (карты канала плагина).
List<PdfLinkAnnotation> pdfLinksFromInspect(Object? raw) {
  if (raw is! List) return const <PdfLinkAnnotation>[];
  final links = <PdfLinkAnnotation>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final uri = item['uri'] as String?;
    final dest = item['destPage'];
    if ((uri == null || uri.isEmpty) && dest is! num) continue;
    links.add(PdfLinkAnnotation(
      page: _num(item['page'], 0).toInt(),
      left: _num(item['left'], 0),
      bottom: _num(item['bottom'], 0),
      right: _num(item['right'], 0),
      top: _num(item['top'], 0),
      pageWidth: _num(item['pageWidth'], 595.28),
      pageHeight: _num(item['pageHeight'], 841.89),
      uri: uri == null || uri.isEmpty ? null : uri,
      destPage: dest is num ? dest.toInt() : null,
    ));
  }
  return links;
}

/// Совпадения поиска из нативного разбора PDFBox.
List<PdfSearchHit> pdfSearchHitsFromInspect(Object? raw) {
  if (raw is! List) return const <PdfSearchHit>[];
  final hits = <PdfSearchHit>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final rects = <PdfPageRect>[];
    final rawRects = item['rects'];
    if (rawRects is List) {
      for (final r in rawRects) {
        if (r is! Map) continue;
        rects.add(PdfPageRect(
          left: _num(r['left'], 0),
          top: _num(r['top'], 0),
          right: _num(r['right'], 0),
          bottom: _num(r['bottom'], 0),
        ));
      }
    }
    if (rects.isEmpty) continue;
    hits.add(PdfSearchHit(
      page: _num(item['page'], 0).toInt(),
      rects: rects,
      pageWidth: _num(item['pageWidth'], 595.28),
      pageHeight: _num(item['pageHeight'], 841.89),
    ));
  }
  return hits;
}

/// L48: строка текста страницы PDF с прямоугольником в пунктах
/// слева сверху. Правка прямо на странице: нажатие находит
/// строку, строка сопоставляется блоку исходника по тексту.
class PdfTextLine {
  final int page;
  final String text;
  final PdfPageRect rect;
  final double pageWidth;
  final double pageHeight;

  const PdfTextLine({
    required this.page,
    required this.text,
    required this.rect,
    required this.pageWidth,
    required this.pageHeight,
  });
}

List<PdfTextLine> pdfTextLinesFromInspect(Object? raw) {
  if (raw is! List) return const <PdfTextLine>[];
  final lines = <PdfTextLine>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final text = item['text'] as String? ?? '';
    if (text.trim().isEmpty) continue;
    lines.add(PdfTextLine(
      page: _num(item['page'], 0).toInt(),
      text: text,
      rect: PdfPageRect(
        left: _num(item['left'], 0),
        top: _num(item['top'], 0),
        right: _num(item['right'], 0),
        bottom: _num(item['bottom'], 0),
      ),
      pageWidth: _num(item['pageWidth'], 595.28),
      pageHeight: _num(item['pageHeight'], 841.89),
    ));
  }
  return lines;
}

/// Нормализация для сопоставления строки PDF блоку исходника:
/// нижний регистр, пробелы схлопнуты, перенос по слогам склеен,
/// разметка markdown и пунктуация по краям не мешают.
String normalizeBlockMatchText(String text) {
  var s = text.toLowerCase();
  s = s.replaceAllMapped(
      RegExp(r'(\p{L})[-‐]\s+(\p{L})', unicode: true),
      (m) => '${m.group(1)}${m.group(2)}');
  s = s.replaceAll(RegExp(r'[#>*_`~\[\]()|]'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

/// Индекс блока исходника, которому принадлежит строка PDF,
/// или null. Блок подходит, если нормализованная строка целиком
/// внутри блока или блок целиком внутри строки; из подходящих
/// берётся с самым длинным перекрытием, при равенстве первый.
int? matchPdfLineToBlock(String lineText, List<String> blockTexts) {
  final line = normalizeBlockMatchText(lineText);
  if (line.length < 3) return null;
  int? best;
  var bestScore = 0;
  for (var i = 0; i < blockTexts.length; i++) {
    final block = normalizeBlockMatchText(blockTexts[i]);
    if (block.isEmpty) continue;
    int score;
    if (block.contains(line)) {
      score = line.length * 2;
    } else if (line.contains(block)) {
      score = block.length * 2;
    } else {
      // Частичное перекрытие: общая самая длинная серия слов
      // строки, встречающаяся в блоке (таблицы, подписи).
      final words = line.split(' ');
      score = 0;
      for (var len = words.length; len >= 3; len--) {
        var found = false;
        for (var start = 0; start + len <= words.length; start++) {
          final probe = words.sublist(start, start + len).join(' ');
          if (probe.length >= 12 && block.contains(probe)) {
            score = probe.length;
            found = true;
            break;
          }
        }
        if (found) break;
      }
      if (score == 0) continue;
    }
    if (score > bestScore) {
      bestScore = score;
      best = i;
    }
  }
  return best;
}

/// Строка под точкой нажатия (нормированные координаты страницы
/// 0..1 слева сверху) или ближайшая в пределах порога.
PdfTextLine? pdfLineAtPoint(
  List<PdfTextLine> lines,
  int page,
  double nx,
  double ny,
) {
  PdfTextLine? nearest;
  var nearestDist = double.infinity;
  for (final line in lines) {
    if (line.page != page || line.pageWidth <= 0 || line.pageHeight <= 0) {
      continue;
    }
    final x = nx * line.pageWidth;
    final y = ny * line.pageHeight;
    final r = line.rect;
    final dx = x < r.left ? r.left - x : (x > r.right ? x - r.right : 0.0);
    final dy = y < r.top ? r.top - y : (y > r.bottom ? y - r.bottom : 0.0);
    final dist = dx * dx + dy * dy;
    if (dist < nearestDist) {
      nearestDist = dist;
      nearest = line;
    }
  }
  // Порог ~28 пунктов: нажатие рядом со строкой ещё её, нажатие
  // в пустом поле страницы блок не выдумывает.
  if (nearest == null || nearestDist > 28 * 28) return null;
  return nearest;
}

/// Ссылки PDF: сначала PDFBox по пути файла (видит сжатые
/// аннотации Chromium), при недоступности канала — прежний
/// текстовый разбор байтов (наши markdown-PDF).
/// L56: ссылки и строки одним разбором PDFBox. Раньше Canvas
/// ждал разбор ссылок (PDFBox извлекает все глифы и строки
/// документа) до показа новых страниц, а строки потом
/// извлекал второй раз при первом нажатии на текст.
Future<({List<PdfLinkAnnotation> links, List<PdfTextLine> lines})>
    loadPdfLinksAndLines({
  required String path,
  Uint8List? bytes,
  Future<Map<String, dynamic>?> Function(String path)? inspectLoader,
}) async {
  try {
    final result = inspectLoader != null
        ? await inspectLoader(path)
        : await GentechDownloads.pdfInspect(path: path);
    final links = pdfLinksFromInspect(result?['links']);
    final lines = pdfTextLinesFromInspect(result?['lines']);
    if (links.isNotEmpty || lines.isNotEmpty) {
      return (links: links, lines: lines);
    }
  } catch (_) {
    // Канала нет (тесты/не Android): текстовый разбор ниже.
  }
  return (
    links: bytes == null
        ? const <PdfLinkAnnotation>[]
        : parsePdfLinkAnnotations(bytes),
    lines: const <PdfTextLine>[],
  );
}

Future<List<PdfLinkAnnotation>> loadPdfLinkAnnotations({
  required String path,
  Uint8List? bytes,
  Future<Map<String, dynamic>?> Function(String path)? inspectLoader,
}) async {
  try {
    final result = inspectLoader != null
        ? await inspectLoader(path)
        : await GentechDownloads.pdfInspect(path: path);
    final links = pdfLinksFromInspect(result?['links']);
    if (links.isNotEmpty) return links;
  } catch (_) {
    // Канала нет (тесты/не Android): текстовый разбор ниже.
  }
  return bytes == null
      ? const <PdfLinkAnnotation>[]
      : parsePdfLinkAnnotations(bytes);
}
