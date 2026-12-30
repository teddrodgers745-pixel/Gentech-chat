// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../app_state.dart';
import '../core/auth/polza_auth_service.dart';
import '../core/auth/routerai_auth_service.dart';
import '../core/errors/friendly_error.dart';
import '../core/generation/active_model_controller.dart';
import '../core/generation/artifact_materializer.dart';
import '../core/generation/model_type_override_store.dart';
import '../core/models/model_identity.dart';
import '../core/generation/search_capability_resolver.dart';
// ignore: unused_import
import '../core/models/message_part.dart';
import '../core/models/learned_reasoning.dart';
import '../core/models/model_id_normalizer.dart';
import '../core/models/model_info.dart' show Modality;
import '../core/models/tool_media.dart';
import '../core/providers/heuristic_rules.dart';
import '../core/providers/model_catalog_adapter.dart';
import '../core/providers/model_info_resolver.dart';
import '../core/search/search_controller.dart';
import '../core/search/search_strategy.dart';
import '../core/security/endpoint_policy.dart';
// ignore: unused_import
import '../core/settings/provider_sort_ext.dart';
import '../core/storage.dart';
// ignore: unused_import
import '../core/utils/reasoning_mapper.dart';
import '../core/utils/stream_pacer.dart';
import '../models/chat_message.dart';
import '../models/tool.dart';
// ignore: unused_import
import 'model_tool.dart';
import 'model_tool_stream.dart';
import 'document_extractor.dart';
import 'search_enhancer.dart';

class StreamChunk {
  final String content;
  final String reasoning;
  final String? toolName;
  final String? toolArgs;
  final String? toolStatus;
  final String? toolResult;

  /// Идентификатор асинхронной задачи инструмента-модели (видео).
  /// null/'' — чанк не о прогрессе задачи. Приходит вместе с
  /// [toolProgress] и статусом running.
  final String? toolJobId;

  /// Прогресс задачи инструмента (0..100); null — не сообщён.
  final double? toolProgress;

  /// Медиа-результат инструмента (image/video): материализуется
  /// в чате как ImagePart/VideoPart. null — инструмент текстовый
  /// либо без результата.
  final List<ToolMedia>? toolMedia;

  final Map<String, dynamic>? usage;
  final List<String> sources;

  const StreamChunk(
    this.content,
    this.reasoning, {
    this.toolName,
    this.toolArgs,
    this.toolStatus,
    this.toolResult,
    this.toolJobId,
    this.toolProgress,
    this.toolMedia,
    this.usage,
    this.sources = const <String>[],
  });
}

class ChatResult {
  final String text;

  /// Текст рассуждений ответа (если провайдер его вернул).
  final String reasoning;
  final Map<String, dynamic>? usage;

  const ChatResult({this.text = '', this.reasoning = '', this.usage});
}

class PickedFileRef {
  final String name;
  final String path;

  /// L28-documents: готовое локальное извлечение документа, сделанное
  /// при прикреплении. null — buildUserContent извлечёт сам (пути без
  /// плитки вложения) либо файл не документ.
  final DocumentExtraction? documentExtraction;

  const PickedFileRef(this.name, this.path, {this.documentExtraction});
}

const int kMaxAttachmentBytes = 8 * 1024 * 1024;

const String kFileBlockInstruction =
    'Если пользователь просит создать файл (HTML, Python, Markdown и т.д.), '
    'ты ДОЛЖЕН выдавать его в блоке кода с указанием имени файла, '
    'например: ```html name=index.html или ```python name=script.py.';

class ToolOutcome {
  final bool ok;
  final String text;

  /// Медиа-результат модели-инструмента (image/video), если инструмент
  /// настроен на медиа-модель каталога. Пустой список — текстовый
  /// результат.
  final List<ToolMedia> media;

  const ToolOutcome(this.ok, this.text, {this.media = const <ToolMedia>[]});
}

class ChatServiceException implements Exception, CodedHttpException {
  @override
  final String message;
  @override
  final int? statusCode;
  final String url;
  final String tokenPrefix;

  /// L10-friendly-errors: санитизированная диагностика (без секретов).
  final String diagnostic;

  /// L43: сырой текст ошибки провайдера для машинного разбора
  /// (уровни reasoning_effort из ошибки RouterAI). Пользователю
  /// не показывается.
  final String providerMessage;

  /// L59: машинный вид неполного ответа ('' — обычная ошибка):
  /// 'length' (лимит длины вывода), 'content_filter', другой
  /// finish_reason провайдера как есть, 'broken_stream' (поток
  /// оборван без finish_reason) либо 'empty_choices'. Чат по этому
  /// полю ведёт length/обрыв в прерванный ответ с «Продолжить»,
  /// а не в карточку «Ошибка генерации»: текст [message] при этом
  /// человеческий, без служебных finish_reason/[DONE].
  final String incompleteKind;

  bool get isIncomplete => incompleteKind.isNotEmpty;

  ChatServiceException(
    this.message, {
    this.statusCode,
    this.url = '',
    this.tokenPrefix = '',
    this.diagnostic = '',
    this.providerMessage = '',
    this.incompleteKind = '',
  });

  @override
  String toString() => message;
}

class _ToolCall {
  final String id;
  final String name;
  final String arguments;
  const _ToolCall({required this.id, required this.name, required this.arguments});
}

class _ToolCallBuilder {
  String id = '';
  String name = '';
  final StringBuffer arguments = StringBuffer();

  bool get isMeaningful => name.isNotEmpty;

  _ToolCall build() => _ToolCall(
        id: id,
        name: name,
        arguments: arguments.toString().trim(),
      );
}

class _RoundResult {
  final String content;
  final String reasoning;
  final List<_ToolCall> toolCalls;
  final Map<String, dynamic>? usage;
  final List<String> sources;

  /// Причина неполного ответа ('' — ответ полный): оборванный SSE-поток
  /// (нет [DONE]/finish_reason), finish_reason length/content_filter
  /// либо пустой choices. Частичный текст ответа сохранён в
  /// [content]/[reasoning] и показывается пользователю.
  final String incompleteReason;

  /// Машинный вид неполноты для [ChatServiceException.incompleteKind].
  final String incompleteKind;

  const _RoundResult(
    this.content,
    this.reasoning,
    this.toolCalls, {
    this.usage,
    this.sources = const <String>[],
    this.incompleteReason = '',
    this.incompleteKind = '',
  });
}

class _RoundHolder {
  _RoundResult? result;
}

/// Результат предзапроса к поисковой модели (modelAsTool).
class _SearchModelResult {
  final String text;
  final List<String> sources;

  /// Ошибка предзапроса (HTTP/сеть/таймаут). Не пустая — поиск не удался,
  /// ошибка показывается пользователю, а не молчит.
  final String error;

  /// Usage предзапроса: стоимость поиска учитывается в итоговой.
  final Map<String, dynamic>? usage;

  const _SearchModelResult({
    this.text = '',
    this.sources = const <String>[],
    this.error = '',
    this.usage,
  });
}

class ChatService {
  static const int _maxToolIterations = 4;

  /// Имя карточки предзапроса поиска в чате (режим «Модель-инструмент»).
  static const String preQueryToolName = 'Поиск (модель-инструмент)';

  /// R-AUDIO-1: признак «активная модель принимает аудио на вход» —
  /// чат-модели с модальностью 'audio' в каталоге (например
  /// openai/gpt-audio) и STT/TTS-модели RouterAI (образец голоса для
  /// клонирования, аудио для распознавания). Устанавливается
  /// ActiveModelController при разрешении активной модели.
  /// false — прежнее поведение: прикреплённые аудиофайлы не кодируются
  /// в контент (чтобы не ломать текстовые модели лишним полем).
  static bool activeModelAcceptsAudioInput = false;

  /// Форматы аудио, кодируемые в input_audio (доки RouterAI:
  /// docs/guides/overview/multimodal/speech-to-text).
  static const Set<String> _audioInputFormats = <String>{
    'wav', 'mp3', 'm4a', 'ogg', 'flac', 'aac', 'webm',
  };

  static Future<dynamic> buildUserContent(
    String text,
    List<PickedFileRef> files,
  ) async {
    const mime = <String, String>{
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'png': 'image/png',
      'webp': 'image/webp',
      'gif': 'image/gif',
    };
    const textExt = <String>{'txt', 'md', 'json', 'dart', 'csv', 'log'};

    final images = <Map<String, dynamic>>[];
    final audioParts = <Map<String, dynamic>>[];
    final extra = <String>[];
    // L28-documents: суммарный бюджет символов документов на сообщение;
    // на файл — kDocumentPerFileChars. Обрезка помечается в самом блоке.
    var documentBudgetLeft = kDocumentTotalChars;
    for (final f in files) {
      try {
        final ext = f.name.contains('.')
            ? f.name.substring(f.name.lastIndexOf('.') + 1).toLowerCase()
            : '';
        final file = File(f.path);
        if (mime.containsKey(ext)) {
          final len = await file.length();
          if (len > kMaxAttachmentBytes) {
            extra.add('(файл ${f.name} пропущен: больше 8 МБ)');
            continue;
          }
          final bytes = await file.readAsBytes();
          images.add(<String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{
              'url': 'data:${mime[ext]};base64,${base64Encode(bytes)}',
            },
          });
        } else if (activeModelAcceptsAudioInput &&
            _audioInputFormats.contains(ext)) {
          // R-AUDIO-1: аудио на вход чата/STT — сырой base64 БЕЗ
          // префикса data: (доки RouterAI: «аудио передаётся как строка
          // base64 (сырые байты, не data URI)»).
          final len = await file.length();
          if (len > kMaxAttachmentBytes) {
            extra.add('(файл ${f.name} пропущен: больше 8 МБ)');
            continue;
          }
          final bytes = await file.readAsBytes();
          audioParts.add(<String, dynamic>{
            'type': 'input_audio',
            'input_audio': <String, dynamic>{
              'data': base64Encode(bytes),
              'format': ext,
            },
          });
        } else if (documentKindForName(f.name) != null) {
          // L28-documents: PDF/DOCX/XLSX/PPTX извлечены локально на
          // телефоне; в запрос идёт текст со структурой (страницы,
          // листы, слайды) и точным покрытием. Не извлёкся — честная
          // записка с причиной, как раньше для неподдерживаемых.
          final kind = documentKindForName(f.name)!;
          var extraction = f.documentExtraction;
          if (extraction == null) {
            final len = await file.length();
            if (len > kDocumentMaxBytes) {
              extraction = const DocumentExtraction.failed(
                'документ больше 25 МБ',
                'слишком большой',
              );
            } else if (kind == DocumentKind.pdf) {
              extraction = await extractPdfDocument(f.path);
            } else {
              final bytes = await file.readAsBytes();
              extraction = await Isolate.run(
                () => extractZipDocument(kind, bytes),
              ).timeout(
                const Duration(seconds: 60),
                onTimeout: () => const DocumentExtraction.failed(
                  'чтение документа заняло слишком долго',
                  'слишком долго',
                ),
              );
            }
          }
          final doc = extraction.document;
          if (doc == null) {
            extra.add('(файл ${f.name} не прочитан: '
                '${extraction.failure ?? 'текст недоступен'}; '
                'содержимое файла тебе недоступно)');
          } else if (documentBudgetLeft <= 0) {
            extra.add('(файл ${f.name} прочитан локально '
                '(${doc.summaryLabel}), но не вошёл в запрос: исчерпан '
                'суммарный лимит текста документов на сообщение; '
                'содержимое тебе недоступно)');
          } else {
            final budget = documentBudgetLeft < kDocumentPerFileChars
                ? documentBudgetLeft
                : kDocumentPerFileChars;
            final formatted = formatDocumentForModel(f.name, doc, budget);
            documentBudgetLeft -= formatted.includedChars;
            extra.add(formatted.text);
          }
        } else if (textExt.contains(ext)) {
          var content = await file.readAsString();
          if (content.length > kDocumentPerFileChars) {
            final omitted = content.length - kDocumentPerFileChars;
            content = content.substring(0, kDocumentPerFileChars);
            extra.add('Содержимое файла ${f.name}:\n$content\n'
                '(обрезано по лимиту: не вошло ещё $omitted симв.; '
                'выводы по обрезанной части делать нельзя)');
          } else {
            extra.add('Содержимое файла ${f.name}:\n$content');
          }
        } else {
          // L23-unread-files: неподдерживаемый формат НЕ пропускается
          // молча — модель явно знает, что файла не видела, и не
          // притворяется, что разобрала его.
          extra.add('(файл ${f.name} не прочитан: формат пока не '
              'поддерживается, содержимое файла тебе недоступно)');
        }
      } catch (_) {
        extra.add('(файл ${f.name} не удалось прочитать)');
      }
    }

    final parts = <String>[
      if (text.trim().isNotEmpty) text,
      ...extra,
    ];
    final full = parts.join('\n\n');
    if (images.isEmpty && audioParts.isEmpty) return full;
    return <Map<String, dynamic>>[
      <String, dynamic>{'type': 'text', 'text': full},
      ...images,
      ...audioParts,
    ];
  }

  static const Duration _apiTimeout = Duration(seconds: 60);

  /// L19-search-timeout: серверный поиск выполняется внутри запроса,
  /// заголовки ответа могут прийти позже обычных 60 секунд (до 10
  /// поисков Polza). Для запросов с поисковым инструментом ждём дольше.
  static const Duration _searchApiTimeout = Duration(seconds: 180);
  static const Duration _toolTimeout = Duration(seconds: 30);

  http.Client? _client;
  bool _wasCancelled = false;
  bool _searchPending = false;
  StreamPacer? _activePacer;
  StreamPacer? get activePacer => _activePacer;

  bool get wasCancelled => _wasCancelled;

  void cancel() {
    if (_client != null) {
      _wasCancelled = true;
      _client!.close();
      _client = null;
    }
  }

  Stream<StreamChunk> sendMessage({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<Map<String, dynamic>> messages,
    bool stream = true,
    double? temperature,
    String? reasoningEffort,
    List<Tool> tools = const <Tool>[],
    bool toolNeedsFetch = false,
    bool toolSuppressSearch = false,
    List<String> toolFetchUrls = const <String>[],
    // L42: снимок поиска исходного запроса для «Продолжить»:
    // null — текущие глобальные настройки, как раньше.
    bool? searchEnabledOverride,
    String? searchModeOverride,
    String? searchToolModelOverride,
    bool? webSearchSupportedOverride,
    // L59: явный лимит вывода из каталога модели (max_completion_tokens)
    // для документального запроса; null — поле не отправляется и
    // действует умолчание провайдера, как раньше.
    int? maxTokens,
  }) async* {
    _wasCancelled = false;
    _searchPending = true;
    final effectiveStream = stream &&
        HeuristicRules.inferRoute(HeuristicRules.normalize(model)).isChat;
    final history = <Map<String, dynamic>>[
      for (final m in messages) Map<String, dynamic>.of(m),
    ];
    final StreamPacer? pacer =
        effectiveStream ? (_activePacer = StreamPacer()) : null;

    for (int iteration = 0; iteration < _maxToolIterations; iteration++) {
      if (_wasCancelled) return;
      final holder = _RoundHolder();
      yield* _pacedRound(
        pacer: pacer,
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        history: history,
        stream: effectiveStream,
        temperature: temperature,
        reasoningEffort: reasoningEffort,
        tools: tools,
        toolNeedsFetch: toolNeedsFetch,
        toolSuppressSearch: toolSuppressSearch,
        toolFetchUrls: toolFetchUrls,
        searchEnabledOverride: searchEnabledOverride,
        searchModeOverride: searchModeOverride,
        searchToolModelOverride: searchToolModelOverride,
        webSearchSupportedOverride: webSearchSupportedOverride,
        maxTokens: maxTokens,
        holder: holder,
      );
      final res = holder.result;
      if (res == null) return;

      // Оборванный/неполный ответ не выглядит успешным: частичный текст
      // показан, неполные tool calls НЕ исполняются.
      if (res.incompleteReason.isNotEmpty) {
        if (!effectiveStream) {
          yield StreamChunk(
            res.content,
            res.reasoning,
            usage: res.usage,
            sources: res.sources,
          );
        }
        throw ChatServiceException(
          res.incompleteReason,
          incompleteKind: res.incompleteKind,
        );
      }

      if (res.toolCalls.isEmpty) {
        if (!effectiveStream) {
          yield StreamChunk(
            res.content,
            res.reasoning,
            usage: res.usage,
            sources: res.sources,
          );
        }
        return;
      }

      // В непотоковом ответе промежуточный раунд не отдаётся целиком:
      // его текст принадлежит вызову инструмента, а не итоговому ответу.
      // Но usage и источники этого раунда нельзя терять.
      if (!effectiveStream &&
          (res.usage != null || res.sources.isNotEmpty)) {
        yield StreamChunk(
          '',
          '',
          usage: res.usage,
          sources: res.sources,
        );
      }

      final callsPayload = <Map<String, dynamic>>[];
      final resolved = <_ToolCall>[];
      for (int i = 0; i < res.toolCalls.length; i++) {
        final c = res.toolCalls[i];
        final id = c.id.trim().isEmpty ? 'call_${iteration}_$i' : c.id.trim();
        resolved.add(_ToolCall(id: id, name: c.name, arguments: c.arguments));
        callsPayload.add({
          'id': id,
          'type': 'function',
          'function': {
            'name': c.name,
            'arguments': c.arguments.trim().isEmpty ? '{}' : c.arguments.trim(),
          },
        });
      }
      history.add({
        'role': 'assistant',
        'content': res.content,
        'tool_calls': callsPayload,
      });

      for (final call in resolved) {
        if (_wasCancelled) return;
        final args =
            call.arguments.trim().isEmpty ? '{}' : call.arguments.trim();
        yield StreamChunk(
          '',
          '',
          toolName: call.name,
          toolArgs: args,
          toolStatus: toolStatusRunning,
        );
        final tool = _findTool(tools, call.name);
        final ToolOutcome outcome;
        if (tool == null) {
          outcome = const ToolOutcome(
            false,
            'Ошибка: инструмент не найден среди доступных.',
          );
        } else if (tool.isModel) {
          // Модель-инструмент: через каталог может оказаться медиа-моделью.
          // События (прогресс видео-задачи, медиа-результат) идут в чат.
          // NOTE(heal1): у ModelToolRunner в репозитории нет runStream
          // (лог CI) и файла model_tool.dart не было прислано; запуск
          // живёт в ModelToolStreamRunner (services/model_tool_stream.dart)
          // с той же семантикой событий.
          ToolOutcome? collected;
          await for (final ev
              in ModelToolStreamRunner.run(tool, call.arguments)) {
            if (ev is ModelToolProgress) {
              yield StreamChunk(
                '',
                '',
                toolName: call.name,
                toolStatus: toolStatusRunning,
                toolJobId: ev.jobId,
                toolProgress: ev.percent,
              );
            } else if (ev is ModelToolDone) {
              collected = ToolOutcome(
                ev.ok,
                ev.text,
                media: List<ToolMedia>.of(ev.media),
              );
            }
          }
          outcome = collected ??
              const ToolOutcome(
                false,
                'Ошибка: пустой результат модели-инструмента.',
              );
        } else {
          outcome = await _executeTool(tool, call.arguments);
        }
        yield StreamChunk(
          '',
          '',
          toolName: call.name,
          toolStatus: outcome.ok ? toolStatusDone : toolStatusError,
          toolResult: outcome.text,
          toolMedia:
              outcome.media.isEmpty ? null : List<ToolMedia>.of(outcome.media),
        );
        history.add({
          'role': 'tool',
          'tool_call_id': call.id,
          'content': outcome.text,
        });
      }
    }

    if (_wasCancelled) return;
    final holder = _RoundHolder();
    yield* _pacedRound(
      pacer: pacer,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      history: history,
      stream: effectiveStream,
      temperature: temperature,
      reasoningEffort: reasoningEffort,
      tools: const <Tool>[],
      searchEnabledOverride: searchEnabledOverride,
      searchModeOverride: searchModeOverride,
      searchToolModelOverride: searchToolModelOverride,
      webSearchSupportedOverride: webSearchSupportedOverride,
      maxTokens: maxTokens,
      holder: holder,
    );
    final res = holder.result;
    if (res == null) return;
    if (res.incompleteReason.isNotEmpty) {
      if (!effectiveStream) {
        yield StreamChunk(
          res.content,
          res.reasoning,
          usage: res.usage,
          sources: res.sources,
        );
      }
      throw ChatServiceException(
        res.incompleteReason,
        incompleteKind: res.incompleteKind,
      );
    }
    if (!effectiveStream) {
      yield StreamChunk(
        res.content,
        res.reasoning,
        usage: res.usage,
        sources: res.sources,
      );
    }
  }

  Stream<StreamChunk> _pacedRound({
    required StreamPacer? pacer,
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<Map<String, dynamic>> history,
    required bool stream,
    double? temperature,
    String? reasoningEffort,
    required List<Tool> tools,
    bool toolNeedsFetch = false,
    bool toolSuppressSearch = false,
    List<String> toolFetchUrls = const <String>[],
    bool? searchEnabledOverride,
    String? searchModeOverride,
    String? searchToolModelOverride,
    bool? webSearchSupportedOverride,
    int? maxTokens,
    required _RoundHolder holder,
  }) {
    final src = _round(
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      history: history,
      stream: stream,
      temperature: temperature,
      reasoningEffort: reasoningEffort,
      tools: tools,
      toolNeedsFetch: toolNeedsFetch,
      toolSuppressSearch: toolSuppressSearch,
      toolFetchUrls: toolFetchUrls,
      searchEnabledOverride: searchEnabledOverride,
      searchModeOverride: searchModeOverride,
      searchToolModelOverride: searchToolModelOverride,
      webSearchSupportedOverride: webSearchSupportedOverride,
      maxTokens: maxTokens,
      holder: holder,
    );
    final p = pacer;
    if (p == null) return src;
    return _pacedStream(p, src);
  }

  Stream<StreamChunk> _pacedStream(StreamPacer pacer, Stream<StreamChunk> src) {
    final out = StreamController<StreamChunk>();
    StreamSubscription<StreamChunk>? sub;

    void cleanup() {
      sub?.cancel();
      sub = null;
      pacer.onTick = null;
      pacer.stop();
      if (identical(_activePacer, pacer)) _activePacer = null;
    }

    pacer.onTick = (portion) {
      if (!out.isClosed) out.add(StreamChunk(portion, ''));
    };
    _activePacer = pacer;
    pacer.start();

    sub = src.listen(
      (chunk) {
        if (out.isClosed) return;
        // L10-reasoning-e2e: метаданные (usage/sources/инструменты)
        // отдаются ОТДЕЛЬНЫМ пустым по content/reasoning чанком.
        // Раньше при наличии метаданных наружу уходил ЦЕЛЫЙ chunk, а
        // затем его reasoning и content добавлялись ещё раз — дубль
        // reasoning/контента, когда провайдер совмещает usage/sources
        // с delta. Текст теперь всегда идёт через pacer ровно один раз,
        // reasoning — ровно один раз отдельным чанком.
        final hasMeta = chunk.toolName != null ||
            chunk.toolArgs != null ||
            chunk.toolStatus != null ||
            chunk.toolResult != null ||
            chunk.toolJobId != null ||
            chunk.toolProgress != null ||
            chunk.toolMedia != null ||
            chunk.usage != null ||
            chunk.sources.isNotEmpty;
        if (hasMeta) {
          out.add(StreamChunk(
            '',
            '',
            toolName: chunk.toolName,
            toolArgs: chunk.toolArgs,
            toolStatus: chunk.toolStatus,
            toolResult: chunk.toolResult,
            toolJobId: chunk.toolJobId,
            toolProgress: chunk.toolProgress,
            toolMedia: chunk.toolMedia,
            usage: chunk.usage,
            sources: chunk.sources,
          ));
        }
        if (chunk.reasoning.isNotEmpty) {
          out.add(StreamChunk('', chunk.reasoning));
        }
        if (chunk.content.isNotEmpty) pacer.add(chunk.content);
      },
      onError: (Object e) {
        if (out.isClosed) return;
        // L59: остаток пейсера — уже полученный и оплаченный текст;
        // при неполном ответе (length/обрыв) он обязан дойти до чата
        // ДО ошибки, иначе частичный ответ теряет хвост в буфере.
        final rest = pacer.flush();
        if (rest.isNotEmpty) out.add(StreamChunk(rest, ''));
        out.addError(e);
        cleanup();
        out.close();
      },
      onDone: () {
        if (out.isClosed) return;
        final rest = pacer.flush();
        if (rest.isNotEmpty) out.add(StreamChunk(rest, ''));
        cleanup();
        out.close();
      },
      cancelOnError: false,
    );

    out.onCancel = () {
      cleanup();
    };
    return out.stream;
  }

  Future<ChatResult> sendMessageResult({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<Map<String, dynamic>> messages,
    double? temperature,
    String? reasoningEffort,
    List<Tool> tools = const <Tool>[],
  }) async {
    _searchPending = true;
    final holder = _RoundHolder();
    await _round(
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      history: <Map<String, dynamic>>[
        for (final m in messages) Map<String, dynamic>.of(m),
      ],
      stream: false,
      temperature: temperature,
      reasoningEffort: reasoningEffort,
      tools: tools,
      holder: holder,
    ).toList();
    final res = holder.result;
    return ChatResult(
      text: res?.content ?? '',
      reasoning: res?.reasoning ?? '',
      usage: res?.usage,
    );
  }

  Tool? _findTool(List<Tool> tools, String name) {
    for (final t in tools) {
      if (t.name == name) return t;
    }
    return null;
  }

  /// R-AUTH-1-switch-heal1 (лог CI run 47553047195, шаг 10 Run tests,
  /// R-AUTH-1-T-ROTATE: «Expected: false / Actual: <true> — протухший
  /// токен не остаётся в состоянии authenticated»): признак RouterAI —
  /// источник правды по адресу, объявлен ПЕРЕД [_isPolza] и используется
  /// ею как исключение. Старый fallback-слой
  /// ModelCatalogAdapter.providerIdFromBaseUrl написан до появления
  /// RouterAI и для адреса routerai.ru отвечает 'polza' (Polza —
  /// провайдер по умолчанию старого слоя), поэтому Polza-классификация
  /// по адаптеру одному доверять нельзя — тот же паттерн двойной
  /// проверки «адаптер || URL» применён в AsyncJobExecutor._createJob.
  /// Классификация важна и вне 401-обработчика: «provider: {sort}»,
  /// «web_search_options», «plugins: web» и блок reasoning —
  /// Polza-специфичные поля, отправлять их RouterAI нельзя.
  ///
  /// R-AUTH-1-fix3-runtests (лог CI run 47553875816): классификация
  /// heal1 сохранена, но настоящая причина падения T-ROTATE была другой —
  /// catch вокруг `yield*` вообще не исполнялся (см. комментарий
  /// в [_round]), поэтому перестановка веток внутри catch не могла
  /// изменить результат.
  ///
  /// R-CHAT-1-provider-search: классификация расширена — RouterAI
  /// принимает СВОЙ серверный инструмент поиска {'type':
  /// 'routerai:web_search'} (имя сверено с доками RouterAI в R-CHAT-1). Источники парсятся из citations/annotations ответа.
  static bool _isRouterAi(String baseUrl) =>
      EndpointPolicy.isRouterAiUrl(baseUrl);

  /// Признак Polza-подключения. RouterAI исключён ЯВНО по адресу
  /// (см. [_isRouterAi]): старый адаптер может вернуть 'polza' для
  /// не-Polza адресов, а «provider: {sort}», «web_search_options»,
  /// «plugins: web» и routing 401 — Polza-специфичные поля, отправлять
  /// их RouterAI нельзя.
  static bool _isPolza(String baseUrl) =>
      EndpointPolicy.isPolzaUrl(baseUrl);

  /// R-CHAT-1-provider-search: провайдеры, принимающие блок размышлений
  /// в OpenRouter-совместимом формате {"reasoning": {"effort": ...}}.
  /// У RouterAI этот формат документирован (supported_parameters —
  /// 'reasoning', а не 'reasoning_effort'), поэтому для RouterAI
  /// используется тот же объект, что и у Polza; прочие не-Polza
  /// провайдеры продолжают получать плоский 'reasoning_effort'
  /// (прежний контракт, не меняем без доказательств).
  static bool _reasoningObjectProvider(String baseUrl) =>
      _isPolza(baseUrl) || _isRouterAi(baseUrl);

  /// Признак «reasoning обязателен» (mandatory: true) из каталога Polza.
  ///
  /// Прокидывается из ActiveModelController (reasoningNoneAllowed) при
  /// разрешении активной модели.
  static bool Function(String model)? reasoningMandatoryProbe;

  static bool _reasoningMandatoryFor(String model) {
    try {
      return reasoningMandatoryProbe?.call(model) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// H3-reasoning-catalog: default_effort каталога для активной модели
  /// (канонический уровень из reasoningLevels, '' — уровней нет).
  ///
  /// Прокидывается из ActiveModelController (_activeReasoningDefault).
  /// Нужен для mandatory-моделей: пропуск блока reasoning недопустим
  /// (без блока у провайдера срабатывает поведение модели по умолчанию,
  /// в том числе reasoning_tokens = 0), поэтому вместо none/off/пустого
  /// уровня подставляется default_effort каталога.
  static String Function(String model)? reasoningDefaultProbe;

  static String _reasoningDefaultFor(String model) {
    try {
      return reasoningDefaultProbe?.call(model) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Признак «у модели есть нативный поиск» — источник: эвристика
  /// SearchCapabilityResolver (каталог поля native search не выражает).
  /// Подменяется тестами; null — используется резолвер.
  static bool Function(String model)? nativeSearchProbe;

  static bool _nativeSearchSupported(String model) {
    try {
      final probe = nativeSearchProbe;
      if (probe != null) return probe.call(model);
    } catch (_) {}
    return SearchCapabilityResolver.supportsNativeSearch(model);
  }

  /// Признак «модель умеет принимать вызов инструментов» (supportsTools
  /// каталога активной модели). Подключается из UI (chat_screen) перед
  /// отправкой; null/ошибка — данных нет, серверный инструмент не
  /// блокируется: отсутствие данных не запрещает polza:web_search.
  static bool Function(String model)? toolSupportProbe;

  static bool _toolsSupportedFor(String model) {
    try {
      final probe = toolSupportProbe;
      if (probe != null) return probe.call(model);
    } catch (_) {}
    return true;
  }

  /// R-MEDIA-1-chat-image: признак «диалоговая модель умеет отдавать
  /// картинки в ответе /chat/completions» — catalog
  /// mediaParams['chat_image_output'] (ставится парсером каталога
  /// RouterAI, R-CAT-1). Подменяется тестами; null — работает фоллбэк
  /// [_chatImageOutputEnabled].
  static bool Function(String model)? chatImageOutputProbe;

  /// R-MEDIA-1-chat-image: решает, нужно ли для модели RouterAI
  /// добавить в тело /chat/completions modalities ["image","text"].
  /// Источники признака по убыванию приоритета:
  ///  1) probe каталога (mediaParams['chat_image_output']);
  ///  2) output_modalities/isImageGenerator активной модели через слой
  ///     резолвера;
  ///  3) консервативный паттерн идентификатора ('...-image',
  ///     'gpt-image-...') — 'grok-imagine' НЕ совпадает ('image' как
  ///     самостоятельный токен пути/суффикса), ложных срабатываний на
  ///     текстовых моделях нет.
  static bool _chatImageOutputEnabled(String baseUrl, String model) {
    try {
      final probe = chatImageOutputProbe;
      if (probe != null) return probe.call(model);
    } catch (_) {}
    try {
      final providerId =
          ModelCatalogAdapter.providerIdFromBaseUrl(baseUrl) ?? '';
      final info = ModelInfoResolver.resolveModel(providerId, model);
      if (info.outputModalities.contains(Modality.image) ||
          info.isImageGenerator) {
        return true;
      }
    } catch (_) {}
    return _chatImageModelIdPattern.hasMatch(model.trim().toLowerCase());
  }

  static final RegExp _chatImageModelIdPattern =
      RegExp(r'(?:^|[/_-])image(?:$|[/_-])', caseSensitive: false);

  static String? _plainString(Object? v) {
    if (v == null) return null;
    final t = v.toString().trim();
    return t.isEmpty ? null : t;
  }

  /// Текст рассуждений из message/delta: RouterAI присылает строку в
  /// поле `reasoning` (или null), Polza/OpenAI-совместимые — в
  /// `reasoning_content`; встречается также объект с `content`/`text`.
  /// null, пустая строка и объект без текста НЕ превращаются в
  /// выдуманный текст; результат сохраняется как пришёл (без trim).
  static String _reasoningFrom(Map? source) {
    if (source == null) return '';
    final rc = source['reasoning_content'];
    if (rc is String && rc.isNotEmpty) return rc;
    final raw = source['reasoning'];
    if (raw is String) return raw;
    if (raw is Map) {
      final t = raw['content'] ?? raw['text'];
      if (t is String) return t;
    }
    return '';
  }

  static String? _normalizeAspectRatio(Object? v) {
    final s = _plainString(v);
    if (s == null) return null;
    final m = RegExp(r'^(\d+)\s*[:/]\s*(\d+)$').firstMatch(s);
    if (m != null) return '${m.group(1)}:${m.group(2)}';
    return s;
  }

  /// A2-9 (IM1-8): `image_config.image_size` принимает ТОЛЬКО тиры
  /// '1K'/'2K'/'4K'/'512'. Пиксельные размеры ('1024x1024') и прочие
  /// строки в image_size не попадают — пиксели идут в 'size', а не в
  /// image_size (A2-9-T-SIZE).
  static bool _isImageConfigSizeTier(String value) {
    final t = value.trim().toUpperCase();
    return t == '1K' || t == '2K' || t == '4K' || t == '512';
  }

  /// Эффективный режим поиска с учётом возможностей модели:
  /// «нативный» у модели БЕЗ нативного поиска переводится в «провайдер» —
  /// серверный инструмент поиска даёт реальные источники и не даёт
  /// модели выдумывать ссылки. Остальные режимы — как выбрано.
  ///
  /// L5-routerai-search-modes: то же правило применено к RouterAI —
  /// как в фиксе Polza. Модель без нативного поиска (например
  /// anthropic haiku 5.5) не получает «нативный» режим: RouterAI
  /// выполняет поиск серверно инструментом routerai:web_search, и
  /// «нативный» у такой модели работал бы вхолостую. Не-Polza и
  /// не-RouterAI провайдеры не изменяются (их контракт не выдумываем).
  static SearchMode effectiveSearchMode({
    required String baseUrl,
    required String model,
    required SearchMode mode,
  }) {
    if (_isPolza(baseUrl) || _isRouterAi(baseUrl)) {
      if (mode == SearchMode.native && !_nativeSearchSupported(model)) {
        return SearchMode.provider;
      }
    }
    return mode;
  }

  /// L10-reasoning-e2e: канонический уровень reasoning, выбранный ТОЛЬКО
  /// из каталога активной модели. Возвращает значение каталога в его
  /// исходном написании: `none` остаётся `none` (не превращается в
  /// `off`), неизвестные enum-значения не теряются. Если сохранённый
  /// уровень не входит в список модели, берётся default_effort каталога,
  /// затем первый уровень каталога; пустой список уровней — null
  /// (блок reasoning не отправляется и не выдумывается).
  static String? resolveReasoningEffort({
    required bool supported,
    required List<String> levels,
    String? savedLevel,
    String defaultEffort = '',
  }) {
    if (!supported || levels.isEmpty) return null;
    String? match(String? value) {
      final v = (value ?? '').trim();
      if (v.isEmpty) return null;
      final low = v.toLowerCase();
      for (final l in levels) {
        final raw = l.trim();
        if (raw.toLowerCase() == low) return raw;
      }
      return null;
    }

    final first = levels.first.trim();
    return match(savedLevel) ??
        match(defaultEffort) ??
        (first.isEmpty ? null : first);
  }

  /// Payload размышлений: выбранный уровень уходит провайдеру КАК ЕСТЬ,
  /// без ремапа (low не превращается в medium, xhigh/max — в high).
  ///
  /// H3-reasoning-catalog: уровни даёт ТОЛЬКО каталог активной модели.
  ///  - пустой уровень / 'off' — блок reasoning НЕ отправляется:
  ///    отсутствие блока означает поведение модели по умолчанию
  ///    (reasoning_tokens = 0 у моделей без обязательного reasoning);
  ///  - 'none' для Polza и RouterAI — ЯВНЫЙ effort: none
  ///    («рассуждения отключены»). Если каталог объявил reasoning
  ///    обязательным (mandatory), none/off/пустой уровень ЗАМЕНЯЮТСЯ
  ///    на default_effort каталога: у mandatory-модели блок reasoning
  ///    обязан уйти в запрос всегда, а не опускаться. Для прочих
  ///    не-Polza провайдеров контракт 'none' неизвестен — выдумывать
  ///    поле нельзя;
  ///  - валидный уровень каталога — {"reasoning": {"effort": "<level>"}}
  ///    как есть, включая 'none' для моделей с mandatory: false.
  ///
  /// R-CHAT-1-provider-search: RouterAI использует тот же объект
  /// reasoning ({"reasoning": {"effort": ...}}), а не плоский
  /// 'reasoning_effort' — в supported_parameters эндпоинтов RouterAI
  /// параметр называется 'reasoning' (OpenRouter-совместимый формат).
  /// Пустой reasoningEffort (у модели каталога RouterAI уровней нет —
  /// в GET /api/v1/models нет объекта reasoning с supported_efforts)
  /// гарантирует, что блок не отправится вовсе.
  ///
  /// Адаптивный reasoning (type: adaptive + effort_level) документация
  /// разрешает только моделям с адаптивным мышлением; наш каталог этого
  /// признака не выражает, поэтому type/effort_level не отправляются —
  /// ничего не выдумываем.
  static Map<String, dynamic> _buildReasoningPayload({
    required String baseUrl,
    required String model,
    required String? reasoningEffort,
  }) {
    final effort = (reasoningEffort ?? '').trim().toLowerCase();
    final mandatory = _reasoningMandatoryFor(model);

    if (effort.isEmpty || effort == 'off' || effort == 'default') {
      if (mandatory) {
        return _mandatoryDefaultPayload(baseUrl, model);
      }
      return const <String, dynamic>{};
    }

    if (effort == 'none') {
      if (mandatory) {
        return _mandatoryDefaultPayload(baseUrl, model);
      }
      if (_reasoningObjectProvider(baseUrl)) {
        // none — легальное значение: «рассуждения отключены».
        return <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'none'},
        };
      }
      // Контракт не-Polza провайдеров неизвестен: не выдумываем.
      return const <String, dynamic>{};
    }

    if (_reasoningObjectProvider(baseUrl)) {
      return <String, dynamic>{
        'reasoning': <String, dynamic>{'effort': effort},
      };
    }

    // Уровень как есть: нормализацию до ближайшего поддерживаемого
    // выполняет провайдер (документация Polza), не клиент.
    return <String, dynamic>{'reasoning_effort': effort};
  }

  /// Блок reasoning с default_effort каталога для mandatory-модели
  /// (H3-reasoning-catalog). Дефолт неизвестен (либо сам равен none/off) —
  /// блок не отправляется: подменять значение выдуманным нельзя.
  static Map<String, dynamic> _mandatoryDefaultPayload(
    String baseUrl,
    String model,
  ) {
    final def = _reasoningDefaultFor(model).trim().toLowerCase();
    if (def.isEmpty || def == 'none' || def == 'off') {
      return const <String, dynamic>{};
    }
    if (_reasoningObjectProvider(baseUrl)) {
      return <String, dynamic>{
        'reasoning': <String, dynamic>{'effort': def},
      };
    }
    return <String, dynamic>{'reasoning_effort': def};
  }

  /// Тестовый доступ к payload размышлений.
  @visibleForTesting
  static Map<String, dynamic> reasoningPayloadForTest({
    required String baseUrl,
    required String model,
    String? reasoningEffort,
  }) =>
      _buildReasoningPayload(
        baseUrl: baseUrl,
        model: model,
        reasoningEffort: reasoningEffort,
      );

  /// Payload выбора провайдера Polza: настройка из настроек приложения
  /// (по умолчанию сортировка по цене — самый дешёвый). Конкретный
  /// провайдер не закрепляется; автоматический автороутинг не считается
  /// доказательством минимальной цены.
  ///
  /// R-CHAT-1-provider-search: для RouterAI возвращается {} — сортировка
  /// по минимальной цене работает у него нативно через стандартный
  /// алгоритм балансировки (приоритет низкой цены среди стабильных
  /// провайдеров), а поля provider.order/only/ignore/allow_fallbacks
  /// в тело без выбора пользователя не отправляются и не выдумываются.
  @visibleForTesting
  static Map<String, dynamic> providerSelectionPayload(String baseUrl) {
    if (!_isPolza(baseUrl)) return const <String, dynamic>{};
    final sort = settings.providerSort.trim().toLowerCase();
    if (sort.isEmpty) return const <String, dynamic>{};
    return <String, dynamic>{
      'provider': <String, dynamic>{'sort': sort},
    };
  }

  /// Документированный параметр нативного поиска Polza для
  /// Chat Completions: `web_search_options`. Поиск выполняет провайдер
  /// модели, если умеет, иначе Polza — запрос не падает. Для не-Polza
  /// провайдеров параметр не выдумывается.
  ///
  /// F2-search-provider: добавляется ТОЛЬКО для моделей с нативным
  /// поиском (режим «нативный» у модели без нативного поиска заранее
  /// переводится в «провайдер» — effectiveSearchMode), чтобы модель
  /// не имитировала поиск выдуманными ссылками.
  @visibleForTesting
  static Map<String, dynamic> nativeSearchBodyPayload(String baseUrl) {
    if (!_isPolza(baseUrl)) return const <String, dynamic>{};
    return <String, dynamic>{'web_search_options': <String, dynamic>{}};
  }

  /// L23-tools-fetch: дополнительные поля тела запроса для серверных
  /// инструментов Polza. Общий лимит вызовов `max_tool_calls` живёт
  /// в теле запроса (документация gaidy/server-tools: по умолчанию
  /// 10, максимум 30), а `max_uses` — в parameters инструмента.
  /// Исследованию (поиск + чтение) задаём 20 явно: 10 поисков +
  /// до 10 чтений страниц (решение владельца 2026-12-24: deep
  /// research читает до десяти страниц), чтобы чтения не съедали
  /// поиски из общего десятка.
  @visibleForTesting
  static Map<String, dynamic> serverToolBodyExtras({
    required String baseUrl,
    bool needsFetch = false,
    bool suppressSearch = false,
  }) {
    if (_isPolza(baseUrl) && needsFetch && !suppressSearch) {
      return <String, dynamic>{'max_tool_calls': 20};
    }
    return const <String, dynamic>{};
  }

  /// Серверные инструменты поиска для тела запроса:
  ///  - native — поиск выполняет сама модель: документированный параметр
  ///    тела `web_search_options` (добавляется в _roundOnce). У модели
  ///    БЕЗ нативного поиска режим заранее переводится в provider
  ///    (effectiveSearchMode) — здесь инструменты добавятся от provider.
  ///    Обычный поиск web_fetch не подразумевает: чтение страниц
  ///    добавляется только инструментами плюсика (L23, needsFetch);
  ///  - provider — серверный поиск: для Polza polza:web_search
  ///    (НЕ зависит от нативного поиска модели и НЕ блокируется его
  ///    отсутствием), для RouterAI — routerai:web_search (имя сверено
  ///    с доками RouterAI: routerai.ru/docs/guides/overview/plugins/
  ///    web-search — элемент массива tools с type "routerai:web_search"),
  ///    для остальных — web_search (legacy-контракт), если модель
  ///    умеет искать;
  ///  - off / modelAsTool / customApi — инструменты поиска
  ///    не добавляются (modelAsTool ищет отдельной моделью до запроса).
  ///
  /// [toolsSupported] — признак «модель принимает вызов инструментов»
  /// (supportsTools каталога): false — серверный инструмент не
  /// прикрепляется к запросу, поиск выполняется предзапросом
  /// (modelAsTool в _roundOnce).
  @visibleForTesting
  static List<Map<String, dynamic>> builtinSearchTools({
    required String baseUrl,
    required String model,
    required bool searchEnabled,
    required SearchMode mode,
    required bool webSearchSupported,
    bool toolsSupported = true,
    bool needsFetch = false,
    bool suppressSearch = false,
    List<String> fetchUrls = const <String>[],
  }) {
    final out = <Map<String, dynamic>>[];
    if (!searchEnabled && !needsFetch) return out;

    // L23-tools-fetch: выжимка по ссылке — ТОЛЬКО чтение страницы,
    // без веб-поиска. Polza: модель сама открывает URL из задания
    // бесплатным polza:web_fetch. RouterAI: routerai:web_fetch
    // принудительный, URL передаём явно из текста пользователя;
    // ссылки нет — инструмент не прикрепляем и не выдумываем,
    // скрипт попросит ссылку или текст.
    if (suppressSearch) {
      if (!needsFetch || !toolsSupported) return out;
      if (_isPolza(baseUrl)) {
        out.add(<String, dynamic>{
          'type': 'polza:web_fetch',
          'parameters': <String, dynamic>{
            'max_uses': fetchUrls.isEmpty
                ? 3
                : fetchUrls.length.clamp(1, 10),
            'max_characters': 20000,
          },
        });
      } else if (_isRouterAi(baseUrl) && fetchUrls.isNotEmpty) {
        out.add(<String, dynamic>{
          'type': 'routerai:web_fetch',
          'parameters': <String, dynamic>{
            'urls': fetchUrls,
            'max_uses': fetchUrls.length.clamp(1, 20),
          },
        });
      }
      return out;
    }

    if (!searchEnabled) return out;
    if (_isPolza(baseUrl)) {
      if (!toolsSupported) {
        // Модель не умеет принимать вызовы инструментов: серверный
        // инструмент не прикрепляется; _roundOnce выполняет поиск
        // предзапросом «модель-инструмент» (плагин web Polza).
        return out;
      }
      var effective = mode;
      if (needsFetch) {
        // L23-tools-fetch: исследование — поиск + чтение страниц
        // серверными инструментами, независимо от режима капсулы.
        effective = SearchMode.provider;
      } else if (effective == SearchMode.native &&
          !_nativeSearchSupported(model)) {
        // F2-search-provider: «нативный» только у моделей с нативным
        // поиском; у остальных — «провайдер» (серверный polza:web_search):
        // реальные источники вместо выдуманных ссылок.
        effective = SearchMode.provider;
      }
      switch (effective) {
        case SearchMode.native:
          break;
        case SearchMode.provider:
          // L14: лимит поисков задан параметром инструмента явно
          // (документированный max_uses), а не текстом в промпте.
          // Значение 10 — решение владельца (2026-12-23) вместо
          // умолчания Polza (3); цена поиска 0,50 ₽/вызов.
          out.add(<String, dynamic>{
            'type': 'polza:web_search',
            'parameters': <String, dynamic>{'max_uses': 10},
          });
          if (needsFetch) {
            // Чтение первоисточников бесплатным polza:web_fetch:
            // до 10 страниц по 20000 символов — решение владельца
            // 2026-12-24 («оставь до 10 страниц, это же deep research»),
            // экономия токенов тут не приоритет. Общий потолок —
            // max_tool_calls: 20 в теле запроса (serverToolBodyExtras).
            out.add(<String, dynamic>{
              'type': 'polza:web_fetch',
              'parameters': <String, dynamic>{
                'max_uses': 10,
                'max_characters': 20000,
              },
            });
          }
        case SearchMode.off:
        case SearchMode.modelAsTool:
        case SearchMode.customApi:
          break;
      }
      return out;
    }
    if (_isRouterAi(baseUrl)) {
      // R-CHAT-1-provider-search: серверный инструмент поиска RouterAI.
      // Имя сверено с живой документацией RouterAI
      // (routerai.ru/docs/guides/overview/plugins/web-search):
      // поиск включается элементом массива tools вида
      // {"type": "routerai:web_search", "parameters": {...}}.
      // Legacy-тип 'web_search' RouterAI не принимает, и webSearchSupported
      // (probe старого контракта) для RouterAI не учитывается.
      if (!toolsSupported) {
        // Модель не принимает вызовы инструментов: серверный инструмент
        // не прикрепляется; _roundOnce выполняет поиск предзапросом
        // «модель-инструмент» (плагин web RouterAI — как у Polza).
        return out;
      }
      var effective = mode;
      if (needsFetch) {
        // L23-tools-fetch: исследование на RouterAI — поиск один раз
        // перед ответом (engine exa); принудительный fetch без
        // известных URL не выдумываем.
        effective = SearchMode.provider;
      } else if (effective == SearchMode.native &&
          !_nativeSearchSupported(model)) {
        // L5-routerai-search-modes: то же правило, что в фиксе Polza —
        // «нативный» только у моделей с нативным поиском; у остальных —
        // «провайдер» (серверный routerai:web_search): реальные источники
        // вместо выдуманных ссылок.
        effective = SearchMode.provider;
      }
      switch (effective) {
        case SearchMode.provider:
          // L5-routerai-search-modes: движок Exa задан ЯВНО. Без
          // параметров RouterAI применяет движок по умолчанию `native` —
          // поиск инструментами провайдера модели (Anthropic, OpenAI,
          // Perplexity, xAI), и у модели, чей провайдер нативного
          // веб-поиска не поддерживает, поиск МОЛЧА не выполняется:
          // ответ 200 без аннотаций и без ошибки (живой тест L5 —
          // «молча НИЧЕГО»). Движок `exa` — документированный
          // собственный поисковый движок RouterAI (routerai.ru/docs/
          // guides/overview/plugins/web-search), выполняется для любой
          // модели, источники приходят аннотациями url_citation.
          out.add(<String, dynamic>{
            'type': 'routerai:web_search',
            'parameters': <String, dynamic>{'engine': 'exa'},
          });
        case SearchMode.native:
          // L5-routerai-search-modes: у модели С нативным поиском режим
          // «нативный» включает РЕАЛЬНЫЙ поиск — серверный инструмент
          // RouterAI с документированным движком `native` (поиск
          // инструментами провайдера модели). Раньше ветка ничего не
          // отправляла — поиск не выполнялся молча.
          out.add(<String, dynamic>{
            'type': 'routerai:web_search',
            'parameters': <String, dynamic>{'engine': 'native'},
          });
        case SearchMode.off:
        case SearchMode.modelAsTool:
        case SearchMode.customApi:
          break;
      }
      return out;
    }
    final nativeSearch = _nativeSearchSupported(model);
    if (mode == SearchMode.native || mode == SearchMode.provider) {
      if (nativeSearch || webSearchSupported) {
        out.add(<String, dynamic>{'type': 'web_search'});
      }
    }
    return out;
  }

  Stream<StreamChunk> _round({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<Map<String, dynamic>> history,
    required bool stream,
    double? temperature,
    String? reasoningEffort,
    required List<Tool> tools,
    bool toolNeedsFetch = false,
    bool toolSuppressSearch = false,
    List<String> toolFetchUrls = const <String>[],
    bool? searchEnabledOverride,
    String? searchModeOverride,
    String? searchToolModelOverride,
    bool? webSearchSupportedOverride,
    int? maxTokens,
    required _RoundHolder holder,
  }) async* {
    // Автоматических повторов после 400 больше нет: распознанный
    // параметр (в том числе tools или reasoning) не удаляется молча,
    // ошибка 400 показывается пользователю как есть.
    //
    // R-AUTH-1-fix3-runtests (лог CI run 47553875816, шаг 10 Run tests,
    // единственное падение R-AUTH-1-T-ROTATE :511: «Expected: false /
    // Actual: <true> — протухший токен не остаётся в состоянии
    // authenticated»). Раунд потребляется через `await for`, а не через
    // `yield*`. Семантика Dart: `yield* s` компилируется в
    // `controller.addStream(s, cancelOnError: false)` — ошибка
    // делегируемого потока доставляется слушателю КАК СОБЫТИЕ, минуя
    // тело генератора (dart-lang/sdk #52464,
    // `_AsyncStarStreamController.addStream`). Поэтому обёртка
    // `try { yield* _roundOnce(...) } on ChatServiceException` не
    // исполнялась НИКОГДА: обработчик 401 был мёртвым кодом, OAuth-сессия
    // при 401 не закрывалась, и протухший токен оставался authenticated
    // в момент доставки ошибки в чат. Именно поэтому heal1 (перестановка
    // веток внутри никогда не исполнявшегося catch) не изменил результат
    // ни на бит. `await for` в противоположность yield* БРОСАЕТ ошибку
    // потока в тело генератора (документированная семантика await-for:
    // «the error is thrown by the loop»): catch гарантированно
    // исполняется, и `rethrow` отдаёт ошибку потребителю только ПОСЛЕ
    // завершения `await logout()` — пользователь видит карточку AuthError
    // (401) при уже закрытой сессии.
    // L43/L65: запомненные уровни RouterAI применяются сразу, без
    // заведомо падающего запроса: medium при low/high/max уходит
    // как high, none без поддержки — самый низкий (low), старый
    // 'default' — ближайший к medium.
    var effectiveEffort = reasoningEffort;
    // L49-B8: выученные уровни — тройки этого маршрута.
    final learnedIdentity = modelIdentityForRoute(
      baseUrl: baseUrl,
      modelId: model,
      connectionId: ModelTypeOverrideStore.resolveConnectionId(
        baseUrl: baseUrl,
        apiKey: apiKey,
      ),
    );
    if (_isRouterAi(baseUrl)) {
      final learned = settings.learnedLevelsFor(baseUrl, model,
          identity: learnedIdentity);
      final wanted = (reasoningEffort ?? '').trim().toLowerCase();
      if (learned.isNotEmpty && wanted.isNotEmpty &&
          !learned.contains(wanted)) {
        effectiveEffort = nearestSupportedEffort(wanted, learned) ?? '';
      }
    }
    var yieldedAny = false;
    try {
      await for (final chunk in _roundOnce(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        history: history,
        stream: stream,
        temperature: temperature,
        reasoningEffort: effectiveEffort,
        tools: tools,
        toolNeedsFetch: toolNeedsFetch,
        toolSuppressSearch: toolSuppressSearch,
        toolFetchUrls: toolFetchUrls,
        searchEnabledOverride: searchEnabledOverride,
        searchModeOverride: searchModeOverride,
        searchToolModelOverride: searchToolModelOverride,
        webSearchSupportedOverride: webSearchSupportedOverride,
        maxTokens: maxTokens,
        holder: holder,
      )) {
        yieldedAny = true;
        yield chunk;
      }
    } on ChatServiceException catch (e) {
      // L43/L65: ошибка reasoning_effort RouterAI (ответ 200 с
      // error или HTTP-ошибка с тем же текстом) учит приложение
      // уровням модели (rememberReasoningLevels перезаписывает
      // прежний список) и повторяет запрос один раз ближайшим
      // уровнем (none отклонён -> low). Ошибка бесплатна: usage
      // первого запроса не yielded, журнал пишет одну запись по
      // usage повтора под тем же резервом действия. Пользователь
      // ошибки не видит при успешном повторе, сырой текст — никогда.
      final raw = e.providerMessage.isNotEmpty
          ? e.providerMessage
          : '${e.message} ${e.diagnostic}';
      final learned = _isRouterAi(baseUrl) && !yieldedAny && !_wasCancelled
          ? parseSupportedReasoningEfforts(raw)
          : const <String>[];
      if (learned.isNotEmpty) {
        settings.rememberReasoningLevels(baseUrl, model, learned,
            identity: learnedIdentity);
        final wanted =
            (effectiveEffort ?? reasoningEffort ?? '').trim().toLowerCase();
        final retryEffort = nearestSupportedEffort(wanted, learned) ?? '';
        try {
          await for (final chunk in _roundOnce(
            baseUrl: baseUrl,
            apiKey: apiKey,
            model: model,
            history: history,
            stream: stream,
            temperature: temperature,
            reasoningEffort: retryEffort,
            tools: tools,
            toolNeedsFetch: toolNeedsFetch,
            toolSuppressSearch: toolSuppressSearch,
            toolFetchUrls: toolFetchUrls,
            searchEnabledOverride: searchEnabledOverride,
            searchModeOverride: searchModeOverride,
            searchToolModelOverride: searchToolModelOverride,
            webSearchSupportedOverride: webSearchSupportedOverride,
            maxTokens: maxTokens,
            holder: holder,
          )) {
            yield chunk;
          }
          return;
        } on ChatServiceException catch (retryError) {
          // Повтор не удался: человеческая ошибка, сырой текст
          // провайдера с угловыми скобками не показываем.
          throw ChatServiceException(
            'Модель не приняла уровень мышления '
            '(${learned.join(', ')}). Повторите запрос.',
            statusCode: retryError.statusCode,
            diagnostic: retryError.diagnostic,
            providerMessage: retryError.providerMessage,
          );
        }
      }
      if (e.statusCode == 401 && !_wasCancelled) {
        final usedKey = apiKey
            .trim()
            .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
        final routerToken = routerAiAuth.accessToken.trim();
        final polzaToken = polzaAuth.accessToken.trim();
        if (usedKey.isNotEmpty && usedKey == routerToken) {
          try {
            await routerAiAuth.logout();
          } catch (_) {}
        } else if (usedKey.isNotEmpty && usedKey == polzaToken) {
          try {
            await polzaAuth.logout();
          } catch (_) {}
        }
      }
      rethrow;
    }
  }

  /// Неполнота ответа; '' — ответ полный.
  ///
  /// Полный ответ: [DONE] получен ИЛИ finish_reason == 'stop' ИЛИ
  /// finish_reason штатно завершает раунд вызова инструментов
  /// ('tool_calls' / 'function_call' — стандартное завершение OpenAI-
  /// совместимого API, когда модель запросила исполнение инструментов;
  /// исполнение tool calls продолжается в sendMessage).
  /// Неполный: finish_reason length/content_filter и т.п.
  /// либо поток оборван — ни [DONE], ни finish_reason.
  /// Машинный вид неполноты ('' — ответ полный) для
  /// [ChatServiceException.incompleteKind].
  @visibleForTesting
  static String incompleteKindOf({
    required bool sawDone,
    required String finishReason,
  }) {
    final fr = finishReason.trim().toLowerCase();
    if (fr.isNotEmpty &&
        fr != 'stop' &&
        fr != 'tool_calls' &&
        fr != 'function_call') {
      return fr;
    }
    if (!sawDone && fr.isEmpty) return 'broken_stream';
    return '';
  }

  /// L59: человеческий текст неполного ответа. Служебные
  /// finish_reason/[DONE] пользователю не показываются (живой скрин
  /// Tedd: «Ошибка генерации… finish_reason «length»»): вид неполноты
  /// несёт [incompleteKindOf], текст объясняет последствие.
  @visibleForTesting
  static String incompleteReasonOf({
    required bool sawDone,
    required String finishReason,
  }) {
    return switch (incompleteKindOf(
      sawDone: sawDone,
      finishReason: finishReason,
    )) {
      '' => '',
      'length' => 'Модель достигла лимита длины ответа и не успела '
          'закончить.',
      'content_filter' => 'Провайдер остановил ответ фильтром '
          'содержимого, ответ неполный.',
      'broken_stream' => 'Соединение оборвалось до конца ответа.',
      _ => 'Провайдер завершил ответ раньше времени, ответ неполный.',
    };
  }

  /// L59: лимит вывода для документального запроса — только значение
  /// каталога модели (max_completion_tokens), ничего не выдумываем.
  /// Без явного max_tokens действует умолчание провайдера, которое
  /// при включённых размышлениях и поиске может целиком уйти на них:
  /// документ не успевает начаться, поток завершается length.
  /// Обычным ответам поле не добавляется (прежнее поведение).
  /// Каталог перечислил supported_parameters и max_tokens среди них
  /// нет — поле не отправляем; пустой список — данных нет, стандартное
  /// поле OpenAI-совместимого API отправляется со значением каталога.
  static int? maxTokensForRequest({
    required bool documentRequest,
    required int? catalogMaxCompletionTokens,
    List<String> supportedParams = const <String>[],
  }) {
    if (!documentRequest) return null;
    final limit = catalogMaxCompletionTokens;
    if (limit == null || limit <= 0) return null;
    if (supportedParams.isNotEmpty &&
        !supportedParams.contains('max_tokens') &&
        !supportedParams.contains('max_completion_tokens')) {
      return null;
    }
    return limit;
  }

  Stream<StreamChunk> _roundOnce({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<Map<String, dynamic>> history,
    required bool stream,
    double? temperature,
    String? reasoningEffort,
    required List<Tool> tools,
    bool toolNeedsFetch = false,
    bool toolSuppressSearch = false,
    List<String> toolFetchUrls = const <String>[],
    bool? searchEnabledOverride,
    String? searchModeOverride,
    String? searchToolModelOverride,
    bool? webSearchSupportedOverride,
    int? maxTokens,
    required _RoundHolder holder,
  }) async* {
    final client = http.Client();
    _client = client;
    try {
      final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

      // A2-2: чистый ключ вычисляется один раз ДО запроса. Пустой ключ —
      // честная ошибка без сетевого вызова: запрос без ключа (пустой
      // заголовок «Bearer ») не должен покидать приложение, провайдер
      // ответил бы 401/400.
      final cleanKey = apiKey
          .trim()
          .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
      if (cleanKey.isEmpty) {
        throw ChatServiceException(
          'Нет ключа доступа: для этого подключения не настроен API-ключ. '
          'Войдите через провайдера или укажите ключ в настройках.',
          url: '$base/chat/completions',
        );
      }

      final uri = Uri.parse('$base/chat/completions');
      final isPolza = _isPolza(base);
      final isRouterAiConn = _isRouterAi(base);
      // L23-tools-fetch: выжимка по ссылке — только чтение страницы,
      // веб-поиск в этом запросе запрещён, даже если капсула включена.
      final searchEnabled =
          (searchEnabledOverride ?? chatSearch.enabled) &&
              !toolSuppressSearch;
      var searchMode = SearchModes.fromId(
          searchModeOverride ?? settings.searchMode);
      final firstRound = _searchPending;
      _searchPending = false;

      // ---- F2-search-provider: приведение режима поиска к
      // возможностям модели (источник — резолвер/каталог).
      // 1) «Нативный» работает ТОЛЬКО у моделей с нативным поиском;
      //    у остальных — «провайдер» (серверный polza:web_search):
      //    реальные источники вместо выдуманных ссылок.
      // 2) «Провайдер» не зависит от нативного поиска, но серверный
      //    инструмент можно прикрепить только к модели, принимающей
      //    вызовы инструментов (supportsTools каталога == false —
      //    ожидаем отказ API). Для таких моделей поиск уходит в
      //    предзапрос «модель-инструмент» (плагин web Polza работает
      //    с любой моделью); для не-Polza — прежнее поведение.
      final modelAcceptsTools = _toolsSupportedFor(model);
      if (searchEnabled) {
        searchMode = effectiveSearchMode(
          baseUrl: base,
          model: model,
          mode: searchMode,
        );
        if (searchMode == SearchMode.provider &&
            (isPolza || isRouterAiConn) &&
            !modelAcceptsTools) {
          // R-CHAT-1-provider-search: для RouterAI — тот же фоллбэк,
          // что у Polza: без вызова инструментов серверный
          // routerai:web_search не прикрепляется, поиск выполняется
          // предзапросом «модель-инструмент» (плагин web работает
          // с любой моделью).
          searchMode = SearchMode.modelAsTool;
        }
      }

      // ---- Режим «Модель-инструмент»: предварительный запрос к
      // поисковой модели. Поиск ВКЛЮЧАЕТСЯ В API (плагин web Polza /
      // RouterAI либо серверный web_search), а не просьба текстом.
      // Результат встраивается в контекст, источники и usage предзапроса
      // доходят до чата, ошибки ПОКАЗЫВАЮТСЯ, а не молчат.
      if (firstRound &&
          searchEnabled &&
          searchMode == SearchMode.modelAsTool) {
        // Выбранная пользователем поисковая модель. Если она не выбрана
        // (в том числе запасной путь режима «провайдер» для модели без
        // вызова инструментов) — Polza и RouterAI ищут плагином web через
        // текущую модель: отдельная поисковая модель не нужна.
        final configured =
            (searchToolModelOverride ?? settings.searchToolModel).trim();
        final sm = configured.isNotEmpty
            ? configured
            : ((isPolza || isRouterAiConn) ? model : '');
        final q = _lastUserText(history);
        if (sm.isNotEmpty && q.isNotEmpty) {
          final res = await _preQuerySearchModel(
            baseUrl: baseUrl,
            apiKey: apiKey,
            searchModelId: sm,
            query: q,
            // L49-A: короткий контекст темы, чтобы «про это»
            // разрешалось по разговору, а не искалось буквально.
            context: _searchContext(history, q),
          );
          if (res.usage != null) {
            yield StreamChunk('', '', usage: res.usage);
          }
          if (res.sources.isNotEmpty) {
            yield StreamChunk('', '', sources: List<String>.of(res.sources));
          }
          final preError = res.error.trim();
          if (preError.isNotEmpty) {
            yield StreamChunk(
              '',
              '',
              toolName: preQueryToolName,
              toolArgs: q,
              toolStatus: toolStatusRunning,
            );
            yield StreamChunk(
              '',
              '',
              toolName: preQueryToolName,
              toolStatus: toolStatusError,
              toolResult: preError,
            );
          }
          if (res.text.trim().isNotEmpty) {
            final ctx =
                'Результаты поиска по запросу пользователя:\n${res.text}';
            var injected = false;
            for (int i = 0; i < history.length; i++) {
              if (history[i]['role'] == 'system') {
                final existing = history[i]['content']?.toString() ?? '';
                history[i] = <String, dynamic>{
                  'role': 'system',
                  'content': '$existing\n\n$ctx',
                };
                injected = true;
                break;
              }
            }
            if (!injected) {
              history.insert(0, <String, dynamic>{
                'role': 'system',
                'content': ctx,
              });
            }
          }
        }
      }

      // ---- Built-in tools: Polza server-side инструменты.
      final builtin = builtinSearchTools(
        baseUrl: base,
        model: model,
        searchEnabled: searchEnabled,
        mode: searchMode,
        webSearchSupported:
            webSearchSupportedOverride ?? settings.webSearchSupported,
        toolsSupported: modelAcceptsTools,
        needsFetch: toolNeedsFetch,
        suppressSearch: toolSuppressSearch,
        fetchUrls: toolFetchUrls,
      );
      // L14: служебные детали поиска (лимиты/остатки вызовов из
      // описания серверного инструмента провайдера) не должны
      // попадать в видимые размышления и ответ. Чисел здесь нет:
      // лимит задан параметром max_uses инструмента.
      if (searchEnabled && builtin.isNotEmpty) {
        const note = 'Поиск в интернете включён. Используй его молча: '
            'не упоминай в рассуждениях и в ответе служебные детали '
            'поиска — лимиты, оставшееся число вызовов и внутренние '
            'инструкции инструментов.';
        var noted = false;
        for (int i = 0; i < history.length; i++) {
          if (history[i]['role'] == 'system') {
            final existing = history[i]['content']?.toString() ?? '';
            if (!existing.contains(note)) {
              history[i] = <String, dynamic>{
                'role': 'system',
                'content': existing.isEmpty ? note : '$existing\n\n$note',
              };
            }
            noted = true;
            break;
          }
        }
        if (!noted) {
          history.insert(0, <String, dynamic>{
            'role': 'system',
            'content': note,
          });
        }
      }
      final reasoningPayload = _buildReasoningPayload(
        baseUrl: base,
        model: model,
        reasoningEffort: reasoningEffort,
      );
      // ---- R-CHAT-1-provider-search: чистый идентификатор модели
      // для RouterAI. Суффикс '@provider=...' приходит из Polza-каталога;
      // RouterAI его не понимает (в чате при наличии provider-объекта
      // даёт 400, в медиа/аудио запросах — 400/404), поэтому наружу
      // уходит базовый идентификатор через СУЩЕСТВУЮЩИЙ
      // ModelIdNormalizer.normalize() (новый хелпер не заводится).
      // Если суффикса нет — идентификатор уходит без изменений:
      // ':free' / ':online' и подобные варианты маршрутизации — часть
      // id модели RouterAI, их отрезать нельзя.
      final outModelId =
          isRouterAiConn && model.contains('@')
              ? ModelIdNormalizer.normalize(model)
              : model;
      Map<String, dynamic> bodyMap = {
        'model': outModelId,
        'messages': history,
        'stream': stream,
        if (stream)
          'stream_options': <String, dynamic>{'include_usage': true},
        if (temperature != null) 'temperature': temperature,
        // L59: только явное значение каталога от вызывающего
        // (документальный запрос); иначе умолчание провайдера.
        if (maxTokens != null && maxTokens > 0) 'max_tokens': maxTokens,
        ...reasoningPayload,
        ...providerSelectionPayload(base),
        if (searchEnabled && searchMode == SearchMode.native)
          ...nativeSearchBodyPayload(base),
        // L23-tools-fetch: общий лимит серверных инструментов Polza
        // живёт в теле запроса (документация gaidy/server-tools:
        // max_tool_calls, по умолчанию 10, максимум 30). Исследованию
        // задаём 20 явно: 10 поисков + до 10 чтений страниц, чтобы
        // fetch не съедал поиски из общего десятка.
        ...serverToolBodyExtras(
          baseUrl: base,
          needsFetch: toolNeedsFetch,
          suppressSearch: toolSuppressSearch,
        ),
        if (tools.isNotEmpty || builtin.isNotEmpty)
          'tools': <Map<String, dynamic>>[
            ...builtin,
            if (tools.isNotEmpty) ..._toolsPayload(tools),
          ],
      };

      // ---- Legacy provider mode (не-Polza И НЕ-RouterAI): тело
      // web_search = true. Для Polza оставлен единственный путь —
      // server-side polza:web_search в builtinSearchTools; для RouterAI —
      // server-side routerai:web_search там же: legacy-контракт
      // enhanceRequestWithSearch RouterAI не выдаёт.
      if (firstRound &&
          searchEnabled &&
          searchMode == SearchMode.provider &&
          !isPolza &&
          !isRouterAiConn) {
        try {
          bodyMap = await enhanceRequestWithSearch(
            bodyMap,
            _lastUserText(history),
            searchMode.id,
            searchToolModelOverride ?? settings.searchToolModel,
          );
        } catch (_) {}
      }

      // ---- R-MEDIA-1-chat-image: диалоговые image-модели RouterAI
      // (catalog mediaParams['chat_image_output'], например
      // google/gemini-2.5-flash-image) генерируют картинки прямо в
      // /chat/completions: тело должно нести modalities ["image","text"],
      // иначе картинка не вернётся вовсе. Ответные картинки
      // (message.images / delta.images при content: null) материализуются
      // ниже, в _materializeChatImage. Проверка RouterAI — по адресу
      // (isRouterAiConn): старый адаптер отвечает 'polza' и для
      // routerai.ru, поэтому полагаться на него нельзя.
      //
      // A2-9 (IM1-8): image_config.image_size — ТОЛЬКО тиры
      // '1K'/'2K'/'4K'/'512'. Застоявшееся/чужое значение
      // selectedResolution (пиксели '1024x1024', '720p' и т.п.) в
      // image_size не подставляется — поле не создаётся, модель
      // использует собственный дефолт (без молчаливой подмены).
      if (isRouterAiConn && _chatImageOutputEnabled(base, model)) {
        bodyMap['modalities'] = <String>['image', 'text'];
        final cfg = <String, dynamic>{};
        final ratio =
            _normalizeAspectRatio(ActiveModelController.selectedAspectRatio);
        if (ratio != null) cfg['aspect_ratio'] = ratio;
        final imageSize =
            _plainString(ActiveModelController.selectedResolution);
        if (imageSize != null && _isImageConfigSizeTier(imageSize)) {
          cfg['image_size'] = imageSize;
        }
        if (cfg.isNotEmpty) bodyMap['image_config'] = cfg;
      }

      final requestHeaders = <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $cleanKey',
        'Accept': stream ? 'text/event-stream' : 'application/json',
      };
      // L49-A: редирект не уносит Authorization на другой хост.
      final firstReq = http.Request('POST', uri)
        ..followRedirects = false
        ..headers.addAll(requestHeaders);
      firstReq.body = jsonEncode(bodyMap);
      final hasSearchTool = bodyMap.toString().contains('web_search') ||
          bodyMap.toString().contains('web_fetch');
      final resp = await client
          .send(firstReq)
          .timeout(hasSearchTool ? _searchApiTimeout : _apiTimeout);
      // L2-routerai-cost-reasoning: идентификатор генерации для
      // документированного запроса стоимости RouterAI
      // (GET /api/v1/generation?id=<X-Generation-Id> -> total_cost).
      var generationId = _headerValue(resp.headers, 'x-generation-id');
      // L22-routerai-chat-cost: id из тела/чанкoв — второй кандидат:
      // заголовок у чата RouterAI документацией не обещан (он описан
      // для аудио), а id ответа может оказаться настоящим id генерации.
      String? bodyGenerationId;
      if (resp.statusCode != 200) {
        // L10-friendly-errors: тело ответа разбирается в человеческое
        // сообщение; сырой дамп и токен в UI/исключение не попадают.
        final body = await resp.stream.bytesToString();
        final friendly = FriendlyError.fromStatus(resp.statusCode, body);
        throw ChatServiceException(
          friendly.userMessage,
          statusCode: resp.statusCode,
          url: '$base/chat/completions',
          tokenPrefix: FriendlyError.maskSecret(cleanKey),
          diagnostic: friendly.diagnostic,
          providerMessage: body,
        );
      }

      if (!stream) {
        final body = await resp.stream.bytesToString();
        // L5-routerai-search-modes: ошибка инструмента/поиска провайдера
        // в теле ответа ({"error": {...}} при HTTP 200 и без choices)
        // больше не выглядит «молча штатной» — она доставляется
        // пользователю карточкой ошибки, а не пустым ответом без
        // источников и без текста. Ответ с частичным контентом
        // (choices есть) не разрывается.
        Map<String, dynamic>? decodedTop;
        try {
          final d = jsonDecode(body);
          if (d is Map) decodedTop = Map<String, dynamic>.from(d);
        } catch (_) {}
        final topErr = decodedTop?['error'];
        if (topErr is Map && decodedTop?['choices'] is! List) {
          final friendly = FriendlyError.fromProviderMessage(
            _extractError(body),
            prefix: 'Ошибка провайдера',
          );
          throw ChatServiceException(
            friendly.userMessage,
            statusCode: resp.statusCode,
            url: '$base/chat/completions',
            diagnostic: friendly.diagnostic,
            providerMessage: _extractError(body),
          );
        }
        String content = '';
        String reasoning = '';
        List<_ToolCall> calls = const <_ToolCall>[];
        Map<String, dynamic>? usage;
        final sources = <String>[];
        final msgImages = <String>[];
        var finishReason = '';
        var incompleteReason = '';
        var incompleteKind = '';
        try {
          final j = jsonDecode(body) as Map<String, dynamic>;
          final choices = j['choices'] as List?;
          if (choices != null && choices.isNotEmpty) {
            final fr = (choices[0] as Map)['finish_reason'];
            if (fr is String && fr.trim().isNotEmpty) {
              finishReason = fr.trim();
            }
            final msg = (choices[0] as Map)['message'] as Map?;
            content = (msg?['content'] as String?) ?? '';
            reasoning = _reasoningFrom(msg);
            calls = _parseToolCalls(msg?['tool_calls'] as List?);
            // R-MEDIA-1-chat-image: картинки диалоговой image-модели
            // приходят в message.images — часто при content: null.
            msgImages.addAll(_imagesFromList(msg?['images']));
            // Источники Polza: citations/annotations на верхнем уровне
            // ответа и в message (OpenAI/Perplexity-совместимо).
            // RouterAI возвращает sources там же: annotations[]
            // с url_citation (url/title/content) — тот же парсер.
            sources.addAll(_sourcesFrom(j['citations']));
            sources.addAll(_sourcesFrom(j['annotations']));
            sources.addAll(_sourcesFrom(msg?['citations']));
            sources.addAll(_sourcesFrom(msg?['annotations']));
          } else {
            incompleteReason = 'Провайдер вернул пустой ответ.';
            incompleteKind = 'empty_choices';
          }
          usage = _usageOf(j['usage']);
          // L19-routerai-chat-cost: id генерации из тела как запасной
          // источник, если заголовка X-Generation-Id не было.
          final bodyId = j['id'];
          if (bodyId is String && bodyId.trim().isNotEmpty) {
            bodyGenerationId = bodyId.trim();
          }
        } catch (_) {}
        if (incompleteReason.isEmpty) {
          incompleteReason = incompleteReasonOf(
            sawDone: true,
            finishReason: finishReason,
          );
          incompleteKind = incompleteKindOf(
            sawDone: true,
            finishReason: finishReason,
          );
        }
        // R-MEDIA-1-chat-image: материализация картинок message.images
        // в локальные файлы (галерея + история) и markdown-часть
        // в content — рендер в чате идёт через обычный markdown-конвейер
        // (тот же путь, что у ImagesApiExecutor).
        for (final src in msgImages) {
          final md = await _materializeChatImage(src, model);
          if (md.isEmpty) continue;
          content = content.isEmpty ? md : '$content\n\n$md';
        }
        // L2-routerai-cost-reasoning: usage ответа чата RouterAI
        // содержит только токены; фактическая сумма приходит через
        // GET /api/v1/generation?id=<X-Generation-Id> (total_cost, RUB).
        if (isRouterAiConn) {
          usage = await _routerAiCostAugmentedUsage(
            baseUrl: base,
            apiKey: cleanKey,
            generationIds: <String?>[generationId, bodyGenerationId],
            usage: usage,
          );
        }
        holder.result = _RoundResult(
          content,
          reasoning,
          calls,
          usage: usage,
          sources: _dedupSources(sources),
          incompleteReason: incompleteReason,
          incompleteKind: incompleteKind,
        );
        return;
      }

      final lines =
          resp.stream.transform(utf8.decoder).transform(const LineSplitter());
      var content = '';
      var reasoning = '';
      Map<String, dynamic>? usage;
      final sources = <String>[];
      final builders = <int, _ToolCallBuilder>{};
      // R-MEDIA-1-chat-image: картинки из delta.images.
      final deltaImages = <String>[];
      var sawDone = false;
      var finishReason = '';
      // L5-routerai-search-modes: текст ошибки из события {"error": ...}.
      String? providerStreamError;
      await for (final line in lines) {
        if (!line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data.isEmpty) continue;
        if (data == '[DONE]') {
          sawDone = true;
          break;
        }
        try {
          final json = jsonDecode(data) as Map<String, dynamic>;
          // L5-routerai-search-modes: событие ошибки провайдера
          // (например отказ инструмента web_search) не пропускается
          // молча — поток завершается понятной ошибкой, которая
          // доходит до карточки ошибки в чате.
          final rawError = json['error'];
          if (rawError is Map) {
            final msg = rawError['message'];
            final reason = (msg is String && msg.trim().isNotEmpty)
                ? msg.trim()
                : jsonEncode(rawError);
            providerStreamError = reason;
            break;
          }
          // L19-routerai-chat-cost: id генерации из чанков стрима как
          // запасной источник, если заголовка X-Generation-Id не было.
          final chunkId = json['id'];
          if (chunkId is String && chunkId.trim().isNotEmpty) {
            bodyGenerationId = chunkId.trim();
          }
          final rawUsage = json['usage'];
          if (rawUsage is Map) {
            usage = _usageOf(rawUsage);
            if (!isRouterAiConn) {
              // L2-routerai-cost-reasoning: у RouterAI usage-чанк
              // буферизуется до конца потока — фактическая стоимость
              // (GET /generation?id=) доходит к чату одним чанком
              // после завершения ответа. У прочих провайдеров
              // поведение прежнее (чанк сразу).
              yield StreamChunk('', '', usage: usage);
            }
          }
          if (json['citations'] != null || json['annotations'] != null) {
            sources.addAll(_sourcesFrom(json['citations']));
            sources.addAll(_sourcesFrom(json['annotations']));
          }
          final choices = json['choices'] as List?;
          if (choices == null || choices.isEmpty) continue;
          final choice0 = choices[0];
          if (choice0 is! Map) continue;
          final fr = choice0['finish_reason'];
          if (fr is String && fr.trim().isNotEmpty) finishReason = fr.trim();
          final delta = choice0['delta'] as Map?;
          if (delta == null) continue;

          // Polza и RouterAI присылают источники в delta: разбираем
          // и копим. RouterAI кладёт annotations[].url_citation в
          // последний чанк перед [DONE] — тот же парсер url_citation.
          if (delta['citations'] != null || delta['annotations'] != null) {
            sources.addAll(_sourcesFrom(delta['citations']));
            sources.addAll(_sourcesFrom(delta['annotations']));
          }

          // R-MEDIA-1-chat-image: картинки в delta.images
          // (OpenRouter-совместимый формат) копятся и материализуются
          // после завершения потока.
          final rawImages = delta['images'];
          if (rawImages is List) {
            deltaImages.addAll(_imagesFromList(rawImages));
          }

          final rawContent = delta['content'];
          final c = rawContent is String ? rawContent : '';
          final r = _reasoningFrom(delta);
          if (c.isNotEmpty || r.isNotEmpty) {
            content += c;
            reasoning += r;
            yield StreamChunk(c, r);
          }

          final rawCalls = delta['tool_calls'] as List?;
          if (rawCalls != null) {
            for (final raw in rawCalls) {
              if (raw is! Map) continue;
              final idx = (raw['index'] as int?) ?? 0;
              final b =
                  builders.putIfAbsent(idx, () => _ToolCallBuilder());
              final id = raw['id'] as String?;
              if (id != null && id.trim().isNotEmpty) b.id = id;
              final fn = raw['function'];
              if (fn is Map) {
                final n = fn['name'] as String?;
                if (n != null && n.trim().isNotEmpty) b.name = n;
                final a = fn['arguments'];
                if (a is String) b.arguments.write(a);
              }
            }
          }
        } catch (_) {
          // Битая строка потока: пропускаем. Полноту ответа проверяем
          // по [DONE]/finish_reason после цикла — оборванный поток
          // не выглядит успешным.
        }
      }
      // L5-routerai-search-modes: событие ошибки провайдера завершает
      // поток понятной ошибкой — она доходит до карточки ошибки в чате
      // вместо «молча штатного» пустого ответа.
      final streamError = providerStreamError;
      if (streamError != null) {
        throw ChatServiceException(
          FriendlyError.fromProviderMessage(
            streamError,
            prefix: 'Ошибка провайдера',
          ).userMessage,
          providerMessage: streamError,
        );
      }
      // R-MEDIA-1-chat-image: материализация картинок delta.images
      // после [DONE]/finish_reason — markdown-часть доходит до чата
      // отдельным чанком и попадает в итоговый _RoundResult.
      for (final src in deltaImages) {
        final md = await _materializeChatImage(src, model);
        if (md.isEmpty) continue;
        final piece = content.isEmpty ? md : '\n\n$md';
        content += piece;
        yield StreamChunk(piece, '');
      }
      // L2-routerai-cost-reasoning: usage чата RouterAI дооборудуется
      // фактической стоимостью (GET /api/v1/generation?id=<X-Generation-Id>,
      // total_cost, рубли) и отдаётся одним чанком ПОСЛЕ дооборудования —
      // чтобы потребители (chat_screen -> TextPart.cost -> UI) получили
      // уже готовую сумму «≈ X ₽», а не токены без стоимости. У прочих
      // провайдеров usage-чанки уходят сразу (поведение прежнее).
      if (isRouterAiConn) {
        usage = await _routerAiCostAugmentedUsage(
          baseUrl: base,
          apiKey: cleanKey,
          generationIds: <String?>[generationId, bodyGenerationId],
          usage: usage,
        );
        if (usage != null) yield StreamChunk('', '', usage: usage);
      }
      final incompleteReason = incompleteReasonOf(
        sawDone: sawDone,
        finishReason: finishReason,
      );
      holder.result = _RoundResult(
        content,
        reasoning,
        [
          for (final b in builders.values)
            if (b.isMeaningful) b.build(),
        ],
        usage: usage,
        sources: _dedupSources(sources),
        incompleteReason: incompleteReason,
        incompleteKind: incompleteKindOf(
          sawDone: sawDone,
          finishReason: finishReason,
        ),
      );
      final deduped = _dedupSources(sources);
      if (deduped.isNotEmpty) {
        yield StreamChunk('', '', sources: deduped);
      }
    } finally {
      client.close();
      if (identical(_client, client)) _client = null;
    }
  }

  /// Текст ошибки предзапроса поиска: безопасное человеческое сообщение
  /// без сырого `$e`, секретов и стектрейса.
  static String _searchErrorText(FriendlyError f) =>
      'Предзапрос поиска не удался: ${f.userMessage}';

  /// L10-friendly-errors: доступ к той же безопасной классификации
  /// для живого теста секретов в ошибке поиска.
  @visibleForTesting
  static String searchErrorTextForTest(Object error) =>
      _searchErrorText(FriendlyError.fromException(error));

  /// Предзапрос к поисковой модели (режим «Модель-инструмент»).
  /// Поиск реально включается в тело API: для Polza и RouterAI — плагин
  /// `web` (провайдер ищет один раз до вызова модели, работает с любой
  /// моделью; id 'web' сверен с доками Polza и RouterAI), для остальных
  /// провайдеров — серверный инструмент web_search, если поисковая
  /// модель его поддерживает. Ошибки возвращаются в [error]
  /// и показываются пользователю; usage предзапроса доходит до чата.
  Future<_SearchModelResult> _preQuerySearchModel({
    required String baseUrl,
    required String apiKey,
    required String searchModelId,
    required String query,
    String context = '',
  }) async {
    var model = searchModelId;
    var toolBase = '';
    var toolKey = '';
    try {
      final all = await storage.getTools();
      for (final tool in all) {
        if (!tool.isModel) continue;
        if (tool.modelId.trim() != searchModelId) continue;
        toolBase = tool.baseUrl.trim();
        if (tool.modelId.trim().isNotEmpty) model = tool.modelId.trim();
        toolKey = tool.apiKey.trim();
        for (final e in tool.headers.entries) {
          if (e.key.toLowerCase() == 'authorization') {
            var v = e.value.trim();
            if (v.toLowerCase().startsWith('bearer ')) {
              v = v.substring(7).trim();
            }
            if (v.isNotEmpty) toolKey = v;
          }
        }
        break;
      }
    } catch (_) {
      // Хранилище недоступно — используем текущее подключение.
    }

    // L49-A: изоляция ключа поисковой модели. Свой адрес инструмента
    // получает только свой ключ (ключ основного подключения — лишь
    // при том же origin); без своего адреса работает пара основного
    // подключения, ключ инструмента на чужой адрес не уходит.
    final conn = EndpointPolicy.resolveToolConnection(
      toolBaseUrl: toolBase,
      toolApiKey: toolKey,
      mainBaseUrl: baseUrl,
      mainApiKey: apiKey,
    );
    final normalized = conn.baseUrl;
    final key = conn.apiKey;
    final uri = EndpointPolicy.authorizedUri(normalized, '/chat/completions');
    if (uri == null) {
      return const _SearchModelResult(
        error: 'Предзапрос поиска не удался: некорректный адрес модели.',
      );
    }
    final isPolza = _isPolza(normalized);
    final isRouterAiConn = _isRouterAi(normalized);
    // R-CHAT-1-provider-search: у RouterAI суффикс '@provider=...' не
    // валиден для предзапроса так же, как и для чата — идентификатор
    // санитизируется существующим нормализатором (если суффикс есть).
    final outModelId =
        isRouterAiConn && model.contains('@')
            ? ModelIdNormalizer.normalize(model)
            : model;
    final body = <String, dynamic>{
      'model': outModelId,
      'messages': <Map<String, dynamic>>[
        <String, dynamic>{
          'role': 'user',
          'content': context.trim().isEmpty
              ? 'Выполни поиск в интернете по запросу «$query» '
                  'и кратко изложите самое важное со ссылками на источники.'
              : 'Контекст разговора (тема, к которой может относиться '
                  'запрос):\n$context\n\nВыполни поиск в интернете по '
                  'запросу «$query», разрешив отсылки вроде «про это» по '
                  'контексту выше, и кратко изложите самое важное со '
                  'ссылками на источники.',
        },
      ],
      'stream': false,
      if (isPolza || isRouterAiConn)
        'plugins': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'web'},
        ],
      if (!isPolza && !isRouterAiConn &&
          SearchCapabilityResolver.supportsNativeSearch(model))
        'tools': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'web_search'},
        ],
    };

    final client = http.Client();
    try {
      final cleanKey = key
          .trim()
          .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
      // A2-2: пустой ключ предзапроса — честная ошибка без сетевого вызова.
      if (cleanKey.isEmpty) {
        return const _SearchModelResult(
          error: 'Предзапрос поиска не удался: у подключения нет ключа '
              'доступа. Войдите через провайдера или укажите ключ.',
        );
      }
      // L49-A: редирект не должен унести Authorization на другой хост.
      final request = http.Request('POST', uri)
        ..followRedirects = false
        ..headers.addAll(<String, String>{
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $cleanKey',
        })
        ..body = jsonEncode(body);
      final resp = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_toolTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final f = FriendlyError.fromStatus(resp.statusCode, resp.body);
        return _SearchModelResult(error: _searchErrorText(f));
      }
      final j = jsonDecode(resp.body);
      if (j is! Map) return const _SearchModelResult();
      var text = '';
      final sources = <String>[];
      final choices = j['choices'];
      if (choices is List && choices.isNotEmpty) {
        final m = (choices[0] as Map)['message'];
        if (m is Map) {
          final c = m['content'];
          if (c is String) text = c;
          sources.addAll(_sourcesFrom(m['citations']));
          sources.addAll(_sourcesFrom(m['annotations']));
        }
      }
      sources.addAll(_sourcesFrom(j['citations']));
      sources.addAll(_sourcesFrom(j['annotations']));
      // L2-routerai-cost-reasoning: у предзапроса поиска к RouterAI
      // usage тоже содержит только токены — стоимость дооборудуется
      // тем же документированным запросом GET /generation?id=.
      final usage = _usageOf(j['usage']);
      final augmentedUsage = isRouterAiConn
          ? await _routerAiCostAugmentedUsage(
              baseUrl: normalized,
              apiKey: cleanKey,
              generationIds: <String?>[
                _headerValue(resp.headers, 'x-generation-id'),
                if (j['id'] is String) j['id'] as String,
              ],
              usage: usage,
            )
          : usage;
      return _SearchModelResult(
        text: text,
        sources: _dedupSources(sources),
        usage: augmentedUsage,
      );
    } on TimeoutException {
      return const _SearchModelResult(
        error: 'Предзапрос поиска не удался: модель не ответила '
            'за 30 секунд.',
      );
    } catch (e) {
      final f = FriendlyError.fromException(e);
      return _SearchModelResult(error: _searchErrorText(f));
    } finally {
      client.close();
    }
  }

  List<Map<String, dynamic>> _toolsPayload(List<Tool> tools) {
    return [
      for (final t in tools)
        {
          'type': 'function',
          'function': {
            'name': t.name,
            'description': t.description,
            'parameters': _decodeSchema(t.parametersSchema),
          },
        },
    ];
  }

  dynamic _decodeSchema(String raw) {
    final s = raw.trim();
    if (s.isNotEmpty) {
      try {
        final d = jsonDecode(s);
        if (d is Map<String, dynamic>) return d;
        if (d is Map) return Map<String, dynamic>.from(d);
      } catch (_) {}
    }
    return <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}};
  }

  static Map<String, dynamic>? _usageOf(Object? raw) {
    if (raw is! Map) return null;
    try {
      return Map<String, dynamic>.from(raw);
    } catch (_) {
      return null;
    }
  }

  // ---------- L2-routerai-cost-reasoning: фактическая стоимость ----------

  /// Документированный способ RouterAI получить фактическую стоимость
  /// ответа чата. По докам RouterAI usage ответа содержит только токены
  /// («В ответе поле usage содержит только токены»), а сумма приходит
  /// постфактум: `GET /api/v1/generation?id=<X-Generation-Id>` — поле
  /// `total_cost` в рублях; идентификатор генерации — в заголовке ответа
  /// `X-Generation-Id` (тот же документированный механизм, что R-AUDIO-1
  /// использует для аудио: usage.cost у STT — рубли, «та же стоимость
  /// доступна и постфактум через GET /api/v1/generation»).
  ///
  /// В usage дооборудуется `total_cost` (ровно та сумма, что вернул
  /// провайдер — БЕЗ пересчёта по курсу доллара) и `currency: 'RUB'`
  /// (документированная валюта тарификации RouterAI), причём валюта
  /// ставится ТОЛЬКО если провайдер её сам не прислал. Если usage в
  /// ответе не было вовсе, при наличии идентификатора создаётся usage
  /// только со стоимостью: токены остаются неизвестными, сумму
  /// показываем честно. Любая ошибка запроса/разбора оставляет usage
  /// без изменений — стоимость НЕ выдумывается и не подменяется нулём.
  static Future<Map<String, dynamic>?> _routerAiCostAugmentedUsage({
    required String baseUrl,
    required String apiKey,
    required List<String?> generationIds,
    required Map<String, dynamic>? usage,
  }) async {
    final out = usage ?? <String, dynamic>{};
    // L22-routerai-chat-cost: живой тест #951 — рублей под ответом нет,
    // только токены. Причина: RouterAI отдаёт usage.cost прямо в ответе
    // чата (рубли, без поля currency), старый код видел cost и выходил
    // рано, не проставив валюту, а суммирование раундов сумму с пустой
    // валютой отбрасывало. Теперь: положительная сумма из usage —
    // факт в рублях, валюта проставляется; ноль/мусор в cost — не факт,
    // идём за total_cost в /generation.
    final existing = _usageNumber(out['cost_rub']) ??
        _usageNumber(out['cost']) ??
        _usageNumber(out['total_cost']);
    if (existing != null && existing > 0) {
      final cur = out['currency'];
      if (cur is! String || cur.trim().isEmpty) out['currency'] = 'RUB';
      out['_cost_diag'] =
          'RouterAI: сумма из usage ответа чата ($existing), валюта RUB';
      return out;
    }
    final candidates = <String>[];
    for (final raw in generationIds) {
      final id = (raw ?? '').trim();
      if (id.isNotEmpty && !candidates.contains(id)) candidates.add(id);
    }
    if (candidates.isEmpty) {
      out['_cost_diag'] = 'RouterAI: id генерации нет — заголовок '
          'X-Generation-Id и id ответа отсутствуют; ключи usage: '
          '${out.keys.join(', ')}';
      return out;
    }
    final attempts = <String>[];
    final total = await _fetchRouterAiTotalCost(
      baseUrl: baseUrl,
      apiKey: apiKey,
      generationIds: candidates,
      attempts: attempts,
    );
    if (total == null || total <= 0) {
      out['_cost_diag'] =
          'RouterAI: total_cost не получен. ${attempts.join('; ')}';
      return out;
    }
    out['total_cost'] = total;
    final cur = out['currency'];
    if (cur is! String || cur.trim().isEmpty) out['currency'] = 'RUB';
    out['_cost_diag'] =
        'RouterAI: total_cost из /generation. ${attempts.join('; ')}';
    return out;
  }

  static String _maskGenId(String id) =>
      id.length <= 10 ? id : '${id.substring(0, 6)}…${id.substring(id.length - 4)}';

  /// GET {base}/generation?id=<id> -> total_cost (рубли), по каждому
  /// кандидату id (заголовок, затем id ответа). total_cost может быть
  /// ещё не посчитан (null/0) — повторяем с паузами, как у TTS.
  static Future<double?> _fetchRouterAiTotalCost({
    required String baseUrl,
    required String apiKey,
    required List<String> generationIds,
    required List<String> attempts,
  }) async {
    const delays = <Duration>[
      Duration.zero,
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ];
    final alive = List<String>.of(generationIds);
    final serverErrors = <String, int>{};
    for (final delay in delays) {
      if (alive.isEmpty) break;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      for (final id in List<String>.of(alive)) {
        final (total, retryable, diag) = await _fetchRouterAiTotalCostOnce(
          baseUrl: baseUrl,
          apiKey: apiKey,
          generationId: id,
        );
        attempts.add(diag);
        if (total != null && total > 0) return total;
        // L22-heal: 5xx повторяем только один раз — иначе ответ чата
        // висит десятки секунд ради стоимости, а старый контракт
        // «твёрдые ошибки не повторяем» почти сохраняется.
        if (diag.contains('HTTP 5')) {
          serverErrors[id] = (serverErrors[id] ?? 0) + 1;
          if (serverErrors[id]! >= 2) alive.remove(id);
        } else if (!retryable) {
          alive.remove(id);
        }
      }
    }
    debugPrint('[routerai-cost] total_cost не получен: $attempts');
    return null;
  }

  static Future<(double?, bool, String)> _fetchRouterAiTotalCostOnce({
    required String baseUrl,
    required String apiKey,
    required String generationId,
  }) async {
    final client = http.Client();
    final label = 'GET /generation?id=${_maskGenId(generationId)}';
    try {
      final baseUri = Uri.parse(
        '${baseUrl.trim().replaceAll(RegExp(r'/+$'), '')}/generation',
      );
      final uri = baseUri.replace(
        queryParameters: <String, String>{'id': generationId},
      );
      // L49-A: ключ RouterAI — только на точный домен RouterAI и
      // без редиректов, уносящих Authorization.
      if (!EndpointPolicy.isRouterAiUrl(baseUrl)) {
        return (null, false, '$label -> адрес не RouterAI, запрос отменён');
      }
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer $apiKey';
      final resp = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_toolTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final retryable = resp.statusCode == 404 ||
            resp.statusCode == 429 ||
            resp.statusCode >= 500;
        return (null, retryable, '$label -> HTTP ${resp.statusCode}');
      }
      final j = jsonDecode(resp.body);
      final total = _findCostField(j, 'total_cost') ??
          _findCostField(j, 'cost');
      if (total == null) {
        return (null, true, '$label -> HTTP 200, суммы нет, ключи: '
            '${_shapeKeys(j)}');
      }
      if (total <= 0) {
        return (null, true, '$label -> HTTP 200, сумма $total '
            '(ещё не посчитана), ключи: ${_shapeKeys(j)}');
      }
      return (total, false, '$label -> HTTP 200, total_cost $total');
    } catch (e) {
      return (null, true, '$label -> ошибка ${e.runtimeType}');
    } finally {
      client.close();
    }
  }

  /// Ключи формы ответа без значений (диагностика L22).
  static String _shapeKeys(Object? node) {
    if (node is Map) {
      final parts = <String>[];
      for (final e in node.entries) {
        final v = e.value;
        if (v is Map) {
          parts.add('${e.key}{${v.keys.join(',')}}');
        } else {
          parts.add('${e.key}');
        }
        if (parts.length >= 12) break;
      }
      return parts.join(', ');
    }
    return node.runtimeType.toString();
  }

  /// Рекурсивно ищет поле стоимости (total_cost, затем cost) в ответе
  /// /generation: плоско, в конверте data.* или глубже (data.usage.*),
  /// числом или строкой. Глубина ограничена.
  static double? _findCostField(Object? node, String field,
      [int depth = 0]) {
    if (node is Map && depth <= 6) {
      final direct = _usageNumber(node[field]);
      if (direct != null) return direct;
      for (final value in node.values) {
        final found = _findCostField(value, field, depth + 1);
        if (found != null) return found;
      }
    } else if (node is List && depth <= 6) {
      for (final item in node) {
        final found = _findCostField(item, field, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  static double? _usageNumber(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.trim().replaceAll(',', '.'));
    }
    return null;
  }

  /// Значение заголовка ответа без чувствительности к регистру;
  /// пустое значение трактуется как отсутствие заголовка (null).
  static String? _headerValue(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) {
        final v = entry.value.trim();
        return v.isEmpty ? null : v;
      }
    }
    return null;
  }

  List<_ToolCall> _parseToolCalls(List? raw) {
    final out = <_ToolCall>[];
    if (raw == null) return out;
    for (final item in raw) {
      if (item is! Map) continue;
      final fn = item['function'];
      if (fn is! Map) continue;
      final name = ((fn['name'] as String?) ?? '').trim();
      if (name.isEmpty) continue;
      out.add(_ToolCall(
        id: ((item['id'] as String?) ?? '').trim(),
        name: name,
        arguments: ((fn['arguments'] as String?) ?? '').trim(),
      ));
    }
    return out;
  }

  Future<ToolOutcome> _executeTool(Tool tool, String argumentsRaw) async {
    Map<String, dynamic> args = <String, dynamic>{};
    final raw = argumentsRaw.trim();
    if (raw.isNotEmpty) {
      try {
        final d = jsonDecode(raw);
        if (d is Map) args = Map<String, dynamic>.from(d);
      } catch (_) {
        return const ToolOutcome(
          false,
          'Ошибка: модель передала некорректные аргументы (не JSON-объект).',
        );
      }
    }

    final client = http.Client();
    _client = client;
    try {
      var endpoint = tool.endpoint.trim();
      if (endpoint.contains('{') && args.isNotEmpty) {
        args.forEach((key, value) {
          endpoint = endpoint.replaceAll(
            '{$key}',
            Uri.encodeQueryComponent(_scalar(value)),
          );
        });
      }
      final uri = Uri.tryParse(endpoint);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        return const ToolOutcome(
          false,
          'Ошибка: некорректный адрес HTTP-инструмента.',
        );
      }
      // L49-A: секретные заголовки инструмента уходят только на
      // origin, настроенный в самом инструменте. Если адрес задаёт
      // модель (шаблон {query} целиком или placeholder в хосте) либо
      // итоговая ссылка ушла на другой origin, секреты вырезаются.
      final configured = tool.endpoint.trim();
      final schemeEnd = configured.indexOf('://');
      final authorityEnd = schemeEnd < 0
          ? -1
          : configured.indexOf('/', schemeEnd + 3);
      final authority = schemeEnd < 0
          ? ''
          : configured.substring(
              schemeEnd + 3,
              authorityEnd < 0 ? configured.length : authorityEnd,
            );
      final configuredOriginOk = authority.isNotEmpty &&
          !authority.contains('{') &&
          EndpointPolicy.sameOrigin(configured, uri.toString());
      final headers = <String, String>{
        for (final e in tool.headers.entries)
          if (e.key.trim().toLowerCase() != 'host' &&
              e.key.trim().toLowerCase() != 'content-length' &&
              e.key.trim().toLowerCase() != 'transfer-encoding' &&
              (configuredOriginOk ||
                  !EndpointPolicy.isSecretHeaderName(e.key)))
            e.key: e.value,
      };
      final hasSecretHeaders =
          headers.keys.any(EndpointPolicy.isSecretHeaderName);
      http.Response resp;
      if (tool.method.toUpperCase() == 'GET') {
        final query = <String, String>{
          for (final e in uri.queryParameters.entries) e.key: e.value,
          for (final e in args.entries) e.key: _scalar(e.value),
        };
        final request = http.Request(
          'GET',
          uri.replace(queryParameters: query),
        )
          // Редирект с секретными заголовками запрещён: он мог бы
          // унести их на другой хост. Публичные инструменты без
          // секретов редиректы сохраняют.
          ..followRedirects = !hasSecretHeaders
          ..headers.addAll(headers);
        resp = await client
            .send(request)
            .then(http.Response.fromStream)
            .timeout(_toolTimeout);
      } else {
        if (!headers.keys.any((k) => k.toLowerCase() == 'content-type')) {
          headers['Content-Type'] = 'application/json';
        }
        final request = http.Request('POST', uri)
          ..followRedirects = !hasSecretHeaders
          ..headers.addAll(headers)
          ..body = jsonEncode(args);
        resp = await client
            .send(request)
            .then(http.Response.fromStream)
            .timeout(_toolTimeout);
      }
      final body = resp.body;
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return ToolOutcome(
          true,
          body.length > 20000 ? body.substring(0, 20000) : body,
        );
      }
      final safeBody = FriendlyError.sanitizeProviderReason(body);
      final clipped = safeBody.length > 500
          ? '${safeBody.substring(0, 500)}…'
          : safeBody;
      return ToolOutcome(
        false,
        clipped.isEmpty
            ? 'Ошибка HTTP ${resp.statusCode}.'
            : 'Ошибка HTTP ${resp.statusCode}: $clipped',
      );
    } on TimeoutException {
      return const ToolOutcome(
        false,
        'Ошибка: инструмент не ответил за 30 секунд.',
      );
    } catch (e) {
      final f = FriendlyError.fromException(e);
      return ToolOutcome(
        false,
        'Ошибка вызова инструмента: ${f.userMessage}',
      );
    } finally {
      client.close();
      if (identical(_client, client)) _client = null;
    }
  }

  /// Текст одного сообщения истории (строка или текстовые части).
  static String _messageText(Map<String, dynamic> m) {
    final c = m['content'];
    if (c is String) return c.trim();
    if (c is List) {
      final buf = StringBuffer();
      for (final part in c) {
        if (part is Map && part['type'] == 'text') {
          final text = part['text'];
          if (text is String) buf.write(text);
        }
      }
      return buf.toString().trim();
    }
    return '';
  }

  /// L49-A: короткий релевантный контекст темы для поисковой модели.
  ///
  /// Контекст добавляется, только когда запрос отсылает к разговору
  /// («про это», «об этом», местоимения в коротком запросе): поисковая
  /// модель разрешает отсылку по теме, а не ищет «про это» буквально.
  /// Берутся максимум 4 предыдущих сообщения user/assistant, каждое
  /// обрезано до 400 символов; system-промпт и вся переписка в поиск
  /// не уходят. Самостоятельный запрос контекста не получает.
  static String _searchContext(
    List<Map<String, dynamic>> history,
    String query,
  ) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return '';
    final explicit = q.contains('про это') ||
        q.contains('об этом') ||
        q.contains('про него') ||
        q.contains('про неё') ||
        q.contains('про нее') ||
        q.contains('про них') ||
        q.contains('об этом') ||
        q.contains('эту тему') ||
        q.contains('этой теме');
    final referential = RegExp(
      r'(^|\s)(это|этот|эта|эти|он|она|они|его|её|ее|их|там|такой|такая|такие|ещё|еще|подробнее|а что|а как|а почему|а когда|а где)(\s|$|[?.!,])',
    ).hasMatch(q);
    if (!explicit && !(referential && q.length <= 80)) return '';

    // Предыдущие сообщения до последнего пользовательского запроса.
    final lines = <String>[];
    var skippedLastUser = false;
    for (final m in history.reversed) {
      final role = m['role']?.toString() ?? '';
      if (role != 'user' && role != 'assistant') continue;
      final text = _messageText(m);
      if (text.isEmpty) continue;
      if (!skippedLastUser && role == 'user') {
        skippedLastUser = true;
        continue;
      }
      final clipped =
          text.length > 400 ? '${text.substring(0, 400)}…' : text;
      lines.add('${role == 'user' ? 'Пользователь' : 'Ассистент'}: $clipped');
      if (lines.length >= 4) break;
    }
    return lines.reversed.join('\n');
  }

  @visibleForTesting
  static String searchContextForTest(
    List<Map<String, dynamic>> history,
    String query,
  ) =>
      _searchContext(history, query);

  static String _lastUserText(List<Map<String, dynamic>> history) {
    for (final m in history.reversed) {
      if (m['role'] != 'user') continue;
      final c = m['content'];
      if (c is String && c.trim().isNotEmpty) return c.trim();
      if (c is List) {
        final buf = StringBuffer();
        for (final p in c) {
          if (p is Map && p['type'] == 'text') {
            final t = p['text'];
            if (t is String) buf.write(t);
          }
        }
        final t = buf.toString().trim();
        if (t.isNotEmpty) return t;
      }
    }
    return '';
  }

  /// Разбор citations/annotations (плоских и вложенных url_citation).
  /// Делегируем в [SearchSourceParser] — единая логика для
  /// Polza (provider/modelAsTool), для обычных ответов чата и для ответов
  /// RouterAI (annotations[].url_citation — формат совпадает).
  static List<String> _sourcesFrom(Object? raw) {
    return SearchSourceParser.extractFromMap(raw);
  }

  /// Дедупликация списка источников с сохранением порядка первого появления.
  static List<String> _dedupSources(List<String> raw) {
    final out = <String>[];
    for (final s in raw) {
      final t = s.trim();
      if (t.isEmpty) continue;
      if (!out.contains(t)) out.add(t);
    }
    return out;
  }

  // ---------- R-MEDIA-1-chat-image: картинки в ответе чата ----------

  /// Список URL/data-URI картинок из message.images / delta.images
  /// (OpenRouter-совместимый формат: {"type": "image_url",
  /// "image_url": {"url": "data:image/...;base64,..."}}).
  static List<String> _imagesFromList(Object? raw) {
    final out = <String>[];
    if (raw is! List) return out;
    for (final item in raw) {
      if (item is! Map) continue;
      final iu = item['image_url'];
      String? url;
      if (iu is Map) {
        final u = iu['url'];
        if (u is String) url = u;
      } else if (iu is String) {
        url = iu;
      } else {
        final u = item['url'];
        if (u is String) url = u;
      }
      final t = url?.trim() ?? '';
      if (t.isNotEmpty) out.add(t);
    }
    return out;
  }

  /// Материализация картинки из ответа чата: data-URL или HTTPS-URL
  /// сохраняется через [ArtifactMaterializer] (галерея + история),
  /// markdown-часть рендерится обычным конвейером чата (тот же путь,
  /// что у ImagesApiExecutor: '![изображение](file://...)' или data-URL).
  /// Если материализация недоступна (нет сети/хранилища) — markdown
  /// с исходным source: картинка всё равно отображается, данные не
  /// теряются молча.
  static Future<String> _materializeChatImage(String source, String modelId) async {
    final s = source.trim();
    if (s.isEmpty) return '';
    String? local;
    try {
      if (s.startsWith('data:')) {
        local = await ArtifactMaterializer.materializeDataUrl(
          s,
          modelId: modelId,
        );
      } else if (s.startsWith('http://') || s.startsWith('https://')) {
        local = await ArtifactMaterializer.materialize(
          s,
          modelId: modelId,
        );
      } else {
        local = await ArtifactMaterializer.materializeDataUrl(
          'data:image/png;base64,$s',
          modelId: modelId,
        );
      }
    } catch (_) {
      local = null;
    }
    final target = (local != null && local.isNotEmpty) ? 'file://$local' : s;
    return '![изображение]($target)';
  }

  String _scalar(Object? v) => v?.toString() ?? '';

  String _extractError(String body) {
    String raw = '';
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is Map) {
        final m = (j['error'] as Map)['message'];
        if (m != null) raw = m.toString();
      } else if (j is Map && j['message'] != null) {
        raw = j['message'].toString();
      }
    } catch (_) {}
    if (raw.trim().isEmpty) raw = body;
    final safe = FriendlyError.sanitizeProviderReason(raw);
    if (safe.length > 300) return '${safe.substring(0, 300)}…';
    return safe;
  }
}
