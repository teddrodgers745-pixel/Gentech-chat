// Copyright (c) 2026 Minkail. All rights reserved.

// L60-document-types: типы содержимого документа и длина словами
// (Tedd, 2026-12-28, скрипты по типам + правки Астры).
//
// Тип содержимого, формат сохранения и объём разделены: тип
// задаётся при создании (чипы «Создание документа» либо явный
// запрос в обычном чате) и определяет структуру и скрипт модели;
// формат выбирается потом в Canvas/просмотрщике из честного списка
// для этого типа и тип не ломает; длина задаётся словами/тезисами,
// а не страницами. Явный объём в задании пользователя приоритетнее
// чипа длины. Каталожный max_tokens при этом не режется: длину
// управляет инструкция, а не лимит вывода (L59).

/// Тип содержимого создаваемого документа.
enum DocumentContentType {
  document('document', 'Документ'),
  html('html', 'HTML'),
  presentation('presentation', 'Презентация'),
  table('table', 'Таблица'),
  code('code', 'Код');

  const DocumentContentType(this.id, this.label);
  final String id;
  final String label;

  static DocumentContentType? fromId(String? raw) {
    final id = (raw ?? '').trim().toLowerCase();
    for (final t in values) {
      if (t.id == id) return t;
    }
    return null;
  }
}

/// L61+L63: главный формат типа в перечне окошка — одним понятным
/// форматом без слэшей (Tedd, живой тест #1084: «HTML/PDF»,
/// «PPTX/PDF» в перечне непонятны). Второй формат — смена формата
/// потом в Canvas, в перечне типов он не показывается: документ —
/// PDF, HTML — HTML, презентация — PPTX, таблица — CSV, код —
/// файл кода.
String documentTypeResultLabel(DocumentContentType type) => switch (type) {
      DocumentContentType.document => 'PDF',
      DocumentContentType.html => 'HTML',
      DocumentContentType.presentation => 'PPTX',
      DocumentContentType.table => 'CSV',
      DocumentContentType.code => 'файл кода',
    };

/// L62: короткая подпись закрытого чипа типа — только формат
/// итога («Тип: PDF», «Тип: PPTX»), без длинного «Документ · PDF»
/// (Tedd, живой тест #1082). Подробности — внутри окошка выбора.
String documentTypeShortLabel(DocumentContentType type) => switch (type) {
      DocumentContentType.document => 'PDF',
      DocumentContentType.html => 'HTML',
      DocumentContentType.presentation => 'PPTX',
      DocumentContentType.table => 'CSV',
      DocumentContentType.code => 'Код',
    };

/// L62: формат файла, который приложение собирает само сразу
/// после создания документа выбранного типа, если пользователь
/// не назвал другой формат словами. Документ — PDF (раньше тип
/// «Документ» из автосборки выпадал и карточка честно писала
/// «Файл ещё не собран» до ручной кнопки — живой тест #1082),
/// презентация — PPTX, таблица — CSV, HTML — HTML, код — 'file'
/// (расширение по языку кода решает resolveGeneratedFormat).
String documentTypeDefaultFileFormat(DocumentContentType type) =>
    switch (type) {
      DocumentContentType.document => 'pdf',
      DocumentContentType.html => 'html',
      DocumentContentType.presentation => 'pptx',
      DocumentContentType.table => 'csv',
      DocumentContentType.code => 'file',
    };

/// Длина документа. Словами для текста, слайдами для презентации;
/// для таблицы и кода объём задаёт задача, длина — степень
/// подробности, а не страницы.
enum DocumentLength {
  brief('brief', 'Кратко'),
  normal('normal', 'Обычно'),
  detailed('detailed', 'Подробно');

  const DocumentLength(this.id, this.label);
  final String id;
  final String label;

  static DocumentLength fromId(String? raw) {
    final id = (raw ?? '').trim().toLowerCase();
    for (final l in values) {
      if (l.id == id) return l;
    }
    return DocumentLength.normal;
  }
}

/// Строка объёма для скрипта. Явный объём пользователя (число слов,
/// слайдов, строк, «на одну страницу» и т.п.) всегда важнее чипа:
/// чип — умолчание, а не приказ спорить с заданием.
String documentLengthInstruction(
  DocumentContentType type,
  DocumentLength length,
) {
  final base = switch (type) {
    DocumentContentType.document || DocumentContentType.html =>
      switch (length) {
        DocumentLength.brief =>
          'Объём: кратко, примерно 300–600 слов видимого текста, '
              'только главное, без воды.',
        DocumentLength.normal =>
          'Объём: обычно, примерно 800–1500 слов видимого текста, '
              'полная структура, примеры по делу.',
        DocumentLength.detailed =>
          'Объём: подробно, примерно 2000–3500 слов видимого '
              'текста, глубокий разбор с примерами и источниками, '
              'если они уместны.',
      },
    DocumentContentType.presentation => switch (length) {
        DocumentLength.brief => 'Объём: кратко, 5–7 слайдов.',
        DocumentLength.normal => 'Объём: обычно, 8–12 слайдов.',
        DocumentLength.detailed => 'Объём: подробно, 13–20 слайдов.',
      },
    DocumentContentType.table => switch (length) {
        DocumentLength.brief =>
          'Объём задаёт задача, а не страницы: кратко — только '
              'главные строки и колонки, без лишних разрезов.',
        DocumentLength.normal =>
          'Объём задаёт задача, а не страницы: обычно — все '
              'строки и колонки, нужные для ответа на задание.',
        DocumentLength.detailed =>
          'Объём задаёт задача, а не страницы: подробно — полные '
              'данные, итоги и примечания о допущениях, если они '
              'осмысленны.',
      },
    DocumentContentType.code => switch (length) {
        DocumentLength.brief =>
          'Объём задаёт задача, а не страницы: кратко — минимальная '
              'рабочая версия без лишних возможностей.',
        DocumentLength.normal =>
          'Объём задаёт задача, а не страницы: обычно — полная '
              'рабочая версия по заданию.',
        DocumentLength.detailed =>
          'Объём задаёт задача, а не страницы: подробно — полная '
              'версия с обработкой ошибок и краевых случаев, которые '
              'реально следуют из задания.',
      },
  };
  return '$base Если пользователь в задании явно назвал другой '
      'объём (число слов, слайдов, строк, страниц, «коротко», '
      '«подробно» и т.п.), слушай задание, а не этот объём. '
      'Не превышай объём ради объёма: плотность важнее длины.';
}

const String _commonInstruction =
    'Ты создаёшь готовый документ, а не ответ в чате. Приложение '
    'само соберёт файл из твоего текста и покажет пользователю '
    'карточку документа. Верни только его, один цельный готовый '
    'документ: '
    'без вступлений '
    'вроде «вот документ», без объяснений до и после него и без '
    'вопросов после.\n'
    'Правила для всех типов:\n'
    '- Один цельный готовый документ по заданию. Не дроби результат '
    'на несколько файлов и не описывай, что можно было бы добавить.\n'
    '- Никаких преамбул вида «я не могу прикрепить файл», '
    '«сохраните код ниже», никаких инструкций по ручной конвертации '
    'и никаких примечаний о подготовке файла, инструментах, '
    'серверах, CDN и редактировании форматов. Служебных примечаний '
    'о подготовке файла не пиши. Ссылок на скачивание '
    'не пиши и вложенный файл не изображай.\n'
    '- Поиск: источники только по теме документа, никогда по '
    'формату файла, если только сама тема документа не об этом '
    'формате. Источники только реальные, из поиска: DOI и URL не '
    'выдумывай, случайный источник утверждению не присваивай, '
    'список источников ради списка не делай. Голый домен без '
    'адреса (например, просто nature.com) запрещён: либо полная '
    'ссылка на конкретную страницу, либо честно без ссылки. '
    'Ссылки-домены в абзацах не пиши: в тексте только номер '
    'источника [1], [2], а полные адреса — списком «Источники» '
    'в конце документа, без дублей.\n'
    '- Язык документа — язык задания пользователя. Термины поясняй '
    'при первом употреблении, английские вставки только там, где '
    'это термин или название.\n'
    '- Не выдумывай факты, цифры, цитаты и ссылки. Не уверен — '
    'честно отметь неопределённость одной фразой, а не заполняй '
    'пробел выдумкой.\n'
    '- Если задание настолько неоднозначно, что документ получится '
    'не о том без ключевого факта, документ не создавай: ответь '
    'одной строкой, начинающейся ровно с «УТОЧНЕНИЕ:», и задай один '
    'главный вопрос. В остальных случаях не спрашивай, а делай.';

String _typeInstruction(DocumentContentType type) => switch (type) {
      DocumentContentType.document =>
        'Тип: текстовый документ. Формат ответа — структурированный '
            'markdown без кодового ограждения, приложение напечатает '
            'его в PDF своим шаблоном и сможет сохранить как '
            'Markdown/TXT. Стилей, HTML и CSS не пиши, вёрстка на '
            'стороне приложения.\n'
            'Структура — по назначению документа, а не формальный '
            'шаблон ради шаблона:\n'
            '- # Заголовок документа, один, по теме, без служебных '
            'слов.\n'
            '- Аналитический/обзорный документ: ## Краткий вывод '
            '(3–6 предложений, главный ответ сразу), разделы по '
            'теме, заключение. Письмо — как письмо, инструкция — '
            'шагами по порядку, резюме — по разделам резюме, '
            'договор — по пунктам договора. Формальные разделы без '
            'необходимости не добавляй: письму не нужен «Краткий '
            'вывод», инструкции не нужно «Заключение».\n'
            '- Заголовок не оставляй пустым, под каждым есть текст. '
            'Абзацы по 3–6 предложений, одна мысль — одно '
            'предложение. Жирным только ключевые термины.\n'
            'Списки:\n'
            '- Перечисление только списком, каждый пункт с новой '
            'строки через «- » или «1. ». Никогда не пиши '
            'перечисление одной строкой через точку с запятой.\n'
            '- Пункт списка короткий, одна мысль; длинное пояснение '
            'выноси в абзац.\n'
            'Таблицы:\n'
            '- Настоящая markdown-таблица, пустая строка до таблицы '
            'и после неё. Заголовок раздела никогда не ставь внутрь '
            'таблицы и не склеивай с ней.\n'
            '- Для PDF предпочитай 3–4 колонки; широкую таблицу дели '
            'по смыслу на две или превращай часть данных в список. '
            'Ячейки короткие, до 6–8 слов; длинный текст в ячейку '
            'не клади, выноси в абзац до или после таблицы.\n'
            '- Числа в таблице с единицами измерения в заголовке '
            'колонки. Все строки таблицы — одинаковое число ячеек.\n'
            'Источники, если был поиск или тема научная/новостная: '
            'раздел ## Источники в конце, каждый источник полной '
            'ссылкой https://… на конкретную статью/страницу или '
            'DOI вида 10.xxxx/…, в тексте ссылки по номерам [1], '
            '[2] в порядке списка. Формулы и обозначения пиши '
            'текстом, если задание не просило иное.',
      DocumentContentType.html =>
        'Тип: статическая HTML-страница. Формат ответа — один '
            'полный самодостаточный HTML-документ в блоке ```html: '
            'приложение покажет его как страницу и сможет '
            'напечатать в PDF. Формат сохранения потом выбирает '
            'пользователь (HTML или PDF), содержание от этого не '
            'меняется.\n'
            'Требования:\n'
            '- Статичная страница: JavaScript не пиши и интерактив '
            'не обещай — скрипты в документе всё равно не '
            'выполняются. Интерактивные мини-приложения, игры и '
            'калькуляторы этим типом не делаются; если задание '
            'требует именно интерактива, честно скажи об этом '
            'одной строкой УТОЧНЕНИЕ: и предложи статичную '
            'страницу по теме.\n'
            '- Один автономный файл без CDN: весь CSS в <style> '
            'внутри файла, никаких внешних шрифтов, библиотек, '
            'картинок и ссылок на ресурсы — страница работает '
            'офлайн. Безопасные встроенные SVG и обычные ссылки '
            'https://… на страницы разрешены.\n'
            '- Структура по назначению, как у текстового документа: '
            'аналитической странице — краткий вывод и заключение, '
            'письму/инструкции/резюме — их собственная структура, '
            'формальные разделы без необходимости не добавляй.\n'
            '- Адаптивность под телефон: ширина не фиксированная в '
            'миллиметрах, max-width в px или %, текст не уезжает за '
            'экран, широкие таблицы прокручиваются внутри своего '
            'блока, а не ломают страницу.\n'
            '- Печать A4 без двойных полей: поля задаёт только '
            '@page, не дублируй их отступами документа и шириной '
            '210мм. Заголовки не отрываются от следующего абзаца, '
            'строки таблиц не режутся между страницами, шапка '
            'таблицы — настоящий <thead> и повторяется.\n'
            '- Дизайн спокойный и читаемый: один акцентный цвет, '
            'достаточный контраст, шрифт системный, основной текст '
            'не меньше 16px на экране. Списки настоящими <ul>/<ol> '
            '(перечисление не одной строкой через точку с '
            'запятой), таблицы настоящими <table> с <thead>, для '
            'печати предпочитай 3–4 колонки.\n'
            '- Источники полными ссылками на конкретные страницы, '
            'голый домен без адреса запрещён.',
      DocumentContentType.presentation =>
        'Тип: презентация слайдами текстом. Формат ответа — '
            'markdown без кодового ограждения, приложение соберёт '
            'PPTX и альбомный PDF, слайд на страницу, заметки '
            'докладчика попадут в заметки слайдов PPTX, а не на '
            'слайды.\n'
            'Структура каждого слайда:\n'
            '- ## Слайд N. Заголовок слайда\n'
            '- 3–5 тезисов списком, каждый тезис одна строка до 12 '
            'слов, каждый пункт с новой строки.\n'
            '- Заметка докладчика одной строкой после списка, '
            'начиная с «Заметка:», только если есть что сказать '
            'сверх тезисов.\n'
            'Правила:\n'
            '- Первый слайд титульный: название и подзаголовок '
            'одной строкой. Последний слайд — выводы и следующий '
            'шаг.\n'
            '- Один слайд — одна мысль; не влезает — дели на два '
            'слайда. Никаких абзацев текста на слайде, текст для '
            'чтения идёт в заметки.\n'
            '- Цифры крупно и с источником, если цифра ключевая. '
            'Ссылка на слайде — только короткой подписью '
            'markdown-ссылкой [nature.com](полный адрес): голый '
            'полный URL и запись «домен (https://…)» на слайде '
            'запрещены, тезис не срезай ради ссылки. Полные '
            'адреса источников собери последним слайдом '
            '«## Слайд N. Источники», каждый пункт — полная '
            'ссылка. Голый домен без адреса запрещён, ссылки и '
            'DOI не выдумывай.\n'
            '- Таблицы только маленькие, до 4 колонок и 6 строк, '
            'иначе список. Пустая строка до и после таблицы, '
            'заголовок слайда внутрь таблицы не ставь.',
      DocumentContentType.table =>
        'Тип: таблица данных. Формат ответа — markdown без '
            'кодового ограждения: сначала # Название таблицы, затем '
            'сама markdown-таблица. Приложение сохранит её в CSV и '
            'сможет напечатать в PDF; XLSX приложение не собирает и '
            'обещать его нельзя.\n'
            'Правила:\n'
            '- Первая строка таблицы — заголовки колонок, короткие, '
            'с единицами измерения: «Цена, ₽», «Срок, дни». Пустая '
            'строка до таблицы и после неё, заголовок внутрь '
            'таблицы не ставь. Все строки — одинаковое число '
            'ячеек.\n'
            '- Колонок столько, сколько требует задача: для '
            'Excel/CSV широкие таблицы допустимы, для печати в PDF '
            'предпочитай 3–4 колонки и дели широкую таблицу по '
            'смыслу, если это не ломает данные.\n'
            '- Одна строка данных — одна запись. В ячейке одно '
            'значение, без перечислений через запятую и без длинных '
            'предложений.\n'
            '- Числа пиши числами, без пробелов внутри и без текста '
            'вокруг: 12500, а не «около 12 500 руб.». Даты в '
            'формате ГГГГ-ММ-ДД. Неизвестное значение — пустая '
            'ячейка: неизвестное отдельно от нуля, ноль пиши только '
            'когда значение правда ноль, «нет данных» в каждую '
            'строку не пиши.\n'
            '- Итоги отдельной последней строкой «Итого», если '
            'итоги осмысленны.\n'
            '- После таблицы короткий блок «Примечания» списком, '
            'каждый пункт с новой строки: источники данных полными '
            'ссылками (голый домен запрещён), допущения, что не '
            'учтено. Без примечаний, если примечать нечего.\n'
            '- Данные не выдумывай. Если данных по заданию нет, '
            'честно скажи об этом одной строкой УТОЧНЕНИЕ: и '
            'предложи, что можно посчитать.',
      DocumentContentType.code =>
        'Тип: код, один файл. Формат ответа — один блок с '
            'указанием языка, приложение сохранит файл с '
            'расширением языка и сможет дать TXT/PDF.\n'
            'Правила:\n'
            '- Только код, без объяснений до и после. Пояснения '
            'комментариями внутри кода, коротко и по делу.\n'
            '- Первая строка комментария: что делает файл и как '
            'запустить.\n'
            '- Код рабочий целиком, без заглушек вида «... '
            'остальной код» и без TODO вместо реализации. Если '
            'задача большая, сделай минимальную рабочую версию и '
            'отметь это комментарием в начале.\n'
            '- Имена понятные, структура по функциям, обработка '
            'ошибок там, где ошибка реальна: ввод, файлы, сеть.\n'
            '- Никаких ключей, паролей и токенов в коде. Секреты '
            'только через переменные окружения, с комментарием, '
            'какую задать.\n'
            '- Зависимости перечисли комментарием в начале файла, '
            'если они нужны сверх стандартной библиотеки.',
    };

/// Полный скрипт создания документа выбранного типа и длины:
/// общий блок + скрипт типа + объём словами. Вшит в приложение,
/// пользователем не виден и не редактируется.
String buildDocumentInstruction(
  DocumentContentType type,
  DocumentLength length,
) =>
    '$_commonInstruction\n\n${_typeInstruction(type)}\n\n'
    '${documentLengthInstruction(type, length)}';

// ---------------------------------------------------------------------------
// Локальная проверка и нормализация markdown перед сборкой файла.
//
// Модель может вернуть таблицу без пустых строк вокруг, заголовок
// внутри таблицы, строки с разным числом ячеек, перечисление одной
// строкой через точку с запятой, источники голыми доменами и
// незакрытый блок кода (живой документ Хэйфлика #1076: таблица
// страниц 5–6, источники nature.com). Приложение чинит это локально
// и детерминированно, без нового платного запроса: нормализация
// приводит документ к собираемому виду, проверка честно называет
// оставшиеся проблемы. УТОЧНЕНИЕ в PDF не оформляется никогда.

final RegExp _fenceRe = RegExp(r'^\s*(```|~~~)');
final RegExp _headingRe = RegExp(r'^\s{0,3}(#{1,6})\s+\S');
final RegExp _separatorCellRe = RegExp(r'^:?-{3,}:?$');

bool _isTableSeparator(String line) {
  final cells = _splitTableRow(line);
  return cells.length >= 2 &&
      cells.every((c) => _separatorCellRe.hasMatch(c.trim()));
}

/// Ячейки строки markdown-таблицы. Экранированная \| не разделитель.
List<String> _splitTableRow(String line) {
  var t = line.trim();
  if (t.startsWith('|')) t = t.substring(1);
  if (t.endsWith('|') && !t.endsWith(r'\|')) {
    t = t.substring(0, t.length - 1);
  }
  final cells = <String>[];
  final buf = StringBuffer();
  for (var i = 0; i < t.length; i++) {
    final ch = t[i];
    if (ch == r'\' && i + 1 < t.length && t[i + 1] == '|') {
      buf.write('|');
      i++;
    } else if (ch == '|') {
      cells.add(buf.toString().trim());
      buf.clear();
    } else {
      buf.write(ch);
    }
  }
  cells.add(buf.toString().trim());
  return cells;
}

bool _looksLikeTableRow(String line) {
  final t = line.trim();
  return t.contains('|') && (t.startsWith('|') || t.contains(' | '));
}

/// Заголовок, застрявший внутри таблицы: строка вида
/// «| ## Сравнение подходов | | |» или заголовок между шапкой и
/// разделителем. Возвращает текст заголовка или null.
String? _headingInsideTableRow(String line) {
  if (!_looksLikeTableRow(line)) return null;
  final cells = _splitTableRow(line);
  final nonEmpty = cells.where((c) => c.isNotEmpty).toList();
  if (nonEmpty.length != 1) return null;
  final m = RegExp(r'^#{1,6}\s+(.+)$').firstMatch(nonEmpty.single);
  return m?.group(1)?.trim();
}

final RegExp _bareDomainRe = RegExp(
  r'(?<![\w@./-])((?:[a-z0-9-]+\.)+(?:com|org|net|ru|gov|edu|io|ai|'
  r'info|biz|me|co|uk|de|fr|jp|cn|su|рф))(?![\w/-])',
  caseSensitive: false,
);

bool _isSourceContextLine(String line, bool inSources) {
  if (inSources) return true;
  final t = line.toLowerCase();
  return t.contains('источник') ||
      t.contains('опубликован') ||
      t.contains('журнал') ||
      t.contains('в работе') ||
      t.contains('ссылк') ||
      t.contains('doi');
}

/// Голый домен в источнике: адрес не выдумываем. Строка-список из
/// одного домена честно помечается, домен в конце предложения после
/// двоеточия убирается вместе с двоеточием.
String _stripBareDomains(String line, bool inSources) {
  if (line.contains('http://') || line.contains('https://')) {
    return line;
  }
  // L61, контроль Хэйфлика #1079: голый doi.org вторым слайдом
  // презентации — пункт списка из одного домена и «Источник:
  // doi.org» убираются/помечаются в любом контексте, не только в
  // разделе источников: адрес не выдумываем.
  final labelled = RegExp(
    r'^(\s*(?:[-*+]|\d+[.)])\s*)?'
    r'(?:источник|source|ссылка|doi)\s*[:：—-]\s*'
    r'(?:[a-z0-9-]+\.)+'
    r'(?:com|org|net|ru|gov|edu|io|ai|info|biz|me|co|uk|de|fr|jp|cn|su|рф)'
    r'\s*\.?\s*$',
    caseSensitive: false,
  ).firstMatch(line);
  if (labelled != null) {
    return '${labelled.group(1) ?? ''}Источник: ссылка не указана';
  }
  if (!_isSourceContextLine(line, inSources)) {
    final only = RegExp(
      r'^(\s*(?:[-*+]|\d+[.)])\s*)?\(?'
      r'(?:[a-z0-9-]+\.)+'
      r'(?:com|org|net|ru|gov|edu|io|ai|info|biz|me|co|uk|de|fr|jp|cn|su|рф)'
      r'\)?\s*\.?\s*$',
      caseSensitive: false,
    ).firstMatch(line);
    if (only != null) {
      return '${only.group(1) ?? ''}Источник: ссылка не указана';
    }
    return line;
  }
  var out = line;
  // Пункт списка/строка целиком из домена.
  final only = RegExp(
    r'^(\s*(?:[-*+]|\d+[.)])\s*)((?:[a-z0-9-]+\.)+'
    r'(?:com|org|net|ru|gov|edu|io|ai|info|biz|me|co|uk|de|fr|jp|cn|su|рф))'
    r'\s*\.?\s*$',
    caseSensitive: false,
  ).firstMatch(out);
  if (only != null) {
    return '${only.group(1)}Источник: ссылка не указана';
  }
  out = out.replaceAllMapped(
    RegExp(
      r'\s*:\s*(?:[a-z0-9-]+\.)+'
      r'(?:com|org|net|ru|gov|edu|io|ai|info|biz|me|co|uk|de|fr|jp|cn|su|рф)'
      r'(?=\s*(?:\.|$))',
      caseSensitive: false,
    ),
    (_) => '',
  );
  out = out.replaceAllMapped(
    RegExp(
      r'\s+(?:[a-z0-9-]+\.)+'
      r'(?:com|org|net|ru|gov|edu|io|ai|info|biz|me|co|uk|de|fr|jp|cn|su|рф)'
      r'(?=\s*(?:\.|$))',
      caseSensitive: false,
    ),
    (_) => '',
  );
  return out;
}

/// Перечисление одной строкой → список пунктами. Только явные
/// случаи: «Входят: a; b; c.», «1. … 2. … 3. …», «• a • b • c».
/// Обычная проза с точками с запятой без вводного двоеточия и
/// короткие сегменты-предложения не трогаются.
List<String>? _oneLineListToItems(String line) {
  final t = line.trim();
  if (t.isEmpty ||
      t.startsWith('#') ||
      t.startsWith('- ') ||
      t.startsWith('* ') ||
      t.startsWith('>') ||
      _looksLikeTableRow(t)) {
    return null;
  }
  // Нумерованное перечисление одной строкой.
  final numbered = RegExp(r'(?:^|\s)(\d+)[.)]\s+').allMatches(t).toList();
  if (numbered.length >= 3 &&
      numbered.first.group(1) == '1' &&
      numbered[1].group(1) == '2') {
    final intro = t.substring(0, numbered.first.start).trim();
    final items = <String>[];
    for (var i = 0; i < numbered.length; i++) {
      final start = numbered[i].end;
      final end =
          i + 1 < numbered.length ? numbered[i + 1].start : t.length;
      final item = t.substring(start, end).trim();
      if (item.isEmpty || item.length > 220) return null;
      items.add('${i + 1}. $item');
    }
    return <String>[if (intro.isNotEmpty) intro, '', ...items];
  }
  // Буллеты одной строкой.
  if ('•'.allMatches(t).length >= 3) {
    final parts = t.split('•').map((s) => s.trim()).toList();
    final intro = parts.first;
    final items = parts.skip(1).where((s) => s.isNotEmpty).toList();
    if (items.length >= 3 && items.every((s) => s.length <= 220)) {
      return <String>[
        if (intro.isNotEmpty) intro,
        '',
        for (final item in items) '- $item',
      ];
    }
    return null;
  }
  // «Вводная часть: a; b; c.» — сегменты короткие, без своих
  // предложений внутри.
  final colon = t.indexOf(':');
  if (colon <= 0 || colon > 120) return null;
  final rest = t.substring(colon + 1).trim();
  if (!rest.contains(';')) return null;
  final segments = rest
      .split(';')
      .map((s) => s.trim().replaceAll(RegExp(r'\.$'), '').trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.length < 3) return null;
  if (segments.any((s) => s.length > 140 || s.contains('. '))) {
    return null;
  }
  final intro = t.substring(0, colon + 1).trim();
  return <String>[
    intro,
    '',
    for (var k = 0; k < segments.length; k++)
      '- ${segments[k]}${k == segments.length - 1 ? '.' : ';'}',
  ];
}


// ---------------------------------------------------------------------------
// L63: ссылки-домены в абзацах документа (Tedd, живой тест #1084:
// «…сенесценции (pmc.ncbi.nlm.nih.gov).Однако…» прямо в абзаце PDF
// после правки). Доменная ссылка из текста убирается, полный адрес
// собирается списком «Источники» в конце документа без дублей;
// адрес не выдумывается: голый домен без полного адреса никуда не
// превращается, а просто уходит из абзаца. Номер [1] в тексте
// сохраняется и указывает на тот же номер списка: существующий
// список источников задаёт нумерацию, новые адреса дописываются
// после него. Презентация сюда не ходит (collectSources: false):
// у неё короткие подписи на слайде и свой слайд источников (L62).

final RegExp _mdHttpLinkRe = RegExp(
  r'(?<!\!)\[([^\]]+)\]\((https?://(?:[^()\s]|\([^()\s]*\))*)\)',
);
final RegExp _bareHttpUrlRe = RegExp(r'https?://[^\s\]\)]+');
final RegExp _sourcesHeadingRe = RegExp(
  r'^\s{0,3}(#{1,6})\s+.*(?:источник|sources|references|литература)',
  caseSensitive: false,
);

String _urlKey(String url) {
  final clean = url.trim().replaceAll(RegExp(r'[.,;:!?]+$'), '');
  final uri = Uri.tryParse(clean);
  if (uri == null || uri.host.isEmpty) return clean.toLowerCase();
  var path = uri.path;
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  return '${uri.scheme.toLowerCase()}://$host$path'
      '${uri.hasQuery ? '?${uri.query}' : ''}';
}

String _trimUrl(String url) =>
    url.trim().replaceAll(RegExp(r'[.,;:!?]+$'), '');

bool _isDomainLabel(String label, String url) {
  final t = label.trim().toLowerCase();
  if (t == url.trim().toLowerCase()) return true;
  if (!_bareDomainRe.hasMatch(t) ||
      _bareDomainRe.firstMatch(t)?.group(0) != t) {
    return false;
  }
  return true;
}

/// Собирает полные адреса из абзацев в «## Источники» в конце.
/// [lines] — уже нормализованные строки документа.
List<String> _collectDocumentSources(List<String> lines) {
  // Разделить тело и существующий раздел источников.
  final body = <String>[];
  final existingEntries = <String>[];
  var inFence = false;
  var inSources = false;
  for (final line in lines) {
    if (_fenceRe.hasMatch(line)) {
      inFence = !inFence;
      if (!inSources) body.add(line);
      continue;
    }
    if (!inFence && _sourcesHeadingRe.hasMatch(line)) {
      inSources = true;
      continue;
    }
    if (!inFence && inSources && _headingRe.hasMatch(line)) {
      inSources = false;
    }
    if (inSources) {
      final entry = line
          .trim()
          .replaceFirst(RegExp(r'^(?:[-*+]|\d+[.)])\s+'), '')
          .trim();
      if (entry.isNotEmpty) existingEntries.add(entry);
    } else {
      body.add(line);
    }
  }

  // Нумерация: существующий список первым, в его порядке.
  final entries = <String>[];
  final numberByKey = <String, int>{};
  final urlsByHost = <String, Set<String>>{};
  void registerHost(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return;
    urlsByHost.putIfAbsent(host, () => <String>{}).add(_urlKey(url));
    final bare = host.replaceFirst(RegExp(r'^www\.'), '');
    urlsByHost.putIfAbsent(bare, () => <String>{}).add(_urlKey(url));
  }

  int numberFor(String url) {
    final clean = _trimUrl(url);
    final key = _urlKey(clean);
    final known = numberByKey[key];
    if (known != null) return known;
    entries.add(clean);
    numberByKey[key] = entries.length;
    registerHost(clean);
    return entries.length;
  }

  final unknownEntries = <String>[];
  for (final entry in existingEntries) {
    final urls = _bareHttpUrlRe
        .allMatches(entry)
        .map((m) => _trimUrl(m.group(0)!))
        .toList();
    if (urls.isEmpty) {
      if (!unknownEntries.contains(entry)) unknownEntries.add(entry);
      continue;
    }
    // Запись целиком — дубль уже известного адреса: не плодим.
    final isOnlyUrl = urls.length == 1 &&
        entry.replaceAll(urls.single, '').trim().isEmpty;
    if (isOnlyUrl && numberByKey.containsKey(_urlKey(urls.single))) {
      continue;
    }
    entries.add(entry);
    for (final url in urls) {
      numberByKey.putIfAbsent(_urlKey(url), () => entries.length);
      registerHost(url);
    }
  }

  // Предскан абзацев: хост голого домена можно связать с полным
  // адресом, только если такой адрес в документе ровно один.
  inFence = false;
  for (final line in body) {
    if (_fenceRe.hasMatch(line)) {
      inFence = !inFence;
      continue;
    }
    if (inFence || _headingRe.hasMatch(line) || _looksLikeTableRow(line)) {
      continue;
    }
    final withoutImages =
        line.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '');
    for (final m in _bareHttpUrlRe.allMatches(withoutImages)) {
      registerHost(_trimUrl(m.group(0)!));
    }
  }

  String? markerForHost(String domain) {
    final keys = urlsByHost[domain.toLowerCase()];
    if (keys == null || keys.length != 1) return null;
    final number = numberByKey[keys.single];
    return number == null ? null : '[$number]';
  }

  String cleanLine(String line) {
    // Инлайн-код и картинки не трогаем: домен в `code` — не
    // ссылка, а адрес внешней картинки не источник документа
    // (её срезает санитизация печати, L47).
    final codeSpans = <String>[];
    String protect(String raw) {
      codeSpans.add(raw);
      return '\u0001${codeSpans.length - 1}\u0002';
    }

    var out = line
        .replaceAllMapped(
          RegExp(r'!\[[^\]]*\]\([^)]*\)'),
          (m) => protect(m.group(0)!),
        )
        .replaceAllMapped(
          RegExp(r'`[^`]+`'),
          (m) => protect(m.group(0)!),
        );
    var removed = false;
    // Markdown-ссылки: доменная подпись или голый адрес — номером,
    // осмысленная подпись остаётся текстом, адрес — в список.
    out = out.replaceAllMapped(_mdHttpLinkRe, (m) {
      final label = m.group(1)!.trim();
      final url = _trimUrl(m.group(2)!);
      final number = numberFor(url);
      if (_isDomainLabel(label, url) ||
          RegExp(r'^\d+$').hasMatch(label)) {
        return '[$number]';
      }
      return label;
    });
    // Автолинк <https://…> и голый полный адрес в абзаце.
    out = out.replaceAllMapped(
      RegExp(r'<(https?://[^>\s]+)>'),
      (m) => '[${numberFor(m.group(1)!)}]',
    );
    out = out.replaceAllMapped(_bareHttpUrlRe, (m) {
      final raw = m.group(0)!;
      final url = _trimUrl(raw);
      final tail = raw.substring(url.length);
      return '[${numberFor(url)}]$tail';
    });
    // Голый домен в скобках: «(pmc.ncbi.nlm.nih.gov)» — убрать;
    // номер, только если полный адрес этого хоста уже известен.
    out = out.replaceAllMapped(
      RegExp(
        r'\(\s*((?:[a-z0-9-]+\.)+(?:com|org|net|ru|gov|edu|io|ai|'
        r'info|biz|me|co|uk|de|fr|jp|cn|su|рф))\s*\)',
        caseSensitive: false,
      ),
      (m) {
        removed = true;
        return markerForHost(m.group(1)!) ?? '';
      },
    );
    // Остальные голые домены в абзаце.
    out = out.replaceAllMapped(_bareDomainRe, (m) {
      removed = true;
      return markerForHost(m.group(1)!) ?? '';
    });
    if (removed) {
      out = out
          .replaceAllMapped(
              RegExp(r'\s+([.,;:!?])'), (m) => m.group(1)!)
          .replaceAllMapped(
              RegExp(r':\s*([.!?])'), (m) => m.group(1)!)
          .replaceAllMapped(RegExp(r'([.!?])([А-ЯЁA-Z])'),
              (m) => '${m.group(1)} ${m.group(2)}')
          .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
          .trimRight();
      // Строка из одного убранного домена не должна стать пустым
      // пунктом списка.
      if (RegExp(r'^\s*(?:[-*+]|\d+[.)])\s*$').hasMatch(out)) {
        out = '';
      }
    }
    for (var i = 0; i < codeSpans.length; i++) {
      out = out.replaceAll('\u0001$i\u0002', codeSpans[i]);
    }
    return out;
  }

  final cleanedBody = <String>[];
  inFence = false;
  for (final line in body) {
    if (_fenceRe.hasMatch(line)) {
      inFence = !inFence;
      cleanedBody.add(line);
      continue;
    }
    if (inFence || _headingRe.hasMatch(line) || _looksLikeTableRow(line)) {
      cleanedBody.add(line);
      continue;
    }
    cleanedBody.add(cleanLine(line));
  }
  while (cleanedBody.isNotEmpty && cleanedBody.last.trim().isEmpty) {
    cleanedBody.removeLast();
  }
  if (entries.isEmpty && unknownEntries.isEmpty) return cleanedBody;
  return <String>[
    ...cleanedBody,
    '',
    '## Источники',
    '',
    for (var i = 0; i < entries.length; i++) '${i + 1}. ${entries[i]}',
    for (final entry in unknownEntries) '- $entry',
  ];
}

/// Нормализация markdown-документа перед сборкой файла и показом в
/// Canvas: пустые строки вокруг таблиц и заголовков, заголовок вне
/// таблицы, строки таблицы с одинаковым числом ячеек (недостающие
/// дополняются пустыми — неизвестное не ноль, лишние склеиваются в
/// последнюю ячейку), перечисления пунктами, источники без голых
/// доменов, незакрытый блок кода закрывается. Код внутри ограждений
/// не трогается. L63: [collectSources] — ссылки-домены и полные
/// адреса из абзацев собираются списком «Источники» в конце
/// (документ); презентация и таблицы CSV зовут с false — у слайдов
/// свои подписи и слайд источников, CSV адреса ячеек не теряет.
String normalizeDocumentMarkdown(
  String text, {
  bool collectSources = true,
}) {
  final rawLines = text.replaceAll('\r\n', '\n').split('\n');
  final out = <String>[];
  var inFence = false;
  var inSources = false;
  var i = 0;

  void blank() {
    if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
  }

  while (i < rawLines.length) {
    final line = rawLines[i];
    final trimmed = line.trim();
    if (_fenceRe.hasMatch(line)) {
      inFence = !inFence;
      out.add(line);
      i++;
      continue;
    }
    if (inFence) {
      out.add(line);
      i++;
      continue;
    }
    if (_headingRe.hasMatch(line)) {
      inSources = RegExp(r'источник', caseSensitive: false)
          .hasMatch(trimmed);
      blank();
      out.add(trimmed);
      out.add('');
      i++;
      continue;
    }
    // Таблица: шапка + разделитель. Заголовок между ними или
    // внутри шапки выносится перед таблицей.
    final next = i + 1 < rawLines.length ? rawLines[i + 1] : '';
    final nextNext = i + 2 < rawLines.length ? rawLines[i + 2] : '';
    String? movedHeading;
    var headerLine = line;
    var separatorLine = next;
    var headerConsumed = 2;
    if (_looksLikeTableRow(line) &&
        _headingRe.hasMatch(next) &&
        _isTableSeparator(nextNext)) {
      movedHeading = next.trim().replaceFirst(RegExp(r'^#{1,6}\s+'), '');
      separatorLine = nextNext;
      headerConsumed = 3;
    } else if (_looksLikeTableRow(line) && _isTableSeparator(next)) {
      final inside = _headingInsideTableRow(line);
      if (inside != null) {
        movedHeading = inside;
        headerLine = '';
      }
    }
    if (_isTableSeparator(separatorLine) &&
        (headerLine.isEmpty || _looksLikeTableRow(headerLine)) &&
        (movedHeading != null || headerLine == line) &&
        _looksLikeTableRow(line)) {
      final cols = _splitTableRow(separatorLine).length;
      String rowOf(List<String> cells) {
        final fixed = List<String>.of(cells);
        if (fixed.length > cols) {
          final extra = fixed.sublist(cols - 1).join('; ');
          fixed
            ..removeRange(cols - 1, fixed.length)
            ..add(extra);
        }
        while (fixed.length < cols) {
          fixed.add('');
        }
        return '| ${fixed.join(' | ')} |';
      }

      blank();
      if (movedHeading != null) {
        out.add('## $movedHeading');
        out.add('');
      }
      out.add(headerLine.isEmpty
          ? '| ${List<String>.filled(cols, '').join(' | ')} |'
          : rowOf(_splitTableRow(headerLine)));
      out.add('| ${List<String>.filled(cols, '---').join(' | ')} |');
      i += headerConsumed;
      while (i < rawLines.length &&
          _looksLikeTableRow(rawLines[i]) &&
          !_isTableSeparator(rawLines[i]) &&
          _headingInsideTableRow(rawLines[i]) == null) {
        out.add(rowOf(_splitTableRow(rawLines[i])));
        i++;
      }
      out.add('');
      continue;
    }
    final items = _oneLineListToItems(line);
    if (items != null) {
      blank();
      out.addAll(items);
      out.add('');
      i++;
      continue;
    }
    out.add(_stripBareDomains(line, inSources));
    i++;
  }
  if (inFence) out.add('```');
  // Схлопнуть повторные пустые строки, срезать края.
  final collapsed = <String>[];
  for (final line in out) {
    if (line.trim().isEmpty &&
        (collapsed.isEmpty || collapsed.last.trim().isEmpty)) {
      continue;
    }
    collapsed.add(line);
  }
  while (collapsed.isNotEmpty && collapsed.last.trim().isEmpty) {
    collapsed.removeLast();
  }
  final result = collectSources
      ? _collectDocumentSources(collapsed)
      : collapsed;
  return result.join('\n');
}

/// Проблемы документа перед сборкой файла, кодами:
/// 'clarification' — УТОЧНЕНИЕ вместо документа, в файл не
/// оформляется; 'empty'; 'unclosed_fence'; 'broken_table' — строки
/// с разным числом ячеек; 'heading_in_table'; 'bare_domain_source';
/// 'one_line_list'; 'no_table' — тип «Таблица» без таблицы;
/// 'no_slides' — презентация без заголовков слайдов;
/// 'truncated' — генерация оборвана (передаёт вызывающий код).
/// Проверка идёт по исходному тексту: нормализация чинит, проверка
/// называет, что было не так.
List<String> validateDocumentMarkdown(
  String text, {
  DocumentContentType? contentType,
  bool truncated = false,
}) {
  final issues = <String>[];
  void add(String code) {
    if (!issues.contains(code)) issues.add(code);
  }

  if (truncated) add('truncated');
  final t = text.trim();
  if (t.isEmpty) {
    add('empty');
    return issues;
  }
  final first = t
      .replaceFirst(RegExp(r'^[#>\s*]+'), '')
      .toLowerCase();
  if (first.startsWith('уточнение:')) add('clarification');

  final lines = t.replaceAll('\r\n', '\n').split('\n');
  var inFence = false;
  var inSources = false;
  var tables = 0;
  var slides = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (_fenceRe.hasMatch(line)) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    if (_headingRe.hasMatch(line)) {
      inSources = RegExp(r'источник', caseSensitive: false)
          .hasMatch(line);
      if (RegExp(r'^\s{0,3}##\s+').hasMatch(line)) slides++;
      continue;
    }
    final next = i + 1 < lines.length ? lines[i + 1] : '';
    if (_looksLikeTableRow(line) && _isTableSeparator(next)) {
      tables++;
      if (_headingInsideTableRow(line) != null) {
        add('heading_in_table');
      }
      final cols = _splitTableRow(next).length;
      if (_splitTableRow(line).length != cols) add('broken_table');
      var j = i + 2;
      while (j < lines.length &&
          _looksLikeTableRow(lines[j]) &&
          !_isTableSeparator(lines[j])) {
        if (_headingInsideTableRow(lines[j]) != null) {
          add('heading_in_table');
          break;
        }
        if (_splitTableRow(lines[j]).length != cols) {
          add('broken_table');
        }
        j++;
      }
      i = j - 1;
      continue;
    }
    if (_oneLineListToItems(line) != null) add('one_line_list');
    // L63: голый домен в абзаце («(pmc.ncbi.nlm.nih.gov)» после
    // правки) и доменная подпись markdown-ссылки вне раздела
    // источников — та же проблема, что домен в списке источников.
    // Таблицы и заголовки не считаем: там домен может быть данными.
    if (!_looksLikeTableRow(line) &&
        ((inSources &&
                !line.contains('http://') &&
                !line.contains('https://') &&
                _bareDomainRe.hasMatch(line)) ||
            (!inSources &&
                ((contentType != DocumentContentType.presentation &&
                        _mdHttpLinkRe.allMatches(line).any((m) =>
                            _isDomainLabel(
                                m.group(1)!, _trimUrl(m.group(2)!)))) ||
                    _bareDomainRe.hasMatch(
                      line
                          .replaceAll(_mdHttpLinkRe, '')
                          .replaceAll(
                              RegExp(r'!\[[^\]]*\]\([^)]*\)'), ''),
                    )))) {
      add('bare_domain_source');
    }
  }
  if (inFence) add('unclosed_fence');
  if (contentType == DocumentContentType.table && tables == 0) {
    add('no_table');
  }
  if (contentType == DocumentContentType.presentation && slides == 0) {
    add('no_slides');
  }
  return issues;
}

/// Таблицы markdown-документа: список таблиц, каждая — строки
/// ячеек, первая строка шапка. Нормализация применяется внутри:
/// битые строки дополняются/склеиваются как в документе.
List<List<List<String>>> markdownTables(String text) {
  final lines =
      normalizeDocumentMarkdown(text, collectSources: false).split('\n');
  final tables = <List<List<String>>>[];
  var inFence = false;
  for (var i = 0; i < lines.length; i++) {
    if (_fenceRe.hasMatch(lines[i])) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    final next = i + 1 < lines.length ? lines[i + 1] : '';
    if (_looksLikeTableRow(lines[i]) && _isTableSeparator(next)) {
      final table = <List<String>>[_splitTableRow(lines[i])];
      var j = i + 2;
      while (j < lines.length &&
          _looksLikeTableRow(lines[j]) &&
          !_isTableSeparator(lines[j])) {
        table.add(_splitTableRow(lines[j]));
        j++;
      }
      tables.add(table);
      i = j - 1;
    }
  }
  return tables;
}

String _csvCellPlain(String cell) {
  var out = cell.trim();
  // Ссылка: виден текст; адрес не теряем, если текст не адрес.
  out = out.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
    (m) => m.group(1) == m.group(2)
        ? m.group(1)!
        : '${m.group(1)} (${m.group(2)})',
  );
  out = out
      .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'__([^_]+)__'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!)
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'</?[a-zA-Z][^>]*>'), '')
      .trim();
  return out;
}

/// CSV из markdown-таблиц документа. Числа остаются числами,
/// неизвестное — пустая ячейка (не ноль). Защита от CSV-инъекции:
/// ячейка, начинающаяся с =, +, -, @ (в том числе после пробелов/
/// табов), экранируется апострофом, чтобы Excel не выполнил её как
/// формулу. Разделитель — запятая, кавычки по RFC 4180, BOM для
/// кириллицы в Excel. Несколько таблиц — блоками через пустую
/// строку. null — таблицы в документе нет.
String? markdownTablesToCsv(String text) {
  final tables = markdownTables(text);
  if (tables.isEmpty) return null;
  String encode(String raw) {
    var cell = _csvCellPlain(raw);
    final probe = cell.replaceFirst(RegExp(r'^[\s\t\r]+'), '');
    if (probe.startsWith('=') ||
        probe.startsWith('+') ||
        probe.startsWith('-') ||
        probe.startsWith('@') ||
        probe.startsWith('|') ||
        probe.startsWith('%')) {
      // Отрицательное число — данные, а не формула: -12 и -1.5
      // апострофом не портим.
      if (!RegExp(r'^-\d+(?:[.,]\d+)?$').hasMatch(probe)) {
        cell = "'$cell";
      }
    }
    if (cell.contains(',') ||
        cell.contains('"') ||
        cell.contains('\n') ||
        cell.contains(';')) {
      return '"${cell.replaceAll('"', '""')}"';
    }
    return cell;
  }

  final blocks = <String>[
    for (final table in tables)
      <String>[
        for (final row in table) row.map(encode).join(','),
      ].join('\r\n'),
  ];
  return '\uFEFF${blocks.join('\r\n\r\n')}\r\n';
}
