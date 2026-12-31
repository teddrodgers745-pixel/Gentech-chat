// Copyright (c) 2026 Minkail. All rights reserved.

// L34-file-card: распознавание запроса файла в обычном чате
// правилами приложения (Tedd, 2026-12-25: Canvas — удобный источник
// документа, из него сохранение в разные форматы; в обычном чате
// запрос файла приложение улавливает само; не уловило — модель пишет
// как обычно, а под ответом выбор формата).
//
// Почему не вызов функции моделью: модели каталога поддерживают
// инструменты неравномерно, а создание файла должно работать на
// любой текстовой модели обоих агрегаторов. Правила детерминированы
// и тестируемы; сомнение всегда трактуется как «не перехватывать» —
// страховкой служит кнопка «Сделать файлом» под ответом.
//
// Перехват = явный глагол создания + формат или файловый маркер в
// одном сообщении. Не перехватываем: вопросы «как сделать PDF…»,
// обсуждение формата, разбор/анализ документа, отрицания, сообщения
// с вложениями, медиа-модели и явно выбранный инструмент плюсика
// (выбор пользователя важнее правил) — последние три условия
// передаёт вызывающий код флагами, в отправке медиа-маршруты и так
// уходят раньше текстового пути.

import 'canvas_document.dart';
import 'document_types.dart';

/// Распознанный запрос файла. [format] — 'pdf', 'md', 'txt', 'html',
/// пока не собираемые 'docx'/'xlsx' (документ всё равно
/// создаётся, карточка честно предложит доступные форматы) или
/// 'file' — готовый файл без названного формата (формат выберет
/// приложение по типу документа: презентация → PPTX, markdown → PDF, HTML → .html,
/// код → файл с расширением языка).
class FileIntent {
  final String format;

  /// L60: тип содержимого, выведенный из запроса ('document',
  /// 'html', 'presentation', 'table', 'code'). Тип отделён от
  /// формата: «презентация» — тип presentation и формат PPTX
  /// (L61), явный PDF — тот же тип альбомным PDF слайдами.
  final String contentType;
  const FileIntent(this.format, {this.contentType = 'document'});
}

String _normalize(String text) =>
    text.toLowerCase().replaceAll('ё', 'е').trim();

// Границы слова для кириллицы: \b и \w в Dart RegExp — только ASCII,
// поэтому границы задаём явным классом букв.
const String _pre = r'(^|[^а-яa-z0-9])';
const String _post = r'(?![а-яa-z0-9])';

final RegExp _verbRe = RegExp(
  '$_pre(сдела[а-я]*|созда[а-я]*|подготов[а-я]*|напиш[а-я]*|'
  'собер[а-я]*|собир[а-я]*|оформ[а-я]*|состав[а-я]*|'
  'сгенерир[а-я]*|сверста[а-я]*|упаку[а-я]*|экспортир[а-я]*|'
  'пришли[а-я]*|отправь[а-я]*|дай|дайте|нужен|нужна|нужно|'
  'make|create|generate|prepare|write)$_post',
);

/// Явные форматы в тексте. Порядок в карте не важен: при нескольких
/// форматах берётся тот, что назван первым.
final Map<String, RegExp> _formatRes = <String, RegExp>{
  'pdf': RegExp('$_pre(pdf|пдф)$_post'),
  'docx': RegExp('$_pre(docx|word|ворд[а-я]*)$_post'),
  'xlsx': RegExp('$_pre(xlsx|excel|эксел[а-я]*)$_post'),
  'pptx': RegExp('$_pre(pptx|powerpoint)$_post'),
  'csv': RegExp('$_pre(csv)$_post'),
  'html': RegExp('$_pre(html|хтмл)$_post'),
  'md': RegExp('$_pre(markdown|маркдаун)$_post'),
  'txt': RegExp('$_pre(txt|текстов[а-я]*\\s+файл[а-я]*)$_post'),
};

/// L60: тип содержимого словами запроса. Презентация и таблица —
/// типы, а не форматы: презентация собирается PPTX и альбомным
/// PDF слайдами (L61), таблица — CSV/PDF, XLSX честно не собирается.
final RegExp _presentationRe =
    RegExp('$_pre(презентаци[а-я]*|слайд[а-я]*|presentation|slides)$_post');
final RegExp _tableRe =
    RegExp('$_pre(таблиц[а-я]*|table|spreadsheet)$_post');

final RegExp _genericFileRe = RegExp(
  '$_pre(готов[а-я]*\\s+файл[а-я]*|файл[а-я]*|документ[а-я]*|'
  'скача[а-я]*|document|file)$_post',
);

/// Обсуждение и вопросы о формате — не запрос файла, даже если рядом
/// стоит глагол создания («объясни и сделай вывод про PDF»).
final RegExp _discussionRe = RegExp(
  '$_pre(расскаж[а-я]*|объясн[а-я]*|опиши[а-я]*|описан[а-я]*|сравни[а-я]*|'
  'подскажи[а-я]*|посоветуй[а-я]*|что\\s+думаешь|'
  'чем\\s+отлича[а-я]*|преимуществ[а-я]*|недостатк[а-я]*)$_post',
);

final RegExp _negationRe = RegExp(
  '$_pre(не\\s+(надо|нужно|делай[а-я]*|создавай[а-я]*|оформляй[а-я]*|'
  'пиши[а-я]*)|без\\s+(pdf|пдф|файла|документа|docx)|'
  'не\\s+в\\s+(pdf|пдф|docx|ворд[а-я]*)|никакого\\s+файла|'
  'файл\\s+не\\s+(надо|нужен))$_post',
);

/// Разбор существующего документа — не создание файла. Блокирует
/// только общий маркер («сделай анализ документа»); явный формат
/// рядом («сделай анализ и оформи в PDF») перехватывается.
final RegExp _reviewRe = RegExp(
  '$_pre(анализ[а-я]*|разбор[а-я]*|обзор[а-я]*|резюме|вывод[а-я]*|'
  'проверь[а-я]*|прочитай[а-я]*|переведи[а-я]*|перескажи[а-я]*|'
  'оцени[а-я]*)$_post',
);

const Set<String> _questionStarts = <String>{
  'как',
  'что',
  'чем',
  'почему',
  'зачем',
  'можно',
  'стоит',
  'какой',
  'какая',
  'какое',
  'какие',
  'где',
  'когда',
  'кто',
  'сколько',
};

String? _explicitFormat(String normalized) {
  String? best;
  var bestAt = 1 << 30;
  for (final entry in _formatRes.entries) {
    final m = entry.value.firstMatch(normalized);
    if (m != null && m.start < bestAt) {
      bestAt = m.start;
      best = entry.key;
    }
  }
  return best;
}

/// Формат, названный в тексте, без требования глагола создания.
/// Для явного инструмента «Создание документа»: пользователь уже
/// выбрал создание, карточка файла нужна, только если формат назван
/// ([explicitOnly] — общий «документ» в задании инструмента карточку
/// не плодит, как раньше). Без [explicitOnly] общий файловый маркер
/// даёт 'file'.
String? detectRequestedFileFormat(String text, {bool explicitOnly = false}) {
  final t = _normalize(text);
  if (t.isEmpty) return null;
  final explicit = _explicitFormat(t);
  if (explicit != null) return explicit;
  if (explicitOnly) return null;
  return _genericFileRe.hasMatch(t) ? 'file' : null;
}

/// Запрос файла в обычном чате или null (обычный ответ, страховка —
/// кнопка «Сделать файлом» под ответом).
FileIntent? detectFileIntent(
  String text, {
  bool hasAttachments = false,
  bool hasExplicitTool = false,
  bool mediaModel = false,
}) {
  // Явный выбор пользователя и контекст важнее правил: вложения —
  // скорее разбор файла, инструмент плюсика выбран осознанно,
  // медиа-модель делает картинку/видео/озвучку, а не документ.
  if (hasAttachments || hasExplicitTool || mediaModel) return null;
  final t = _normalize(text);
  if (t.isEmpty) return null;

  final firstWord = t.split(RegExp(r'[^а-яa-z0-9]+')).firstWhere(
        (w) => w.isNotEmpty,
        orElse: () => '',
      );
  if (_questionStarts.contains(firstWord)) return null;
  // «Нужно ли делать PDF?» — вопрос, а не запрос файла.
  if (t.contains('?') && RegExp(r'(^|[^а-я])ли(?![а-я])').hasMatch(t)) {
    return null;
  }
  if (_discussionRe.hasMatch(t)) return null;
  if (_negationRe.hasMatch(t)) return null;
  if (!_verbRe.hasMatch(t)) return null;

  final explicit = _explicitFormat(t);
  final presentation = _presentationRe.hasMatch(t);
  final table = _tableRe.hasMatch(t);
  if (explicit != null) {
    // Тип словами важнее формата сохранения: «таблицу в PDF» —
    // таблица, «презентацию в PDF» — презентация слайдами.
    if (presentation &&
        const <String>{'pdf', 'pptx'}.contains(explicit)) {
      return FileIntent(explicit, contentType: 'presentation');
    }
    if (table &&
        const <String>{'pdf', 'xlsx', 'csv'}.contains(explicit)) {
      return FileIntent(explicit, contentType: 'table');
    }
    return FileIntent(
      explicit,
      contentType: switch (explicit) {
        'html' => 'html',
        'xlsx' || 'csv' => 'table',
        'pptx' => 'presentation',
        _ => 'document',
      },
    );
  }
  if (presentation) {
    // L61: презентация без названного формата — PPTX итогом,
    // PDF слайдами доступен сменой формата на карточке.
    return const FileIntent('pptx', contentType: 'presentation');
  }
  if (table && !_reviewRe.hasMatch(t)) {
    return const FileIntent('file', contentType: 'table');
  }
  if (_genericFileRe.hasMatch(t) && !_reviewRe.hasMatch(t)) {
    return const FileIntent('file');
  }
  return null;
}

/// Форматы, которые приложение честно собирает, в порядке показа
/// в листе выбора. L60: тип содержимого при создании задаёт
/// таблицу форматов — документ PDF/Markdown/TXT, HTML HTML/PDF,
/// презентация PPTX/PDF (L61), таблица CSV/PDF (XLSX экспортёра
/// нет, честно недоступен), код расширение/TXT/PDF. DOCX не собирается
/// ни из какого типа и не фейкаются. Без типа (старый/обычный
/// документ) — прежние форматы по фактическому типу Canvas.
/// Модель могла вернуть не тот вид, что просили (HTML вместо
/// документа): тогда форматы честно пересекаются с фактическим
/// содержимым, PDF остаётся всегда, смена формата не ломается.
List<String> availableGeneratedFormats(
  CanvasDocType type,
  String language, {
  String contentType = '',
}) {
  final typed = DocumentContentType.fromId(contentType);
  if (typed == null) {
    switch (type) {
      case CanvasDocType.markdown:
        return const <String>['pdf', 'md', 'txt'];
      case CanvasDocType.html:
        return const <String>['html', 'pdf', 'txt'];
      case CanvasDocType.code:
        final native = canvasExportExtension(type, language);
        return <String>[
          'pdf',
          native,
          if (native != 'txt') 'txt',
        ];
    }
  }
  switch (typed) {
    case DocumentContentType.document:
      return switch (type) {
        CanvasDocType.markdown => const <String>['pdf', 'md', 'txt'],
        CanvasDocType.html => const <String>['pdf'],
        CanvasDocType.code => const <String>['pdf', 'txt'],
      };
    case DocumentContentType.html:
      return switch (type) {
        CanvasDocType.html => const <String>['html', 'pdf'],
        CanvasDocType.markdown => const <String>['pdf', 'md', 'txt'],
        CanvasDocType.code => const <String>['pdf', 'txt'],
      };
    case DocumentContentType.presentation:
      return switch (type) {
        // PPTX собирается из текста слайдов; модель вернула HTML
        // вместо слайдов — честно только PDF печатью страницы.
        CanvasDocType.markdown => const <String>['pptx', 'pdf'],
        CanvasDocType.html => const <String>['pdf'],
        CanvasDocType.code => const <String>['pdf', 'txt'],
      };
    case DocumentContentType.table:
      return switch (type) {
        CanvasDocType.markdown => const <String>['csv', 'pdf'],
        CanvasDocType.html => const <String>['pdf'],
        CanvasDocType.code => const <String>['pdf', 'txt'],
      };
    case DocumentContentType.code:
      if (type == CanvasDocType.code) {
        final native = canvasExportExtension(type, language);
        return <String>[
          'pdf',
          native,
          if (native != 'txt') 'txt',
        ];
      }
      return const <String>['pdf', 'txt'];
  }
}

/// Собирается ли запрошенный формат из документа этого типа.
/// 'file' (формат не назван) собирается всегда — формат выберет
/// [resolveGeneratedFormat]. DOCX/XLSX не собираются ни из
/// какого типа, PPTX — только из презентации слайдами.
bool isSupportedGeneratedFormat(
  String format,
  CanvasDocType type,
  String language, {
  String contentType = '',
}) {
  final f = format.trim().toLowerCase();
  if (f == 'file') return true;
  final normalized = f == 'markdown' ? 'md' : f;
  return availableGeneratedFormats(type, language,
          contentType: contentType)
      .contains(normalized);
}

/// Конкретный формат файла по запросу, типу содержимого и
/// фактическому типу документа.
String resolveGeneratedFormat(
  String requested,
  CanvasDocType type,
  String language, {
  String contentType = '',
}) {
  final f = requested.trim().toLowerCase();
  if (f == 'markdown') return 'md';
  if (f != 'file') return f;
  final typed = DocumentContentType.fromId(contentType);
  if (typed != null) {
    return switch (typed) {
      DocumentContentType.document => 'pdf',
      DocumentContentType.html =>
        type == CanvasDocType.html ? 'html' : 'pdf',
      DocumentContentType.presentation =>
        type == CanvasDocType.markdown ? 'pptx' : 'pdf',
      DocumentContentType.table =>
        type == CanvasDocType.markdown ? 'csv' : 'pdf',
      DocumentContentType.code => type == CanvasDocType.code
          ? canvasExportExtension(type, language)
          : 'txt',
    };
  }
  switch (type) {
    case CanvasDocType.markdown:
      return 'pdf';
    case CanvasDocType.html:
      return 'html';
    case CanvasDocType.code:
      return canvasExportExtension(type, language);
  }
}

String _formatLabel(String format) => switch (format) {
      'pdf' => 'PDF',
      'md' => 'Markdown',
      'txt' => 'TXT',
      'html' => 'HTML',
      'csv' => 'CSV',
      'pptx' => 'PPTX',
      _ => format.toUpperCase(),
    };

/// Добавка к скрипту «Создание документа», когда запрос файла
/// распознан: файл собирает приложение, модель не изображает
/// готовый файл и не обещает формат, которого приложение не умеет.
String fileIntentInstructionNote(
  String format, {
  String contentType = '',
}) {
  final f = format.trim().toLowerCase();
  // L59-1: поиск и источники держатся темы документа, а не
  // формата файла: модель нахватала источников про автономные
  // PDF-инструменты и вставила «Примечание о подготовке PDF»
  // после источников по теме (живой PDF Tedd).
  const topicNote = ' Если пользуешься поиском, ищи и приводи '
      'источники только по теме документа: не ищи и не цитируй '
      'источники о подготовке и формате файла (как собрать PDF, '
      'HTML или Markdown, автономные инструменты, серверы и CDN, '
      'редактирование файлов), если только сама тема документа не '
      'об этом. Служебных примечаний о подготовке файла '
      '(«Примечание о подготовке PDF» и подобных) и объяснений, '
      'как собран файл, в документ не пиши.';
  if (f == 'docx' || f == 'xlsx') {
    final label = f.toUpperCase();
    final typed = DocumentContentType.fromId(contentType) ??
        switch (f) {
          'xlsx' => DocumentContentType.table,
          _ => DocumentContentType.document,
        };
    // Честный список именно этого типа, а не общий для всех.
    final available = switch (typed) {
      DocumentContentType.document => 'PDF, Markdown, TXT',
      DocumentContentType.html => 'HTML, PDF',
      DocumentContentType.presentation => 'PPTX, PDF слайдами',
      DocumentContentType.table => 'CSV, PDF',
      DocumentContentType.code => 'файл с расширением языка, TXT, PDF',
    };
    return '\n\nПользователь просил формат $label, но приложение '
        'пока не собирает такие файлы: верни обычный документ по '
        'правилам выше, приложение честно предложит доступные '
        'форматы ($available). Не обещай готовый $label, '
        'не пиши ссылок на скачивание и не изображай вложенный файл.'
        '$topicNote';
  }
  if (f == 'pptx') {
    return '\n\nПриложение само соберёт PPTX из твоего текста '
        'слайдов (заметки докладчика — в заметки слайдов) и '
        'покажет карточку файла в чате; альбомный PDF слайдами '
        'доступен сменой формата. Не пиши ссылок на скачивание, '
        'не изображай вложенный файл и не упоминай base64.$topicNote';
  }
  if (f == 'pdf') {
    final typed = DocumentContentType.fromId(contentType);
    final what = typed == DocumentContentType.presentation
        ? 'альбомный PDF слайдами, слайд на страницу,'
        : 'готовый PDF-файл';
    return '\n\nПриложение само соберёт $what из твоего '
        'документа и покажет карточку файла в чате. Не пиши ссылок '
        'на скачивание, не изображай вложенный файл и не упоминай '
        'base64.$topicNote';
  }
  if (f == 'csv') {
    return '\n\nПриложение само соберёт CSV из твоей таблицы и '
        'покажет карточку файла в чате. Не пиши ссылок на '
        'скачивание и не изображай вложенный файл.$topicNote';
  }
  return '\n\nПриложение само упакует твой документ в готовый файл '
      '(${_formatLabel(f)}) и покажет карточку файла в чате. '
      'Не пиши ссылок на скачивание, не изображай вложенный файл '
      'и не упоминай base64.$topicNote';
}

/// L68: название чата для документа — из темы, а не из запроса
/// «Сделай пдф про…» (внешний макет, принят Tedd). «Сделай пдф
/// про криспр» -> «Криспр», «Презентация про историю Рима» ->
/// «История Рима». Тему выделить не удалось — пустая строка,
/// вызывающий оставляет прежнее название; существующие чаты
/// задним числом не переименовываются.
String documentChatTitleFromRequest(String request) {
  var text = request.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (text.isEmpty) return '';
  text = text.replaceAll(RegExp(r'[.!?]+$'), '').trim();
  final lower = _normalize(text);
  // «… про/о/об/на тему/по теме X» — тема после предлога.
  final topicMatch = RegExp(
    r'(?:^|\s)(?:на тему|по теме|про|об|о)\s+(.+)$',
  ).firstMatch(lower);
  String topic;
  if (topicMatch != null) {
    topic = text.substring(topicMatch.start + topicMatch.group(0)!.length -
        topicMatch.group(1)!.length);
  } else {
    // Без предлога: срезаем глагол создания и слова формата/типа
    // в начале, остаток — тема («Сделай документ История Рима»).
    topic = text.replaceFirst(
      RegExp(
        r'^(сдела[а-я]*|созда[а-я]*|подготов[а-я]*|напиш[а-я]*|'
        r'собер[а-я]*|состав[а-я]*|сгенерир[а-я]*|make|create|'
        r'prepare|write)\s+',
        caseSensitive: false,
      ),
      '',
    );
    topic = topic.replaceFirst(
      RegExp(
        r'^(pdf|пдф|docx|word|ворд[а-я]*|xlsx|excel|эксел[а-я]*|'
        r'pptx|csv|html|хтмл|markdown|маркдаун|txt|документ[а-я]*|'
        r'файл[а-я]*|презентаци[а-я]*|таблиц[а-я]*|стать[а-я]*|'
        r'доклад[а-я]*|отч[её]т[а-я]*)\s+',
        caseSensitive: false,
      ),
      '',
    );
    if (topic == text) return '';
  }
  topic = topic.trim().replaceAll(RegExp(r'^[«"“]|[»"”]$'), '').trim();
  if (topic.length < 3) return '';
  // Тема не должна быть самим служебным словом.
  if (RegExp(r'^(документ|файл|презентация|таблица)$',
          caseSensitive: false)
      .hasMatch(topic)) {
    return '';
  }
  topic = topic[0].toUpperCase() + topic.substring(1);
  return topic.length > 40 ? '${topic.substring(0, 40)}…' : topic;
}
