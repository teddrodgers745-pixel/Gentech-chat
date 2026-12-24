// Copyright (c) 2026 Minkail. All rights reserved.

/// Локальный OCR сканов PDF: PaddleOCR PP-OCRv5 (детектор mobile +
/// распознаватель eslav для русского/украинского/белорусского) через
/// ONNX Runtime на устройстве. ML Kit Text Recognition v2 кириллицу не
/// читает (только Latin/Chinese/Devanagari/Japanese/Korean), поэтому
/// не используется.
///
/// Разделение работы: нативный Kotlin рендерит страницы PdfRenderer'ом
/// и гоняет обе ONNX-модели; постобработка детектора (порог, связные
/// компоненты, unclip), сортировка строк по порядку чтения и
/// CTC-декодирование живут здесь, в Dart, и покрыты юнит-тестами.
/// Через канал на страницу уходит карта вероятностей детектора
/// (Float32List, ~2,6 МБ для A4), обратно по строкам — только argmax
/// индексы и их вероятности, не полные логиты.
///
/// Происхождение моделей и sha256 — README пакета. Границы честные:
/// кроп строки axis-aligned с паддингом (без перспективной коррекции),
/// рукописное и таблицы распознаются слабо, повёрнутая вверх ногами
/// страница не читается.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// Прямоугольник текстовой строки в координатах рендера страницы.
class OcrBox {
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// Средняя вероятность детектора внутри компонента 0..1.
  final double score;

  const OcrBox(this.left, this.top, this.right, this.bottom, this.score);

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  OcrBox union(OcrBox other) => OcrBox(
        math.min(left, other.left),
        math.min(top, other.top),
        math.max(right, other.right),
        math.max(bottom, other.bottom),
        math.max(score, other.score),
      );

  double overlapArea(OcrBox other) {
    final w = math.min(right, other.right) - math.max(left, other.left);
    final h = math.min(bottom, other.bottom) - math.max(top, other.top);
    if (w <= 0 || h <= 0) return 0;
    return w * h;
  }
}

/// Группа боксов одной визуальной строки (сегменты слева направо).
class OcrBoxGroup {
  final List<OcrBox> boxes;

  /// Перед группой — пустая строка (абзац или смена колонки).
  final bool breakBefore;

  const OcrBoxGroup(this.boxes, {this.breakBefore = false});

  double get top => boxes.map((b) => b.top).reduce(math.min);
  double get bottom => boxes.map((b) => b.bottom).reduce(math.max);
  double get height => bottom - top;
}

/// Распознанная строка с уверенностью CTC-декодирования.
class OcrLine {
  final String text;
  final double confidence;
  const OcrLine(this.text, this.confidence);
}

/// Одна страница OCR: текст в порядке чтения и средняя уверенность,
/// взвешенная по длине строк.
class OcrPage {
  final int pageNumber;
  final String text;
  final double confidence;
  final int lineCount;
  const OcrPage({
    required this.pageNumber,
    required this.text,
    required this.confidence,
    required this.lineCount,
  });
}

class OcrPdfResult {
  final List<OcrPage> pages;

  /// Всего страниц в PDF (может быть больше прочитанных по лимиту).
  final int totalPages;

  /// true — страниц больше лимита, хвост не распознавался.
  final bool truncated;

  final bool cancelled;

  const OcrPdfResult({
    required this.pages,
    required this.totalPages,
    required this.truncated,
    this.cancelled = false,
  });

  /// Средняя уверенность по страницам, взвешенная по символам.
  double get confidence {
    var chars = 0;
    var weighted = 0.0;
    for (final page in pages) {
      chars += page.text.length;
      weighted += page.confidence * page.text.length;
    }
    return chars == 0 ? 0 : weighted / chars;
  }

  int get charCount =>
      pages.fold<int>(0, (sum, page) => sum + page.text.length);
}

typedef OcrProgressCallback = void Function(
  int page,
  int pagesToRead,
  int totalPages,
);

// ---------------------------------------------------------------------------
// Постобработка детектора DBNet.
// ---------------------------------------------------------------------------

/// Боксы строк из карты вероятностей детектора.
///
/// Порог и box_thresh — из inference.yml официальной модели
/// (thresh 0.3, box_thresh 0.6, unclip_ratio 1.5). Компоненты —
/// 8-связные области выше порога; оценка бокса — средняя вероятность
/// по пикселям компонента (DB считает по полигону, здесь честное
/// приближение без OpenCV). Unclip расширяет бокс на
/// area*ratio/perimeter, как DBPostProcess. Координаты сразу
/// переводятся в пространство рендера страницы через [scaleX]/[scaleY]
/// и получают небольшой паддинг под распознаватель.
List<OcrBox> boxesFromProbabilityMap(
  Float32List prob,
  int width,
  int height, {
  required double scaleX,
  required double scaleY,
  double thresh = 0.3,
  double boxThresh = 0.6,
  double unclipRatio = 1.5,
  int maxCandidates = 400,
}) {
  if (prob.length < width * height || width <= 0 || height <= 0) {
    return const <OcrBox>[];
  }
  final visited = Uint8List(width * height);
  final boxes = <OcrBox>[];
  final stack = <int>[];
  for (var start = 0; start < width * height; start++) {
    if (visited[start] != 0 || prob[start] <= thresh) continue;
    // Flood fill одной компоненты.
    var minX = width, minY = height, maxX = -1, maxY = -1;
    var area = 0;
    var probSum = 0.0;
    stack
      ..clear()
      ..add(start);
    visited[start] = 1;
    while (stack.isNotEmpty) {
      final idx = stack.removeLast();
      final x = idx % width;
      final y = idx ~/ width;
      area++;
      probSum += prob[idx];
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= height) continue;
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = x + dx;
          if (nx < 0 || nx >= width) continue;
          final nIdx = ny * width + nx;
          if (visited[nIdx] == 0 && prob[nIdx] > thresh) {
            visited[nIdx] = 1;
            stack.add(nIdx);
          }
        }
      }
    }
    final bw = maxX - minX + 1;
    final bh = maxY - minY + 1;
    if (area < 20 || bw < 6 || bh < 5) continue;
    final score = probSum / area;
    if (score < boxThresh) continue;
    final perimeter = 2.0 * (bw + bh);
    final expand = perimeter == 0 ? 0.0 : area * unclipRatio / perimeter;
    final left = math.max(0.0, minX - expand) * scaleX;
    final top = math.max(0.0, minY - expand) * scaleY;
    final right = math.min(width - 1.0, maxX + expand) * scaleX;
    final bottom = math.min(height - 1.0, maxY + expand) * scaleY;
    // Паддинг под распознаватель: по горизонтали щедрее, чтобы не
    // срезать крайние буквы, по вертикали — в меру.
    final padX = math.max(4.0, (bottom - top) * 0.18);
    // По вертикали паддинг минимальный: unclip уже расширил бокс, а
    // куски соседних строк в кропе вредят распознавателю.
    final padY = math.max(1.0, (bottom - top) * 0.05);
    boxes.add(OcrBox(
      math.max(0.0, left - padX),
      math.max(0.0, top - padY),
      right + padX,
      bottom + padY,
      score,
    ));
    if (boxes.length >= maxCandidates) break;
  }
  return mergeOverlappingBoxes(boxes);
}

/// Сливает боксы, сильно перекрывающиеся после unclip (одна строка,
/// разрезанная детектором на куски с общим телом).
List<OcrBox> mergeOverlappingBoxes(List<OcrBox> boxes) {
  final result = <OcrBox>[];
  for (final box in boxes) {
    var merged = box;
    var i = 0;
    while (i < result.length) {
      final other = result[i];
      final overlap = merged.overlapArea(other);
      final smaller = math.min(
        merged.width * merged.height,
        other.width * other.height,
      );
      if (smaller > 0 && overlap / smaller > 0.45) {
        merged = merged.union(other);
        result.removeAt(i);
        i = 0;
      } else {
        i++;
      }
    }
    result.add(merged);
  }
  return result;
}

// ---------------------------------------------------------------------------
// Порядок чтения: колонки и строки.
// ---------------------------------------------------------------------------

/// Группирует боксы в визуальные строки в порядке чтения.
///
/// Колонки: если находится вертикальный жёлоб в средней части страницы,
/// который почти не пересекают боксы, а по обе стороны есть текст, —
/// левая колонка читается целиком, затем правая (иначе двухколоночный
/// скан перемешался бы построчно). Внутри колонки строки идут сверху
/// вниз, сегменты строки — слева направо; большой вертикальный зазор
/// помечается разрывом абзаца.
List<OcrBoxGroup> groupBoxesIntoLines(List<OcrBox> boxes, double pageWidth) {
  if (boxes.isEmpty) return const <OcrBoxGroup>[];
  final gutter = _findGutter(boxes, pageWidth);
  if (gutter == null) return _groupColumn(boxes);
  final left = boxes.where((b) => b.centerX < gutter).toList();
  final right = boxes.where((b) => b.centerX >= gutter).toList();
  if (left.length < 3 || right.length < 3) return _groupColumn(boxes);
  final leftGroups = _groupColumn(left);
  final rightGroups = _groupColumn(right);
  if (rightGroups.isEmpty) return leftGroups;
  return <OcrBoxGroup>[
    ...leftGroups,
    OcrBoxGroup(rightGroups.first.boxes, breakBefore: true),
    ...rightGroups.skip(1),
  ];
}

/// X-координата жёлоба между колонками или null, если колонок нет.
double? _findGutter(List<OcrBox> boxes, double pageWidth) {
  if (boxes.length < 6 || pageWidth <= 0) return null;
  double? best;
  var bestCrossings = boxes.length;
  for (var f = 0.35; f <= 0.651; f += 0.025) {
    final x = pageWidth * f;
    var crossings = 0;
    var left = 0;
    var right = 0;
    for (final b in boxes) {
      if (b.left < x && b.right > x) crossings++;
      if (b.centerX < x) {
        left++;
      } else {
        right++;
      }
    }
    if (left >= 3 && right >= 3 && crossings < bestCrossings) {
      bestCrossings = crossings;
      best = x;
    }
  }
  // Жёлоб настоящий, только если его пересекает не больше десятой
  // части боксов (заголовок на всю ширину допустим).
  if (best == null || bestCrossings > math.max(1, boxes.length ~/ 10)) {
    return null;
  }
  return best;
}

List<OcrBoxGroup> _groupColumn(List<OcrBox> boxes) {
  final sorted = List<OcrBox>.of(boxes)
    ..sort((a, b) {
      final byY = a.centerY.compareTo(b.centerY);
      return byY != 0 ? byY : a.left.compareTo(b.left);
    });
  final lines = <List<OcrBox>>[];
  for (final box in sorted) {
    List<OcrBox>? target;
    for (final line in lines) {
      final lineTop = line.map((b) => b.top).reduce(math.min);
      final lineBottom = line.map((b) => b.bottom).reduce(math.max);
      final overlap =
          math.min(box.bottom, lineBottom) - math.max(box.top, lineTop);
      final minHeight = math.min(box.height, lineBottom - lineTop);
      if (minHeight > 0 && overlap / minHeight > 0.5) {
        target = line;
        break;
      }
    }
    if (target == null) {
      lines.add(<OcrBox>[box]);
    } else {
      target.add(box);
    }
  }
  for (final line in lines) {
    line.sort((a, b) => a.left.compareTo(b.left));
  }
  lines.sort((a, b) {
    final aTop = a.map((x) => x.top).reduce(math.min);
    final bTop = b.map((x) => x.top).reduce(math.min);
    return aTop.compareTo(bTop);
  });
  final groups = <OcrBoxGroup>[];
  double? prevBottom;
  var prevHeight = 0.0;
  for (final line in lines) {
    final top = line.map((b) => b.top).reduce(math.min);
    final bottom = line.map((b) => b.bottom).reduce(math.max);
    final height = bottom - top;
    final gap = prevBottom == null ? 0.0 : top - prevBottom;
    final breakBefore =
        prevBottom != null && gap > math.max(prevHeight, height) * 1.1;
    groups.add(OcrBoxGroup(line, breakBefore: breakBefore));
    prevBottom = bottom;
    prevHeight = height;
  }
  return groups;
}

/// Собирает текст страницы из распознанных групп строк.
String assemblePageText(List<OcrBoxGroup> groups, List<OcrLine> lines) {
  // lines идут в том же порядке, что боксы групп, развёрнутые плоско.
  final out = StringBuffer();
  var cursor = 0;
  var first = true;
  for (final group in groups) {
    final segments = <String>[];
    for (var i = 0; i < group.boxes.length; i++) {
      if (cursor < lines.length) {
        final text = lines[cursor].text.trim();
        if (text.isNotEmpty) segments.add(text);
      }
      cursor++;
    }
    if (segments.isEmpty) continue;
    if (!first) out.write(group.breakBefore ? '\n\n' : '\n');
    out.write(segments.join(' '));
    first = false;
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// CTC-декодирование распознавателя eslav.
// ---------------------------------------------------------------------------

/// Декодирует argmax-выход распознавателя: индекс 0 — blank,
/// 1..dict.length — символы словаря, dict.length + 1 — пробел
/// (use_space_char в CTCLabelDecode PaddleOCR). Повторы схлопываются,
/// blank разделяет одинаковые соседние буквы. Уверенность — средняя
/// вероятность выбранных символов.
OcrLine ctcDecode(
  List<int> indices,
  List<double> probs,
  List<String> dict,
) {
  final out = StringBuffer();
  var confSum = 0.0;
  var confCount = 0;
  var prev = -1;
  for (var t = 0; t < indices.length; t++) {
    final idx = indices[t];
    if (idx != 0 && idx != prev) {
      if (idx >= 1 && idx <= dict.length) {
        out.write(dict[idx - 1]);
      } else if (idx == dict.length + 1) {
        out.write(' ');
      }
      if (t < probs.length) {
        confSum += probs[t].clamp(0.0, 1.0);
        confCount++;
      }
    }
    prev = idx;
  }
  final text = out.toString().replaceAll(RegExp(r' {2,}'), ' ').trim();
  return OcrLine(text, confCount == 0 ? 0 : confSum / confCount);
}

// ---------------------------------------------------------------------------
// Канал к нативному плагину.
// ---------------------------------------------------------------------------

class GentechOcr {
  static const MethodChannel _channel = MethodChannel('gentech_ocr');

  static List<String>? _dictCache;

  /// Словарь распознавателя eslav из ассета пакета (517 символов,
  /// порядок — как в inference.yml официальной модели).
  static Future<List<String>> loadDict() async {
    final cached = _dictCache;
    if (cached != null) return cached;
    final raw = await rootBundle
        .loadString('packages/gentech_ocr/assets/eslav_dict.txt');
    final dict = raw.split('\n');
    while (dict.isNotEmpty && dict.last.isEmpty) {
      dict.removeLast();
    }
    _dictCache = dict;
    return dict;
  }

  /// Отменяет OCR этого файла: нативный цикл распознавания прервётся,
  /// Dart-цикл страниц — между страницами. Удаление вложения во время
  /// OCR не должно вешать процесс.
  static Future<void> cancel(String path) async {
    try {
      await _channel.invokeMethod<void>('cancelPdf', {'path': path});
    } catch (_) {
      // Плагина нет (VM/тесты) — отменять нечего.
    }
  }

  /// Распознаёт скан-PDF локально, страница за страницей.
  ///
  /// [maxPages] — лимит страниц OCR на документ; хвост помечается
  /// [OcrPdfResult.truncated]. [onProgress] вызывается перед каждой
  /// страницей. [isCancelled] проверяется между страницами.
  /// PlatformException/MissingPluginException пробрасываются: вызывающий
  /// честно покажет отказ, а не пустое «прочитано».
  static Future<OcrPdfResult> ocrPdf(
    String path, {
    int maxPages = 30,
    OcrProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) async {
    final dict = await loadDict();
    final opened = await _channel.invokeMapMethod<String, dynamic>(
      'openPdf',
      {'path': path},
    );
    if (opened == null) {
      throw PlatformException(code: 'pdf_open', message: 'no result');
    }
    final session = opened['session'] as int;
    final totalPages = opened['totalPages'] as int;
    final pagesToRead = math.min(totalPages, maxPages);
    final pages = <OcrPage>[];
    var cancelled = false;
    try {
      for (var page = 0; page < pagesToRead; page++) {
        if (isCancelled?.call() ?? false) {
          cancelled = true;
          break;
        }
        onProgress?.call(page + 1, pagesToRead, totalPages);
        final detected = await _channel.invokeMapMethod<String, dynamic>(
          'detectPage',
          {'session': session, 'page': page},
        );
        if (detected == null) continue;
        final bitmapWidth = (detected['bitmapWidth'] as num).toDouble();
        final bitmapHeight = (detected['bitmapHeight'] as num).toDouble();
        final detWidth = detected['detWidth'] as int;
        final detHeight = detected['detHeight'] as int;
        final prob = detected['prob'] as Float32List;
        final boxes = boxesFromProbabilityMap(
          prob,
          detWidth,
          detHeight,
          scaleX: bitmapWidth / detWidth,
          scaleY: bitmapHeight / detHeight,
        );
        if (boxes.isEmpty) {
          pages.add(OcrPage(
            pageNumber: page + 1,
            text: '',
            confidence: 0,
            lineCount: 0,
          ));
          continue;
        }
        final groups = groupBoxesIntoLines(boxes, bitmapWidth);
        final flat = <OcrBox>[
          for (final group in groups) ...group.boxes,
        ];
        final flatCoords = Float64List(flat.length * 4);
        for (var i = 0; i < flat.length; i++) {
          flatCoords[i * 4] = flat[i].left;
          flatCoords[i * 4 + 1] = flat[i].top;
          flatCoords[i * 4 + 2] = flat[i].right;
          flatCoords[i * 4 + 3] = flat[i].bottom;
        }
        final recognized = await _channel.invokeListMethod<dynamic>(
          'recognize',
          {'session': session, 'page': page, 'boxes': flatCoords},
        );
        final lines = <OcrLine>[];
        if (recognized != null) {
          for (final entry in recognized) {
            final map = (entry as Map).cast<String, dynamic>();
            final indices = (map['indices'] as Int32List).toList();
            final probs = (map['probs'] as Float32List)
                .map((v) => v.toDouble())
                .toList();
            final line = ctcDecode(indices, probs, dict);
            // Совсем неуверенные строки — шум детектора (печать, рамка),
            // в текст не тащим.
            lines.add(line.confidence < 0.3
                ? const OcrLine('', 0)
                : line);
          }
        }
        while (lines.length < flat.length) {
          lines.add(const OcrLine('', 0));
        }
        final text = assemblePageText(groups, lines);
        var chars = 0;
        var weighted = 0.0;
        var lineCount = 0;
        for (final line in lines) {
          if (line.text.trim().isEmpty) continue;
          chars += line.text.length;
          weighted += line.confidence * line.text.length;
          lineCount++;
        }
        pages.add(OcrPage(
          pageNumber: page + 1,
          text: text,
          confidence: chars == 0 ? 0 : weighted / chars,
          lineCount: lineCount,
        ));
      }
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') {
        cancelled = true;
      } else {
        rethrow;
      }
    } finally {
      try {
        await _channel.invokeMethod<void>('closePdf', {'session': session});
      } catch (_) {
        // Закрытие не должно маскировать результат OCR.
      }
    }
    return OcrPdfResult(
      pages: pages,
      totalPages: totalPages,
      truncated: totalPages > pagesToRead,
      cancelled: cancelled,
    );
  }
}
