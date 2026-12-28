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

/// Распознанный запрос файла. [format] — 'pdf', 'md', 'txt', 'html',
/// пока не собираемые 'docx'/'xlsx'/'pptx' (документ всё равно
/// создаётся, карточка честно предложит доступные форматы) или
/// 'file' — готовый файл без названного формата (формат выберет
/// приложение по типу документа: markdown → PDF, HTML → .html,
/// код → файл с расширением языка).
class FileIntent {
  final String format;
  const FileIntent(this.format);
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
  'pptx': RegExp('$_pre(pptx|powerpoint|презентаци[а-я]*)$_post'),
  'html': RegExp('$_pre(html|хтмл)$_post'),
  'md': RegExp('$_pre(markdown|маркдаун)$_post'),
  'txt': RegExp('$_pre(txt|текстов[а-я]*\\s+файл[а-я]*)$_post'),
};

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
  if (explicit != null) return FileIntent(explicit);
  if (_genericFileRe.hasMatch(t) && !_reviewRe.hasMatch(t)) {
    return const FileIntent('file');
  }
  return null;
}

/// Форматы, которые приложение честно собирает из документа этого
/// типа, в порядке показа в листе выбора. L42: HTML в PDF теперь
/// собирается настоящей печатью страницы WebView локально (решение
/// Tedd: HTML модели не вырезать, дать перевод в PDF одним кликом),
/// а не выдачей исходника за PDF.
List<String> availableGeneratedFormats(CanvasDocType type, String language) {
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

/// Собирается ли запрошенный формат из документа этого типа.
/// 'file' (формат не назван) собирается всегда — формат выберет
/// [resolveGeneratedFormat]. DOCX/XLSX/PPTX в этом срезе не
/// собираются ни из какого типа.
bool isSupportedGeneratedFormat(
  String format,
  CanvasDocType type,
  String language,
) {
  final f = format.trim().toLowerCase();
  if (f == 'file') return true;
  final normalized = f == 'markdown' ? 'md' : f;
  return availableGeneratedFormats(type, language).contains(normalized);
}

/// Конкретный формат файла по запросу и типу документа.
String resolveGeneratedFormat(
  String requested,
  CanvasDocType type,
  String language,
) {
  final f = requested.trim().toLowerCase();
  if (f == 'markdown') return 'md';
  if (f != 'file') return f;
  switch (type) {
    case CanvasDocType.markdown:
      return 'pdf';
    case CanvasDocType.html:
      return 'html';
    case CanvasDocType.code:
      return canvasExportExtension(type, language);
  }
}

/// Добавка к скрипту «Создание документа», когда запрос файла
/// распознан: файл собирает приложение, модель не изображает
/// готовый файл и не обещает формат, которого приложение не умеет.
String fileIntentInstructionNote(String format) {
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
  if (f == 'docx' || f == 'xlsx' || f == 'pptx') {
    final label = f.toUpperCase();
    return '\n\nПользователь просил формат $label, но приложение '
        'пока не собирает такие файлы: верни обычный документ по '
        'правилам выше, приложение честно предложит доступные '
        'форматы (PDF, Markdown, TXT). Не обещай готовый $label, '
        'не пиши ссылок на скачивание и не изображай вложенный файл.'
        '$topicNote';
  }
  if (f == 'pdf') {
    return '\n\nПриложение само соберёт готовый PDF-файл из твоего '
        'документа и покажет карточку файла в чате. Не пиши ссылок '
        'на скачивание, не изображай вложенный файл и не упоминай '
        'base64.$topicNote';
  }
  return '\n\nПриложение само упакует твой документ в готовый файл '
      'и покажет карточку файла в чате. Не пиши ссылок на '
      'скачивание, не изображай вложенный файл и не упоминай base64.'
      '$topicNote';
}
