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

import 'canvas_document.dart' show stripModelFilePreamble;

String _escapeHtml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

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
String prepareHtmlForPdfPrint(String html) {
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
      'tr { break-inside: avoid; }'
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
  final headClose =
      RegExp(r'</head\s*>', caseSensitive: false).firstMatch(html);
  if (headClose != null) {
    return html.replaceRange(headClose.start, headClose.start, style);
  }
  final bodyOpen =
      RegExp(r'<body[^>]*>', caseSensitive: false).firstMatch(html);
  if (bodyOpen != null) {
    return html.replaceRange(bodyOpen.end, bodyOpen.end, style);
  }
  return '$style$html';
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
p { margin: 0 0 8pt 0; orphans: 2; widows: 2; }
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
  table-layout: auto; }
table.wide-table { font-size: 8.5pt; line-height: 1.35; }
thead { display: table-header-group; }
th, td { border: 0.5pt solid #b8afa3; padding: 4pt 6pt;
  vertical-align: top; text-align: left;
  overflow-wrap: break-word; }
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
  final clean = stripModelFilePreamble(text);
  final body = _markWideTables(md.markdownToHtml(
    clean,
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: true,
  ));
  return '<!doctype html><html lang="ru"><head><meta charset="utf-8">'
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
