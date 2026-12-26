// Copyright (c) 2026 Minkail. All rights reserved.

// L42: HTML → PDF одним кликом. Решение Tedd (2026-12-26): если
// модель написала HTML вместо markdown, это не страшно и жёстко
// вырезать HTML не надо — документ остаётся как есть, а PDF из него
// печатает Android WebView локально, с сохранением дизайна
// (обложка, таблицы, SVG, цвета). Здесь только чистая подготовка
// разметки к печати; сама печать — плагин gentech_downloads.

/// Печатная нормализация HTML перед WebView print.
///
/// Контрольный документ Tedd несёт двойные поля: @page margin 18мм
/// плюс .document padding 20мм и width 210мм — при печати это даёт
/// узкую колонку посреди листа. Нормализуем только печатный слой
/// инъекцией стиля в конец head (без @media print: копия
/// живёт только ради PDF-рендера, экранный WebView должен
/// видеть нормализацию): поля страницы 12мм, обёртка
/// документа во всю ширину печатной области без своей тени и
/// отступов, цвета фона печатаются как задумано. Сам HTML-файл
/// пользователя не меняется: нормализация живёт только в копии,
/// уходящей в печать.
String prepareHtmlForPdfPrint(String html) {
  const style = '<style id="gentech-print-normalize">'
      '@page { size: A4; margin: 12mm; }'
      'html, body { width: auto !important; max-width: none !important;'
      ' margin: 0 !important; padding: 12mm !important;'
      ' box-sizing: border-box !important;'
      ' background: #ffffff !important; }'
      '.document, .page, .sheet { width: auto !important;'
      ' max-width: none !important; margin: 0 !important;'
      ' padding: 0 !important; box-shadow: none !important; }'
      '.cover { min-height: auto !important; }'
      '* { -webkit-print-color-adjust: exact !important;'
      ' print-color-adjust: exact !important; }'
      '</style>';
  final headClose = RegExp(r'</head\s*>', caseSensitive: false)
      .firstMatch(html);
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
