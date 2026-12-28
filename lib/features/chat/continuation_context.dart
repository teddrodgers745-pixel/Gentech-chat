// Copyright (c) 2026 Minkail. All rights reserved.

// L42: контекст исходного текстового запроса для «Продолжить».
//
// Живой кейс Tedd (2026-12-26): запрос «Создай пдф…» прервался при
// сворачивании приложения, кнопка «Продолжить» из L41 отправила голый
// повтор без инструмента «Создание документа», без формата PDF и без
// скрипта, поэтому модель написала преамбулу «не могу прикрепить
// бинарный PDF», HTML и инструкцию по ручной печати, а карточки
// готового файла не появилось. Снимок ниже пишется в parameters
// GenerationSnapshot пользовательского сообщения и переживает
// перезапуск: инструмент, формат файла, текст задания для модели
// (скрипт уже применён), поиск, рассуждения, вложения по путям.

/// Вложение исходного запроса: только имя и локальный путь.
/// Содержимое не копируется в снимок: buildUserContent перечитает
/// файл по пути, а пропавшее вложение честно пометит непрочитанным.
class ContinuationAttachment {
  final String name;
  final String path;

  const ContinuationAttachment({required this.name, required this.path});

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'name': name, 'path': path};

  static ContinuationAttachment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final path = raw['path'];
    if (name is! String || path is! String || path.trim().isEmpty) {
      return null;
    }
    return ContinuationAttachment(name: name, path: path);
  }
}

/// Полный контекст текстового запроса на момент отправки.
class TextRequestContext {
  /// Инструмент плюсика ('create_document' и т.д.; '' — обычный чат).
  final String chatToolId;

  /// Запрошенный формат файла ('pdf', 'docx', 'file'; '' — не просили).
  final String requestedFileFormat;

  /// L60: тип содержимого и длина документа при создании
  /// ('' — обычный запрос/старая история). Скрипт уже в apiText,
  /// поля нужны карточке файла и форматам после продолжения.
  final String documentContentType;
  final String documentLength;

  /// Задание для модели как оно ушло в первый запрос: скрипт
  /// инструмента и добавка про файл уже применены. Видимый текст
  /// пользователя хранится в самом сообщении и сюда не дублируется.
  final String apiText;

  final bool searchEnabled;
  final String searchMode;
  final String searchToolModel;
  final bool webSearchSupported;
  final String reasoningLevel;
  final String systemPrompt;
  final double? temperature;
  final bool stream;
  final bool toolNeedsFetch;
  final bool toolSuppressSearch;
  final List<String> toolFetchUrls;
  final List<ContinuationAttachment> attachments;

  /// Usage предварительного вызова (роутер исследования): стоимость
  /// уже понесена, при успешном продолжении входит в итог один раз.
  final Map<String, dynamic>? preliminaryUsage;

  // Возможности модели, нужные _runCompletion для уровня рассуждений:
  // каталог мог измениться, а продолжение идёт той же моделью.
  final bool capsReasoning;
  final List<String> capsReasoningLevels;
  final String capsReasoningDefault;
  final bool capsReasoningToggle;
  final bool capsSupportsNativeSearch;

  const TextRequestContext({
    this.chatToolId = '',
    this.requestedFileFormat = '',
    this.documentContentType = '',
    this.documentLength = '',
    required this.apiText,
    this.searchEnabled = false,
    this.searchMode = 'off',
    this.searchToolModel = '',
    this.webSearchSupported = false,
    this.reasoningLevel = '',
    this.systemPrompt = '',
    this.temperature,
    this.stream = true,
    this.toolNeedsFetch = false,
    this.toolSuppressSearch = false,
    this.toolFetchUrls = const <String>[],
    this.attachments = const <ContinuationAttachment>[],
    this.preliminaryUsage,
    this.capsReasoning = false,
    this.capsReasoningLevels = const <String>[],
    this.capsReasoningDefault = '',
    this.capsReasoningToggle = false,
    this.capsSupportsNativeSearch = false,
  });

  bool get isDocument =>
      chatToolId == 'create_document' || requestedFileFormat.isNotEmpty;

  Map<String, dynamic> toParameters() => <String, dynamic>{
        'l42TextContext': true,
        'chatToolId': chatToolId,
        'requestedFileFormat': requestedFileFormat,
        'documentContentType': documentContentType,
        'documentLength': documentLength,
        'apiText': apiText,
        'searchEnabled': searchEnabled,
        'searchMode': searchMode,
        'searchToolModel': searchToolModel,
        'webSearchSupported': webSearchSupported,
        'reasoningLevel': reasoningLevel,
        'systemPrompt': systemPrompt,
        if (temperature != null) 'temperature': temperature,
        'stream': stream,
        'toolNeedsFetch': toolNeedsFetch,
        'toolSuppressSearch': toolSuppressSearch,
        'toolFetchUrls': toolFetchUrls,
        'attachments': <Map<String, dynamic>>[
          for (final a in attachments) a.toJson(),
        ],
        if (preliminaryUsage != null) 'preliminaryUsage': preliminaryUsage,
        'capsReasoning': capsReasoning,
        'capsReasoningLevels': capsReasoningLevels,
        'capsReasoningDefault': capsReasoningDefault,
        'capsReasoningToggle': capsReasoningToggle,
        'capsSupportsNativeSearch': capsSupportsNativeSearch,
      };

  /// Терпимый разбор: снимок без маркера L42 (старая история, медиа)
  /// даёт null, вызывающий код строит контекст из полей ответа.
  static TextRequestContext? fromParameters(Map<String, dynamic> p) {
    if (p['l42TextContext'] != true) return null;
    String str(String key) {
      final v = p[key];
      return v is String ? v : '';
    }

    bool boolean(String key, {bool fallback = false}) {
      final v = p[key];
      return v is bool ? v : fallback;
    }

    List<String> strings(String key) {
      final v = p[key];
      if (v is! List) return const <String>[];
      return <String>[
        for (final e in v)
          if (e is String && e.trim().isNotEmpty) e,
      ];
    }

    final rawTemp = p['temperature'];
    final rawUsage = p['preliminaryUsage'];
    final rawAttachments = p['attachments'];
    return TextRequestContext(
      chatToolId: str('chatToolId'),
      requestedFileFormat: str('requestedFileFormat'),
      documentContentType: str('documentContentType'),
      documentLength: str('documentLength'),
      apiText: str('apiText'),
      searchEnabled: boolean('searchEnabled'),
      searchMode: str('searchMode').isEmpty ? 'off' : str('searchMode'),
      searchToolModel: str('searchToolModel'),
      webSearchSupported: boolean('webSearchSupported'),
      reasoningLevel: str('reasoningLevel'),
      systemPrompt: str('systemPrompt'),
      temperature: rawTemp is num ? rawTemp.toDouble() : null,
      stream: boolean('stream', fallback: true),
      toolNeedsFetch: boolean('toolNeedsFetch'),
      toolSuppressSearch: boolean('toolSuppressSearch'),
      toolFetchUrls: strings('toolFetchUrls'),
      attachments: rawAttachments is List
          ? <ContinuationAttachment>[
              for (final e in rawAttachments)
                if (ContinuationAttachment.fromJson(e) case final a?) a,
            ]
          : const <ContinuationAttachment>[],
      preliminaryUsage: rawUsage is Map
          ? <String, dynamic>{
              for (final e in rawUsage.entries)
                if (e.key is String) e.key as String: e.value,
            }
          : null,
      capsReasoning: boolean('capsReasoning'),
      capsReasoningLevels: strings('capsReasoningLevels'),
      capsReasoningDefault: str('capsReasoningDefault'),
      capsReasoningToggle: boolean('capsReasoningToggle'),
      capsSupportsNativeSearch: boolean('capsSupportsNativeSearch'),
    );
  }
}

/// Инструкция продолжения прерванного ответа. Частичный текст уже
/// стоит в истории как assistant-сообщение, модель дописывает его,
/// а не начинает заново и не дублирует написанное.
String continuationInstruction(
  TextRequestContext context, {
  required bool hasPartial,
}) {
  final buffer = StringBuffer(
    // L59: нейтрально — ответ мог оборваться соединением, а мог
    // упереться в лимит длины вывода; модели важен факт незавершённости.
    'Предыдущий ответ не был завершён. ',
  );
  if (hasPartial) {
    buffer.write(
      'Продолжи ровно с того места, где текст оборвался: не повторяй '
      'уже написанное, не начинай заново, не пиши вступлений вида '
      '«продолжаю» и не пересказывай начало. ',
    );
  } else {
    buffer.write('Выполни исходное задание целиком. ');
  }
  if (context.isDocument) {
    final format = context.requestedFileFormat.trim().toUpperCase();
    buffer.write(
      'Это создание документа'
      '${format.isEmpty ? '' : ' в формате $format'}: заверши документ '
      'по правилам исходного задания. Готовый файл собирает само '
      'приложение локально и покажет карточку файла в чате. Не пиши, '
      'что не можешь прикрепить или создать файл, не давай инструкций '
      '«сохраните код и распечатайте сами», не изображай вложенный '
      'файл и не пиши ссылок на скачивание. HTML-документ допустим, '
      'если он уместен: приложение само переведёт его в PDF одним '
      'кликом.',
    );
  } else {
    buffer.write('Доведи ответ до конца по исходному заданию.');
  }
  return buffer.toString();
}
