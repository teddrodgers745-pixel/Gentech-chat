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
