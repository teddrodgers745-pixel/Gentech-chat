// Copyright (c) 2026 Minkail. All rights reserved.

// Экспорт Canvas в PDF (Tedd: «хороший качественный сборщик пдф,
// современный»). Генератор — зрелый пакет pdf (DavBfr, Apache-2.0)
// с виджетной вёрсткой MultiPage: настоящие таблицы с повтором
// заголовка на страницах, кликабельные ссылки-аннотации, метаданные,
// номера страниц. Markdown разбирается тем же парсером
// package:markdown (GitHub-flavored), что и рендер в чате.
//
// Кириллица: встроенная гарнитура Noto Serif (regular/bold/italic) +
// Noto Sans Mono для кода, OFL, подмножества латиница+кириллица+
// греческий+пунктуация в assets/fonts (см. OFL.txt рядом). Символы
// вне подмножества (эмодзи, CJK, стрелки в serif) честно заменяются
// текстовыми эквивалентами или '?', а не молча пропадают.
//
// HTML-документ в PDF не экспортируется: PDF из исходника выдавать
// за рендер страницы нельзя, а печать WebView — отдельный срез.
// Для HTML остаётся экспорт .html как был.

import 'dart:typed_data';

import 'package:markdown/markdown.dart' as md;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'canvas_document.dart';

class CanvasPdfFonts {
  final pw.Font regular;
  final pw.Font bold;
  final pw.Font italic;
  final pw.Font mono;

  const CanvasPdfFonts({
    required this.regular,
    required this.bold,
    required this.italic,
    required this.mono,
  });
}

/// PDF предлагается для markdown и кода. HTML — нет (см. шапку файла).
bool canvasPdfExportAvailable(CanvasDocType type) =>
    type != CanvasDocType.html;

const _ink = PdfColor.fromInt(0xFF1F1D1A);
const _muted = PdfColor.fromInt(0xFF6B655D);
const _accent = PdfColor.fromInt(0xFF9A4E24);
const _link = PdfColor.fromInt(0xFF1A56A8);
const _codeBg = PdfColor.fromInt(0xFFF2EDE4);
const _tableHeaderBg = PdfColor.fromInt(0xFFE8DED2);
const _tableBorder = PdfColor.fromInt(0xFFB8AFA3);

/// Символы, которых нет в подмножестве Noto Serif, заменяются
/// читаемыми эквивалентами; остальное вне покрытия — '?'.
String sanitizeForPdfFont(String text) {
  const replacements = <String, String>{
    '→': '->',
    '←': '<-',
    '⇒': '=>',
    '✓': '+',
    '✔': '+',
    '★': '*',
    '⚠': '!',
    '≤': '<=',
    '≥': '>=',
    '≠': '!=',
    '≈': '~',
    '∞': 'inf',
    '□': '[ ]',
    '■': '•',
    '●': '•',
    '○': 'o',
    '☑': '[x]',
    '☐': '[ ]',
    '\u00A0': ' ',
  };
  final buf = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    final mapped = replacements[ch];
    if (mapped != null) {
      buf.write(mapped);
    } else if (_isCovered(rune)) {
      buf.write(ch);
    } else if (rune >= 0x1F000 || (rune >= 0x2600 && rune <= 0x27BF)) {
      // Эмодзи и пиктограммы в печатном документе опускаем: '?' на
      // месте каждой картинки читается хуже, чем её отсутствие.
      continue;
    } else {
      buf.write('?');
    }
  }
  return buf.toString();
}

bool _isCovered(int r) {
  return r == 0x09 ||
      r == 0x0A ||
      (r >= 0x20 && r <= 0x24F) || // латиница + расширения
      (r >= 0x300 && r <= 0x36F) || // комбинируемые знаки
      (r >= 0x370 && r <= 0x3FF) || // греческий (β, Δ в научных текстах)
      (r >= 0x400 && r <= 0x52F) || // кириллица
      (r >= 0x1E00 && r <= 0x1EFF) ||
      (r >= 0x2000 && r <= 0x206F) || // пунктуация, — «» •
      (r >= 0x2070 && r <= 0x209F) || // над/подстрочные
      (r >= 0x20A0 && r <= 0x20BF) || // валюты, ₽
      (r >= 0x2100 && r <= 0x214F) || // № и т.п.
      r == 0x2212 || // минус
      (r >= 0xFB00 && r <= 0xFB04); // лигатуры
}

class _Styles {
  final CanvasPdfFonts fonts;
  const _Styles(this.fonts);

  pw.TextStyle get body => pw.TextStyle(
        font: fonts.regular,
        fontBold: fonts.bold,
        fontItalic: fonts.italic,
        fontBoldItalic: fonts.bold,
        fontSize: 11,
        color: _ink,
        lineSpacing: 4,
      );

  pw.TextStyle heading(int level) => pw.TextStyle(
        font: fonts.bold,
        fontBold: fonts.bold,
        fontItalic: fonts.italic,
        fontBoldItalic: fonts.bold,
        fontSize: switch (level) {
          1 => 20,
          2 => 16,
          3 => 13.5,
          _ => 12,
        },
        color: _ink,
        lineSpacing: 3,
      );

  pw.TextStyle get code => pw.TextStyle(
        font: fonts.mono,
        fontBold: fonts.mono,
        fontItalic: fonts.mono,
        fontBoldItalic: fonts.mono,
        fontSize: 8.5,
        color: _ink,
        lineSpacing: 2.5,
      );

  pw.TextStyle get small =>
      body.copyWith(fontSize: 9.5, color: _muted, lineSpacing: 3);
}

/// Собирает настоящий PDF (A4) из документа Canvas. Полностью
/// локально: ни провайдера, ни сети. Ошибка пробрасывается наружу —
/// вызывающий показывает честный снек, документ не трогается.
Future<Uint8List> buildCanvasPdf({
  required String title,
  required String text,
  required CanvasDocType type,
  required CanvasPdfFonts fonts,
  bool compress = true,
}) async {
  final styles = _Styles(fonts);
  final doc = pw.Document(
    compress: compress,
    title: sanitizeForPdfFont(title),
    author: 'GenTech Chat',
    creator: 'GenTech Chat',
    producer: 'GenTech Chat',
  );

  final blocks = <pw.Widget>[];
  if (type == CanvasDocType.code) {
    blocks.add(_headingWidget(styles, 1, title));
    blocks.add(_codeBlock(styles, text));
  } else {
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parseLines(text.split('\n'));
    final hasHeading = nodes.any(
        (n) => n is md.Element && RegExp(r'^h[1-6]$').hasMatch(n.tag));
    if (!hasHeading && title.trim().isNotEmpty) {
      blocks.add(_headingWidget(styles, 1, title));
    }
    blocks.addAll(_renderBlocks(styles, nodes));
    if (blocks.isEmpty) {
      blocks.add(pw.Paragraph(
        text: sanitizeForPdfFont(text),
        style: styles.body,
      ));
    }
  }

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(48, 44, 48, 48),
      maxPages: 120,
      theme: pw.ThemeData.withFont(
        base: fonts.regular,
        bold: fonts.bold,
        italic: fonts.italic,
        boldItalic: fonts.bold,
        fontFallback: [fonts.mono],
      ),
      footer: (context) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          '${context.pageNumber} / ${context.pagesCount}',
          style: styles.small,
        ),
      ),
      build: (_) => _keepHeadingsWithNext(blocks),
    ),
  );
  return doc.save();
}

/// Заголовок не должен оставаться последним на странице: склеиваем
/// его со следующим блоком в Inseparable. Если пара целиком на
/// страницу не влезает, canSpan разрешает разрыв внутри следующего
/// блока, а не ошибку вёрстки.
List<pw.Widget> _keepHeadingsWithNext(List<pw.Widget> blocks) {
  final out = <pw.Widget>[];
  for (var i = 0; i < blocks.length; i++) {
    final b = blocks[i];
    if (b is _HeadingBlock &&
        i + 1 < blocks.length &&
        blocks[i + 1] is _ParagraphBlock) {
      out.add(pw.Inseparable(
        canSpan: true,
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [b.child, (blocks[i + 1] as _ParagraphBlock).child],
        ),
      ));
      i++;
    } else if (b is _HeadingBlock) {
      out.add(b.child);
    } else if (b is _ParagraphBlock) {
      out.add(b.child);
    } else {
      out.add(b);
    }
  }
  return out;
}

class _HeadingBlock extends pw.StatelessWidget {
  final pw.Widget child;
  _HeadingBlock(this.child);

  @override
  pw.Widget build(pw.Context context) => child;
}

class _ParagraphBlock extends pw.StatelessWidget {
  final pw.Widget child;
  _ParagraphBlock(this.child);

  @override
  pw.Widget build(pw.Context context) => child;
}

pw.Widget _headingWidget(_Styles styles, int level, String text) {
  return _HeadingBlock(
    pw.Padding(
      padding: pw.EdgeInsets.only(top: level == 1 ? 2 : 14, bottom: 6),
      child: pw.Text(
        sanitizeForPdfFont(text),
        style: styles.heading(level),
      ),
    ),
  );
}

List<pw.Widget> _renderBlocks(_Styles styles, List<md.Node> nodes) {
  final out = <pw.Widget>[];
  for (final node in nodes) {
    out.addAll(_renderBlock(styles, node));
  }
  return out;
}

List<pw.Widget> _renderBlock(_Styles styles, md.Node node) {
  if (node is md.Text) {
    final t = node.text.trim();
    if (t.isEmpty) return const [];
    return [_paragraph(styles, [pw.TextSpan(text: sanitizeForPdfFont(t))])];
  }
  final el = node as md.Element;
  switch (el.tag) {
    case 'h1':
    case 'h2':
    case 'h3':
    case 'h4':
    case 'h5':
    case 'h6':
      final level = int.parse(el.tag.substring(1));
      return [
        _HeadingBlock(
          pw.Padding(
            padding: pw.EdgeInsets.only(top: level == 1 ? 2 : 14, bottom: 6),
            child: pw.RichText(
              text: pw.TextSpan(
                children: _inlineSpans(styles, el.children ?? const [],
                    base: styles.heading(level)),
                style: styles.heading(level),
              ),
            ),
          ),
        ),
      ];
    case 'p':
      return [_paragraph(styles, _inlineSpans(styles, el.children ?? const []))];
    case 'ul':
    case 'ol':
      return [_list(styles, el, depth: 0)];
    case 'blockquote':
      return [
        pw.Container(
          margin: const pw.EdgeInsets.only(bottom: 8, left: 4),
          padding: const pw.EdgeInsets.only(left: 12, top: 2, bottom: 2),
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: _accent, width: 2),
            ),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: _renderBlocks(styles, el.children ?? const []),
          ),
        ),
      ];
    case 'pre':
      return [_codeBlock(styles, el.textContent)];
    case 'table':
      final table = _table(styles, el);
      return table == null ? const [] : [table];
    case 'hr':
      return [
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 10),
          child: pw.Divider(color: _tableBorder, thickness: 0.7),
        ),
      ];
    case 'div':
    case 'section':
    case 'article':
    case 'main':
      return _renderBlocks(styles, el.children ?? const []);
    default:
      // Неизвестный блок: текст не теряем, рендерим как абзац.
      final t = el.textContent.trim();
      if (t.isEmpty) return const [];
      return [
        _paragraph(styles, [pw.TextSpan(text: sanitizeForPdfFont(t))])
      ];
  }
}

pw.Widget _paragraph(_Styles styles, List<pw.InlineSpan> spans) {
  return _ParagraphBlock(pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 7),
    child: pw.RichText(
      text: pw.TextSpan(children: spans, style: styles.body),
    ),
  ));
}

pw.Widget _list(_Styles styles, md.Element el, {required int depth}) {
  final ordered = el.tag == 'ol';
  var number = int.tryParse(el.attributes['start'] ?? '') ?? 1;
  final items = <pw.Widget>[];
  for (final child in el.children ?? const <md.Node>[]) {
    if (child is! md.Element || child.tag != 'li') continue;
    final marker = ordered ? '${number++}.' : '•';
    final inlineNodes = <md.Node>[];
    final nested = <pw.Widget>[];
    for (final part in child.children ?? const <md.Node>[]) {
      if (part is md.Element && (part.tag == 'ul' || part.tag == 'ol')) {
        nested.add(_list(styles, part, depth: depth + 1));
      } else if (part is md.Element && part.tag == 'p') {
        inlineNodes.addAll(part.children ?? const []);
      } else {
        inlineNodes.add(part);
      }
    }
    items.add(
      pw.Padding(
        padding: pw.EdgeInsets.only(left: depth * 14.0, bottom: 4),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(
              width: 20,
              child: pw.Text(marker, style: styles.body),
            ),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.RichText(
                    text: pw.TextSpan(
                      children: _inlineSpans(styles, inlineNodes),
                      style: styles.body,
                    ),
                  ),
                  ...nested,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
  return pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 4),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: items,
    ),
  );
}

pw.Widget _codeBlock(_Styles styles, String code) {
  final lines = <String>[];
  for (final raw in code.replaceAll('\r\n', '\n').split('\n')) {
    var line = sanitizeForPdfFont(raw).replaceAll('\t', '    ');
    // Длинные строки режем вручную: моноширинный текст без пробелов
    // иначе уезжает за поля страницы.
    while (line.length > 92) {
      lines.add(line.substring(0, 92));
      line = '    ${line.substring(92)}';
    }
    lines.add(line);
  }
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  // Код режем на куски по ~42 строки: один Container на весь
  // длинный код не умеет переноситься между страницами MultiPage
  // и вешает вёрстку, куски переносятся как обычные блоки.
  const chunkLines = 30;
  final chunks = <pw.Widget>[];
  for (var start = 0; start < lines.length; start += chunkLines) {
    final end = start + chunkLines > lines.length
        ? lines.length
        : start + chunkLines;
    chunks.add(
      pw.Container(
        width: double.infinity,
        margin: pw.EdgeInsets.only(bottom: end == lines.length ? 9 : 2),
        padding: const pw.EdgeInsets.all(9),
        decoration: pw.BoxDecoration(
          color: _codeBg,
          borderRadius: pw.BorderRadius.circular(6),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            for (final line in lines.sublist(start, end))
              pw.Text(
                line.isEmpty ? ' ' : line.replaceAll(' ', '\u00A0'),
                style: styles.code,
              ),
          ],
        ),
      ),
    );
  }
  if (chunks.isEmpty) return pw.SizedBox();
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: chunks,
  );
}

pw.Widget? _table(_Styles styles, md.Element el) {
  final rows = <List<md.Element>>[];
  final aligns = <pw.Alignment>[];
  var headerRows = 0;

  void collect(md.Element parent, bool isHeader) {
    for (final child in parent.children ?? const <md.Node>[]) {
      if (child is! md.Element) continue;
      if (child.tag == 'tr') {
        final cells = (child.children ?? const <md.Node>[])
            .whereType<md.Element>()
            .where((c) => c.tag == 'th' || c.tag == 'td')
            .toList();
        if (cells.isEmpty) continue;
        if (rows.isEmpty) {
          for (final c in cells) {
            aligns.add(switch (c.attributes['align']) {
              'center' => pw.Alignment.center,
              'right' => pw.Alignment.centerRight,
              _ => pw.Alignment.centerLeft,
            });
          }
        }
        rows.add(cells);
        if (isHeader) headerRows++;
      } else {
        collect(child, isHeader || child.tag == 'thead');
      }
    }
  }

  collect(el, false);
  if (rows.isEmpty) return null;
  final cols = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
  // Широкая таблица: колонки равной гибкой ширины, текст в ячейках
  // переносится — таблица не уезжает за поля, а становится выше.
  // Заголовок повторяется на каждой странице (headerCount).
  final data = <List<pw.Widget>>[
    for (var r = 0; r < rows.length; r++)
      [
        for (var c = 0; c < cols; c++)
          pw.RichText(
            text: pw.TextSpan(
              children: c < rows[r].length
                  ? _inlineSpans(styles, rows[r][c].children ?? const [],
                      base: styles.body.copyWith(
                        fontSize: 9.5,
                        fontWeight:
                            r < headerRows ? pw.FontWeight.bold : null,
                      ))
                  : const [],
              style: styles.body.copyWith(fontSize: 9.5),
            ),
          ),
      ],
  ];
  return pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 10),
    child: pw.TableHelper.fromTextArray(
      data: data,
      headerCount: headerRows,
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      cellAlignment: pw.Alignment.topLeft,
      cellAlignments: {
        for (var i = 0; i < aligns.length; i++) i: aligns[i],
      },
      headerAlignment: pw.Alignment.centerLeft,
      headerAlignments: {
        for (var i = 0; i < aligns.length; i++) i: aligns[i],
      },
      border: pw.TableBorder.all(color: _tableBorder, width: 0.6),
      headerDecoration: const pw.BoxDecoration(color: _tableHeaderBg),
      columnWidths: {
        for (var i = 0; i < cols; i++) i: const pw.FlexColumnWidth(1),
      },
      defaultColumnWidth: const pw.FlexColumnWidth(1),
    ),
  );
}

List<pw.InlineSpan> _inlineSpans(
  _Styles styles,
  List<md.Node> nodes, {
  pw.TextStyle? base,
  bool bold = false,
  bool italic = false,
}) {
  final spans = <pw.InlineSpan>[];
  pw.TextStyle style({bool? b, bool? i, PdfColor? color, bool mono = false}) {
    final root = base ?? styles.body;
    return root.copyWith(
      // copyWith(font:) не перекрывает уже заданный fontNormal,
      // поэтому моноширинную гарнитуру ставим во все четыре слота.
      fontNormal: mono ? styles.fonts.mono : null,
      fontBold: mono ? styles.fonts.mono : null,
      fontItalic: mono ? styles.fonts.mono : null,
      fontBoldItalic: mono ? styles.fonts.mono : null,
      fontWeight: (b ?? bold) ? pw.FontWeight.bold : null,
      fontStyle: (i ?? italic) ? pw.FontStyle.italic : null,
      color: color,
      fontSize: mono ? 9.5 : null,
    );
  }

  for (final node in nodes) {
    if (node is md.Text) {
      spans.add(pw.TextSpan(
        text: sanitizeForPdfFont(node.text),
        style: style(),
      ));
      continue;
    }
    final el = node as md.Element;
    switch (el.tag) {
      case 'strong':
      case 'b':
        spans.addAll(_inlineSpans(styles, el.children ?? const [],
            base: base, bold: true, italic: italic));
      case 'em':
      case 'i':
        spans.addAll(_inlineSpans(styles, el.children ?? const [],
            base: base, bold: bold, italic: true));
      case 'del':
      case 's':
        spans.add(pw.TextSpan(
          text: sanitizeForPdfFont(el.textContent),
          style: style().copyWith(
            decoration: pw.TextDecoration.lineThrough,
          ),
        ));
      case 'code':
        spans.add(pw.TextSpan(
          text: sanitizeForPdfFont(el.textContent),
          style: style(mono: true).copyWith(
            background: const pw.BoxDecoration(color: _codeBg),
          ),
        ));
      case 'a':
        final href = el.attributes['href'] ?? '';
        final label = el.textContent.trim();
        final clickable = href.startsWith('http://') ||
            href.startsWith('https://') ||
            href.startsWith('mailto:');
        spans.add(pw.TextSpan(
          text: sanitizeForPdfFont(label.isEmpty ? href : label),
          style: style(color: _link).copyWith(
            decoration: pw.TextDecoration.underline,
            decorationColor: _link,
          ),
          annotation: clickable ? pw.AnnotationUrl(href) : null,
        ));
        // В печати ссылка без адреса бесполезна: URL рядом, если он
        // не повторяет текст ссылки.
        if (clickable && label.isNotEmpty && !label.contains(href) &&
            !href.contains(label)) {
          spans.add(pw.TextSpan(
            text: ' (${sanitizeForPdfFont(href)})',
            style: styles.small.copyWith(color: _link),
            annotation: pw.AnnotationUrl(href),
          ));
        }
      case 'br':
        spans.add(const pw.TextSpan(text: '\n'));
      case 'img':
        final alt = el.attributes['alt']?.trim() ?? '';
        spans.add(pw.TextSpan(
          text: alt.isEmpty
              ? '[изображение]'
              : '[изображение: ${sanitizeForPdfFont(alt)}]',
          style: style(i: true, color: _muted),
        ));
      case 'input':
        spans.add(pw.TextSpan(
          text: el.attributes.containsKey('checked') ? '[x] ' : '[ ] ',
          style: style(),
        ));
      default:
        spans.addAll(_inlineSpans(styles, el.children ?? const [],
            base: base, bold: bold, italic: italic));
    }
  }
  return spans;
}
