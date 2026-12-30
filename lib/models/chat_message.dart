// Copyright (c) 2026 Minkail. All rights reserved.

import '../core/models/gen_error.dart';
import '../core/models/gen_error_mapper.dart';
import '../core/models/message_part.dart';
import 'generated_file.dart';

/// Статусы специального сообщения-вызова инструмента.
const String toolStatusRunning = 'running';
const String toolStatusDone = 'done';
const String toolStatusError = 'error';

/// Версия схемы сериализации частей сообщения (R6-audio-robustness-2,
/// п.7). Рост версии означает изменение формата parts: старые записи
/// читаются терпимо, файлы будущих версий — не угадываются.
const int partSchemaVersion = 2;

/// Снимок запроса, необходимый для повторной генерации.
///
/// [route] содержит исходный маршрут: text, image или video.
/// [connectionId] идентифицирует исходное подключение; секреты в снимке
/// не хранятся. [connectionBaseUrl] позволяет обнаружить изменение адреса
/// подключения. [typeOverride] равен null, если был выбран автоматический
/// тип модели.
///
/// Некорректный снимок не следует считать отсутствующим: при повторе
/// его необходимо отклонить с понятной ошибкой, а не выбирать маршрут
/// заново.
class GenerationSnapshot {
  final String route;
  final String modelId;
  final String connectionId;
  final String connectionBaseUrl;
  final String prompt;
  final String? typeOverride;
  final Map<String, dynamic> parameters;

  /// Идентификатор созданной асинхронной задачи (видео/изображение).
  /// Пустая строка — задача ещё не создана. Сохраняется, чтобы повтор
  /// возобновлял существующую задачу, а не создавал новую.
  String jobId;

  /// SQLite-история: неизвестные этой версии поля снимка — круг
  /// запись-чтение их не теряет (известные поля выигрывают).
  final Map<String, dynamic> unknownFields;

  GenerationSnapshot({
    required this.route,
    required this.modelId,
    required this.connectionId,
    required this.connectionBaseUrl,
    required this.prompt,
    this.typeOverride,
    Map<String, dynamic> parameters = const <String, dynamic>{},
    this.jobId = '',
    Map<String, dynamic>? unknownFields,
  })  : parameters = Map<String, dynamic>.unmodifiable(parameters),
        unknownFields = unknownFields ?? <String, dynamic>{};

  static const Set<String> knownJsonKeys = <String>{
    'route',
    'modelId',
    'connectionId',
    'connectionBaseUrl',
    'prompt',
    'typeOverride',
    'parameters',
    'jobId',
  };

  Map<String, dynamic> toJson() => <String, dynamic>{
        ...unknownFields,
        'route': route,
        'modelId': modelId,
        'connectionId': connectionId,
        'connectionBaseUrl': connectionBaseUrl,
        'prompt': prompt,
        if (typeOverride != null) 'typeOverride': typeOverride,
        'parameters': parameters,
        if (jobId.isNotEmpty) 'jobId': jobId,
      };

  factory GenerationSnapshot.fromJson(Object? raw) {
    final j = raw is Map ? raw : const <String, dynamic>{};
    final rawParams = j['parameters'];
    final params = <String, dynamic>{};
    if (rawParams is Map) {
      for (final entry in rawParams.entries) {
        if (entry.key is String) {
          params[entry.key as String] = entry.value;
        }
      }
    }

    String stringValue(String key) {
      final value = j[key];
      return value is String ? value : '';
    }

    final rawOverride = j['typeOverride'];
    return GenerationSnapshot(
      route: stringValue('route'),
      modelId: stringValue('modelId'),
      connectionId: stringValue('connectionId'),
      connectionBaseUrl: stringValue('connectionBaseUrl'),
      prompt: stringValue('prompt'),
      typeOverride: rawOverride is String ? rawOverride : null,
      parameters: params,
      jobId: stringValue('jobId'),
      unknownFields: <String, dynamic>{
        for (final e in j.entries)
          if (e.key is String && !knownJsonKeys.contains(e.key))
            e.key as String: e.value,
      },
    );
  }
}

class ChatMessage {
  final String id;
  final String role;

  /// Текст сообщения (для role 'tool_call' обычно пустой).
  String content;
  String reasoning;

  /// Поля специального сообщения-вызова инструмента (role == 'tool_call'):
  /// имя инструмента, аргументы JSON-строкой, результат и статус.
  String toolName;
  String toolArgs;
  String toolResult;
  String toolStatus;

  /// Инструмент плюсика, которым создан этот ответ ('create_document'
  /// и т.д.; '' — обычный ответ). Нужен после перезапуска: короткий
  /// документ инструмента «Создание документа» должен переоткрываться
  /// кнопкой «В Canvas» в обход порога длины обычных ответов.
  String chatToolId;

  /// Формат файла, запрошенный пользователем для этого документа
  /// ('pdf', 'docx', 'file' — готовый файл без формата; '' — файл
  /// не запрашивали). L34: ставится распознаванием запроса в обычном
  /// чате или названным форматом в инструменте «Создание документа».
  /// По нему после генерации собирается карточка файла, а для пока
  /// не собираемых форматов (DOCX/XLSX) показывается честное
  /// предложение доступных форматов.
  String requestedFileFormat;

  /// L60: тип содержимого документа при создании ('document',
  /// 'html', 'presentation', 'table', 'code'; '' — обычный ответ).
  /// Тип отделён от формата сохранения: форматы потом честно
  /// предлагаются по типу в Canvas/просмотрщике.
  String documentContentType;

  /// L60: длина при создании ('brief', 'normal', 'detailed';
  /// '' — не задавалась). Нужна продолжению/повтору того же
  /// запроса, объём при этом словами, а не страницами.
  String documentLength;

  /// Готовый файл, собранный приложением из документа этого ответа
  /// (карточка в чате). Байты — в приватной папке приложения, здесь
  /// метаданные и хэш исходника для проверки устаревания.
  GeneratedFileMeta? generatedFile;

  /// Ошибка генерации для отображения через ErrorPart/ErrorBubble:
  /// код [GenError.code] и сырые детали провайдера ('' — ошибки нет).
  /// Сообщение с ошибкой имеет пустой content и не отправляется модели.
  String errorCode;
  String errorText;

  /// Части составного сообщения: изображения, видео, аудио, ожидающие задачи.
  /// Для обычных текстовых сообщений список пуст.
  final List<MessagePart> parts;

  /// Исходный запрос для повтора. В старой истории отсутствует.
  final GenerationSnapshot? generationSnapshot;

  final DateTime createdAt;

  /// SQLite-история: поля сообщения, неизвестные этой версии
  /// приложения (будущие поля формата: новые части метаданных,
  /// связи и т.п.). Возвращаются в [toJson] как есть, поэтому
  /// payload_json переживает круг запись-чтение без потерь;
  /// известные поля всегда выигрывают у одноимённых.
  final Map<String, dynamic> unknownFields;

  ChatMessage({
    required this.id,
    required this.role,
    this.content = '',
    this.reasoning = '',
    this.toolName = '',
    this.toolArgs = '',
    this.toolResult = '',
    this.toolStatus = toolStatusDone,
    this.chatToolId = '',
    this.requestedFileFormat = '',
    this.documentContentType = '',
    this.documentLength = '',
    this.generatedFile,
    this.errorCode = '',
    this.errorText = '',
    List<MessagePart>? parts,
    this.generationSnapshot,
    DateTime? createdAt,
    Map<String, dynamic>? unknownFields,
  })  : parts = parts ?? <MessagePart>[],
        createdAt = createdAt ?? DateTime.now(),
        unknownFields = unknownFields ?? <String, dynamic>{};

  static const Set<String> knownJsonKeys = <String>{
    'id',
    'role',
    'content',
    'reasoning',
    'toolName',
    'toolArgs',
    'toolResult',
    'toolStatus',
    'chatToolId',
    'requestedFileFormat',
    'documentContentType',
    'documentLength',
    'generatedFile',
    'errorCode',
    'errorText',
    'partSchemaVersion',
    'parts',
    'generationSnapshot',
    'createdAt',
  };

  bool get isToolCall => role == 'tool_call';

  Map<String, dynamic> toJson() => {
        ...unknownFields,
        'id': id,
        'role': role,
        'content': content,
        'reasoning': reasoning,
        'toolName': toolName,
        'toolArgs': toolArgs,
        'toolResult': toolResult,
        'toolStatus': toolStatus,
        if (chatToolId.isNotEmpty) 'chatToolId': chatToolId,
        if (requestedFileFormat.isNotEmpty)
          'requestedFileFormat': requestedFileFormat,
        if (documentContentType.isNotEmpty)
          'documentContentType': documentContentType,
        if (documentLength.isNotEmpty) 'documentLength': documentLength,
        if (generatedFile != null) 'generatedFile': generatedFile!.toJson(),
        'errorCode': errorCode,
        'errorText': errorText,
        'partSchemaVersion': partSchemaVersion,
        'parts': <Map<String, dynamic>>[
          for (final p in parts) _encodePart(p),
        ],
        if (generationSnapshot != null)
          'generationSnapshot': generationSnapshot!.toJson(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String,
        role: j['role'] as String,
        content: (j['content'] as String?) ?? '',
        reasoning: (j['reasoning'] as String?) ?? '',
        toolName: (j['toolName'] as String?) ?? '',
        toolArgs: (j['toolArgs'] as String?) ?? '',
        toolResult: (j['toolResult'] as String?) ?? '',
        toolStatus: (j['toolStatus'] as String?) ?? toolStatusDone,
        chatToolId: (j['chatToolId'] as String?) ?? '',
        requestedFileFormat: (j['requestedFileFormat'] as String?) ?? '',
        documentContentType:
            (j['documentContentType'] as String?) ?? '',
        documentLength: (j['documentLength'] as String?) ?? '',
        generatedFile: GeneratedFileMeta.fromJson(j['generatedFile']),
        errorCode: (j['errorCode'] as String?) ?? '',
        errorText: (j['errorText'] as String?) ?? '',
        parts: _decodeParts(j['parts']),
        generationSnapshot: j.containsKey('generationSnapshot')
            ? GenerationSnapshot.fromJson(j['generationSnapshot'])
            : null,
        createdAt:
            DateTime.tryParse((j['createdAt'] as String?) ?? '') ??
                DateTime.now(),
        unknownFields: <String, dynamic>{
          for (final e in j.entries)
            if (!knownJsonKeys.contains(e.key)) e.key: e.value,
        },
      );
}

/// Сериализация части сообщения (дискриминатор 'type').
///
/// Версионирование: каждая запись сообщения несёт partSchemaVersion
/// (см. [ChatMessage.toJson]). Неизвестная часть сохраняется как
/// {'type': 'unknown', ...} и НЕ превращается в пустой текст.
///
/// L10-audio-result-cost: AudioPart пишется отдельным типом 'audio'
/// (с localPath/remoteUrl, MessageCost и generationId); у ImagePart и
/// VideoPart стоимость также сохраняется — после перезапуска строка
/// стоимости не теряется.
Map<String, dynamic> _encodePart(MessagePart part) {
  final p = part;
  if (p is UnknownPart) {
    return <String, dynamic>{
      'type': 'unknown',
      'kind': p.kind,
      'raw': p.raw,
    };
  }
  if (p is TextPart) {
    return <String, dynamic>{
      'type': 'text',
      'text': p.text,
      if (p.cost != null) 'cost': p.cost!.toJson(),
      if (p.sources.isNotEmpty) 'sources': p.sources,
    };
  }
  if (p is ImagePart) {
    return <String, dynamic>{
      'type': 'image',
      'localPath': p.localPath,
      'remoteUrl': p.remoteUrl,
      if (p.cost != null) 'cost': p.cost!.toJson(),
    };
  }
  if (p is AudioPart) {
    return <String, dynamic>{
      'type': 'audio',
      'localPath': p.localPath,
      'remoteUrl': p.remoteUrl,
      if (p.cost != null) 'cost': p.cost!.toJson(),
      if (p.generationId.trim().isNotEmpty)
        'generationId': p.generationId.trim(),
    };
  }
  if (p is VideoPart) {
    return <String, dynamic>{
      'type': 'video',
      'localPath': p.localPath,
      'remoteUrl': p.remoteUrl,
      if (p.cost != null) 'cost': p.cost!.toJson(),
    };
  }
  if (p is PendingPart) {
    return <String, dynamic>{
      'type': 'pending',
      'name': p.name,
      'localPath': p.localPath,
      'jobId': p.jobId,
      'progress': p.progress,
      'indeterminate': p.indeterminate,
      if (p.debugSnippets != null) 'debugSnippets': p.debugSnippets,
      if (p.debugLogPath != null) 'debugLogPath': p.debugLogPath,
    };
  }
  if (p is ErrorPart) {
    // Тип ошибки и параметры повтора сохраняются (R6, п.7): после
    // перезапуска ошибка восстанавливается по коду, а не заглушкой.
    return <String, dynamic>{
      'type': 'error',
      'code': p.error.code,
      'details': GenErrorMapper.detailsOf(p.error),
      'prompt': p.originalPrompt,
      if (p.retryParams.isNotEmpty) 'retryParams': p.retryParams,
    };
  }
  // Любая новая часть, незнакомая этой версии сериализации, сохраняется
  // как «неизвестная» с фактическим типом — данные не теряются.
  return <String, dynamic>{
    'type': 'unknown',
    'kind': p.runtimeType.toString(),
    'raw': <String, dynamic>{},
  };
}

MessageCost? _costFromRaw(Object? raw) {
  if (raw is! Map) return null;
  return MessageCost.fromJson(Map<String, dynamic>.from(raw));
}

/// Надёжные признаки того, что старый VideoPart на самом деле содержит
/// аудио (L10-audio-result-cost): до появления AudioPart озвучка
/// сохранялась как VideoPart.
///
/// Классифицируем ТОЛЬКО по достоверным признакам: локальный путь в
/// папке GenTech/audio либо известное аудио-расширение (mp3/wav/m4a/...),
/// data:audio/... или http-URL с аудио-расширением. Обычные видео
/// (mp4/webm/mov) и папка GenTech/videos никогда не переклассифицируются.
bool _looksLikeLegacyAudioArtifact(String? localPath, String? remoteUrl) {
  final local = (localPath ?? '').trim();
  if (local.isNotEmpty) {
    final norm = local.replaceAll(r'\', '/').toLowerCase();
    if (norm.contains('/gentech/audio/') ||
        norm.startsWith('gentech/audio/')) {
      return true;
    }
    return _hasAudioExtension(norm);
  }
  final remote = (remoteUrl ?? '').trim();
  if (remote.isEmpty) return false;
  final low = remote.toLowerCase();
  if (low.startsWith('data:audio/')) return true;
  final clean = low.split('?').first.split('#').first;
  if (_hasAudioExtension(clean)) return true;
  try {
    final uri = Uri.parse(remote);
    final path = uri.path.toLowerCase();
    if (path.isNotEmpty && _hasAudioExtension(path)) return true;
  } catch (_) {}
  return false;
}

bool _hasAudioExtension(String path) {
  final clean = path.trim().toLowerCase();
  const exts = <String>[
    '.mp3',
    '.wav',
    '.m4a',
    '.aac',
    '.ogg',
    '.oga',
    '.opus',
    '.flac',
    '.wma',
    '.aiff',
    '.aif',
  ];
  for (final e in exts) {
    if (clean.endsWith(e)) return true;
  }
  return false;
}

MessagePart? _decodePart(Object? raw) {
  if (raw is! Map) return null;
  final j = Map<String, dynamic>.from(raw);
  switch ((j['type'] ?? '').toString()) {
    case 'text':
      // Восстановление текстовой части со стоимостью и источниками:
      // без этой ветки TextPart после перезапуска терял бы cost/sources
      // (стоимость ответа и ссылки пропадали бы из истории).
      final rawCost = j['cost'];
      final rawSources = j['sources'];
      return TextPart(
        (j['text'] as String?) ?? '',
        cost: rawCost is Map
            ? MessageCost.fromJson(Map<String, dynamic>.from(rawCost))
            : null,
        sources: rawSources is List
            ? <String>[
                for (final e in rawSources) if (e != null) e.toString(),
              ]
            : const <String>[],
      );
    case 'image':
      return ImagePart.fromJson(j);
    case 'video':
      final localPath =
          j['localPath'] is String ? j['localPath'] as String : null;
      final remoteUrl =
          j['remoteUrl'] is String ? j['remoteUrl'] as String : null;
      final cost = _costFromRaw(j['cost']);
      final generationId = j['generationId'] is String
          ? (j['generationId'] as String).trim()
          : '';
      final declaredAudio =
          (j['kind']?.toString().trim().toLowerCase() ?? '') == 'audio';
      // L10-audio-result-cost: старый VideoPart с достоверным аудио-
      // файлом читается как AudioPart (аудиокарточка вместо плеера),
      // путь/стоимость сохраняются. Обычное видео остаётся VideoPart.
      if (declaredAudio ||
          _looksLikeLegacyAudioArtifact(localPath, remoteUrl)) {
        return AudioPart(
          localPath: localPath,
          remoteUrl: remoteUrl,
          cost: cost,
          generationId: generationId,
        );
      }
      return VideoPart(
        localPath: localPath,
        remoteUrl: remoteUrl,
        cost: cost,
      );
    case 'audio':
      return AudioPart(
        localPath:
            j['localPath'] is String ? j['localPath'] as String : null,
        remoteUrl:
            j['remoteUrl'] is String ? j['remoteUrl'] as String : null,
        cost: _costFromRaw(j['cost']),
        generationId: j['generationId'] is String
            ? (j['generationId'] as String).trim()
            : '',
      );
    case 'pending':
      final rawSnippets = j['debugSnippets'];
      return PendingPart(
        name: (j['name'] as String?) ?? '',
        localPath: (j['localPath'] as String?) ?? '',
        jobId: (j['jobId'] as String?) ?? '',
        progress: (j['progress'] as num?)?.toDouble() ?? 0,
        indeterminate: j['indeterminate'] == true,
        debugSnippets: rawSnippets is List
            ? <String>[for (final e in rawSnippets) if (e != null) e.toString()]
            : null,
        debugLogPath: (j['debugLogPath'] as String?),
      );
    case 'error':
      // Восстановление типизированной ошибки: код и детали сохранены
      // при записи. Формат v1 ('message') тоже читается.
      final code = ((j['code'] ?? '') as String?)?.trim() ?? '';
      final details = ((j['details'] ?? '') as String?)?.trim() ??
          ((j['message'] ?? '') as String?)?.trim() ??
          '';
      final rawRetry = j['retryParams'];
      final retry = <String, dynamic>{};
      if (rawRetry is Map) {
        for (final entry in rawRetry.entries) {
          if (entry.key is String) {
            retry[entry.key as String] = entry.value;
          }
        }
      }
      return ErrorPart(
        error: code.isNotEmpty
            ? GenErrorMapper.fromCode(code, details: details)
            : UnknownGenError(details: details),
        originalPrompt: (j['prompt'] as String?) ?? '',
        retryParams: retry,
      );
    case 'unknown':
      final rawMap = j['raw'];
      return UnknownPart(
        kind: (j['kind'] as String?) ?? '',
        raw: rawMap is Map
            ? Map<String, dynamic>.from(rawMap)
            : const <String, dynamic>{},
      );
    default:
      // Неизвестный тип части: данные сохраняются, пустым текстом
      // больше не подменяются (R6, п.7).
      return UnknownPart(kind: (j['type'] ?? '').toString(), raw: j);
  }
}

/// Безопасный разбор списка частей: битые элементы пропускаются.
List<MessagePart> _decodeParts(Object? raw) {
  if (raw is! List) return <MessagePart>[];
  final out = <MessagePart>[];
  for (final e in raw) {
    final p = _decodePart(e);
    if (p != null) out.add(p);
  }
  return out;
}
