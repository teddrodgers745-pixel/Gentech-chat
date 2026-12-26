// Copyright (c) 2026 Minkail. All rights reserved.

/// L47: правка HTML обычным текстом по блокам (замечание Tedd:
/// в режиме «Правка» HTML был представлен исходным кодом).
///
/// Документ не пересобирается парсером: находятся текстовые блоки
/// (заголовки, абзацы, пункты списков, ячейки таблиц, цитаты),
/// каждый правится как обычный текст, а при записи заменяется
/// только внутреннее содержимое изменённого блока по его спанам.
/// Всё остальное — стили, структура, атрибуты, скрипты, дизайн —
/// сохраняется байт-в-байт. Внутри изменённого блока inline-
/// разметка (жирный, ссылки) упрощается до текста: это честная
/// цена текстовой правки, исходник рядом кнопкой «Исходник».
class HtmlTextBlock {
  /// Тег блока в нижнем регистре: h1..h6, p, li, td, th,
  /// blockquote, figcaption, dt, dd, caption, summary.
  final String tag;

  /// Спаны внутреннего содержимого в исходном HTML.
  final int innerStart;
  final int innerEnd;

  /// Текст блока без тегов, с раскрытыми сущностями.
  final String text;

  /// Была ли внутри блока inline-разметка (ссылки, жирный и т.п.).
  final bool hasInlineMarkup;

  const HtmlTextBlock({
    required this.tag,
    required this.innerStart,
    required this.innerEnd,
    required this.text,
    required this.hasInlineMarkup,
  });

  String get label => switch (tag) {
        'h1' => 'Заголовок',
        'h2' || 'h3' || 'h4' || 'h5' || 'h6' => 'Подзаголовок',
        'p' => 'Абзац',
        'li' => 'Пункт списка',
        'td' => 'Ячейка таблицы',
        'th' => 'Заголовок таблицы',
        'blockquote' => 'Цитата',
        'figcaption' => 'Подпись',
        'dt' => 'Термин',
        'dd' => 'Определение',
        'caption' => 'Название таблицы',
        'summary' => 'Сводка',
        _ => 'Текст',
      };
}

const Set<String> _blockTags = <String>{
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
  'p', 'li', 'td', 'th', 'blockquote',
  'figcaption', 'dt', 'dd', 'caption', 'summary',
};

/// Блочные теги, вложенность которых делает внешний блок
/// не текстовым (правим внутренние, а не контейнер целиком).
const Set<String> _containerTags = <String>{
  'div', 'section', 'article', 'main', 'header', 'footer', 'nav',
  'aside', 'table', 'thead', 'tbody', 'tfoot', 'tr', 'ul', 'ol',
  'dl', 'figure', 'form', 'fieldset', 'details', 'address',
};

final RegExp _tagRe = RegExp(
  r'<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\?[\s\S]*?\?>|'
  r'</?([a-zA-Z][a-zA-Z0-9-]*)((?:"[^"]*"|' r"'[^']*'" r'|[^>"' r"'])*)>",
);

/// Текстовые блоки HTML в порядке документа. Блок берётся, только
/// если внутри нет вложенных блочных тегов и текст непустой:
/// контейнеры и пустые распорки не показываем, чтобы правка не
/// ломала вёрстку. Содержимое script/style пропускается целиком.
List<HtmlTextBlock> extractHtmlTextBlocks(String html) {
  final blocks = <HtmlTextBlock>[];
  // Стек открытых блочных тегов: (тег, конец открывающего тега).
  final stack = <(String, int)>[];
  var skipDepth = 0; // внутри script/style/textarea/pre/code
  for (final m in _tagRe.allMatches(html)) {
    final raw = m.group(0)!;
    if (raw.startsWith('<!--') ||
        raw.startsWith('<![CDATA[') ||
        raw.startsWith('<?')) {
      continue;
    }
    final name = m.group(1)!.toLowerCase();
    final closing = raw.startsWith('</');
    final selfClosing = raw.endsWith('/>');
    if (name == 'script' ||
        name == 'style' ||
        name == 'textarea' ||
        name == 'pre' ||
        name == 'code' ||
        name == 'svg' ||
        name == 'math') {
      if (!closing && !selfClosing) skipDepth++;
      if (closing && skipDepth > 0) skipDepth--;
      continue;
    }
    if (skipDepth > 0) continue;
    if (!closing) {
      if (_blockTags.contains(name) && !selfClosing) {
        stack.add((name, m.end));
      } else if (_containerTags.contains(name)) {
        // Контейнер внутри открытого текстового блока делает его
        // не текстовым: снимаем такие блоки со стека.
        stack.removeWhere((_) => true);
      }
    } else if (_blockTags.contains(name)) {
      // Закрытие: ищем ближайший открытый тот же тег.
      final idx = stack.lastIndexWhere((e) => e.$1 == name);
      if (idx < 0) continue;
      final (tag, innerStart) = stack[idx];
      // Всё, что открыто внутри и не закрыто, — вложенные блоки:
      // внешний тогда не берём, внутренние уже могли попасть.
      final hasNestedBlock = idx != stack.length - 1;
      stack.removeRange(idx, stack.length);
      if (hasNestedBlock) continue;
      final inner = html.substring(innerStart, m.start);
      if (_containsBlockTag(inner)) continue;
      final text = htmlBlockPlainText(inner);
      if (text.trim().isEmpty) continue;
      blocks.add(HtmlTextBlock(
        tag: tag,
        innerStart: innerStart,
        innerEnd: m.start,
        text: text,
        hasInlineMarkup: inner.contains('<'),
      ));
    }
  }
  blocks.sort((a, b) => a.innerStart.compareTo(b.innerStart));
  return blocks;
}

bool _containsBlockTag(String inner) {
  for (final m in _tagRe.allMatches(inner)) {
    final name = m.group(1)?.toLowerCase();
    if (name == null) continue;
    if (_blockTags.contains(name) || _containerTags.contains(name)) {
      return true;
    }
    if (name == 'br') continue;
  }
  return false;
}

/// Текст блока без тегов: <br> — перевод строки, сущности
/// раскрыты, пробельные хвосты по краям срезаны.
String htmlBlockPlainText(String inner) {
  var s = inner.replaceAll(
      RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  s = s.replaceAll(_tagRe, '');
  s = _decodeEntities(s);
  // Схлопнуть пробелы внутри строк, как это делает браузер,
  // но сохранить переводы строк от <br>.
  final lines = s
      .split('\n')
      .map((l) => l.replaceAll(RegExp(r'[ \t\r\f]+'), ' ').trim())
      .toList();
  while (lines.isNotEmpty && lines.first.isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

String _decodeEntities(String s) {
  var out = s
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'");
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    if (code == null || code <= 0 || code > 0x10FFFF) return m.group(0)!;
    return String.fromCharCode(code);
  });
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    if (code == null || code <= 0 || code > 0x10FFFF) return m.group(0)!;
    return String.fromCharCode(code);
  });
  // &amp; последним, чтобы не раскрыть дважды.
  return out.replaceAll('&amp;', '&');
}

String _escapeHtmlText(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('\n', '<br>');

/// Применить правки блоков к исходному HTML. [edits] — индекс
/// блока в [blocks] → новый текст. Неизменённые блоки и всё вне
/// блоков сохраняются байт-в-байт; замены идут от конца документа,
/// чтобы спаны не сдвигались.
String applyHtmlBlockEdits(
  String html,
  List<HtmlTextBlock> blocks,
  Map<int, String> edits,
) {
  if (edits.isEmpty) return html;
  final indices = edits.keys
      .where((i) => i >= 0 && i < blocks.length)
      .toList()
    ..sort((a, b) => blocks[b].innerStart.compareTo(blocks[a].innerStart));
  var out = html;
  for (final i in indices) {
    final block = blocks[i];
    final newText = edits[i]!;
    if (newText == block.text) continue;
    out = out.replaceRange(
      block.innerStart,
      block.innerEnd,
      _escapeHtmlText(newText),
    );
  }
  return out;
}
