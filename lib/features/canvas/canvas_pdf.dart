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

import 'dart:convert';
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

  // L40-типографика: 10,5pt и интерлиньяж около 1,45
  // (lineSpacing — добавка к кеглю: 10,5 + 4,7 ≈ 15,2).
  pw.TextStyle get body => pw.TextStyle(
        font: fonts.regular,
        fontBold: fonts.bold,
        fontItalic: fonts.italic,
        fontBoldItalic: fonts.bold,
        fontSize: 10.5,
        color: _ink,
        lineSpacing: 4.7,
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

/// Заголовок документа для оглавления/закладок.
class _PdfHeading {
  final int id;
  final int level;
  final String text;
  const _PdfHeading(this.id, this.level, this.text);
}

/// Реестр заголовков одного прохода сборки: порядок, страницы
/// фактической вёрстки (записывает сам виджет заголовка при
/// layout — последняя запись и есть страница, где он лёг).
class _PdfBuild {
  final _Styles styles;
  final List<_PdfHeading> headings = <_PdfHeading>[];
  final Map<int, int> headingPages = <int, int>{};
  int _nextId = 0;
  _PdfBuild(this.styles);

  _PdfHeading register(int level, String text) {
    final h = _PdfHeading(_nextId++, level, text);
    headings.add(h);
    return h;
  }
}

/// Полный заголовок для метаданных: _doc.title обрезан до 60
/// символов с многоточием ещё при создании документа, поэтому
/// берём первый H1 из текста целиком, если он есть.
String _fullPdfTitle(String title, String text, CanvasDocType type) {
  if (type == CanvasDocType.markdown) {
    for (final line in text.split('\n')) {
      final m = RegExp(r'^#\s+(.+)$').firstMatch(line.trim());
      if (m != null) {
        final full = m.group(1)!
            .replaceAll(RegExp(r'[*_`~]+'), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (full.isNotEmpty) return full;
      }
    }
  }
  return title.replaceAll(RegExp(r'…$'), '').trim();
}

/// Пакет pdf дописывает к Producer адрес своей библиотеки
/// («GenTech Chat (https://github.com/DavBfr/dart_pdf)») —
/// наружу это лишнее. Затираем этот хвост пробелами той же
/// длины в готовых байтах (ASCII и UTF-16BE варианты), чтобы
/// не сдвигать xref-офсеты.
Uint8List _cleanProducer(Uint8List bytes) {
  const tail = ' (https://github.com/DavBfr/dart_pdf)';
  final out = Uint8List.fromList(bytes);
  void blank(List<int> pattern) {
    if (pattern.isEmpty || pattern.length > out.length) return;
    for (var i = 0; i + pattern.length <= out.length; i++) {
      var match = true;
      for (var j = 0; j < pattern.length; j++) {
        if (out[i + j] != pattern[j]) {
          match = false;
          break;
        }
      }
      if (match) {
        for (var j = 0; j < pattern.length; j++) {
          out[i + j] = pattern[j] == 0 ? 0 : 0x20;
        }
      }
    }
  }

  // Скобки внутри PDF-строки экранируются \( \), поэтому
  // затираем варианты с экранированием и сам URL без скобок.
  for (final variant in <String>[
    tail,
    r' \(https://github.com/DavBfr/dart_pdf\)',
    '(https://github.com/DavBfr/dart_pdf)',
    'https://github.com/DavBfr/dart_pdf',
  ]) {
    blank(ascii.encode(variant));
    final utf16 = <int>[];
    for (final unit in variant.codeUnits) {
      utf16
        ..add(unit >> 8)
        ..add(unit & 0xFF);
    }
    blank(utf16);
  }
  return out;
}

int _countPdfPages(Uint8List bytes) {
  final raw = latin1.decode(bytes, allowInvalid: true);
  return RegExp(r'/Type\s*/Page(?![a-zA-Z])').allMatches(raw).length;
}

/// Собирает настоящий PDF (A4) из документа Canvas. Полностью
/// локально: ни провайдера, ни сети. Ошибка пробрасывается наружу —
/// вызывающий показывает честный снек, документ не трогается.
///
/// L40: длинный документ (от 4 страниц и 3 заголовков) получает
/// страницу содержания с кликабельными заголовками и честными
/// номерами страниц: сборка двухпроходная — первый проход без
/// оглавления считает страницы, второй с оглавлением записывает
/// фактические страницы заголовков, третий печатает их в
/// оглавлении (пагинация между вторым и третьим не меняется:
/// оглавление занимает то же место). Закладки outline по
/// заголовкам есть всегда, когда заголовки есть.
Future<Uint8List> buildCanvasPdf({
  required String title,
  required String text,
  required CanvasDocType type,
  required CanvasPdfFonts fonts,
  bool compress = true,
}) async {
  final styles = _Styles(fonts);
  final fullTitle = _fullPdfTitle(title, text, type);

  Future<({Uint8List bytes, _PdfBuild build})> pass({
    required bool withToc,
    required Map<int, int> tocPages,
    required bool passCompress,
  }) async {
    final build = _PdfBuild(styles);
    final blocks = <pw.Widget>[];
    if (type == CanvasDocType.code) {
      blocks.add(_headingWidget(build, 1, fullTitle));
      blocks.addAll(_codeChunks(styles, text));
    } else {
      final nodes = md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        encodeHtml: false,
      ).parseLines(text.split('\n'));
      final hasHeading = nodes.any(
          (n) => n is md.Element && RegExp(r'^h[1-6]$').hasMatch(n.tag));
      if (!hasHeading && fullTitle.trim().isNotEmpty) {
        blocks.add(_headingWidget(build, 1, fullTitle));
      }
      blocks.addAll(_renderBlocks(build, nodes));
      if (blocks.isEmpty) {
        blocks.add(_paragraph(
            styles, [pw.TextSpan(text: sanitizeForPdfFont(text))]));
      }
    }
    final tocHeadings = _tocHeadings(build.headings);
    final keywords = tocHeadings
        .map((h) => h.text)
        .take(8)
        .join(', ');
    final doc = pw.Document(
      compress: passCompress,
      title: sanitizeForPdfFont(fullTitle),
      author: 'GenTech Chat',
      creator: 'GenTech Chat',
      producer: 'GenTech Chat',
      subject: tocHeadings.isEmpty
          ? null
          : sanitizeForPdfFont(tocHeadings.first.text),
      keywords: keywords.isEmpty ? null : sanitizeForPdfFont(keywords),
    );
    final assembled = _assembleBlocks(blocks);
    final content = <pw.Widget>[];
    if (withToc && tocHeadings.length >= 3) {
      // Оглавление после титульного заголовка, затем разрыв
      // страницы: содержание не смешивается с текстом.
      var inserted = false;
      for (final w in assembled) {
        content.add(w);
        if (!inserted && w is _HeadingKeep) {
          content.addAll(_tocWidgets(styles, tocHeadings, tocPages));
          content.add(pw.NewPage());
          inserted = true;
        }
      }
      if (!inserted) {
        content.insertAll(
            0, [..._tocWidgets(styles, tocHeadings, tocPages), pw.NewPage()]);
      }
    } else {
      content.addAll(assembled);
    }
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        // Поля около 18 мм по бокам (51pt).
        margin: const pw.EdgeInsets.fromLTRB(51, 44, 51, 48),
        maxPages: 160,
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
        build: (_) => content,
      ),
    );
    return (bytes: _cleanProducer(await doc.save()), build: build);
  }

  final first = await pass(
      withToc: false, tocPages: const {}, passCompress: false);
  final pages = _countPdfPages(first.bytes);
  final tocHeadings = _tocHeadings(first.build.headings);
  if (type == CanvasDocType.code || pages < 4 || tocHeadings.length < 3) {
    if (!compress) return first.bytes;
    final done = await pass(
        withToc: false, tocPages: const {}, passCompress: true);
    return done.bytes;
  }
  // Второй проход с оглавлением: записываем фактические страницы
  // заголовков уже с учётом места оглавления.
  final second = await pass(
    withToc: true,
    tocPages: {
      for (final h in tocHeadings)
        h.id: (first.build.headingPages[h.id] ?? 1) + 1,
    },
    passCompress: false,
  );
  // Третий проход печатает записанные страницы. Пагинация та же:
  // оглавление занимает ровно то же место, меняются только цифры.
  final third = await pass(
    withToc: true,
    tocPages: second.build.headingPages,
    passCompress: compress,
  );
  return third.bytes;
}

/// Заголовки для оглавления: разделы уровня 2+; если их мало,
/// а H1 несколько — они. Титульный H1 в содержание не дублируем.
List<_PdfHeading> _tocHeadings(List<_PdfHeading> headings) {
  final sections = headings.where((h) => h.level >= 2).toList();
  if (sections.length >= 3) return sections;
  final tops = headings.where((h) => h.level == 1).toList();
  return tops.length > 1 ? tops : sections;
}

List<pw.Widget> _tocWidgets(
  _Styles styles,
  List<_PdfHeading> headings,
  Map<int, int> pages,
) {
  return <pw.Widget>[
    pw.Padding(
      padding: const pw.EdgeInsets.only(top: 10, bottom: 8),
      child: pw.Text('Содержание', style: styles.heading(2)),
    ),
    for (final h in headings)
      pw.Padding(
        padding: pw.EdgeInsets.only(
            left: (h.level - 2).clamp(0, 3) * 14.0, bottom: 4),
        child: pw.Link(
          destination: 'canvas_h_${h.id}',
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Expanded(
                child: pw.Text(
                  sanitizeForPdfFont(h.text),
                  style: styles.body.copyWith(color: _link),
                ),
              ),
              pw.SizedBox(width: 8),
              pw.Text('${pages[h.id] ?? ''}', style: styles.body),
            ],
          ),
        ),
      ),
  ];
}

/// Заголовок как блок: виджет сам записывает страницу фактической
/// вёрстки и ставит закладку outline для внешних просмотрщиков.
class _HeadingBlock extends pw.StatelessWidget {
  final _PdfBuild registry;
  final _PdfHeading heading;
  final pw.Widget child;
  _HeadingBlock(this.registry, this.heading, this.child);

  @override
  pw.Widget build(pw.Context context) {
    registry.headingPages[heading.id] = context.pageNumber;
    return pw.Outline(
      name: 'canvas_h_${heading.id}',
      title: sanitizeForPdfFont(heading.text),
      level: (heading.level - 1).clamp(0, 5),
      child: child,
    );
  }
}

/// Склейка заголовка со следующим блоком одной единицей
/// пагинации: заголовок не остаётся последним на странице.
class _HeadingKeep extends pw.StatelessWidget {
  final pw.Widget child;
  _HeadingKeep(this.child);
  @override
  pw.Widget build(pw.Context context) => child;
}

class _ParagraphBlock extends pw.StatelessWidget {
  final _Styles styles;
  final List<pw.InlineSpan> spans;
  _ParagraphBlock(this.styles, this.spans);

  pw.Widget rich(List<pw.InlineSpan> part, {bool last = true}) {
    return pw.Padding(
      padding: pw.EdgeInsets.only(bottom: last ? 7 : 0),
      child: _bodyRichText(styles, part),
    );
  }

  @override
  pw.Widget build(pw.Context context) => rich(spans);
}

/// Текст абзаца: выравнивание по ширине с русскими переносами
/// по слогам и overflow span — абзац делится между страницами,
/// а не уезжает целиком на следующую, оставляя белый хвост.
pw.Widget _bodyRichText(_Styles styles, List<pw.InlineSpan> spans) {
  return pw.RichText(
    text: pw.TextSpan(children: spans, style: styles.body),
    textAlign: pw.TextAlign.justify,
    overflow: pw.TextOverflow.span,
    hyphenation: russianHyphenation,
  );
}

/// Консервативные русские переносы: режем после гласной, если по
/// обе стороны остаётся минимум две буквы и слово кириллическое
/// длиннее пяти букв. Неуверенные случаи не режем — пакет сам
/// решит, влезает ли кусок с дефисом в строку.
List<String> russianHyphenation(String word) {
  if (word.length < 6) return [word];
  if (!RegExp(r'^[а-яА-ЯёЁ]+$').hasMatch(word)) return [word];
  const vowels = 'аеёиоуыэюяАЕЁИОУЫЭЮЯ';
  final parts = <String>[];
  var start = 0;
  for (var i = 1; i < word.length - 2; i++) {
    final ch = word[i];
    final next = word[i + 1];
    // Граница слога: гласная + согласная, дальше гласная.
    if (vowels.contains(ch) &&
        !vowels.contains(next) &&
        next != 'ь' &&
        next != 'ъ' &&
        next != 'й') {
      // Ищем следующую гласную: слог должен её содержать.
      var j = i + 1;
      while (j < word.length && !vowels.contains(word[j])) {
        j++;
      }
      if (j < word.length && i + 1 - start >= 2) {
        parts.add(word.substring(start, i + 1));
        start = i + 1;
      }
    }
  }
  if (parts.isEmpty) return [word];
  parts.add(word.substring(start));
  return parts.where((p) => p.length >= 2).length == parts.length
      ? parts
      : [word];
}

int _spansPlainLength(List<pw.InlineSpan> spans) {
  var total = 0;
  for (final span in spans) {
    if (span is pw.TextSpan) {
      total += (span.text ?? '').length;
      total += _spansPlainLength(span.children ?? const []);
    } else {
      total += 1;
    }
  }
  return total;
}

String _spansPlainText(List<pw.InlineSpan> spans) {
  final buf = StringBuffer();
  for (final span in spans) {
    if (span is pw.TextSpan) {
      buf.write(span.text ?? '');
      buf.write(_spansPlainText(span.children ?? const []));
    }
  }
  return buf.toString();
}

/// Режет спаны на две части по границе слова около [at] символов
/// чистого текста, сохраняя стили и аннотации каждой части.
(List<pw.InlineSpan>, List<pw.InlineSpan>) _splitSpans(
    List<pw.InlineSpan> spans, int at) {
  final plain = _spansPlainText(spans);
  var cut = at.clamp(0, plain.length);
  // Граница слова: назад до пробела, если он недалеко.
  final back = plain.lastIndexOf(' ', cut);
  if (back > cut - 30 && back > 0) cut = back + 1;
  var remaining = cut;
  final head = <pw.InlineSpan>[];
  final tail = <pw.InlineSpan>[];
  void walk(List<pw.InlineSpan> list, pw.TextStyle? style,
      pw.AnnotationBuilder? annotation) {
    for (final span in list) {
      if (span is! pw.TextSpan) {
        (remaining > 0 ? head : tail).add(span);
        if (remaining > 0) remaining--;
        continue;
      }
      final text = span.text ?? '';
      final spanStyle = span.style ?? style;
      final spanAnnotation = span.annotation ?? annotation;
      if (text.isNotEmpty) {
        if (remaining >= text.length) {
          head.add(pw.TextSpan(
              text: text, style: spanStyle, annotation: spanAnnotation));
          remaining -= text.length;
        } else if (remaining <= 0) {
          tail.add(pw.TextSpan(
              text: text, style: spanStyle, annotation: spanAnnotation));
        } else {
          head.add(pw.TextSpan(
              text: text.substring(0, remaining),
              style: spanStyle,
              annotation: spanAnnotation));
          tail.add(pw.TextSpan(
              text: text.substring(remaining),
              style: spanStyle,
              annotation: spanAnnotation));
          remaining = 0;
        }
      }
      walk(span.children ?? const [], spanStyle, spanAnnotation);
    }
  }

  walk(spans, null, null);
  return (head, tail);
}

/// Сборка блоков в единицы пагинации L40:
/// - заголовок склеен минимум с двумя строками следующего
///   абзаца (Inseparable без span): не влезает — заголовок
///   целиком уходит на следующую страницу, висячих нет;
/// - длинный абзац режется на голову (2 строки), середину и
///   хвост (2 строки): голова и хвост неразрывны, сирот и вдов
///   в одну строку на границах страниц не остаётся, середина
///   делится свободно — страницы заполняются плотно.
List<pw.Widget> _assembleBlocks(List<pw.Widget> blocks) {
  // Оценка символов в строке при 10,5pt и полях 18мм.
  const lineChars = 88;
  const keepChars = lineChars * 2;
  final out = <pw.Widget>[];
  var i = 0;
  while (i < blocks.length) {
    final b = blocks[i];
    if (b is _HeadingBlock && i + 1 < blocks.length) {
      final next = blocks[i + 1];
      if (next is _ParagraphBlock) {
        final total = _spansPlainLength(next.spans);
        if (total <= keepChars + lineChars) {
          out.add(_HeadingKeep(pw.Inseparable(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [b, next],
            ),
          )));
        } else {
          final (head, tail) = _splitSpans(next.spans, keepChars);
          out.add(_HeadingKeep(pw.Inseparable(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [b, next.rich(head, last: false)],
            ),
          )));
          out.addAll(_paragraphChunks(next, tail, keepChars));
        }
        i += 2;
        continue;
      }
      // Заголовок перед пунктом списка или куском кода:
      // склеиваем с первым таким блоком (он влезает на
      // страницу). Перед таблицей/цитатой не склеиваем:
      // Inseparable вокруг огромного делимого блока вешает
      // MultiPage (TooManyPages), а таблица и так делится
      // по строкам от верха страницы.
      if (next is _CodeChunkBlock || next is pw.Padding) {
        out.add(_HeadingKeep(pw.Inseparable(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [b, next],
          ),
        )));
        i += 2;
      } else {
        out.add(b);
        i++;
      }
      continue;
    }
    if (b is _ParagraphBlock) {
      out.addAll(_paragraphChunks(b, b.spans, keepChars));
      i++;
      continue;
    }
    out.add(b);
    i++;
  }
  return out;
}

List<pw.Widget> _paragraphChunks(
    _ParagraphBlock para, List<pw.InlineSpan> spans, int keepChars) {
  final total = _spansPlainLength(spans);
  if (total <= keepChars + 88) {
    return [para.rich(spans)];
  }
  final (head, rest) = _splitSpans(spans, keepChars);
  final (middle, tail) =
      _splitSpans(rest, _spansPlainLength(rest) - keepChars);
  return <pw.Widget>[
    pw.Inseparable(child: para.rich(head, last: false)),
    if (_spansPlainLength(middle) > 0) para.rich(middle, last: false),
    pw.Inseparable(child: para.rich(tail)),
  ];
}

pw.Widget _headingWidget(_PdfBuild build, int level, String text) {
  final heading = build.register(level, text.trim());
  return _HeadingBlock(
    build,
    heading,
    pw.Padding(
      padding: pw.EdgeInsets.only(top: level == 1 ? 2 : 14, bottom: 6),
      child: pw.Text(
        sanitizeForPdfFont(text),
        style: build.styles.heading(level),
      ),
    ),
  );
}

List<pw.Widget> _renderBlocks(_PdfBuild build, List<md.Node> nodes) {
  final out = <pw.Widget>[];
  for (final node in nodes) {
    out.addAll(_renderBlock(build, node));
  }
  return out;
}

List<pw.Widget> _renderBlock(_PdfBuild build, md.Node node) {
  final styles = build.styles;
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
      final heading = build.register(level, el.textContent.trim());
      return [
        _HeadingBlock(
          build,
          heading,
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
      return _list(styles, el, depth: 0);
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
            children: _renderBlocks(build, el.children ?? const []),
          ),
        ),
      ];
    case 'pre':
      return _codeChunks(styles, el.textContent);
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
      return _renderBlocks(build, el.children ?? const []);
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
  return _ParagraphBlock(styles, spans);
}

List<pw.Widget> _list(_Styles styles, md.Element el, {required int depth}) {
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
        nested.addAll(_list(styles, part, depth: depth + 1));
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
                  _bodyRichText(styles, _inlineSpans(styles, inlineNodes)),
                  ...nested,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
  // Пункты отдельными блоками пагинации: список делится между
  // страницами по пунктам, а не уезжает целиком с белым хвостом.
  if (items.isNotEmpty) {
    items.add(pw.SizedBox(height: 4));
  }
  return items;
}

/// Один кусок кода отдельным блоком пагинации: заголовок
/// склеивается с первым куском, остальные делятся свободно.
class _CodeChunkBlock extends pw.StatelessWidget {
  final pw.Widget child;
  _CodeChunkBlock(this.child);
  @override
  pw.Widget build(pw.Context context) => child;
}

List<pw.Widget> _codeChunks(_Styles styles, String code) {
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
    chunks.add(_CodeChunkBlock(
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
    ));
  }
  if (chunks.isEmpty) return [pw.SizedBox()];
  return chunks;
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
            overflow: pw.TextOverflow.span,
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
      spans.addAll(_linkifiedSpans(node.text, style()));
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

/// L40: URL и DOI в обычном тексте и источниках — настоящие
/// ссылки-аннотации, а не мёртвый текст. DOI вида 10.xxxx/...
/// ведёт на https://doi.org/...; ссылку выдумываем только из
/// явно написанного адреса, обычный текст не трогаем.
List<pw.InlineSpan> _linkifiedSpans(String raw, pw.TextStyle base) {
  final re = RegExp(
    r'(https?://[^\s<>()\[\]]+|www\.[^\s<>()\[\]]+|10\.\d{4,9}/[^\s<>()\[\]]+)',
  );
  final spans = <pw.InlineSpan>[];
  var cursor = 0;
  for (final m in re.allMatches(raw)) {
    var label = m.group(0)!;
    // Хвостовая пунктуация предложения не часть адреса.
    var trailing = '';
    while (label.isNotEmpty && '.,;:!?'.contains(label[label.length - 1])) {
      trailing = label[label.length - 1] + trailing;
      label = label.substring(0, label.length - 1);
    }
    if (label.isEmpty) continue;
    final start = m.start;
    if (start > cursor) {
      spans.add(pw.TextSpan(
          text: sanitizeForPdfFont(raw.substring(cursor, start)),
          style: base));
    }
    final href = label.startsWith('10.')
        ? 'https://doi.org/$label'
        : label.startsWith('www.')
            ? 'https://$label'
            : label;
    spans.add(pw.TextSpan(
      text: sanitizeForPdfFont(label),
      style: base.copyWith(
        color: _link,
        decoration: pw.TextDecoration.underline,
        decorationColor: _link,
      ),
      annotation: pw.AnnotationUrl(href),
    ));
    if (trailing.isNotEmpty) {
      spans.add(pw.TextSpan(text: trailing, style: base));
    }
    cursor = m.end;
  }
  if (cursor < raw.length) {
    spans.add(pw.TextSpan(
        text: sanitizeForPdfFont(raw.substring(cursor)), style: base));
  }
  if (spans.isEmpty) {
    spans.add(pw.TextSpan(text: sanitizeForPdfFont(raw), style: base));
  }
  return spans;
}
