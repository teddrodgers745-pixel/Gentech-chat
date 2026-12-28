// Copyright (c) 2026 Minkail. All rights reserved.

// L44-print-engine: HTML и markdown → PDF одним печатным
// движком Chromium (PrintDocumentAdapter в локальном плагине
// gentech_downloads). Постраничный захват WebView в PdfDocument
// выброшен: живой тест Tedd дал 38 страниц узкой полоской в
// одну-две буквы. Адаптер сам знает ширину A4, сам раскладывает
// текст и таблицы и сам режет страницы; ссылки и текстовый слой
// даёт Chromium, а не картинка страницы.
//
// Здесь только чистая подготовка разметки: нормализация полей
// HTML-документа и печатный шаблон markdown первого варианта
// вида (левый край, без переносов по слогам, без видимого
// оглавления посреди документа).

import 'package:markdown/markdown.dart' as md;

import 'canvas_document.dart' show stripFilePrepNote, stripModelFilePreamble;
import 'document_types.dart' show normalizeDocumentMarkdown;

String _escapeHtml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');


/// L44 (ревью Астры): HTML модели — недоверенный. Перед печатью
/// вырезаются script/iframe/object/embed/form/base/link,
/// обработчики событий on*, внешние импорты/картинки/шрифты и
/// опасные протоколы ссылок; разрешённые inline-стили и обычные
/// https-ссылки сохраняются. Нативно JS и сеть тоже выключены —
/// это второй рубеж, а не единственный.
String _decodeAttrEntities(String v) {
  var out = v.replaceAllMapped(RegExp(r'&#(\d+);?'), (m) {
    final c = int.tryParse(m.group(1)!);
    return (c == null || c <= 0 || c > 0x10FFFF)
        ? ''
        : String.fromCharCode(c);
  });
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);?'), (m) {
    final c = int.tryParse(m.group(1)!, radix: 16);
    return (c == null || c <= 0 || c > 0x10FFFF)
        ? ''
        : String.fromCharCode(c);
  });
  return out
      .replaceAll('&colon;', ':')
      .replaceAll('&Tab;', '\t')
      .replaceAll('&NewLine;', '\n')
      .replaceAll('&amp;', '&');
}

/// Схема ссылки после декодирования сущностей и удаления
/// управляющих символов/пробелов, как это делает браузер:
/// `java&#115;cript:` и ` java\tscript:` не проходят.
bool _isDangerousUrl(String raw) {
  final decoded = _decodeAttrEntities(raw);
  final compact = decoded.replaceAll(RegExp(r'[\x00-\x20\x7f]'), '');
  final low = compact.toLowerCase();
  return low.startsWith('javascript:') ||
      low.startsWith('vbscript:') ||
      low.startsWith('data:text/html') ||
      low.startsWith('data:application/xhtml') ||
      low.startsWith('file:') ||
      low.startsWith('content:') ||
      low.startsWith('blob:');
}

bool _isExternalResource(String raw) {
  final low = _decodeAttrEntities(raw).trim().toLowerCase();
  return low.startsWith('http://') ||
      low.startsWith('https://') ||
      low.startsWith('//');
}

String sanitizeHtmlForPdfPrint(String html) {
  var out = html;
  out = out.replaceAll(
      RegExp(
          r'<(script|iframe|object|embed|form|base|link|frame|frameset|'
          r'applet|portal)\b[^>]*>(.*?</\1\s*>)?',
          caseSensitive: false, dotAll: true),
      '');
  out = out.replaceAll(
      RegExp(r'<meta\b[^>]*http-equiv\s*=\s*["\x27]?refresh[^>]*>',
          caseSensitive: false),
      '');
  // CSP документа не должна спорить с нашей: чужая политика
  // вырезается, изолирующая вставляется вызывающим кодом
  // (isolateHtmlDocument / печатная подготовка).
  out = out.replaceAll(
      RegExp(
          r'<meta\b[^>]*http-equiv\s*=\s*["\x27]?'
          r'content-security-policy[^>]*>',
          caseSensitive: false),
      '');
  // Обработчики событий: пробел или слеш перед on*, значения в
  // кавычках и без.
  out = out.replaceAll(
      RegExp(r'[\s/]on\w+\s*=\s*("[^"]*"|\x27[^\x27]*\x27|[^\s>]+)',
          caseSensitive: false),
      ' ');
  // Ссылки/ресурсы: href/src/action/formaction/poster/srcset,
  // значения в кавычках и без, сущности декодируются перед
  // проверкой схемы.
  out = out.replaceAllMapped(
      RegExp(
          r'\b(href|xlink:href|src|action|formaction|poster|background|'
          r'dynsrc|lowsrc)\s*=\s*'
          r'("([^"]*)"|\x27([^\x27]*)\x27|([^\s>]+))',
          caseSensitive: false), (m) {
    final attr = m.group(1)!.toLowerCase();
    final value = m.group(3) ?? m.group(4) ?? m.group(5) ?? '';
    final resource = attr != 'href' && attr != 'xlink:href';
    if (_isDangerousUrl(value) ||
        (resource && _isExternalResource(value))) {
      return '$attr="#"';
    }
    return m.group(0)!;
  });
  out = out.replaceAllMapped(
      RegExp(r'\bsrcset\s*=\s*("([^"]*)"|\x27([^\x27]*)\x27|[^\s>]+)',
          caseSensitive: false), (m) {
    final value = m.group(2) ?? m.group(3) ?? '';
    final bad = value
        .split(',')
        .any((part) =>
            _isDangerousUrl(part.trim()) ||
            _isExternalResource(part.trim()));
    return bad ? 'srcset=""' : m.group(0)!;
  });
  // Внешние импорты и url() в стилях: остаются только встроенные
  // data:-картинки/шрифты и фрагменты (#id для SVG-градиентов).
  // http/https/file/content и относительные пути режутся здесь же,
  // а не только CSP: экспортированный файл открывается и вне
  // приложения.
  out = out.replaceAll(
      RegExp(r'@import[^;]+;', caseSensitive: false), '');
  out = out.replaceAllMapped(
      RegExp(r'url\(\s*(["\x27]?)(.*?)\1\s*\)',
          caseSensitive: false, dotAll: true), (m) {
    final value = _decodeAttrEntities(m.group(2) ?? '').trim();
    final low = value.toLowerCase();
    final allowed = low.startsWith('#') ||
        low.startsWith('data:image/') ||
        low.startsWith('data:font/') ||
        low.startsWith('data:application/font') ||
        low.startsWith('data:application/x-font');
    return allowed ? m.group(0)! : 'none';
  });
  return out;
}

/// L49-B4: та же санитизация для превью и экспорта HTML, что и для
/// печатного пути: код документа не выполняется, внешние загрузки
/// и file/content вырезаны.
String sanitizeHtmlDocument(String html) =>
    sanitizeHtmlForPdfPrint(html);

/// CSP изолированного HTML (превью Canvas/просмотрщика/файла и
/// экспорт): скриптов нет вовсе, сеть и фреймы закрыты, картинки/
/// медиа/шрифты — только встроенные data:/blob:. Доверенный
/// слушатель нажатий редактора вставляется приложением через
/// evaluateJavascript и политикой документа не является.
const String htmlDocumentCsp = "default-src 'none'; "
    "script-src 'none'; "
    "style-src 'unsafe-inline'; "
    'img-src data: blob:; '
    'media-src data: blob:; '
    'font-src data:; '
    "connect-src 'none'; "
    "frame-src 'none'; "
    "form-action 'none'; "
    "base-uri 'none'";

/// Санитизированный HTML с изолирующей CSP в начале head — для
/// превью в WebView и для экспортируемого .html файла одинаково.
/// Исходный документ в Canvas при этом не меняется.
String isolateHtmlDocument(String html) {
  final clean = sanitizeHtmlDocument(html);
  const meta = '<meta http-equiv="Content-Security-Policy" '
      'content="$htmlDocumentCsp">';
  final headRe = RegExp(r'<head[^>]*>', caseSensitive: false);
  if (headRe.hasMatch(clean)) {
    return clean.replaceFirstMapped(headRe, (m) => '${m.group(0)}$meta');
  }
  final htmlRe = RegExp(r'<html[^>]*>', caseSensitive: false);
  if (htmlRe.hasMatch(clean)) {
    return clean.replaceFirstMapped(
        htmlRe, (m) => '${m.group(0)}<head>$meta</head>');
  }
  return '<head>$meta</head>$clean';
}

/// Печатная нормализация HTML перед адаптером Chromium.
///
/// Контрольный документ Tedd несёт двойные поля: @page margin
/// 18мм плюс .document padding 20мм и width 210мм. Поля листа
/// задаёт только @page (адаптер получает NO_MARGINS, чтобы не
/// задваивать), обёртка документа во всю ширину печатной
/// области без тени и своих отступов, цвета фона печатаются как
/// задумано. CSP режет внешние загрузки и скрипты в самой
/// копии печати; нативно JS и сеть тоже выключены. Сам
/// HTML-файл пользователя не меняется.
String prepareHtmlForPdfPrint(String rawHtml) {
  // L59-1: служебное примечание о подготовке файла не печатается
  // и из старого HTML-документа, как преамбула из markdown.
  final html = sanitizeHtmlForPdfPrint(stripFilePrepNote(rawHtml));
  const style = '<style id="gentech-print-normalize">'
      '@page { size: A4; margin: 12mm; }'
      'html, body { width: auto !important; max-width: none !important;'
      ' margin: 0 !important; padding: 0 !important;'
      ' box-sizing: border-box !important;'
      ' background: #ffffff !important; }'
      '.document, .page, .sheet { width: auto !important;'
      ' max-width: none !important; margin: 0 !important;'
      ' padding: 0 !important; box-shadow: none !important; }'
      '.cover { min-height: auto !important; }'
      'img, svg, table, pre { max-width: 100% !important; }'
      'table { border-collapse: collapse; }'
      'thead { display: table-header-group; }'
      'table { break-inside: auto; }'
      'tr { break-inside: avoid; }'
      'h1, h2, h3, h4 { break-after: avoid; }'
      'a { overflow-wrap: anywhere; }'
      '* { -webkit-print-color-adjust: exact !important;'
      ' print-color-adjust: exact !important; }'
      '</style>'
      '<meta http-equiv="Content-Security-Policy" content="'
      "default-src 'none'; style-src 'unsafe-inline'; "
      "img-src data: blob:; media-src data: blob:; font-src data:; "
      "script-src 'none'; connect-src 'none'; frame-src 'none'; "
      "form-action 'none'; base-uri 'none'"
      '">';
  // L47-аудит: CSP — рано в head, нормализующий стиль — последним
  // в body, чтобы авторский CSS не перекрывал поля листа и
  // ширину. Комментарии не должны уводить вставку: ищем вне их.
  final withoutComments =
      html.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
  final cspStart = style.indexOf('<meta');
  final cssPart = style.substring(0, cspStart);
  final cspPart = style.substring(cspStart);
  var out = html;
  if (RegExp(r'</head\s*>', caseSensitive: false)
      .hasMatch(withoutComments)) {
    out = out.replaceFirstMapped(
        RegExp(r'</head\s*>', caseSensitive: false),
        (m) => '$cspPart${m.group(0)}');
  } else if (RegExp(r'<body[^>]*>', caseSensitive: false)
      .hasMatch(withoutComments)) {
    out = out.replaceFirstMapped(
        RegExp(r'<body[^>]*>', caseSensitive: false),
        (m) => '${m.group(0)}$cspPart');
  } else {
    out = '$cspPart$out';
  }
  final bodyClose =
      RegExp(r'</body\s*>', caseSensitive: false).allMatches(out).lastOrNull;
  if (bodyClose != null) {
    return out.replaceRange(bodyClose.start, bodyClose.start, cssPart);
  }
  return '$out$cssPart';
}

/// Широким таблицам (4+ колонки) — класс с уменьшенным шрифтом
/// только в них: аналитический обзор Tedd из 4 колонок с
/// длинными ячейками читается, а обычный текст не мельчит.
String _markWideTables(String bodyHtml) {
  return bodyHtml.replaceAllMapped(
    RegExp(r'<table>(.*?)</table>', dotAll: true),
    (m) {
      final inner = m.group(1)!;
      final head = RegExp(r'<thead>(.*?)</thead>', dotAll: true)
          .firstMatch(inner)
          ?.group(1);
      final cols = head == null
          ? 0
          : RegExp(r'<th[\s>]').allMatches(head).length;
      if (cols >= 4) return '<table class="wide-table">$inner</table>';
      return m.group(0)!;
    },
  );
}


/// Длинные автолинкованные URL видимым текстом — домен с
/// многоточием, адрес в href сохраняется целиком: таблица не
/// распирается сырой ссылкой, ссылка остаётся кликабельной.
String _shortenLongLinkText(String bodyHtml) {
  return bodyHtml.replaceAllMapped(
    RegExp(r'<a href="(https?://[^"]+)">([^<]+)</a>'),
    (m) {
      final href = m.group(1)!;
      final text = m.group(2)!;
      if (text != href || href.length <= 48) return m.group(0)!;
      final host = Uri.tryParse(href)?.host ?? href;
      return '<a href="$href">$host/…</a>';
    },
  );
}

const String _printCss = '''
@page { size: A4; margin: 16mm 14mm 18mm 14mm;
  @bottom-center { content: counter(page) " / " counter(pages);
    font-family: sans-serif; font-size: 9pt; color: #6b655d; } }
html, body { margin: 0; padding: 0; background: #ffffff; }
body { font-family: "Noto Serif", Georgia, "Times New Roman", serif;
  font-size: 11pt; line-height: 1.5; color: #1f1d1a;
  text-align: left; hyphens: none; overflow-wrap: break-word; }
h1 { font-size: 20pt; line-height: 1.25; margin: 0 0 14pt 0;
  break-after: avoid; }
h2 { font-size: 15pt; line-height: 1.3; margin: 18pt 0 8pt 0;
  break-after: avoid; }
h3 { font-size: 12.5pt; margin: 14pt 0 6pt 0; break-after: avoid; }
h4, h5, h6 { font-size: 11pt; margin: 12pt 0 5pt 0;
  break-after: avoid; }
p { margin: 0 0 8pt 0; orphans: 3; widows: 3; }
a { color: #1a56a8; text-decoration: none; overflow-wrap: anywhere; }
ul, ol { margin: 0 0 8pt 0; padding-left: 18pt; }
li { margin-bottom: 3pt; }
blockquote { margin: 10pt 0; padding: 2pt 0 2pt 12pt;
  border-left: 2.5pt solid #9a4e24; color: #3d3831; }
code { font-family: "Noto Sans Mono", monospace; font-size: 9pt;
  background: #f2ede4; padding: 0 2pt; }
pre { background: #f2ede4; padding: 8pt 10pt; margin: 0 0 10pt 0;
  white-space: pre-wrap; overflow-wrap: anywhere;
  break-inside: avoid; }
pre code { background: transparent; padding: 0; font-size: 8.5pt; }
table { border-collapse: collapse; width: 100%;
  margin: 0 0 12pt 0; font-size: 9.5pt; line-height: 1.4;
  table-layout: auto; break-inside: auto; }
table.wide-table { font-size: 9pt; line-height: 1.35;
  table-layout: fixed; }
thead { display: table-header-group; }
th, td { border: 0.5pt solid #b8afa3; padding: 4pt 6pt;
  vertical-align: top; text-align: left;
  overflow-wrap: break-word; word-break: normal; }
th { background: #e8ded2; font-weight: bold; }
tr { break-inside: avoid; }
hr { border: none; border-top: 0.7pt solid #b8afa3;
  margin: 14pt 0; }
img { max-width: 100%; }
.footnotes { font-size: 9.5pt; color: #3d3831; }
* { -webkit-print-color-adjust: exact;
  print-color-adjust: exact; }
''';

/// Markdown → печатный HTML первого варианта вида. Служебные
/// преамбулы модели срезаются и в печатной копии: документ,
/// созданный до расширения срезки, в PDF тоже чистый.
/// Исходный markdown не меняется.
String markdownToPrintHtml({
  required String title,
  required String text,
}) {
  final clean = normalizeDocumentMarkdown(stripModelFilePreamble(text));
  // L47-аудит: markdown — тоже недоверенный вход. Ссылки
  // javascript:/file: и внешние картинки из него не должны
  // попадать в экспортируемый PDF; CSP второй рубеж.
  final body = sanitizeHtmlForPdfPrint(
      _shortenLongLinkText(_markWideTables(md.markdownToHtml(
    clean,
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: true,
  ))));
  return '<!doctype html><html lang="ru"><head><meta charset="utf-8">'
      '<meta http-equiv="Content-Security-Policy" content="'
      "default-src 'none'; style-src 'unsafe-inline'; "
      "img-src data: blob:; font-src data:; script-src 'none'; "
      "connect-src 'none'; frame-src 'none'; base-uri 'none'"
      '">'
      '<title>${_escapeHtml(title)}</title>'
      '<style>$_printCss</style></head><body>$body</body></html>';
}

/// Код → печатный HTML: моноширинный блок с переносом длинных
/// строк, тот же движок и поля, что у markdown.
String codeToPrintHtml({
  required String title,
  required String text,
}) {
  return '<!doctype html><html lang="ru"><head><meta charset="utf-8">'
      '<title>${_escapeHtml(title)}</title>'
      '<style>$_printCss</style></head><body>'
      '<pre><code>${_escapeHtml(text)}</code></pre>'
      '</body></html>';
}


/// L60: презентация слайдами текстом → печатный HTML, слайд на
/// страницу. Слайды режутся по заголовкам ## (титульный # перед
/// первым слайдом — свой слайд), заметки докладчика печатаются
/// мелко под тезисами, а не теряются. Шаблонов типов слайдов нет:
/// один спокойный вид, заголовок + тезисы списком.
String presentationToPrintHtml({
  required String title,
  required String text,
}) {
  final clean = normalizeDocumentMarkdown(stripModelFilePreamble(text));
  final lines = clean.split('\n');
  final slides = <String>[];
  var current = <String>[];
  void flush() {
    final slide = current.join('\n').trim();
    if (slide.isNotEmpty) slides.add(slide);
    current = <String>[];
  }

  for (final line in lines) {
    if (RegExp(r'^##\s+\S').hasMatch(line.trim()) &&
        current.any((l) => l.trim().isNotEmpty)) {
      flush();
    }
    current.add(line);
  }
  flush();
  if (slides.isEmpty) slides.add(clean);
  final body = slides.map((slide) {
    final html = sanitizeHtmlForPdfPrint(
        _shortenLongLinkText(_markWideTables(md.markdownToHtml(
      slide,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: true,
    ))));
    final withNotes = html.replaceAllMapped(
      RegExp(r'<p>Заметка:\s*(.*?)</p>', dotAll: true),
      (m) => '<p class="slide-note">Заметка: ${m.group(1)}</p>',
    );
    return '<section class="slide">$withNotes</section>';
  }).join('\n');
  const slideCss = '.slide { break-after: page; break-inside: avoid;'
      ' padding-top: 18mm; }'
      '.slide:last-child { break-after: auto; }'
      '.slide h1 { font-size: 28pt; }'
      '.slide h2 { font-size: 22pt; margin-top: 0; }'
      '.slide li { font-size: 14pt; line-height: 1.45;'
      ' margin-bottom: 8pt; }'
      '.slide p { font-size: 13pt; }'
      '.slide-note { font-size: 10pt !important; color: #6b655d;'
      ' border-top: 0.5pt solid #b8afa3; padding-top: 6pt; }';
  return '<!doctype html><html lang="ru"><head><meta charset="utf-8">'
      '<meta http-equiv="Content-Security-Policy" content="'
      "default-src 'none'; style-src 'unsafe-inline'; "
      "img-src data: blob:; font-src data:; script-src 'none'; "
      "connect-src 'none'; frame-src 'none'; base-uri 'none'"
      '">'
      '<title>${_escapeHtml(title)}</title>'
      '<style>$_printCss$slideCss</style></head><body>$body</body></html>';
}
