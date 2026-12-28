// Copyright (c) 2026 Minkail. All rights reserved.

/// Canvas v1: документ, открытый из ответа модели отдельным экраном
/// (в духе Gemini Canvas / Claude Artifacts, адаптация под телефон).
///
/// Этот файл — чистая логика без Flutter: определение типа документа
/// по тексту ответа, заголовок, имя файла экспорта, замена фрагмента
/// по офсетам с проверкой совпадения. Всё покрывается юнит-тестами
/// без виджетов и без живой модели.

import 'document_types.dart';

enum CanvasDocType { markdown, code, html }

/// Пороги входа в Canvas: короткие ответы не тащим в документ.
/// Длинный текст — от [kCanvasMinChars] символов; отдельный кодовый
/// блок — от [kCanvasMinCodeChars] символов или [kCanvasMinCodeLines]
/// строк; HTML — всегда, если это правда HTML-документ.
const int kCanvasMinChars = 600;
const int kCanvasMinCodeChars = 200;
const int kCanvasMinCodeLines = 8;

/// Предел размера документа в Canvas. Ответы длиннее обрезаются при
/// открытии с честной пометкой [CanvasDocument.truncated]; правки,
/// уводящие документ за предел, хранилище отклоняет.
const int kCanvasMaxChars = 200000;

/// Что именно откроется в Canvas из текста ответа модели.
class CanvasCandidate {
  final CanvasDocType type;

  /// Язык кода ('dart', 'python', 'html', ...); '' для markdown.
  final String language;

  /// Текст документа: для кодового/файлового блока — сам код без
  /// ограждения ```, для длинного ответа — весь ответ как markdown.
  final String text;

  final String title;

  /// L60: тип содержимого при создании ('document', 'html',
  /// 'presentation', 'table', 'code'; '' — обычный ответ без
  /// выбранного типа). Тип задаёт структуру и честные форматы
  /// сохранения, формат потом меняется в Canvas/просмотрщике.
  final String contentType;

  const CanvasCandidate({
    required this.type,
    required this.language,
    required this.text,
    required this.title,
    this.contentType = '',
  });
}

final RegExp _fenceOpenRe = RegExp(r'^```[ \t]*([A-Za-z0-9_+#.-]*)[ \t]*(.*)$');
final RegExp _fenceCloseRe = RegExp(r'^```[ \t]*$');
final RegExp _nameRe = RegExp(r'name\s*=\s*(\S+)');

bool _looksLikeHtml(String text) {
  final t = text.trimLeft().toLowerCase();
  if (t.startsWith('<!doctype html')) return true;
  if (t.startsWith('<html')) return true;
  // Фрагмент без <html>, но с явной разметкой страницы.
  return t.startsWith('<') &&
      (t.contains('<body') || t.contains('<head')) &&
      t.contains('</');
}

String _typeName(CanvasDocType type, String language) {
  switch (type) {
    case CanvasDocType.html:
      return 'HTML';
    case CanvasDocType.code:
      return language.isEmpty ? 'Код' : 'Код · $language';
    case CanvasDocType.markdown:
      return 'Документ';
  }
}

/// Заголовок документа: первый markdown-заголовок, <title> у HTML,
/// первая содержательная строка; для кода — имя файла или первая
/// строка-комментарий. Длинный заголовок обрезается.
String canvasTitleFor(CanvasDocType type, String language, String text,
    {String fileName = ''}) {
  String clean(String s) {
    var v = s.trim();
    v = v.replaceAll(RegExp(r'^[#>\s]+'), '');
    v = v.replaceAll(RegExp(r'[*_`~]+'), '');
    v = v.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (v.length > 60) v = '${v.substring(0, 57).trimRight()}…';
    return v;
  }

  if (fileName.trim().isNotEmpty) return clean(fileName);
  if (type == CanvasDocType.html) {
    final m = RegExp(r'<title[^>]*>([^<]+)</title>', caseSensitive: false)
        .firstMatch(text);
    if (m != null && clean(m.group(1)!).isNotEmpty) {
      return clean(m.group(1)!);
    }
    final h = RegExp(r'<h1[^>]*>([^<]+)</h1>', caseSensitive: false)
        .firstMatch(text);
    if (h != null && clean(h.group(1)!).isNotEmpty) {
      return clean(h.group(1)!);
    }
    return 'HTML-документ';
  }
  // L41: заголовок документа — первый H1, даже если перед ним
  // служебная преамбула модели («Готовый файл приложить не
  // могу…»): она не должна становиться заголовком и именем
  // файла (живой файл Tedd gotovyy-fayl-ya-prilozhit-ne-mogu…).
  if (type == CanvasDocType.markdown) {
    var scanned = 0;
    for (final raw in text.split('\n')) {
      if (++scanned > 40) break;
      final line = raw.trim();
      if (line.startsWith('# ') || line == '#') {
        final v = clean(line);
        if (v.isNotEmpty) return v;
      }
    }
  }
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (type == CanvasDocType.markdown && line.startsWith('#')) {
      final v = clean(line);
      if (v.isNotEmpty) return v;
      continue;
    }
    if (type == CanvasDocType.code) {
      // Первая строка-комментарий часто называет файл/задачу.
      final comment = RegExp(r'^(?://|#|--|/\*+|\*)\s*(.+)$').firstMatch(line);
      if (comment != null) {
        final v = clean(comment.group(1)!);
        if (v.length >= 3) return v;
      }
      return _typeName(type, language);
    }
    final v = clean(line);
    if (v.isNotEmpty) return v;
  }
  return _typeName(type, language);
}

/// L41+L44: срезает явные служебные мета-инструкции модели про
/// невозможность приложить файл и ручную конвертацию («Прикрепить
/// бинарный PDF-файл в этом чате я не могу… текст можно перенести
/// в Word или Google Docs и экспортировать в PDF», «сохраните как
/// .md и конвертируйте (pandoc, typora, Obsidian)») в начале и
/// конце документа: в документ, карточку, имя файла и печатный
/// PDF они не попадают (живые PDF Tedd 2026-12-26).
///
/// Режутся только предложения с явными маркерами мета-отказа или
/// ручного экспорта, в первых и последних абзацах: содержательный
/// абзац, где отказ стоит рядом с кратким выводом, сохраняет
/// вывод. Обычный текст про Word/PDF без отказа и инструкции
/// не калечится; при сомнении возвращается исходный текст.
final RegExp _metaFileSentenceRe = RegExp(
  r'(не\s+могу|невозможно|не\s+удастся)[^.!\n]{0,80}'
  r'(прикрепить|приложить|создать|сгенерировать|отправить|прислать)'
  r'[^.!\n]{0,60}(файл|pdf|пдф|документ)'
  r'|(прикрепить|приложить)[^.!\n]{0,60}не\s+могу'
  r'|ниже\s*[—-]\s*готовый\s+текст'
  r'|готовый\s+(файл|текст\s+документа)[^.!\n]{0,60}'
  r'(приложить|прикрепить|ниже)'
  r'|(скопируйте|вставьте|перенесите|перенести|вставить|скопировать)'
  r'[^.!\n]{0,80}(word|google\s*docs|гугл\s*док)'
  r'|(word|google\s*docs)[^.!\n]{0,80}'
  r'(экспортируйте|сохраните|скачайте|конвертируйте)'
  r'|(сохраните|сохранить|экспортируйте|конвертируйте|конвертировать)'
  r'[^.!\n]{0,80}(как\s+pdf|в\s+pdf|как\s+\.md|pandoc|typora|obsidian)'
  r'|(pandoc|typora|obsidian)[^.!\n]{0,60}(конверт|экспорт|pdf)'
  // L59-6, живой скриншот гистонов: «В этом интерфейсе я не могу
  // прикрепить готовый бинарный PDF… Сохраните код ниже как…».
  r'|в\s+этом\s+интерфейсе\s+я\s+не\s+могу'
  r'|(сохраните|скопируйте|вставьте)\s+(код|текст|документ)\s+ниже',
  caseSensitive: false,
);

bool _isMetaFileSentence(String sentence) =>
    _metaFileSentenceRe.hasMatch(sentence.toLowerCase());

/// L59-1: служебное примечание о подготовке файла («Примечание о
/// подготовке PDF» про автономные инструменты, HTML без сервера и
/// CDN, редактирование PDF/Markdown/HTML и источники вида
/// github.com/dev.to/teacherjournal.ru — живой PDF Tedd
/// «Частичное перепрограммирование клеток»): модель с поиском
/// нахватала источников по формату файла, а не по теме, и вставила
/// их разделом после источников по теме. Такое примечание —
/// не часть документа: вырезается в начале и в конце, заключение
/// и источники по теме сохраняются. Содержательный раздел в
/// середине документа (в том числе обычный текст про PDF) не
/// трогается: режется только явно помеченный служебный раздел у
/// края документа либо крайний абзац с плотным набором маркеров
/// подготовки файла.
final RegExp _prepNotePhraseRe = RegExp(
  r'(служебн\w+\s+)?(примечание|комментарий|заметка)\s+'
  r'(о|об|про)\s+'
  r'(подготовк\w*|создани\w*|сборк\w*|вёрстк\w*|верстк\w*|'
  r'оформлени\w*|формат\w*)'
  r'|служебн\w+\s+(примечание|комментарий|заметка)\b'
  r'|note\s+on\s+(the\s+)?(preparation|creation|formatting)',
  caseSensitive: false,
);

/// Строка-заголовок служебного примечания: markdown-заголовок,
/// жирная строка или строка, начинающаяся с самой пометки
/// (заголовок и текст в одном абзаце: «**Примечание о подготовке
/// PDF.** Такие подходы…»).
bool _isPrepNoteHeadingLine(String line) {
  var t = line.trim();
  t = t.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
  t = t.replaceFirst(RegExp(r'^\d+[.)]\s+'), '');
  t = t.replaceFirst(RegExp(r'^>\s?'), '');
  t = t.replaceFirst(RegExp(r'^(\*\*|__)'), '');
  return _prepNotePhraseRe.hasMatch(t) &&
      _prepNotePhraseRe.firstMatch(t)!.start <= 2;
}

bool _isMarkdownHeadingLine(String line) =>
    RegExp(r'^\s{0,3}#{1,6}\s+\S').hasMatch(line);

/// Крайний абзац без заголовка, целиком про подготовку файла:
/// плотный набор маркеров (автономность, сервер/CDN, внешние
/// зависимости, редактирование форматов), а не обычный текст про
/// PDF. Одного-двух упоминаний мало — при сомнении не режем.
bool _isPrepNoteParagraph(String paragraph) {
  final t = paragraph.toLowerCase();
  if (!t.contains('pdf') && !t.contains('html') && !t.contains('markdown')) {
    return false;
  }
  const markers = <String>[
    'автономн',
    'без сервера',
    'cdn',
    'внешних зависимостей',
    'без внешних',
    'редактирования pdf',
    'редактирование pdf',
    'одном html',
    'подготовке pdf',
    'подготовки файла',
    'подготовке файла',
  ];
  var hits = 0;
  for (final m in markers) {
    if (t.contains(m)) hits++;
  }
  return hits >= 4;
}

/// Вырезает служебное примечание о подготовке файла из markdown
/// (раздел в начале/конце или крайний абзац без заголовка) и из
/// HTML (заголовок h1–h6 с той же пометкой в начале/конце тела).
/// Без примечания возвращает исходный текст без изменений.
String stripFilePrepNote(String content) {
  var out = _stripHtmlPrepNote(content);
  out = _stripMarkdownPrepNoteSection(out);
  out = _stripEdgePrepNoteParagraphs(out);
  return out;
}

String _stripMarkdownPrepNoteSection(String content) {
  final lines = content.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (!_isPrepNoteHeadingLine(lines[i])) continue;
    final hasContentBefore =
        lines.sublist(0, i).any((l) => l.trim().isNotEmpty);
    var nextHeading = -1;
    for (var j = i + 1; j < lines.length; j++) {
      if (_isMarkdownHeadingLine(lines[j])) {
        nextHeading = j;
        break;
      }
    }
    // «В начале» — до примечания нет содержательного текста,
    // только заголовок документа и/или служебная преамбула.
    // Примечание после вводного абзаца — содержательная часть,
    // её не режем.
    final substantiveBefore = lines.sublist(0, i).any((l) {
      final t = l.trim();
      return t.isNotEmpty &&
          !_isMarkdownHeadingLine(t) &&
          !_isMetaFileSentence(t);
    });
    if (nextHeading < 0) {
      // Раздел в конце: всё после заголовка примечания — его тело.
      // Документ из одного примечания не опустошаем.
      if (!hasContentBefore) return content;
      final kept = lines.sublist(0, i).join('\n').trimRight();
      return kept.isEmpty ? content : kept;
    }
    if (!substantiveBefore) {
      // Раздел в начале (до него в лучшем случае заголовок
      // документа и преамбула): режем до следующего заголовка.
      final kept = <String>[
        ...lines.sublist(0, i),
        ...lines.sublist(nextHeading),
      ].join('\n').trim();
      return kept.isEmpty ? content : kept;
    }
    // Содержательная середина: заголовки есть с обеих сторон —
    // не трогаем, это может быть часть темы документа.
    return content;
  }
  return content;
}

String _stripEdgePrepNoteParagraphs(String content) {
  final raw = content.trim();
  if (raw.isEmpty || raw.startsWith('<')) return content;
  final paragraphs = raw.split(RegExp(r'\n\s*\n'));
  if (paragraphs.length < 2) return content;
  var changed = false;
  for (var i = 0; i < paragraphs.length && i < 2; i++) {
    final p = paragraphs[i].trim();
    if (p.startsWith('#') || p.startsWith('```')) continue;
    if (_isPrepNoteParagraph(p)) {
      paragraphs[i] = '';
      changed = true;
    }
  }
  for (var i = paragraphs.length - 1;
      i >= 0 && i >= paragraphs.length - 2;
      i--) {
    final p = paragraphs[i].trim();
    if (p.isEmpty || p.startsWith('#') || p.startsWith('```')) continue;
    if (_isPrepNoteParagraph(p)) {
      paragraphs[i] = '';
      changed = true;
    }
  }
  if (!changed) return content;
  final rest =
      paragraphs.where((p) => p.trim().isNotEmpty).join('\n\n').trim();
  return rest.isEmpty ? content : rest;
}

String _stripHtmlPrepNote(String content) {
  if (!content.contains('<')) return content;
  final headingRe = RegExp(
    r'<h[1-6]\b[^>]*>(.*?)</h[1-6]\s*>',
    caseSensitive: false,
    dotAll: true,
  );
  for (final m in headingRe.allMatches(content)) {
    final headingText =
        (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), ' ').trim();
    if (!_prepNotePhraseRe.hasMatch(headingText)) continue;
    final before = content.substring(0, m.start);
    final after = content.substring(m.end);
    final nextHeading =
        RegExp(r'<h[1-6]\b', caseSensitive: false).firstMatch(after);
    if (nextHeading == null) {
      // Примечание в конце тела: режем заголовок и его тело,
      // закрывающие обёртки (</body></html> и т.п.) сохраняем.
      final suffix = RegExp(
        r'(\s*</(div|section|article|main|body|html|footer|header)>\s*)+$',
        caseSensitive: false,
      ).firstMatch(after);
      final keptAfter =
          suffix == null ? '' : after.substring(suffix.start);
      final kept = '$before$keptAfter'.trimRight();
      // Документ из одного примечания не опустошаем: содержательный
      // текст до заголовка обязан быть.
      final beforeText =
          before.replaceAll(RegExp(r'<[^>]+>'), ' ').trim();
      return beforeText.isEmpty ? content : kept;
    }
    // Примечание в начале тела: до него нет содержательного
    // текста, кроме заголовка документа и служебной преамбулы.
    var beforeBody = before;
    for (final tag in const <String>['head', 'style', 'script']) {
      beforeBody = beforeBody.replaceAll(
        RegExp('<$tag\\b[^>]*>.*?</$tag\\s*>',
            caseSensitive: false, dotAll: true),
        ' ',
      );
    }
    beforeBody = beforeBody.replaceAll(
      RegExp(r'<h[1-6]\b[^>]*>.*?</h[1-6]\s*>',
          caseSensitive: false, dotAll: true),
      ' ',
    );
    final beforeText =
        beforeBody.replaceAll(RegExp(r'<[^>]+>'), ' ').trim();
    if (beforeText.isEmpty || _isMetaFileSentence(beforeText)) {
      return before + after.substring(nextHeading.start);
    }
    return content;
  }
  return content;
}

/// Убирает мета-предложения из одного абзаца; null — абзац был
/// целиком служебным.
String? _stripMetaSentences(String paragraph) {
  if (!_isMetaFileSentence(paragraph)) return paragraph;
  final sentences = paragraph
      .split(RegExp(r'(?<=[.!?])\s+'))
      .where((s) => s.trim().isNotEmpty)
      .toList();
  final kept =
      sentences.where((s) => !_isMetaFileSentence(s)).toList();
  if (kept.length == sentences.length) return paragraph;
  final rest = kept.join(' ').trim();
  return rest.isEmpty ? null : rest;
}

String stripModelFilePreamble(String content) {
  // L59-1: сначала служебное примечание о подготовке файла
  // (раздел в начале/конце), затем мета-предложения преамбулы.
  final withoutNote = stripFilePrepNote(content);
  final raw = withoutNote.trim();
  if (raw.isEmpty) return content;
  final paragraphs = raw.split(RegExp(r'\n\s*\n'));
  if (paragraphs.length < 2) return withoutNote;
  var changed = false;

  // Начало: первые два абзаца, заголовок не трогаем.
  for (var i = 0; i < paragraphs.length && i < 2; i++) {
    final p = paragraphs[i].trim();
    if (p.startsWith('#') || p.startsWith('```')) break;
    final stripped = _stripMetaSentences(p);
    if (stripped == null) {
      paragraphs[i] = '';
      changed = true;
    } else if (stripped != p) {
      paragraphs[i] = stripped;
      changed = true;
    }
  }
  // Конец: последние два абзаца (экспортная инструкция после
  // источников/вывода), заголовок и код не трогаем.
  for (var i = paragraphs.length - 1;
      i >= 0 && i >= paragraphs.length - 2;
      i--) {
    final p = paragraphs[i].trim();
    if (p.isEmpty || p.startsWith('#') || p.startsWith('```')) continue;
    final stripped = _stripMetaSentences(p);
    if (stripped == null) {
      paragraphs[i] = '';
      changed = true;
    } else if (stripped != p) {
      paragraphs[i] = stripped;
      changed = true;
    }
  }
  if (!changed) return withoutNote;
  final rest =
      paragraphs.where((p) => p.trim().isNotEmpty).join('\n\n').trim();
  return rest.isEmpty ? withoutNote : rest;
}

/// Определяет, можно ли открыть ответ в Canvas и что именно станет
/// документом. null — ответ короткий/пустой, кнопки Canvas нет.
///
/// Правила:
/// - один файловый блок ```lang name=file```, занимающий почти весь
///   ответ, — документ этого файла (код или HTML по языку/расширению);
/// - один кодовый блок, занимающий почти весь ответ, — код/HTML;
/// - сырой HTML-документ — HTML;
/// - длинный текст от [kCanvasMinChars] — markdown целиком.
CanvasCandidate? canvasCandidateFor(
  String content, {
  bool force = false,
  String contentType = '',
}) {
  final raw = content.trim();
  if (raw.isEmpty) return null;
  final typed = DocumentContentType.fromId(contentType);
  final typedId = typed?.id ?? '';

  // L60: markdown-документ нормализуется при рождении (таблицы,
  // списки пунктами, источники без голых доменов), статичный HTML
  // типа «HTML» — без скриптов: интерактив этим типом не обещан и
  // в документе не остаётся. Код не трогаем.
  String cleanText(CanvasDocType type, String value) => switch (type) {
        CanvasDocType.markdown => normalizeDocumentMarkdown(
            stripModelFilePreamble(value),
            // L63: у презентации подписи на слайдах и свой слайд
            // источников; документу адреса — списком в конце.
            collectSources: typed != DocumentContentType.presentation,
          ),
        CanvasDocType.html => typed == DocumentContentType.html
            ? stripFilePrepNote(value).replaceAll(
                RegExp(r'<script\b[^>]*>.*?</script\s*>',
                    caseSensitive: false, dotAll: true),
                '',
              )
            : stripFilePrepNote(value),
        CanvasDocType.code => value,
      };

  // Разбор ограждённых блоков построчно (тот же приём, что
  // splitFileBlocks в file_card, но здесь нужен и обычный код).
  final lines = raw.split('\n');
  final blocks = <({String lang, String name, String code, int chars})>[];
  var outsideChars = 0;
  var i = 0;
  while (i < lines.length) {
    final m = _fenceOpenRe.firstMatch(lines[i].trimRight());
    if (m != null) {
      var lang = (m.group(1) ?? '').trim().toLowerCase();
      var tail = m.group(2) ?? '';
      if (lang.startsWith('name=')) {
        tail = ' $lang';
        lang = '';
      }
      final name = _nameRe.firstMatch(tail)?.group(1)?.trim() ?? '';
      final codeLines = <String>[];
      var j = i + 1;
      var closed = false;
      while (j < lines.length) {
        if (_fenceCloseRe.hasMatch(lines[j].trimRight())) {
          closed = true;
          break;
        }
        codeLines.add(lines[j]);
        j++;
      }
      if (closed) {
        final code = codeLines.join('\n');
        blocks.add((lang: lang, name: name, code: code, chars: code.length));
        i = j + 1;
        continue;
      }
    }
    outsideChars += lines[i].length + 1;
    i++;
  }

  if (blocks.length == 1) {
    final b = blocks.single;
    final dominates = outsideChars <= 120 || outsideChars * 4 <= b.chars;
    final ext = b.name.contains('.')
        ? b.name.substring(b.name.lastIndexOf('.') + 1).toLowerCase()
        : '';
    final isHtml = b.lang == 'html' ||
        b.lang == 'htm' ||
        ext == 'html' ||
        ext == 'htm' ||
        _looksLikeHtml(b.code);
    // HTML-документ открывается в Canvas независимо от размера:
    // даже короткая страница — это превью, а не абзац текста.
    // force — документ создан инструментом «Создание документа»:
    // намерение пользователя явно, пороги длины не действуют.
    final bigEnough = force ||
        isHtml ||
        b.chars >= kCanvasMinCodeChars ||
        '\n'.allMatches(b.code).length + 1 >= kCanvasMinCodeLines ||
        b.name.isNotEmpty;
    if (dominates && bigEnough && b.code.trim().isNotEmpty) {
      final isMarkdown = b.lang == 'markdown' || b.lang == 'md' || ext == 'md';
      final type = isHtml
          ? CanvasDocType.html
          : (isMarkdown ? CanvasDocType.markdown : CanvasDocType.code);
      final language = type == CanvasDocType.html
          ? 'html'
          : (b.lang.isNotEmpty ? b.lang : ext);
      // L59-1: документ в ограждении чистится так же, как обычный
      // markdown: преамбула и примечание о подготовке файла внутрь
      // документа, карточки и PDF не попадают. Код не трогаем.
      // L60: выбранный тип направляет интерпретацию: презентация/
      // таблица/документ в ограждении markdown — markdown, код без
      // языка в блоке — код. Явный HTML/код модели не перебиваем:
      // форматы потом честно пересекутся с фактическим типом.
      final effectiveType = switch (typed) {
        DocumentContentType.document ||
        DocumentContentType.presentation ||
        DocumentContentType.table =>
          type == CanvasDocType.code && b.lang.isEmpty
              ? CanvasDocType.markdown
              : type,
        DocumentContentType.code =>
          type == CanvasDocType.markdown ? CanvasDocType.code : type,
        _ => type,
      };
      final effectiveLanguage = effectiveType == CanvasDocType.markdown
          ? ''
          : language;
      final text = cleanText(effectiveType, b.code);
      return CanvasCandidate(
        type: effectiveType,
        language: effectiveLanguage,
        text: text,
        title: canvasTitleFor(effectiveType, effectiveLanguage, text,
            fileName: b.name),
        contentType: typedId,
      );
    }
  }

  if (_looksLikeHtml(raw) &&
      typed != DocumentContentType.code) {
    final text = cleanText(CanvasDocType.html, raw);
    return CanvasCandidate(
      type: CanvasDocType.html,
      language: 'html',
      text: text,
      title: canvasTitleFor(CanvasDocType.html, 'html', text),
      contentType: typedId,
    );
  }

  if (force || typed != null || raw.length >= kCanvasMinChars) {
    // L60: тип «Код» без ограждения — весь ответ кодом, а не
    // markdown: расширение/TXT/PDF потом честные для кода.
    if (typed == DocumentContentType.code) {
      return CanvasCandidate(
        type: CanvasDocType.code,
        language: '',
        text: raw,
        title: canvasTitleFor(CanvasDocType.code, '', raw),
        contentType: typedId,
      );
    }
    final text = cleanText(CanvasDocType.markdown, raw);
    return CanvasCandidate(
      type: CanvasDocType.markdown,
      language: '',
      text: text,
      title: canvasTitleFor(CanvasDocType.markdown, '', text),
      contentType: typedId,
    );
  }
  return null;
}

/// Уточняющий вопрос вместо документа: скрипт инструмента «Создание
/// документа» велит модели в этом случае ответить одной строкой с
/// маркером «УТОЧНЕНИЕ:». Маркер — надёжный признак: обычный
/// документ так не начинается, а гадать по знаку вопроса в конце
/// нельзя (письмо тоже может заканчиваться вопросом).
bool isCanvasClarification(String content) {
  final t = content
      .trimLeft()
      .replaceFirst(RegExp(r'^[#>\s*]+'), '')
      .toLowerCase();
  return t.startsWith('уточнение:');
}

/// Открывать ли Canvas автоматически по завершении генерации.
/// Только ответ инструмента с [opensCanvas], только успешный
/// (ошибка/прерывание/пустой ответ — нет), только пока пользователь
/// в том же чате и на экране чата (ушёл в другой чат — под ответом
/// останется кнопка «В Canvas», экран не дёргаем), и не уточняющий
/// вопрос вместо документа. Вызывается один раз из отправки именно
/// этого запроса: открытие истории и перезапуск сюда не попадают.
bool shouldAutoOpenCanvas({
  required bool opensCanvas,
  required bool success,
  required bool sameChat,
  required String content,
}) {
  if (!opensCanvas || !success || !sameChat) return false;
  if (content.trim().isEmpty) return false;
  if (isCanvasClarification(content)) return false;
  return canvasCandidateFor(content, force: true) != null;
}

/// Расширение файла экспорта по типу и языку.
String canvasExportExtension(CanvasDocType type, String language) {
  switch (type) {
    case CanvasDocType.html:
      return 'html';
    case CanvasDocType.markdown:
      return 'md';
    case CanvasDocType.code:
      const map = <String, String>{
        'dart': 'dart',
        'python': 'py',
        'py': 'py',
        'javascript': 'js',
        'js': 'js',
        'typescript': 'ts',
        'ts': 'ts',
        'java': 'java',
        'kotlin': 'kt',
        'kt': 'kt',
        'go': 'go',
        'rust': 'rs',
        'rs': 'rs',
        'c': 'c',
        'cpp': 'cpp',
        'c++': 'cpp',
        'csharp': 'cs',
        'cs': 'cs',
        'swift': 'swift',
        'php': 'php',
        'ruby': 'rb',
        'rb': 'rb',
        'bash': 'sh',
        'sh': 'sh',
        'shell': 'sh',
        'sql': 'sql',
        'json': 'json',
        'yaml': 'yaml',
        'yml': 'yaml',
        'xml': 'xml',
        'css': 'css',
        'html': 'html',
      };
      return map[language.trim().toLowerCase()] ?? 'txt';
  }
}

/// Имя файла экспорта: слаг заголовка (кириллица сохраняется,
/// запрещённые для ФС символы убираются) + расширение по типу.
/// Заголовок-имя файла (index.html) не двоит расширение.
/// L40: имя файла slug-ом латиницей. Кириллическое имя по пути
/// сохранения/отправки через мессенджеры и файловые менеджеры
/// превращалось в подчёркивания (живой файл Tedd
/// «CRISPR-_______-__-...pdf»); человеческий заголовок живёт
/// внутри документа и в метаданных, а имя файла — транслит.
String canvasFileSlug(String title) {
  const translit = <String, String>{
    'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e',
    'ё': 'yo', 'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k',
    'л': 'l', 'м': 'm', 'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r',
    'с': 's', 'т': 't', 'у': 'u', 'ф': 'f', 'х': 'h', 'ц': 'ts',
    'ч': 'ch', 'ш': 'sh', 'щ': 'shch', 'ъ': '', 'ы': 'y', 'ь': '',
    'э': 'e', 'ю': 'yu', 'я': 'ya',
  };
  final buf = StringBuffer();
  for (final ch in title.toLowerCase().split('')) {
    final mapped = translit[ch];
    if (mapped != null) {
      buf.write(mapped);
    } else if (RegExp(r'[a-z0-9]').hasMatch(ch)) {
      buf.write(ch);
    } else {
      buf.write('-');
    }
  }
  var slug = buf
      .toString()
      .replaceAll(RegExp(r'-+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.length > 60) {
    slug = slug.substring(0, 60).replaceAll(RegExp(r'-+$'), '');
  }
  return slug;
}

String canvasExportFileName(
    String title, CanvasDocType type, String language) {
  final ext = canvasExportExtension(type, language);
  var base = title.trim();
  final dot = base.lastIndexOf('.');
  if (dot > 0 && base.substring(dot + 1).toLowerCase() == ext) {
    base = base.substring(0, dot);
  }
  base = canvasFileSlug(base);
  if (base.isEmpty) base = 'canvas-document';
  return '$base.$ext';
}

/// Одна версия документа. Текст хранится целиком: документы Canvas
/// невелики, а откат к любой версии должен быть точным.
class CanvasVersion {
  final String text;
  final DateTime createdAt;

  /// Откуда версия: 'Исходный ответ', 'Ручная правка',
  /// 'Правка: <инструкция>', 'Откат к версии от …'.
  final String origin;

  const CanvasVersion({
    required this.text,
    required this.createdAt,
    required this.origin,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'text': text,
        'createdAt': createdAt.toIso8601String(),
        'origin': origin,
      };

  factory CanvasVersion.fromJson(Map<String, dynamic> j) => CanvasVersion(
        text: (j['text'] as String?) ?? '',
        createdAt:
            DateTime.tryParse((j['createdAt'] as String?) ?? '') ??
                DateTime.now(),
        origin: (j['origin'] as String?) ?? '',
      );
}

/// Документ Canvas, привязанный к чату и исходному сообщению.
/// Повторное открытие того же ответа даёт тот же [id] и тот же
/// документ с его версиями, дубли не плодятся.
class CanvasDocument {
  final String id;
  final String chatId;
  final String messageId;
  String title;
  final CanvasDocType type;
  final String language;

  /// L60: тип содержимого при создании ('' — старый/обычный
  /// документ). Переживает перезапуск и задаёт честные форматы
  /// экспорта в Canvas; сам формат меняется свободно внутри них.
  String contentType;

  /// Исходный ответ был длиннее [kCanvasMaxChars] и обрезан при
  /// открытии. Показывается честно в интерфейсе.
  final bool truncated;

  final List<CanvasVersion> versions;

  CanvasDocument({
    required this.id,
    required this.chatId,
    required this.messageId,
    required this.title,
    required this.type,
    required this.language,
    required this.versions,
    this.truncated = false,
    this.contentType = '',
  });

  String get text => versions.isEmpty ? '' : versions.last.text;

  /// Детерминированный id по паре чат+сообщение.
  static String idFor(String chatId, String messageId) {
    String clean(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return 'canvas_${clean(chatId)}_${clean(messageId)}';
  }

  factory CanvasDocument.fromCandidate({
    required String chatId,
    required String messageId,
    required CanvasCandidate candidate,
    DateTime? now,
  }) {
    var text = candidate.text;
    var truncated = false;
    if (text.length > kCanvasMaxChars) {
      text = text.substring(0, kCanvasMaxChars);
      truncated = true;
    }
    return CanvasDocument(
      id: idFor(chatId, messageId),
      chatId: chatId,
      messageId: messageId,
      title: candidate.title,
      type: candidate.type,
      language: candidate.language,
      truncated: truncated,
      contentType: candidate.contentType,
      versions: <CanvasVersion>[
        CanvasVersion(
          text: text,
          createdAt: now ?? DateTime.now(),
          origin: 'Исходный ответ',
        ),
      ],
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'chatId': chatId,
        'messageId': messageId,
        'title': title,
        'type': type.name,
        'language': language,
        if (contentType.isNotEmpty) 'contentType': contentType,
        'truncated': truncated,
        'versions': versions.map((v) => v.toJson()).toList(),
      };

  factory CanvasDocument.fromJson(Map<String, dynamic> j) {
    final rawVersions = (j['versions'] as List?) ?? const [];
    return CanvasDocument(
      id: (j['id'] as String?) ?? '',
      chatId: (j['chatId'] as String?) ?? '',
      messageId: (j['messageId'] as String?) ?? '',
      title: (j['title'] as String?) ?? 'Документ',
      type: CanvasDocType.values.firstWhere(
        (t) => t.name == j['type'],
        orElse: () => CanvasDocType.markdown,
      ),
      language: (j['language'] as String?) ?? '',
      contentType: (j['contentType'] as String?) ?? '',
      truncated: (j['truncated'] as bool?) ?? false,
      versions: rawVersions
          .whereType<Map>()
          .map((e) => CanvasVersion.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

/// Результат попытки применить правку фрагмента.
sealed class CanvasReplaceResult {
  const CanvasReplaceResult();
}

class CanvasReplaceOk extends CanvasReplaceResult {
  final String text;
  const CanvasReplaceOk(this.text);
}

/// Документ изменился, пока запрос к модели летел: фрагмент по старым
/// офсетам больше не совпадает. Применять вслепую нельзя.
class CanvasReplaceMismatch extends CanvasReplaceResult {
  const CanvasReplaceMismatch();
}

/// Заменяет [fragment] по офсетам [start]..[end] на [replacement],
/// только если текущий текст документа в этих офсетах всё ещё равен
/// исходному фрагменту. Иначе — честный отказ, документ не тронут.
CanvasReplaceResult replaceCanvasFragment({
  required String currentText,
  required int start,
  required int end,
  required String fragment,
  required String replacement,
}) {
  if (start < 0 ||
      end < start ||
      end > currentText.length ||
      currentText.substring(start, end) != fragment) {
    return const CanvasReplaceMismatch();
  }
  return CanvasReplaceOk(
    currentText.substring(0, start) +
        replacement +
        currentText.substring(end),
  );
}

/// Снимает ограждение ```, если модель обернула весь результат в один
/// кодовый блок вопреки инструкции вернуть только текст. Для markdown
/// не применяется вызывающим кодом: там блок может быть содержимым.
String stripWrappingFence(String text) {
  final lines = text.trim().split('\n');
  if (lines.length < 2) return text.trim();
  if (!_fenceOpenRe.hasMatch(lines.first.trimRight())) return text.trim();
  if (!_fenceCloseRe.hasMatch(lines.last.trimRight())) return text.trim();
  // Внутри не должно быть ещё одного закрывающего ограждения на
  // отдельной строке — иначе это не обёртка, а содержимое с блоками.
  for (var i = 1; i < lines.length - 1; i++) {
    if (_fenceCloseRe.hasMatch(lines[i].trimRight())) return text.trim();
  }
  return lines.sublist(1, lines.length - 1).join('\n');
}

/// Простой построчный дифф для превью правки: какие строки убраны и
/// какие добавлены (без общего префикса/суффикса). Не претендует на
/// настоящий diff-алгоритм — для превью «было/стало» этого хватает,
/// а точный текст виден в блоках ниже в интерфейсе.
({List<String> removed, List<String> added}) canvasLineDiff(
    String before, String after) {
  final a = before.split('\n');
  final b = after.split('\n');
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    start++;
  }
  var endA = a.length;
  var endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  return (
    removed: a.sublist(start, endA),
    added: b.sublist(start, endB),
  );
}
