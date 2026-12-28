// Copyright (c) 2026 Minkail. All rights reserved.

import 'canvas_document.dart';
import 'document_types.dart' show normalizeDocumentMarkdown;
import 'presentation_slides.dart'
    show normalizePresentationEditText;

/// Canvas v1: контракт правки документа моделью.
///
/// Экран Canvas не знает про провайдеров: он зовёт [CanvasEditRunner],
/// который собирает chat_screen из текущего подключения, модели и
/// настроек существующими сервисами (ChatService.sendMessageResult).
/// В тестах runner подменяется фейком — живая модель в CI не зовётся.

class CanvasEditRequest {
  /// Инструкция пользователя: «короче и жёстче», «переведи» и т.п.
  final String instruction;

  final CanvasDocType type;
  final String language;

  /// L60: тип содержимого при создании ('' — обычный документ):
  /// правка сохраняет структуру типа (слайды, таблица, статичный
  /// HTML без скриптов).
  final String contentType;
  final String title;

  /// Весь текущий текст документа (для правки целиком и контекста).
  final String documentText;

  /// Выделенный фрагмент; null — инструкция применяется ко всему
  /// документу.
  final String? fragment;

  /// L40: несколько выделенных участков одной общей инструкцией.
  /// Непустой список важнее [fragment]: один запрос, фрагменты
  /// пронумерованы разделителями, дифф по каждому.
  final List<CanvasFragment> fragments;

  const CanvasEditRequest({
    required this.instruction,
    required this.type,
    required this.language,
    this.contentType = '',
    required this.title,
    required this.documentText,
    this.fragment,
    this.fragments = const <CanvasFragment>[],
  });

  bool get isFragment => fragment != null;
  bool get isMultiFragment => fragments.isNotEmpty;
}

/// Один выделенный участок документа для мультиправки L40:
/// диапазон в тексте на момент добавления и сам текст участка
/// для сверки перед применением.
class CanvasFragment {
  final int start;
  final int end;
  final String text;

  const CanvasFragment({
    required this.start,
    required this.end,
    required this.text,
  });

  /// Короткое начало для чипа над полем инструкции.
  String get excerpt {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 28 ? flat : '${flat.substring(0, 28)}…';
  }
}

const int kCanvasMaxFragments = 10;
const int kCanvasMaxFragmentsChars = 60000;

/// Проверка добавления фрагмента: null — можно, иначе честная
/// причина отказа для снека. Пересечения и дубли не добавляются:
/// применение по диапазонам с пересечением испортило бы текст.
String? validateCanvasFragment(
  List<CanvasFragment> existing,
  CanvasFragment candidate,
) {
  if (candidate.text.trim().isEmpty || candidate.end <= candidate.start) {
    return 'Выделите текст фрагмента.';
  }
  if (existing.length >= kCanvasMaxFragments) {
    return 'Больше $kCanvasMaxFragments фрагментов за раз нельзя.';
  }
  for (final f in existing) {
    if (f.start == candidate.start && f.end == candidate.end) {
      return 'Этот фрагмент уже добавлен.';
    }
    if (candidate.start < f.end && f.start < candidate.end) {
      return 'Фрагмент пересекается с уже добавленным.';
    }
  }
  final total = existing.fold<int>(0, (sum, f) => sum + f.text.length) +
      candidate.text.length;
  if (total > kCanvasMaxFragmentsChars) {
    return 'Фрагменты слишком большие суммарно '
        '(больше $kCanvasMaxFragmentsChars симв.).';
  }
  return null;
}

/// Строгий разбор ответа мультиправки: ровно [count] блоков
/// <<<FRAGMENT N>>> ... <<<END FRAGMENT N>>> по порядку, вне
/// блоков только пробелы, каждый блок непустой. Любое
/// несовпадение — null, документ не трогается.
List<String>? parseCanvasMultiEditResult(String raw, int count) {
  final re = RegExp(
    r'<<<FRAGMENT (\d+)>>>\s*([\s\S]*?)\s*<<<END FRAGMENT \1>>>',
  );
  final matches = re.allMatches(raw).toList();
  if (matches.length != count) return null;
  var cursor = 0;
  final out = <String>[];
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    if (raw.substring(cursor, m.start).trim().isNotEmpty) return null;
    if (int.parse(m.group(1)!) != i + 1) return null;
    final text = m.group(2)!.trim();
    if (text.isEmpty) return null;
    out.add(text);
    cursor = m.end;
  }
  if (raw.substring(cursor).trim().isNotEmpty) return null;
  return out;
}

/// Применяет принятые замены фрагментов к текущему тексту по
/// диапазонам с конца документа. Фрагмент, чей текст по диапазону
/// больше не совпадает (документ изменился), честно пропускается
/// и попадает в skipped, остальные применяются.
({String text, List<int> skipped}) applyCanvasFragments({
  required String currentText,
  required List<CanvasFragment> fragments,
  required List<String> replacements,
  required Set<int> accepted,
}) {
  final order = accepted.toList()
    ..sort((a, b) => fragments[b].start.compareTo(fragments[a].start));
  var text = currentText;
  final skipped = <int>[];
  for (final i in order) {
    final f = fragments[i];
    if (f.start < 0 ||
        f.end > text.length ||
        text.substring(f.start, f.end) != f.text) {
      skipped.add(i);
      continue;
    }
    text = text.substring(0, f.start) + replacements[i] + text.substring(f.end);
  }
  skipped.sort();
  return (text: text, skipped: skipped);
}

class CanvasEditOutcome {
  /// Новый текст фрагмента (или всего документа при правке целиком),
  /// уже без обёртки ```, если модель её добавила.
  final String text;

  /// Готовая строка стоимости как в чате («≈ 0,43 ₽ · 1714 ток.»);
  /// '' — провайдер стоимость не сообщил, выдумывать нечего.
  final String costLabel;

  const CanvasEditOutcome({required this.text, this.costLabel = ''});
}

typedef CanvasEditRunner = Future<CanvasEditOutcome> Function(
    CanvasEditRequest request);

/// Сообщения запроса правки. Модель обязана вернуть ТОЛЬКО новый
/// текст: без пояснений, без ограждения ```, без повтора инструкции.
/// Для фрагмента отправляется сам фрагмент и краткий контекст типа
/// документа, а не весь документ: дешевле и модель не переписывает
/// лишнее. Граница v1 честная: далёкий контекст документа модель
/// при фрагментной правке не видит.
List<Map<String, dynamic>> buildCanvasEditMessages(CanvasEditRequest req) {
  final kind = switch (req.contentType) {
    'presentation' => 'презентацию слайдами (## Слайд N, тезисы списком, '
        'заметки докладчика строкой «Заметка:»)',
    'table' => 'таблицу данных (markdown-таблица, числа числами, '
        'неизвестное пустой ячейкой, а не нулём)',
    'html' => 'статичную HTML-страницу без JavaScript и внешних '
        'ресурсов',
    'code' => 'один файл кода',
    'document' => 'текстовый документ (структура по назначению, '
        'списки пунктами, таблицы с пустыми строками вокруг)',
    _ => switch (req.type) {
    CanvasDocType.html => 'HTML-документ',
    CanvasDocType.code =>
      req.language.isEmpty ? 'код' : 'код на языке ${req.language}',
      CanvasDocType.markdown => 'markdown-документ',
    },
  };
  // L62: правка презентации держит структуру слайда и короткие
  // подписи источников (живой тест #1082: модель вернула тезисы
  // с полными URL в скобках, слайды стали обрывками).
  final presentationNote = req.contentType == 'presentation'
      ? ' Это презентация: сохраняй структуру слайда — заголовок '
          '«## Слайд N. …» (если он был во фрагменте; если даны '
          'только тезисы, заголовок не добавляй), тезисы списком '
          'каждый с новой строки через «- », заметку докладчика '
          'отдельной строкой «Заметка: …» после списка, а не '
          'внутри тезисов. Текст '
          'тезисов не срезай и не склеивай в абзац. Ссылки на '
          'слайде — только короткой подписью markdown-ссылкой '
          '[nature.com](полный адрес): голый полный URL и запись '
          '«домен (https://…)» в тезисе запрещены; приложение '
          'покажет на слайде подпись, а полный адрес соберёт в '
          'слайд источников в конце, адрес не потеряется. Ссылки '
          'и DOI не выдумывай: только те, что были во фрагменте '
          'или реально даны поиском.'
      : '';
  // L63: правка документа не возвращает ссылки-домены в абзацы
  // (живой тест #1084, версия 2 с pmc.ncbi.nlm.nih.gov в тексте):
  // в тексте номер [1], полные адреса — «Источники» в конце.
  final documentNote = req.type == CanvasDocType.markdown &&
          req.contentType != 'presentation'
      ? ' Ссылки-домены и полные адреса в абзацах не пиши: в '
          'тексте только номер источника [1], [2], а полные '
          'адреса — списком «## Источники» в конце документа, '
          'без дублей и выдуманных адресов. Уже стоящие [1] в '
          'тексте сохраняй.'
      : '';
  if (req.isMultiFragment) {
    final system = 'Ты редактируешь $kind «${req.title}» в Canvas. '
        'Дано ${req.fragments.length} фрагментов одного документа и одна '
        'общая инструкция. Перепиши каждый фрагмент по инструкции и верни '
        'ТОЛЬКО переписанные фрагменты в том же порядке, каждый строго '
        'между разделителями <<<FRAGMENT N>>> и <<<END FRAGMENT N>>>, '
        'где N — номер фрагмента. Без пояснений, без ограждения ```, '
        'без текста вне разделителей. Сохраняй формат, язык и разметку '
        'каждого фрагмента, если инструкция не требует обратного.'
        '$presentationNote$documentNote';
    final buf = StringBuffer('Инструкция: ${req.instruction}\n');
    for (var i = 0; i < req.fragments.length; i++) {
      buf.write('\n<<<FRAGMENT ${i + 1}>>>\n'
          '${req.fragments[i].text}\n'
          '<<<END FRAGMENT ${i + 1}>>>\n');
    }
    return <Map<String, dynamic>>[
      <String, dynamic>{'role': 'system', 'content': system},
      <String, dynamic>{'role': 'user', 'content': buf.toString()},
    ];
  }
  final system = 'Ты редактируешь $kind «${req.title}» в Canvas. '
      'Верни ТОЛЬКО новый текст ${req.isFragment ? 'фрагмента' : 'документа'} '
      'целиком: без пояснений, без ограждения ```, без повтора инструкции '
      'и без служебных пометок. Сохраняй формат, язык и разметку исходника, '
      'если инструкция не требует обратного. Ничего не добавляй от себя '
      'сверх инструкции.$presentationNote$documentNote';
  final user = req.isFragment
      ? 'Инструкция: ${req.instruction}\n\n'
          'Фрагмент документа, который нужно переписать:\n'
          '<<<\n${req.fragment}\n>>>'
      : 'Инструкция: ${req.instruction}\n\n'
          'Документ целиком:\n<<<\n${req.documentText}\n>>>';
  return <Map<String, dynamic>>[
    <String, dynamic>{'role': 'system', 'content': system},
    <String, dynamic>{'role': 'user', 'content': user},
  ];
}

/// Нормализация ответа модели: обрезка пробелов по краям и снятие
/// обёртки ``` для кода/HTML и правки целиком. Для markdown-фрагмента
/// ограждение может быть содержимым, его не трогаем.
String normalizeCanvasEditResult(CanvasEditRequest req, String raw) {
  // Мультиответ с разделителями не трогаем: его строго разбирает
  // parseCanvasMultiEditResult на экране Canvas.
  if (req.isMultiFragment) {
    var multi = raw.trim();
    if (req.contentType == 'presentation') {
      multi = multi.replaceAllMapped(
        RegExp(r'(<<<FRAGMENT \d+>>>)([\s\S]*?)(<<<END FRAGMENT \d+>>>)'),
        (m) => '${m.group(1)}\n'
            '${normalizePresentationEditText(m.group(2)!)}\n'
            '${m.group(3)}',
      );
    }
    return multi;
  }
  var text = raw.trim();
  if (req.contentType == 'presentation') {
    text = normalizePresentationEditText(text);
  }
  final stripFence = req.type != CanvasDocType.markdown || !req.isFragment;
  if (stripFence) text = stripWrappingFence(text);
  // L63: правка документа целиком — та же нормализация, что при
  // создании: домены из абзацев уходят, адреса списком в конце.
  // Фрагмент нормализует экран Canvas после применения к целому
  // документу (список источников живёт не во фрагменте).
  if (req.type == CanvasDocType.markdown &&
      req.contentType != 'presentation' &&
      !req.isFragment) {
    text = normalizeDocumentMarkdown(text);
  }
  return text;
}
