// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:flutter/foundation.dart';

import '../../app_state.dart' show settings;
import '../models/gen_error.dart';
import '../models/gen_error_mapper.dart';
import '../models/message_part.dart';
import '../models/model_info.dart' show GenerationRoute, Modality;
import '../providers/model_catalog_adapter.dart';
import '../security/endpoint_policy.dart';
import '../providers/model_info_resolver.dart';
import 'active_jobs_store.dart';
import 'artifact_materializer.dart';
import 'generation_event.dart';
import 'generation_executor.dart';
import 'generation_request.dart';
import '../models/model_identity.dart';
import 'media_status_poller.dart';
import 'model_type_override_store.dart';
import 'parameter_translator.dart';
import 'parameter_validation_exception.dart';

/// Результат одного опроса состояния задачи.
class _PollResult {
  final String videoUrl;
  final double? percent;

  /// Сервер сообщил «в процессе» без числового прогресса (не прислал
  /// процент вовсе либо прислал <= 0). true — интерфейс показывает
  /// неопределённую индикацию «в процессе…», а не выдуманные проценты
  /// (F1-seedance-restore).
  final bool indeterminate;
  final GenError? fatal;

  /// Фактическая стоимость генерации из usage ответа задачи
  /// (J1-media-cost); null — usage в ответе нет.
  final MessageCost? cost;

  const _PollResult({
    this.videoUrl = '',
    this.percent,
    this.indeterminate = false,
    this.fatal,
    this.cost,
  });

  bool get isFatal => fatal != null;
  bool get isDone => videoUrl.isNotEmpty;
}

/// Результат публичного опроса медиа-задачи (модель-инструмент):
/// ссылка готова либо задача ещё выполняется.
class _PublicJobPoll {
  /// Готовая ссылка на медиа ('' — задача ещё выполняется).
  final String url;

  /// Текстовый статус для колбэка прогресса.
  final String statusText;

  const _PublicJobPoll({this.url = '', this.statusText = 'processing'});

  bool get isDone => url.isNotEmpty;
}

/// Результат создания задачи.
class _CreateResult {
  final AsyncJobRecord? record;

  /// Провайдер иногда отдаёт готовое видео сразу — тогда опрос не нужен.
  final String directUrl;

  /// Стоимость из usage в ответе создания (мгновенная генерация),
  /// J1-media-cost; null — usage нет.
  final MessageCost? cost;

  const _CreateResult({this.record, this.directUrl = '', this.cost});
}

/// Исполнитель асинхронных видео-задач (kling, veo, sora, wan ...).
///
/// Схема Polza Media API:
///  1. POST {baseUrl}/media с телом {model, input: {...}, async: true};
///  2. При готовом результате сразу скачиваем его;
///  3. Иначе опрашиваем GET {baseUrl}/media/{id} каждые 5 секунд.
/// Для Polza запасные REST-эндпоинты не используются.
///
/// R-MEDIA-1-routerai-video: у RouterAI свой контракт (сверён с доками
/// routerai.ru/docs/guides/overview/multimodal/video-generation):
///  1. создание — строго один POST {base}/videos с ПЛОСКИМ телом
///     (model, prompt, duration int, resolution, aspect_ratio, size,
///     seed int, generate_audio, negative_prompt; без async: true и
///     без обёртки input); ответ 202 Accepted с id/status/polling_url;
///  2. опрос — строго GET {base}/videos/{id} (либо polling_url);
///  3. если в ответе статуса нет прямой ссылки, готовый ролик берётся
///     через GET {base}/videos/{id}/content, и скачивание выполняется
///     с Authorization: Bearer ([_materializeVideoHeaders], R-MEDIA-1),
///     иначе routerai.ru отвечает 401.
/// Перезебор путей /media, /videos/generations и т.д. для RouterAI
/// исключён: это лишние 404/405 и риск двойного списания.
///
/// Циклы опроса (внутренний [_watch] и публичный [pollMediaJob]) выполняются
/// общим каркасом [MediaStatusPoller] — единым с исполнителем изображений
/// (R6-audio-robustness-3, п.8); HTTP-коды сводятся к общей типизированной
/// функции GenErrorMapper.fromStatusCode (расхождение 403/402 устранено).
///
/// F1-retry-resume: сетевая ошибка ОПРОСА (DNS/таймаут/обрыв) не убивает
/// задачу — запись остаётся в [ActiveJobsStore], событие ошибки несёт
/// jobId как [JobStatusUnknown], и «Повторить» продолжает опрос ТОЙ ЖЕ
/// задачи без нового POST /media и без новой резервации.
///
/// A2-3-cancel-keep: локальная отмена (PollCancelled) НЕ удаляет запись —
/// серверная задача уже создана и оплачена. Запись помечается в
/// [ActiveJobsStore] как cancelled, а GenerationFailure несёт jobId,
/// чтобы карточка предложила «Возобновить» (resumeJob опрашивает ТО ЖЕ
/// задачу без нового POST).
///
/// J1-media-cost: ответ задачи GET /v1/media/{id} несёт usage
/// (cost_rub/cost, input_tokens/output_tokens) — он извлекается и
/// прикрепляется к GenCompleted, чтобы фактическое списание дошло до UI.
///
/// A5-media-poll-warnings-and-input:
///  * публичный опрос бросает фатальные коды (400/401/402/403/404/405/429)
///    немедленно — раньше 404/405/429 молча крутились все 150 попыток;
///  * `error.metadata.raw` (MediaErrorPresenter) включается в текст ошибки;
///  * `warnings` (MediaStatusPresenter.warnings) попадают в отладочный лог
///    и в сниппеты карточки ожидания.
///
/// V7-video-lifecycle: опрос УЖЕ созданной задачи различает фатальные
/// и транзиентные коды без потери оплаченной задачи:
///  * 429/408/5xx при опросе статуса — транзиентный сбой опроса
///    ([PollTransientFailure]): задача жива и оплачена, повторяем опрос
///    бюджетом [MediaStatusPoller], а не убиваем задачу;
///  * 400 — фатальный исход (повторные опросы не исправят);
///  * при исчерпании лимита попыток (JobTimeout) запись задачи
///    СОХРАНЯЕТСЯ в [ActiveJobsStore] (сервер не сообщал failed/404 —
///    задача, возможно, ещё жива), «Повторить» и
///    [GenerationService.restorePendingJobs] продолжат опрос той же
///    задачи без повторной оплаты;
///  * сбой скачивания готового видео не роняет поток исключением
///    с потерей jobId — отдаётся GenCompleted с удалённой ссылкой.
///
/// V8-video-show-immediately: при completed видео показывается СРАЗУ
/// по ссылке (GenCompleted с remoteUrl — плеер стримит по URL), файл
/// докачивается ФОНОМ, и когда скачивание готово локальный путь
/// доносится в чат через [MediaLocalReady] (тот же jobId; без нового
/// POST /media и без второй задачи). Запись из [ActiveJobsStore]
/// удаляется РОВНО ОДИН раз — до отдачи GenCompleted; стоимость
/// (usage) не теряется и идёт в первом GenCompleted. Отмена во время
/// фонового скачивания не роняет поток и не удаляет уже показанное
/// видео; при ошибке скачивания локальный путь просто не появляется —
/// видео остаётся играемым по ссылке.
///
/// L3-routerai-video-load: готовое видео RouterAI отдаётся ТОЛЬКО через
/// content-эндпоинт {base}/videos/{id}/content, требующий
/// Authorization: Bearer ([_materializeVideoHeaders] вернул
/// непустой набор). Плеер по такой ссылке стримить не может: сетевой
/// VideoPlayerController не умеет прикладывать заголовки, его GET без
/// Bearer отвечает 401, и карточка показывает «Не удалось загрузить
/// видео», хотя задача создана и завершена. Поэтому ссылки, для которых
/// нужны авторизационные заголовки ([_materializeVideoHeaders] вернул
/// непустой набор), СКАЧИВАЮТСЯ ДО показа ([_materializeForeground]) и в
/// чат отдаётся GenCompleted с localPath и ПУСТЫМ remoteUrl —
/// исторический путь для видео (как до V8), на котором чат строит
/// VideoPart из локального файла. Polza-путь (публичные ссылки) не
/// тронут. Если скачивание готового ролика падает — запись задачи
/// СОХРАНЯЕТСЯ в [ActiveJobsStore]: «Повторить» доскачивает готовый
/// ролик резюмом той же задачи (без нового POST /videos и без
/// повторной оплаты), а ошибка называет стадию «загрузка файла»
/// (L3-T-ERROR-STAGE), отличая её от ошибки задачи на сервере.
///
/// A2-4-retry: RouterAI в completed-ответе отдаёт `unsigned_urls`
/// (массив строк, реальный адрес контента); `polling_url` — адрес
/// СТАТУСА задачи, а не видео. Читаем `unsigned_urls` ДО блуждающего
/// `_findAnyMediaUrl`, исключаем `polling_url` из перебора и делаем
/// fallback `{base}/videos/{id}/content?index=0` (а не голый /content).
/// Ошибка скачивания несёт не только стадию «загрузка файла», но и
/// реальную причину (нет ответа / 200 с не-видео телом / пустое тело /
/// превышение лимита) — в текст ошибки, debugSnippets и JSONL-журнал.
///
/// A2-10: медиа-стоимость RouterAI — валюта. RouterAI не передаёт
/// валюту в usage (все цены — в рублях, R-COST-1), поэтому слой,
/// знающий подключение, передаёт providerCurrency: 'RUB' в
/// MessageCost.fromUsage — и в ответе создания, и в ответе опроса
/// статуса. Подстановка применяется ТОЛЬКО когда usage сам не сообщил
/// ни cost_rub, ни currency: Polza (cost_rub) и другие провайдеры не
/// затронуты. Благодаря штампу RUB фактическая стоимость под медиа
/// показывает «1,875 ₽», а итог чата (Chat.totalCost через
/// _addKnownRub) включает медиа-суммы RouterAI.
///
/// A2-11: 2xx ответ создания БЕЗ идентификатора задачи и без прямой
/// ссылки останавливает цикл создания честной ошибкой (раньше
/// `continue` отправлял ВТОРОЙ POST создания на следующем пути —
/// двойная оплата при неизвестном исходе первого).
class AsyncJobExecutor extends GenerationExecutor {
  static const Duration _pollInterval = Duration(seconds: 5);
  static const int _maxAttempts = 150;
  static const Duration _requestTimeout = Duration(seconds: 60);

  /// J4-dns-poll: бюджет транзиентных повторов опроса, прежде чем
  /// признать статус задачи неизвестным. Сетевой сбой (DNS «Failed host
  /// lookup», обрыв, таймаут) длительностью до ~1.5 минуты больше НЕ
  /// убивает задачу: 13 запросов подряд с паузами 2..8 с (кап 8 с) дают
  /// суммарную выдержку ~84 с. Раньше бюджет из 3 повторов (~12 с)
  /// исчерпывался одним коротким DNS-сбоем — задача была жива на сервере
  /// и возобновлялась только вручную («Повторить», F1-retry-resume).
  /// Фатальные исходы (failed-статус, 401/402/403, 404/405, 400)
  /// повторами не проглатываются — карточки ошибок показываются как раньше.
  static const int _maxTransientRetries = 12;
  static const Duration _transientBackoffBase = Duration(seconds: 2);

  /// Верхняя граница паузы между транзиентными повторами: большой
  /// бюджет без линейного взрыва пауз (J4-dns-poll).
  static const Duration _transientBackoffCap = Duration(seconds: 8);

  /// A5-media-poll: фатальные коды опроса GET /v1/media/{id} —
  /// документированные ответы Polza (api-reference/media/status.md).
  /// Дальнейший опрос бессмыслен: некорректный запрос, авторизация,
  /// баланс, доступ, отсутствующая задача и лимит запросов.
  /// V7-video-lifecycle: 429 выведен из этого набора для ВНУТРЕННЕГО
  /// опроса [_pollOnce] (там он транзиентный сбой опроса живой задачи),
  /// публичный опрос [_publicPollAttempt] сохраняет прежний контракт.
  /// 408/409/413 и 5xx остаются транзиентными.
  static const Set<int> _fatalPollCodes = <int>{
    400, 401, 402, 403, 404, 405, 429,
  };

  /// Пути создания задачи для провайдеров, отличных от Polza.
  static const List<String> _createPaths = <String>[
    '/media',
    '/v1/media',
    '/videos/generations',
    '/generations',
    '/videos',
  ];

  /// Пути опроса для провайдеров, отличных от Polza.
  static const List<String> _pollPrefixes = <String>[
    '/media/',
    '/v1/media/',
    '/videos/',
    '/generations/',
    '/jobs/',
  ];

  static const Set<String> _doneStatuses = <String>{
    'completed', 'succeeded', 'success', 'succeed', 'complete', 'done',
    'finished', 'ok',
  };
  static const Set<String> _failedStatuses = <String>{
    'failed', 'failure', 'error', 'canceled', 'cancelled', 'rejected',
    'expired',
  };

  /// Статусы «задача ещё выполняется»: при отсутствии явного прогресса
  /// для них генерируется плавный процент по попыткам/времени.
  static const Set<String> _runningStatuses = <String>{
    'pending', 'processing', 'queued', 'starting', 'in_progress', 'running',
    'created', 'submitted', 'generating', 'modifying', 'started',
  };

  /// Активные исполнители по jobId — для отмены из интерфейса.
  static final Map<String, AsyncJobExecutor> _active =
      <String, AsyncJobExecutor>{};

  bool _cancelled = false;
  String _jobId = '';

  /// R-MEDIA-1: polling_url из ответа создания RouterAI (202 Accepted);
  /// абсолютный HTTPS-URL — приоритетный адрес опроса текущего процесса.
  /// '' — опрос по каноническому GET {base}/videos/{jobId} (в том числе
  /// после перезапуска приложения: polling_url не сохраняется в
  /// AsyncJobRecord и не теряет работоспособности — канонический
  /// адрес опроса документирован).
  String _pollingUrl = '';

  /// Путь к JSONL-файлу диагностики текущей задачи
  /// (Documents/GenTech/debug/video_<timestamp>.log); null — недоступен.
  String? debugLogPath;

  /// События задачи для сниппетов PendingPart.
  final List<String> _snippets = <String>[];

  /// Raw-тело последнего ответа создания задачи.
  String rawCreateBody = '';

  /// Сниппет 'file: <путь>' добавляется в debugSnippets один раз.
  bool _fileSnippetAdded = false;

  /// Отменяет активную задачу по идентификатору.
  static void cancelJob(String jobId) {
    final id = jobId.trim();
    if (id.isEmpty) return;
    _active[id]?._cancelled = true;
  }

  /// Отменяет все активные задачи.
  static void cancelAll() {
    for (final e in _active.values) {
      e._cancelled = true;
    }
  }

  /// V7-video-lifecycle: выполняется ли опрос задачи в текущем процессе.
  /// [GenerationService.restorePendingJobs] обязан пропускать задачи,
  /// чей исполнитель ещё жив (например, после возврата
  /// приложения из фона), — иначе на один jobId работает второй параллельный поллер.
  static bool isJobActive(String jobId) => _active.containsKey(jobId.trim());

  @override
  void cancel() {
    _cancelled = true;
  }

  /// Выбор провайдера Polza из настроек приложения: сортировка
  /// (по умолчанию по цене — самый дешёвый), конкретный провайдер
  /// не закрепляется. Для не-Polza провайдеров поле не добавляется.
  static Map<String, dynamic> _providerSelectionBody() {
    final sort = settings.providerSort.trim().toLowerCase();
    if (sort.isEmpty) return const <String, dynamic>{};
    return <String, dynamic>{
      'provider': <String, dynamic>{'sort': sort},
    };
  }

  @override
  Stream<GenerationEvent> run(GenerationRequest request) async* {
    _cancelled = false;
    _pollingUrl = '';
    final prompt = _promptFrom(request);
    if (prompt.isEmpty) {
      yield const GenerationFailure(
        BadRequestError(details: 'Промпт пуст — опишите видео.'),
      );
      return;
    }
    final base = request.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final client = http.Client();
    try {
      await _initDebugLog();
      final created = await _createJob(client, base, request, prompt);
      final record = created.record;
      // A2-3-cancel-keep + A2-4-retry: как только провайдер создал задачу,
      // её нужно сохранить ДО проверки локальной отмены. Сохраняем и для
      // прямого результата (record может присутствовать вместе с
      // directUrl): если прямое скачивание упадёт, «Повторить» доскачает
      // готовый ролик резюмом той же задачи без нового POST.
      if (record != null) {
        _jobId = record.jobId;
        _active[_jobId] = this;
        await ActiveJobsStore.instance.save(record);
      }
      if (_cancelled) {
        if (_jobId.isNotEmpty) {
          await ActiveJobsStore.instance.markCancelled(_jobId);
        }
        yield GenerationFailure(
          const UnknownGenError(details: 'Задача отменена.'),
          jobId: _jobId,
        );
        return;
      }
      if (created.directUrl.isNotEmpty) {
        // L3-routerai-video-load: если ссылка требует Authorization
        // (RouterAI content-эндпоинт), плеер по ней не стримит —
        // скачиваем ДО показа и отдаём локальный файл.
        final directHeaders =
            _materializeVideoHeaders(created.directUrl, request.apiKey,
                baseUrl: request.baseUrl);
        if (directHeaders.isNotEmpty) {
          yield GenProgress(
            jobId: _jobId.isEmpty ? 'direct' : _jobId,
            percent: 100,
          );
          var directCode = 0;
          var directFailure = '';
          final directLocal = await _materializeForeground(
            created.directUrl,
            client: client,
            prompt: prompt,
            modelId: request.model,
            headers: directHeaders,
            onHttpStatus: (code, _) => directCode = code,
            onFailure: (reason) => directFailure = reason,
          );
          if (_cancelled) {
            if (_jobId.isNotEmpty) {
              await ActiveJobsStore.instance.markCancelled(_jobId);
            }
            return;
          }
          if (directLocal != null && directLocal.isNotEmpty) {
            if (record != null) {
              await ActiveJobsStore.instance.remove(record.jobId);
            }
            _addSnippet('download: ok');
            yield GenCompleted(
              jobId: _jobId.isEmpty ? 'direct' : _jobId,
              localPath: directLocal,
              remoteUrl: '',
              cost: created.cost,
            );
            return;
          }
          _addSnippet(
            'download: ${_downloadFailureText(directFailure, directCode)}',
          );
          await _logJson(<String, dynamic>{
            'phase': 'materialize_failed',
            'jobId': _jobId.isEmpty ? 'direct' : _jobId,
            'url': created.directUrl,
            'http': directCode,
            'reason': directFailure,
          });
          yield GenerationFailure(
            UnknownGenError(
              details:
                  'Задача завершена, но не удалось скачать готовое видео '
                  '(стадия: загрузка файла'
                  '${_downloadFailureSuffix(directFailure, directCode)}). '
                  '«Повторить» доскачает готовый ролик без повторной '
                  'генерации.',
            ),
            jobId: _jobId,
          );
          return;
        }
        // V8-video-show-immediately: провайдер отдал готовое видео при
        // создании задачи. Ссылка показывается в чате СРАЗУ (GenCompleted
        // с remoteUrl), файл докачивается ФОНОМ и доносится через
        // MediaLocalReady. Стоимость (created.cost) — в первом
        // GenCompleted, не теряется.
        yield GenCompleted(
          jobId: _jobId.isEmpty ? 'direct' : _jobId,
          localPath: '',
          remoteUrl: created.directUrl,
          cost: created.cost,
        );
        if (record != null) {
          await ActiveJobsStore.instance.remove(record.jobId);
        }
        final local = await _materializeInBackground(
          created.directUrl,
          client: client,
          prompt: prompt,
          modelId: request.model,
          jobId: _jobId.isEmpty ? 'direct' : _jobId,
          apiKey: request.apiKey,
          baseUrl: request.baseUrl,
        );
        if (_cancelled) return;
        if (local != null && local.isNotEmpty) {
          yield MediaLocalReady(
            jobId: _jobId.isEmpty ? 'direct' : _jobId,
            localPath: local,
            remoteUrl: created.directUrl,
            cost: created.cost,
          );
        }
        return;
      }
      if (record == null) {
        yield const GenerationFailure(
          UnknownGenError(
            details: 'Провайдер не создал задачу: идентификатор не найден.',
          ),
        );
        return;
      }
      // A2-3: запись уже сохранена выше; повторно не сохраняем, чтобы
      // не затереть возможный cancelled-флаг (хотя в этой точке отмены нет).
      _jobId = record.jobId;
      _active[_jobId] = this;
      // F1-seedance-restore: до первого ответа провайдера процент не
      // известен — первый прогресс неопределённый («в процессе…»),
      // а не фиктивные 5%/0%.
      yield GenProgress(
        jobId: record.jobId,
        percent: 5,
        indeterminate: true,
        debugSnippets: _debugPayload(),
        debugLogPath: debugLogPath,
      );
      yield* _watch(client, base, record);
    } on GenError catch (g) {
      if (_cancelled) {
        if (_jobId.isNotEmpty) {
          await ActiveJobsStore.instance.markCancelled(_jobId);
        }
        yield GenerationFailure(
          const UnknownGenError(details: 'Задача отменена.'),
          jobId: _jobId,
        );
      } else {
        // F1-retry-resume: jobId для повтора несёт только транзиентная
        // сетевая ошибка ОПРОСА (JobStatusUnknown) — задача жива у
        // провайдера, «Повторить» продолжит её. Фатальные ошибки
        // (провалена на сервере / отменена / ошибка создания) jobId не
        // несут: повтор обязан создать НОВУЮ задачу, а не крутить мёртвую.
        yield GenerationFailure(
          g,
          jobId: g is JobStatusUnknown ? g.jobId : '',
        );
      }
    } on ParameterValidationException catch (e) {
      if (_cancelled) {
        if (_jobId.isNotEmpty) {
          await ActiveJobsStore.instance.markCancelled(_jobId);
        }
        yield GenerationFailure(
          const UnknownGenError(details: 'Задача отменена.'),
          jobId: _jobId,
        );
      } else {
        yield GenerationFailure(BadRequestError(details: e.message));
      }
    } catch (e, st) {
      if (!_cancelled) {
        // TEMP-DIAG-UNMODIFIABLE
        // TODO(2026-12-31): удалить после установления причины исключения.
        // Стек остаётся в локальной диагностике, но не попадает в карточку.
        await _logJson(<String, dynamic>{
          'phase': 'exception',
          'exceptionType': e.runtimeType.toString(),
          'stack': st.toString(),
        });
        if (kDebugMode) {
          debugPrint(
            '[TEMP-DIAG-UNMODIFIABLE] ${e.runtimeType}\n$st',
          );
        }
        yield const GenerationFailure(
          NetworkError(details: 'Не удалось выполнить генерацию видео.'),
        );
      } else {
        if (_jobId.isNotEmpty) {
          await ActiveJobsStore.instance.markCancelled(_jobId);
        }
        yield GenerationFailure(
          const UnknownGenError(details: 'Задача отменена.'),
          jobId: _jobId,
        );
      }
    } finally {
      if (_jobId.isNotEmpty && identical(_active[_jobId], this)) {
        _active.remove(_jobId);
      }
      client.close();
    }
  }

  /// Продолжает ранее созданную задачу после перезапуска приложения.
  Stream<GenerationEvent> resume(AsyncJobRecord record) async* {
    _cancelled = false;
    // R-MEDIA-1: polling_url после перезапуска недоступен (не
    // сохраняется) — RouterAI-задача опрашивается каноническим
    // GET {base}/videos/{jobId}.
    _pollingUrl = '';
    _jobId = record.jobId;
    _active[_jobId] = this;
    // A2-3-cancel-keep: явное «Возобновить» снимает флаг отмены.
    await ActiveJobsStore.instance.markActive(record.jobId);
    await _initDebugLog();
    final client = http.Client();
    try {
      // F1-seedance-restore: сохранённый прогресс мог быть синтетическим
      // (сервер не сообщал процент) — первый прогресс после возобновления
      // неопределённый, пока опрос не принесёт реальный процент > 0.
      yield GenProgress(
        jobId: _jobId,
        percent: record.progress > 0 ? record.progress : 5,
        indeterminate: true,
        debugSnippets: _debugPayload(),
        debugLogPath: debugLogPath,
      );
      yield* _watch(
        client,
        record.baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        record,
      );
    } finally {
      if (_jobId.isNotEmpty && identical(_active[_jobId], this)) {
        _active.remove(_jobId);
      }
      client.close();
    }
  }

  /// Цикл опроса: каждые 5 секунд, максимум 150 попыток. Каркас попыток
  /// и транзиентных повторов общий с исполнителем изображений и публичным
  /// опросом — [MediaStatusPoller]; различия интервалов и UI остаются здесь.
  Stream<GenerationEvent> _watch(
    http.Client client,
    String base,
    AsyncJobRecord record,
  ) async* {
    var lastPct = record.progress > 0 ? record.progress : 5.0;
    final poller = MediaStatusPoller<_PollResult>(
      interval: _pollInterval,
      maxAttempts: _maxAttempts,
      maxTransientRetries: _maxTransientRetries,
      transientBackoffBase: _transientBackoffBase,
      transientBackoffCap: _transientBackoffCap,
      isCancelled: () => _cancelled,
      onTransientRetry: (attempt, retry, message) {
        // Диагностика повторов остаётся в JSONL-журнале задачи.
        unawaited(_logJson(<String, dynamic>{
          'phase': 'poll_transient',
          'n': attempt,
          'retry': retry,
          'error': message,
        }));
      },
    );
    try {
      await for (final res in poller.poll(
        (attempt) => _pollOnce(
          client,
          base,
          record.jobId,
          record.apiKey,
          record.createdAt,
          attempt,
        ),
      )) {
        if (res.isFatal) {
          await ActiveJobsStore.instance.remove(record.jobId);
          yield GenerationFailure(res.fatal!, jobId: record.jobId);
          return;
        }
        if (res.isDone) {
          // L3-routerai-video-load: если ссылка готового видео требует
          // Authorization (RouterAI content-эндпоинт
          // {base}/videos/{id}/content), плеер по такой ссылке не
          // стримит: сетевой VideoPlayerController не умеет прикладывать
          // заголовки и его GET получает 401 — карточка «Не удалось
          // загрузить видео». Готовый ролик скачивается ДО показа (с
          // Bearer) и в чат отдаётся GenCompleted с localPath —
          // исторический путь для видео (как до V8). Polza-путь
          // (публичные ссылки) ниже не тронут.
          final authHeaders =
              _materializeVideoHeaders(res.videoUrl, record.apiKey,
              baseUrl: record.baseUrl);
          if (authHeaders.isNotEmpty) {
            yield GenProgress(
              jobId: record.jobId,
              percent: 100,
              debugSnippets: _debugPayload(),
              debugLogPath: debugLogPath,
            );
            var downloadCode = 0;
            var downloadFailure = '';
            final authLocal = await _materializeForeground(
              res.videoUrl,
              client: client,
              prompt: record.prompt,
              modelId: record.model,
              headers: authHeaders,
              onHttpStatus: (code, _) => downloadCode = code,
              onFailure: (reason) => downloadFailure = reason,
            );
            if (_cancelled) return;
            if (authLocal != null && authLocal.isNotEmpty) {
              _addSnippet('download: ok');
              // V8-video-show-immediately: запись задачи удаляется РОВНО
              // ОДИН раз — до отдачи GenCompleted (успешное скачивание).
              await ActiveJobsStore.instance.remove(record.jobId);
              yield GenCompleted(
                jobId: record.jobId,
                localPath: authLocal,
                remoteUrl: '',
                cost: res.cost,
              );
              return;
            }
            // Скачивание готового ролика не удалось. Задача завершена и
            // оплачена: запись СОХРАНЯЕМ в ActiveJobsStore — «Повторить»
            // доскачет готовый ролик резюмом той же задачи (без нового
            // POST /videos и без повторной оплаты). Ошибка называет
            // стадию «загрузка файла» (L3-T-ERROR-STAGE), а не «ошибку
            // задачи», и реальную причину сбоя (A2-4-retry).
            _addSnippet(
              'download: ${_downloadFailureText(downloadFailure, downloadCode)}',
            );
            await _logJson(<String, dynamic>{
              'phase': 'materialize_failed',
              'jobId': record.jobId,
              'url': res.videoUrl,
              'http': downloadCode,
              'reason': downloadFailure,
            });
            yield GenerationFailure(
              UnknownGenError(
                details:
                    'Задача завершена, но не удалось скачать готовое видео '
                    '(стадия: загрузка файла'
                    '${_downloadFailureSuffix(downloadFailure, downloadCode)}). '
                    '«Повторить» доскачает готовый ролик без повторной '
                    'генерации.',
              ),
              jobId: record.jobId,
            );
            return;
          }
          // V8-video-show-immediately: запись задачи удаляется РОВНО
          // ОДИН раз — до отдачи GenCompleted. Фоновое скачивание ниже
          // запись уже не держит и повторно не удаляет.
          await ActiveJobsStore.instance.remove(record.jobId);
          yield GenProgress(
            jobId: record.jobId,
            percent: 100,
            debugSnippets: _debugPayload(),
            debugLogPath: debugLogPath,
          );
          // V8-video-show-immediately: видео показывается СРАЗУ по
          // ссылке — плеер стримит по URL, пока файл ещё качается.
          // Стоимость (res.cost) из usage задачи не теряется: она идёт
          // в первом GenCompleted. Сбой/таймаут скачивания ниже не
          // роняет поток: локальный путь просто не появляется, видео
          // остаётся играемым по ссылке.
          yield GenCompleted(
            jobId: record.jobId,
            localPath: '',
            remoteUrl: res.videoUrl,
            cost: res.cost,
          );
          // V8-video-show-immediately: файл докачивается ФОНОМ; когда
          // скачивание готово — донести локальный путь в чат через
          // MediaLocalReady (тот же jobId; вторая задача не создаётся,
          // POST /media не повторяется). Отмена во время скачивания не
          // роняет поток и не удаляет уже показанное видео: GenCompleted
          // уже отдан, ссылка остаётся играемой.
          final local = await _materializeInBackground(
            res.videoUrl,
            client: client,
            prompt: record.prompt,
            modelId: record.model,
            jobId: record.jobId,
            apiKey: record.apiKey,
            baseUrl: record.baseUrl,
          );
          if (_cancelled) return;
          if (local != null && local.isNotEmpty) {
            yield MediaLocalReady(
              jobId: record.jobId,
              localPath: local,
              remoteUrl: res.videoUrl,
              cost: res.cost,
            );
          }
          return;
        }
        final computed = res.percent ?? 5.0;
        if (computed > lastPct) lastPct = computed;
        await ActiveJobsStore.instance.updateProgress(record.jobId, lastPct);
        yield GenProgress(
          jobId: record.jobId,
          percent: lastPct,
          indeterminate: res.indeterminate,
          debugSnippets: _debugPayload(),
          debugLogPath: debugLogPath,
        );
      }
      // Лимит попыток исчерпан без результата.
      // V7-video-lifecycle: фатальный исход (failed-статус, 404/405, 400)
      // был бы обработан выше с удалением записи — сервер ни разу не
      // сообщил о провале задачи. Задача, возможно, всё ещё выполняется
      // у провайдера: запись СОХРАНЯЕМ в ActiveJobsStore, чтобы
      // «Повторить» и restorePendingJobs продолжили опрос ТОЙ ЖЕ задачи
      // без повторной оплаты (не теряем оплаченную задачу).
      yield GenerationFailure(
        const JobTimeout(
          details: 'Задача не завершилась за отведённое время.',
        ),
        jobId: record.jobId,
      );
    } on PollCancelled {
      // A2-3-cancel-keep: сохраняем запись (cancelled=true), а НЕ удаляем:
      // задача на сервере жива и оплачена, «Возобновить» продолжит опрос
      // того же jobId без нового POST.
      await ActiveJobsStore.instance.markCancelled(record.jobId);
      yield GenerationFailure(
        const UnknownGenError(details: 'Задача отменена.'),
        jobId: record.jobId,
      );
      return;
    } on PollTransientFailure catch (e) {
      await _logJson(<String, dynamic>{
        'phase': 'poll_give_up',
        'jobId': record.jobId,
        'error': e.message,
      });
      // Задача уже создана: не удаляем запись, чтобы её можно было
      // возобновить без повторной оплаты.
      yield GenerationFailure(
        JobStatusUnknown(
          jobId: record.jobId,
          details: 'Не удалось получить статус задачи: ${e.message}',
        ),
        jobId: record.jobId,
      );
      return;
    }
  }

  /// L3-routerai-video-load: СИНХРОННОЕ (до показа) скачивание готового
  /// видео, когда ссылка требует авторизационных заголовков. Ошибка
  /// скачивания не роняет поток: возвращается null, а реальная причина
  /// передаётся через [onFailure] (A2-4-retry) для текста ошибки,
  /// сниппетов и JSONL-журнала.
  Future<String?> _materializeForeground(
    String url, {
    http.Client? client,
    String prompt = '',
    String modelId = '',
    String jobId = '',
    required Map<String, String> headers,
    void Function(int statusCode, String contentType)? onHttpStatus,
    void Function(String reason)? onFailure,
  }) async {
    try {
      return await ArtifactMaterializer.materializeVideo(
        url,
        client: client,
        prompt: prompt,
        modelId: modelId,
        headers: headers,
        onHttpStatus: onHttpStatus,
        onFailure: onFailure,
      );
    } catch (e, st) {
      onFailure?.call('ошибка скачивания: $e');
      await _logJson(<String, dynamic>{
        'phase': 'materialize_failed',
        'jobId': jobId,
        'error': '$e',
        'stack': st.toString(),
      });
      return null;
    }
  }

  /// V8-video-show-immediately: фоновое скачивание готового видео.
  /// Ошибка скачивания (не-200, таймаут, DNS, ошибка записи) не роняет
  /// поток событий: локальный путь просто не появляется (null), видео
  /// остаётся играемым по удалённой ссылке.
  Future<String?> _materializeInBackground(
    String url, {
    http.Client? client,
    String prompt = '',
    String modelId = '',
    String jobId = '',
    String apiKey = '',
    String baseUrl = '',
  }) async {
    try {
      return await ArtifactMaterializer.materializeVideo(
        url,
        client: client,
        prompt: prompt,
        modelId: modelId,
        headers: _materializeVideoHeaders(url, apiKey, baseUrl: baseUrl),
      );
    } catch (e, st) {
      await _logJson(<String, dynamic>{
        'phase': 'materialize_failed',
        'jobId': jobId,
        'error': '$e',
        'stack': st.toString(),
      });
      return null;
    }
  }

  /// R-MEDIA-1: заголовки скачивания готового видео. Ссылки на
  /// routerai.ru (в том числе content-эндпоинт
  /// {base}/videos/{id}/content) требуют Authorization: Bearer —
  /// без него скачивание падает с 401.
  static Map<String, String> _materializeVideoHeaders(
    String url,
    String apiKey, {
    String baseUrl = '',
  }) {
    // L49-A: Authorization — только ключу RouterAI-подключения и
    // только на точный домен RouterAI. Ссылка провайдера на чужой
    // хост с подстрокой routerai.ru ключ не получает.
    if (!EndpointPolicy.isRouterAiUrl(url) ||
        !EndpointPolicy.isRouterAiUrl(baseUrl)) {
      return const <String, String>{};
    }
    final cleanKey = apiKey
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    if (cleanKey.isEmpty) return const <String, String>{};
    return <String, String>{'Authorization': 'Bearer $cleanKey'};
  }

  /// L3-routerai-video-load: HTTP-код для текста ошибки стадии
  /// скачивания; 0 (ответа нет — сеть/таймаут) или успешный код
  /// дают пустой суффикс.
  static String _httpSuffix(int code) =>
      (code > 0 && (code < 200 || code >= 300)) ? ', HTTP $code' : '';

  /// A2-4-retry: суффикс ошибки стадии скачивания — реальная причина
  /// (если её сообщил ArtifactMaterializer) плюс HTTP-код для не-2xx
  /// ответов (например «, сервер вернул код 401, HTTP 401»). Для кода 200
  /// HTTP-суффикс пуст, чтобы причина называлась словами, а не «HTTP».
  static String _downloadFailureSuffix(String reason, int code) {
    final r = reason.trim();
    if (r.isEmpty) return _httpSuffix(code);
    return ', $r${_httpSuffix(code)}';
  }

  /// Короткий текст сбоя скачивания для debugSnippets.
  static String _downloadFailureText(String reason, int code) {
    final r = reason.trim();
    if (r.isNotEmpty) return r;
    if (code > 0) return 'HTTP $code';
    return 'нет ответа';
  }

  /// Плавная оценка прогресса, когда провайдер его не сообщает.
  static double _defaultPercent(int attempt) {
    final v = 5.0 + attempt * 2.5;
    return v > 92.0 ? 92.0 : v;
  }

  Future<_CreateResult> _createJob(
    http.Client client,
    String base,
    GenerationRequest request,
    String prompt,
  ) async {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      ..._authHeaders(request.apiKey),
    };
    final providerId =
        ModelCatalogAdapter.providerIdFromBaseUrl(base) ?? '';
    final info = ModelInfoResolver.resolveModel(providerId, request.model);
    final rawParams = Map<String, dynamic>.of(request.parameters);
    final translated = await ParameterTranslator.translateWithCatalog(
      modelId: request.model,
      rawParams: rawParams,
      fallback: () => ParameterTranslator.translate(rawParams, info),
      // L49-B8: параметры — только своей тройки подключения.
      identity: modelIdentityForRoute(
        baseUrl: base,
        modelId: request.model,
        connectionId: ModelTypeOverrideStore.resolveConnectionId(
          baseUrl: base,
          apiKey: request.apiKey,
        ),
      ),
    );
    // R-MEDIA-1: RouterAI проверяется ПЕРЕД isPolza — старый
    // fallback-слой отвечает 'polza' и для routerai.ru.
    if (base.toLowerCase().contains('routerai.ru')) {
      return _createRouterAiJob(
        client,
        base,
        request,
        prompt,
        translated,
        headers,
      );
    }
    final isVideoModel = info.outputModalities.contains(Modality.video) ||
        info.route == GenerationRoute.asyncJob;
    final isPolza = providerId == 'polza' ||
        base.toLowerCase().contains('polza.ai');
    debugPrint('[PolzaVideo] create: async=true (video route: $isVideoModel)');
    final bodyMap = isPolza
        ? <String, dynamic>{
            'model': request.model,
            'input': ParameterTranslator.toPolzaMediaInput(
              prompt,
              translated,
              isVideo: true,
            ),
            'async': true,
            // Выбор провайдера из настроек (по умолчанию sort: price) —
            // конкретный провайдер не закрепляется.
            ..._providerSelectionBody(),
          }
        : <String, dynamic>{
            'model': request.model,
            'prompt': prompt,
            ...translated,
            'async': true,
          };
    final body = jsonEncode(bodyMap);
    final paths = isPolza ? const <String>['/media'] : _createPaths;
    for (final path in paths) {
      final uri = Uri.tryParse('$base$path');
      if (uri == null) continue;
      final http.Response resp;
      try {
        if (isPolza) {
          debugPrint('[PolzaVideo] Request body: $body');
        }
        final request = http.Request('POST', uri)
          ..followRedirects = false
          ..headers.addAll(headers)
          ..body = body;
        resp = await client
            .send(request)
            .then(http.Response.fromStream)
            .timeout(_requestTimeout);
      } on TimeoutException {
        if (isPolza) {
          throw const NetworkError(
            details: 'Провайдер не ответил при создании задачи.',
          );
        }
        continue;
      } catch (e) {
        if (e is GenError) rethrow;
        throw NetworkError(details: 'Ошибка соединения: $e');
      }
      final String rawCreate = resp.body;
      rawCreateBody = rawCreate;
      debugPrint(
        'AsyncJobExecutor CREATE $base$path -> ${resp.statusCode}: '
        '${_debugBody(rawCreate)}',
      );
      await _logCreate('$base$path', resp.statusCode, rawCreate);
      final code = resp.statusCode;
      if (code == 404 || code == 405) {
        if (isPolza) {
          throw GenErrorMapper.fromStatusCode(code, resp.body);
        }
        continue;
      }
      if (code < 200 || code >= 300) {
        throw GenErrorMapper.fromStatusCode(code, resp.body);
      }
      Object? json;
      try {
        json = jsonDecode(rawCreate);
      } catch (_) {}
      // A5-media-warnings: предупреждения провайдера в ответе создания
      // не теряются молча — в лог и в сниппеты.
      _handleWarnings(json, phase: 'create');
      // J1-media-cost: usage в ответе создания (мгновенная генерация).
      // Polza-usage несёт cost_rub — валюта RUB определяется им сам.
      final createCost =
          MessageCost.fromUsage(MessageCost.findUsageIn(json));
      final status = (_findStatus(json, 0) ?? '').trim().toLowerCase();
      if (_failedStatuses.contains(status)) {
        throw UnknownGenError(details: _pollErrorText(json));
      }
      final direct = _extractCompletedUrl(json) ??
          (_doneStatuses.contains(status) ? _findAnyMediaUrl(json, 0) : null) ??
          _urlFromMessage(json);
      final id = _findJobId(json, 0);
      if (direct != null &&
          direct.isNotEmpty &&
          (id == null || id.isEmpty || _doneStatuses.contains(status))) {
        _addSnippet('create: ${_excerpt(rawCreateBody)}');
        return _CreateResult(
          directUrl: direct,
          cost: createCost,
          record: (id != null && id.isNotEmpty)
              ? AsyncJobRecord(
                  jobId: id,
                  baseUrl: base,
                  apiKey: request.apiKey,
                  model: request.model,
                  prompt: prompt,
                )
              : null,
        );
      }
      if (id == null || id.isEmpty) {
        final fallbackDirect = _findVideoUrl(json, 0);
        if (fallbackDirect != null && fallbackDirect.isNotEmpty) {
          _addSnippet('create: ${_excerpt(rawCreateBody)}');
          return _CreateResult(directUrl: fallbackDirect, cost: createCost);
        }
        // A2-11-ONEPOST: 2xx без идентификатора задачи и без прямой
        // ссылки — НЕ продолжаем цикл: следующий POST создания на другом
        // пути привёл бы к ДВОЙНОЙ оплате (первый 2xx уже мог списать).
        // Честная ошибка вместо второго POST.
        throw const UnknownGenError(
          details:
              'Провайдер не создал задачу: идентификатор результата не найден.',
        );
      }
      _addSnippet('create: ${_excerpt(rawCreateBody)}');
      return _CreateResult(
        record: AsyncJobRecord(
          jobId: id,
          baseUrl: base,
          apiKey: request.apiKey,
          model: request.model,
          prompt: prompt,
        ),
      );
    }
    throw const UnknownGenError(
      details:
          'Провайдер не создал задачу: идентификатор результата не найден.',
    );
  }

  /// R-MEDIA-1: создание видео-задачи RouterAI — строго один
  /// POST {base}/videos (доки RouterAI: routerai.ru/docs/guides/
  /// overview/multimodal/video-generation). Ответ 202 Accepted:
  /// {"id", "status": "pending", "polling_url"}.
  Future<_CreateResult> _createRouterAiJob(
    http.Client client,
    String base,
    GenerationRequest request,
    String prompt,
    Map<String, dynamic> translated,
    Map<String, String> headers,
  ) async {
    final bodyMap = ParameterTranslator.toRouterAiVideoBody(
      request.model,
      prompt,
      translated,
    );
    final body = jsonEncode(bodyMap);
    debugPrint('[PolzaVideo] create: RouterAI POST $base/videos');
    final uri = Uri.tryParse('$base/videos');
    if (uri == null) {
      throw const NetworkError(details: 'Некорректный адрес создания задачи.');
    }
    final http.Response resp;
    try {
      final request = http.Request('POST', uri)
        ..followRedirects = false
        ..headers.addAll(headers)
        ..body = body;
      resp = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw const NetworkError(
        details: 'Провайдер не ответил при создании задачи.',
      );
    } catch (e) {
      if (e is GenError) rethrow;
      throw NetworkError(details: 'Ошибка соединения: $e');
    }
    final String rawCreate = resp.body;
    rawCreateBody = rawCreate;
    debugPrint(
      'AsyncJobExecutor CREATE $base/videos -> ${resp.statusCode}: '
      '${_debugBody(rawCreate)}',
    );
    await _logCreate('$base/videos', resp.statusCode, rawCreate);
    final code = resp.statusCode;
    if (code < 200 || code >= 300) {
      throw GenErrorMapper.fromStatusCode(code, rawCreate);
    }
    Object? json;
    try {
      json = jsonDecode(rawCreate);
    } catch (_) {}
    // A5-media-warnings: предупреждения провайдера не теряются молча.
    _handleWarnings(json, phase: 'create');
    // J1-media-cost: usage в ответе создания (мгновенная генерация).
    // A2-10: RouterAI не передаёт валюту в usage — известное
    // подключение передаёт RUB (все цены RouterAI в рублях, R-COST-1).
    final createCost = MessageCost.fromUsage(
      MessageCost.findUsageIn(json),
      providerCurrency: 'RUB',
    );
    final status = (_findStatus(json, 0) ?? '').trim().toLowerCase();
    if (_failedStatuses.contains(status)) {
      throw UnknownGenError(details: _pollErrorText(json));
    }
    // polling_url — абсолютный HTTPS-URL из ответа создания
    // (доки RouterAI); относительные значения опросом по
    // {base}/videos/{jobId} игнорируются, чтобы не склеить дублирующиеся
    // префиксы пути.
    _pollingUrl = _normalizePollingUrl(json);
    // A2-4-retry: completed-ответ RouterAI несёт unsigned_urls — реальный
    // адрес контента. Его читает _extractCompletedUrl ДО перебора
    // _findAnyMediaUrl, поэтому в прямой ветке directUrl не становится
    // polling_url.
    final direct = _extractCompletedUrl(json) ??
        (_doneStatuses.contains(status) ? _findAnyMediaUrl(json, 0) : null) ??
        _urlFromMessage(json);
    final id = _findJobId(json, 0);
    if (direct != null &&
        direct.isNotEmpty &&
        (id == null || id.isEmpty || _doneStatuses.contains(status))) {
      _addSnippet('create: ${_excerpt(rawCreateBody)}');
      _pollingUrl = '';
      // A2-4-retry: при прямом completed-результате запись сохраняется,
      // чтобы неудачное скачивание можно было резюмить тем же jobId
      // (A2-4-T-DIRECT, A2-4-T-ERROR).
      return _CreateResult(
        directUrl: direct,
        cost: createCost,
        record: (id != null && id.isNotEmpty)
            ? AsyncJobRecord(
                jobId: id,
                baseUrl: base,
                apiKey: request.apiKey,
                model: request.model,
                prompt: prompt,
              )
            : null,
      );
    }
    if (id == null || id.isEmpty) {
      final fallbackDirect = _findVideoUrl(json, 0);
      if (fallbackDirect != null && fallbackDirect.isNotEmpty) {
        _addSnippet('create: ${_excerpt(rawCreateBody)}');
        _pollingUrl = '';
        return _CreateResult(directUrl: fallbackDirect, cost: createCost);
      }
      // RouterAI не перебирает пути: других эндпоинтов создания нет.
      throw const UnknownGenError(
        details: 'Провайдер не создал задачу: идентификатор не найден.',
      );
    }
    _addSnippet('create: ${_excerpt(rawCreateBody)}');
    return _CreateResult(
      record: AsyncJobRecord(
        jobId: id,
        baseUrl: base,
        apiKey: request.apiKey,
        model: request.model,
        prompt: prompt,
      ),
    );
  }

  /// R-MEDIA-1: нормализует polling_url из ответа создания RouterAI.
  /// Только абсолютный http(s)-URL; иначе '' — опрос по
  /// {base}/videos/{jobId} (документированный адрес статуса).
  static String _normalizePollingUrl(Object? json) {
    if (json is! Map) return '';
    final p = json['polling_url'];
    if (p is! String) return '';
    final t = p.trim();
    if (t.startsWith('http://') || t.startsWith('https://')) return t;
    return '';
  }

  Future<_PollResult> _pollOnce(
    http.Client client,
    String base,
    String jobId,
    String apiKey,
    DateTime createdAt,
    int attempt,
  ) async {
    var notFound = 0;
    // R-MEDIA-1: RouterAI — строго один адрес опроса
    // {base}/videos/{jobId} (либо polling_url); перебор /media/... для
    // него не выполняется.
    final isRouterAi = base.toLowerCase().contains('routerai.ru');
    final prefixes = isRouterAi
        ? const <String>['/videos/']
        : base.toLowerCase().contains('polza.ai')
            ? const <String>['/media/']
            : _pollPrefixes;
    for (final prefix in prefixes) {
      final queryUrl = isRouterAi && _pollingUrl.isNotEmpty
          ? _pollingUrl
          : '$base$prefix$jobId';
      final uri = Uri.tryParse(queryUrl);
      if (uri == null) continue;
      final http.Response resp;
      try {
        // L49-A: polling URL приходит от провайдера: Authorization
        // прикладывается, только если адрес остался на origin
        // подключения. Чужой хост опрашивается без ключа.
        final pollHeaders = EndpointPolicy.sameOrigin(base, queryUrl)
            ? _authHeaders(apiKey)
            : const <String, String>{};
        final request = http.Request('GET', uri)
          ..followRedirects = false
          ..headers.addAll(pollHeaders);
        resp = await client
            .send(request)
            .then(http.Response.fromStream)
            .timeout(_requestTimeout);
      } on TimeoutException catch (e) {
        await _logPollError(attempt, queryUrl, 'timeout: $e');
        _addSnippet('poll $attempt (ошибка): timeout');
        throw PollTransientFailure('timeout: $e');
      } catch (e) {
        await _logPollError(attempt, queryUrl, '$e');
        _addSnippet('poll $attempt (ошибка): $e');
        throw PollTransientFailure('$e');
      }
      final String rawPollBody = resp.body;
      debugPrint(
        'AsyncJobExecutor POLL $queryUrl -> ${resp.statusCode}: '
        '${_debugBody(rawPollBody)}',
      );
      final code = resp.statusCode;
      if (code >= 200 && code < 300) {
        await _logPollBody(attempt, queryUrl, code, rawPollBody);
        _addSnippet('poll $attempt (http=$code): ${_excerpt(rawPollBody)}');
      } else {
        final err = 'HTTP $code: ${_details(rawPollBody)}';
        await _logPollError(attempt, queryUrl, err);
        _addSnippet('poll $attempt (http=$code): ${_excerpt(err)}');
      }
      if (code == 401 || code == 403 || code == 402 || code == 400) {
        // Единая типизированная функция: расхождения 403/402 между
        // исполнителями устранены (R6, п.8).
        // V7-video-lifecycle: 400 при опросе статуса уже созданной задачи —
        // фатальный исход (некорректный запрос повторными опросами не
        // исправить), а не бесконечный indeterminate-прогресс до таймаута.
        return _PollResult(
          fatal: GenErrorMapper.fromStatusCode(code, resp.body),
        );
      }
      if (code == 404 || code == 405) {
        notFound++;
        continue;
      }
      if (code >= 200 && code < 300) {
        // R-MEDIA-1: RouterAI может завершить задачу без прямой ссылки
        // в JSON — тогда ролик берётся content-эндпоинтом
        // {base}/videos/{jobId}/content?index=0 (см. _parsePollBody,
        // A2-4-T-FALLBACK).
        return _parsePollBody(
          resp.body,
          createdAt,
          attempt,
          fallbackContentUrl:
              isRouterAi ? '$base/videos/$jobId/content?index=0' : '',
          // A2-10: usage RouterAI не сообщает валюту — известное
          // подключение передаёт RUB (все цены RouterAI в рублях,
          // R-COST-1). Polza-usage несёт cost_rub — валюта RUB
          // определяется им сам, подстановка не применяется.
          providerCurrency: isRouterAi ? 'RUB' : '',
        );
      }
      if (code == 429 || code == 408 || code >= 500) {
        // V7-video-lifecycle: 429/408/5xx при опросе УЖЕ созданной задачи —
        // транзиентный сбой ОПРОСА, а не фатальный исход: задача оплачена
        // и жива у провайдера. Раньше 429 фатально убивал оплаченную
        // задачу (удаление из ActiveJobsStore), а 408/5xx попадали в
        // ветку indeterminate-прогресса вместо транзиентного повтора.
        throw PollTransientFailure('HTTP $code: ${_details(rawPollBody)}');
      }
      // F1-seedance-restore: сервер не сообщил процент — прогресс
      // неопределённый, а не выдуманное число.
      return _PollResult(
        percent: _defaultPercent(attempt),
        indeterminate: true,
      );
    }
    if (notFound >= prefixes.length) {
      return const _PollResult(
        fatal: UnknownGenError(
          details: 'Задача не найдена у провайдера (404/405).',
        ),
      );
    }
    return _PollResult(percent: _defaultPercent(attempt), indeterminate: true);
  }

  /// Разбор тела ответа опроса статуса.
  _PollResult _parsePollBody(
    String body,
    DateTime createdAt,
    int attempt, {
    String fallbackContentUrl = '',
    String providerCurrency = '',
  }) {
    Object? json;
    try {
      json = jsonDecode(body);
    } catch (_) {
      return _PollResult(
        percent: _defaultPercent(attempt),
        indeterminate: true,
      );
    }
    // A5-media-warnings: предупреждения провайдера в ответе статуса
    // (например «Параметр isEnhance не поддерживается и будет
    // проигнорирован») — в лог и в сниппеты карточки ожидания.
    _handleWarnings(json, phase: 'poll');
    final status = (_findStatus(json, 0) ?? '').trim().toLowerCase();
    final pct = _findPercent(json, 0);
    debugPrint('[Polling] status: $status, progress: ${pct ?? '-'}');

    // J1-media-cost: usage готовой задачи (cost_rub/cost,
    // input_tokens/output_tokens) разбирается в MessageCost.
    // A2-10: [providerCurrency] — валюта подключения ('RUB' для
    // RouterAI), применяется только когда usage сам не сообщил
    // cost_rub/currency.
    final usageCost = MessageCost.fromUsage(
      MessageCost.findUsageIn(json),
      providerCurrency: providerCurrency.isEmpty ? null : providerCurrency,
    );

    if (_failedStatuses.contains(status)) {
      return _PollResult(
        fatal: UnknownGenError(details: _pollErrorText(json)),
      );
    }

    // A2-4-retry: _extractCompletedUrl теперь читает unsigned_urls
    // (реальный адрес контента RouterAI) ДО _findAnyMediaUrl, поэтому
    // polling_url не может быть принят за видео.
    final url = _extractCompletedUrl(json) ??
        (_doneStatuses.contains(status) ? _findAnyMediaUrl(json, 0) : null) ??
        _findVideoUrl(json, 0) ??
        _urlFromMessage(json) ??
        '';

    if (url.isNotEmpty &&
        (_doneStatuses.contains(status) ||
            (!_runningStatuses.contains(status)))) {
      return _PollResult(videoUrl: url, percent: 100, cost: usageCost);
    }

    if (_doneStatuses.contains(status)) {
      if (url.isNotEmpty) {
        return _PollResult(videoUrl: url, percent: 100, cost: usageCost);
      }
      // R-MEDIA-1: RouterAI завершает задачу без прямой ссылки в JSON:
      // готовый ролик отдаёт content-эндпоинт
      // GET {base}/videos/{id}/content (сверено с доками RouterAI;
      // по той же схеме работает /3d/{id}/content). Адрес отдаётся как
      // videoUrl — скачивание выполнит ArtifactMaterializer с
      // Authorization: Bearer (_materializeVideoHeaders), иначе
      // routerai.ru отвечает 401. A2-4-T-FALLBACK: fallback несёт
      // ?index=0, а не голый /content.
      if (fallbackContentUrl.isNotEmpty) {
        return _PollResult(
          videoUrl: fallbackContentUrl,
          percent: 100,
          cost: usageCost,
        );
      }
      return const _PollResult(
        fatal: UnknownGenError(
          details: 'Провайдер завершил задачу, но не вернул ссылку на медиа.',
        ),
      );
    }

    // F1-seedance-restore: прогресс неопределён, когда сервер НЕ прислал
    // процент ИЛИ прислал <= 0 (видео-модели Polza отдают progress: 0,
    // пока задача processing). Плавная оценка остаётся в поле percent
    // для совместимости, но indeterminate=true не позволяет карточке
    // выдавать её за реальный процент провайдера.
    final hasServerPct = pct != null && pct > 0;
    var percent = pct;
    if (!hasServerPct) {
      final elapsed = DateTime.now().difference(createdAt).inSeconds;
      final byTime = (5.0 + elapsed * 1.5).clamp(5.0, 92.0);
      final byAttempt = _defaultPercent(attempt);
      percent = byTime > byAttempt ? byTime : byAttempt;
    }
    return _PollResult(percent: percent, indeterminate: !hasServerPct);
  }

  /// Извлекает URL из полей ответа медиа-задачи.
  ///
  /// A2-4-retry: сначала читается `unsigned_urls` (реальный адрес
  /// контента RouterAI) — первый элемент. Это происходит ДО
  /// блуждающего [_findAnyMediaUrl], чтобы `polling_url` (адрес статуса)
  /// не был принят за готовое видео.
  static String? _extractCompletedUrl(Object? node) {
    if (node is! Map) return null;
    final unsigned = _extractUnsignedUrl(node);
    if (unsigned != null) return unsigned;

    final data = node['data'];
    if (data is Map) {
      final u = data['url'] ?? data['video_url'] ?? data['file_url'];
      if (u is String && _isHttpOrDataUrl(u)) return u.trim();
      final nestedOut = data['output'];
      final fromNested = _extractFromOutput(nestedOut);
      if (fromNested != null) return fromNested;
    } else if (data is List) {
      for (final item in data) {
        if (item is Map) {
          final u = item['url'] ?? item['video_url'] ?? item['file_url'];
          if (u is String && _isHttpOrDataUrl(u)) return u.trim();
        } else if (item is String && _isHttpOrDataUrl(item)) {
          return item.trim();
        }
      }
    }
    final fromOutput = _extractFromOutput(node['output']);
    if (fromOutput != null) return fromOutput;

    final fromResult = _extractFromOutput(node['result']);
    if (fromResult != null) return fromResult;

    final topUrl = node['video_url'] ?? node['url'];
    if (topUrl is String && _isHttpOrDataUrl(topUrl)) return topUrl.trim();

    return null;
  }

  /// Возвращает первый элемент `unsigned_urls` (RouterAI completed):
  /// массив строк (или объектов с url/video_url/file_url). Рекурсивно
  /// ищет поле во вложенных объектах ответа (data/output/result),
  /// не завися от точной формы.
  static String? _extractUnsignedUrl(Object? node, [int depth = 0]) {
    if (node == null || depth > 6) return null;
    if (node is Map) {
      final direct = _firstUnsignedUrl(node['unsigned_urls']);
      if (direct != null) return direct;
      for (final entry in node.entries) {
        final r = _extractUnsignedUrl(entry.value, depth + 1);
        if (r != null) return r;
      }
      return null;
    }
    if (node is List) {
      for (final item in node) {
        final r = _extractUnsignedUrl(item, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// Первый валидный http(s)/data URL из строки, списка или объекта.
  static String? _firstUnsignedUrl(Object? value) {
    if (value == null) return null;
    if (value is String) {
      final t = value.trim();
      return _isHttpOrDataUrl(t) ? t : null;
    }
    if (value is List) {
      for (final item in value) {
        final r = _firstUnsignedUrl(item);
        if (r != null) return r;
      }
      return null;
    }
    if (value is Map) {
      for (final key in const <String>['url', 'video_url', 'file_url']) {
        final r = _firstUnsignedUrl(value[key]);
        if (r != null) return r;
      }
    }
    return null;
  }

  static String? _extractFromOutput(Object? output) {
    if (output == null) return null;
    if (output is String && _isHttpOrDataUrl(output)) return output.trim();
    if (output is Map) {
      final u = output['url'] ?? output['video_url'] ?? output['audio_url'];
      if (u is String && _isHttpOrDataUrl(u)) return u.trim();
      final list = output['urls'] ?? output['files'] ?? output['data'];
      if (list is List) return _extractFromOutput(list);
    }
    if (output is List) {
      for (final item in output) {
        if (item is String && _isHttpOrDataUrl(item)) return item.trim();
        if (item is Map) {
          final u = item['url'] ?? item['video_url'] ?? item['file_url'];
          if (u is String && _isHttpOrDataUrl(u)) return u.trim();
        }
      }
    }
    return null;
  }

  static bool _isHttpOrDataUrl(String s) {
    final t = s.trim();
    return t.startsWith('http://') ||
        t.startsWith('https://') ||
        t.startsWith('data:');
  }

  /// Любой валидный URL в дереве ответа, когда статус уже completed.
  ///
  /// A2-4-retry: ключ `polling_url` исключён из перебора так же, как
  /// служебные `id`/`model`/`status` — polling_url является адресом
  /// СТАТУСА задачи, а не готовым медиа.
  static String? _findAnyMediaUrl(Object? node, int depth) {
    if (node == null || depth > 8) return null;
    if (node is String) {
      return _isHttpOrDataUrl(node) ? node.trim() : null;
    }
    if (node is Map) {
      for (final k in const <String>[
        'url',
        'video_url',
        'output',
        'file_url',
        'download_url',
      ]) {
        final v = node[k];
        if (v is String && _isHttpOrDataUrl(v)) return v.trim();
      }
      for (final entry in node.entries) {
        final k = entry.key.toString().toLowerCase();
        if (k == 'id' ||
            k == 'model' ||
            k == 'status' ||
            k == 'polling_url') {
          continue;
        }
        final r = _findAnyMediaUrl(entry.value, depth + 1);
        if (r != null) return r;
      }
    }
    if (node is List) {
      for (final item in node) {
        final r = _findAnyMediaUrl(item, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// Текст ошибки задачи из JSON.
  ///
  /// A5-3-T-ERROR-RAW: Polza отдаёт причину апстрима в
  /// `error.metadata.raw` (MediaErrorPresenter, api-reference/media/status.md)
  /// — она включается рядом с русским сообщением, если не дублирует его:
  /// «Ошибка генерации медиа контента (content policy violation)».
  static String _pollErrorText(Object? json) {
    if (json is Map) {
      for (final key in const <String>[
        'error', 'message', 'details', 'reason',
      ]) {
        final t = _errorFieldText(json[key]);
        if (t != null) return _clip(t);
      }
      final data = json['data'];
      if (data is Map) {
        for (final key in const <String>[
          'error', 'message', 'details', 'reason',
        ]) {
          final t = _errorFieldText(data[key]);
          if (t != null) return _clip(t);
        }
      }
    }
    return 'Провайдер сообщил об ошибке задачи.';
  }

  static String? _errorFieldText(Object? v) {
    if (v is Map) {
      final m = v['message'] ?? v['detail'] ?? v['error'];
      final msg = (m is String) ? m.trim() : '';
      final raw = _metadataRaw(v);
      final combined = _combineMessageAndRaw(msg, raw);
      if (combined != null) return combined;
      return null;
    }
    if (v is String && v.trim().isNotEmpty) return v;
    return null;
  }

  /// Причина апстрима из `error.metadata.raw` (MediaErrorPresenter);
  /// '' — метаданных нет. Поле `provider_name` в текст не включается:
  /// имя провайдера выбирается в настройках, а не отдаётся пользователю.
  static String _metadataRaw(Map err) {
    final md = err['metadata'];
    if (md is Map) {
      final raw = md['raw'];
      if (raw != null) {
        final t = raw.toString().trim();
        if (t.isNotEmpty) return t;
      }
    }
    return '';
  }

  /// Склеивает сообщение и причину апстрима: «msg (raw)».
  /// Если raw пуст — сообщение (или null, если и оно пустое); если raw
  /// уже входит в сообщение — сообщение без дублирования.
  static String? _combineMessageAndRaw(String message, String raw) {
    final m = message.trim();
    final r = raw.trim();
    if (r.isEmpty) return m.isEmpty ? null : m;
    if (m.isEmpty) return r;
    if (m.toLowerCase().contains(r.toLowerCase())) return m;
    return '$m ($r)';
  }

  static String? _urlFromMessage(Object? json) {
    if (json is! Map) return null;
    final choices = json['choices'];
    if (choices is! List || choices.isEmpty || choices.first is! Map) {
      return null;
    }
    final msg = (choices.first as Map)['message'];
    final String? text;
    if (msg is Map) {
      final content = msg['content'];
      text = content is String ? content : null;
    } else if (msg is String) {
      text = msg;
    } else {
      text = null;
    }
    if (text == null) return null;
    final m = RegExp(r'https?://\S+?\.(?:mp4|webm|mov)(?:\?\S*)?')
        .firstMatch(text);
    return m?.group(0);
  }

  static String? extractJobId(Map<String, dynamic> json) =>
      _findJobId(json, 0);

  static String? extractMediaUrl(Map<String, dynamic> json) {
    final byCompleted = _extractCompletedUrl(json);
    if (byCompleted != null) return byCompleted;
    final byField = _findVideoUrl(json, 0);
    if (byField != null) return byField;
    return _urlFromMessage(json);
  }

  /// Публичный опрос медиа-задачи (модель-инструмент): каждые 5 секунд,
  /// максимум 150 попыток. Выполняется тем же каркасом [MediaStatusPoller],
  /// что и внутренний цикл видео-задачи (единый компонент опроса, R6 п.8);
  /// публичный контракт колбэков и исключений сохранён прежним: GenError
  /// при фатальных HTTP-кодах опроса (400/401/402/403/404/405/429 —
  /// [_fatalPollCodes], A5-media-poll), Exception при остальных неудачах.
  Future<String> pollMediaJob({
    required http.Client client,
    required String baseUrl,
    required String apiKey,
    required String jobId,
    required void Function(double progress, String statusText) onProgress,
    bool Function()? isCancelled,
  }) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    var percent = 5.0;
    onProgress(percent, 'pending');
    final poller = MediaStatusPoller<_PublicJobPoll>(
      interval: _pollInterval,
      maxAttempts: _maxAttempts,
      maxTransientRetries: _maxTransientRetries,
      transientBackoffBase: _transientBackoffBase,
      transientBackoffCap: _transientBackoffCap,
      isCancelled: isCancelled,
      onTransientRetry: (attempt, retry, message) {
        onProgress(percent, 'сеть недоступна, попытка $attempt');
      },
    );
    try {
      await for (final st in poller.poll(
        (attempt) => _publicPollAttempt(
          client,
          base,
          apiKey,
          jobId,
          attempt,
          onProgress: (pct, text) {
            if (pct > percent) percent = pct;
            onProgress(percent, text);
          },
        ),
      )) {
        onProgress(100, 'completed');
        return st.url;
      }
    } on PollCancelled {
      throw Exception('Задача отменена.');
    } on PollTransientFailure catch (e) {
      throw Exception('Не удалось получить статус задачи: ${e.message}');
    }
    throw Exception('Задача не завершилась за отведённое время.');
  }

  /// Одна логическая попытка публичного опроса. Фатальные коды
  /// (400/401/402/403/404/405/429 — [_fatalPollCodes]) сводятся к общей
  /// типизированной функции GenErrorMapper.fromStatusCode и бросаются
  /// немедленно: раньше 404/405/429 молча возвращали «processing», и
  /// мёртвая задача опрашивалась все 150 попыток (A5-media-poll).
  /// Сбои сети — PollTransientFailure; остальные коды — «ещё не готово».
  Future<_PublicJobPoll> _publicPollAttempt(
    http.Client client,
    String base,
    String apiKey,
    String jobId,
    int attempt, {
    required void Function(double percent, String statusText) onProgress,
  }) async {
    final uri = Uri.tryParse('$base/media/$jobId');
    if (uri == null) {
      throw const PollTransientFailure('Некорректный адрес опроса задачи.');
    }
    final http.Response resp;
    try {
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(_authHeaders(apiKey));
      resp = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_requestTimeout);
    } on TimeoutException catch (e) {
      throw PollTransientFailure('timeout: $e');
    } catch (e) {
      throw PollTransientFailure('$e');
    }
    final code = resp.statusCode;
    if (_fatalPollCodes.contains(code)) {
      // A5-media-poll: фатальные коды опроса не проглатываются —
      // типизированный GenError доходит до карточки ошибки немедленно.
      throw GenErrorMapper.fromStatusCode(code, resp.body);
    }
    if (code < 200 || code >= 300) {
      onProgress(_defaultPercent(attempt), 'HTTP $code, попытка $attempt');
      return const _PublicJobPoll(statusText: 'processing');
    }
    Map<String, dynamic> json = <String, dynamic>{};
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map) json = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    _handleWarnings(json, phase: 'poll_public');
    final status = (_findStatus(json, 0) ?? '').trim().toLowerCase();
    if (_failedStatuses.contains(status)) {
      throw Exception(_pollErrorText(json));
    }
    final url = extractMediaUrl(json) ??
        (_doneStatuses.contains(status) ? _findAnyMediaUrl(json, 0) : null) ??
        '';
    if (url.isNotEmpty &&
        (_doneStatuses.contains(status) ||
            !_runningStatuses.contains(status))) {
      return _PublicJobPoll(url: url, statusText: 'completed');
    }
    if (_doneStatuses.contains(status)) {
      throw Exception('Провайдер завершил задачу, но не вернул медиа.');
    }
    final serverPct = _findPercent(json, 0);
    final double pct;
    if (serverPct != null && serverPct > 0) {
      pct = serverPct.clamp(5.0, 95.0);
    } else {
      pct = _defaultPercent(attempt);
    }
    onProgress(pct, status.isEmpty ? 'processing' : status);
    return _PublicJobPoll(statusText: status.isEmpty ? 'processing' : status);
  }

  // ---------- диагностика зависания (JSONL-лог) ----------

  Future<void> _initDebugLog() async {
    if (debugLogPath != null) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/GenTech/debug');
      await dir.create(recursive: true);
      final ts = DateTime.now().millisecondsSinceEpoch;
      debugLogPath = '${dir.path}/video_$ts.log';
    } catch (e) {
      debugPrint('AsyncJobExecutor: debug log init failed: $e');
      debugLogPath = null;
    }
  }

  Future<void> _logJson(Map<String, dynamic> entry) async {
    final path = debugLogPath;
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      await f.parent.create(recursive: true);
      await f.writeAsString('${jsonEncode(entry)}\n', mode: FileMode.append);
    } catch (e) {
      debugPrint('AsyncJobExecutor: debug log write failed: $e');
    }
  }

  Future<void> _logCreate(String url, int code, String raw) =>
      _logJson(<String, dynamic>{
        'phase': 'create',
        'url': url,
        'http': code,
        'body': raw,
      });

  Future<void> _logPollBody(int n, String url, int code, String raw) =>
      _logJson(<String, dynamic>{
        'phase': 'poll',
        'n': n,
        'url': url,
        'http': code,
        'body': raw,
      });

  Future<void> _logPollError(int n, String url, String error) =>
      _logJson(<String, dynamic>{
        'phase': 'poll',
        'n': n,
        'url': url,
        'error': error,
      });

  void _addSnippet(String s) {
    _snippets.add(s);
    if (_snippets.length > 6) {
      _snippets.removeRange(0, _snippets.length - 6);
    }
  }

  /// A5-media-warnings: предупреждения провайдера
  /// (MediaStatusPresenter.warnings, массив строк) попадают в отладочный
  /// лог и в сниппеты карточки ожидания (A5-3-T-WARNINGS), а не молча
  /// теряются: раньше пользователь не видел, что сервер проигнорировал
  /// выбранный им параметр.
  void _handleWarnings(Object? json, {required String phase}) {
    if (json is! Map) return;
    final w = json['warnings'];
    if (w is! List || w.isEmpty) return;
    final items = <String>[
      for (final e in w)
        if (e != null && e.toString().trim().isNotEmpty)
          e.toString().trim(),
    ];
    if (items.isEmpty) return;
    final text = items.join('; ');
    debugPrint('[AsyncJob] provider warnings ($phase): $text');
    _addSnippet('warnings: $text');
    unawaited(_logJson(<String, dynamic>{
      'phase': 'warnings',
      'where': phase,
      'items': items,
    }));
  }

  List<String> _debugPayload() {
    final out = <String>[];
    final path = debugLogPath;
    if (path != null && path.isNotEmpty && !_fileSnippetAdded) {
      _fileSnippetAdded = true;
      out.add('file: $path');
    }
    final events = _snippets.length > 3
        ? _snippets.sublist(_snippets.length - 3)
        : _snippets;
    return <String>[...out, ...events];
  }

  static String _excerpt(String raw) {
    final t = raw.replaceAll('\n', ' ').trim();
    return t.length > 500 ? '${t.substring(0, 500)}…' : t;
  }

  static String _debugBody(String body) {
    try {
      final s = jsonEncode(jsonDecode(body));
      return s.length > 2000 ? '${s.substring(0, 2000)}…' : s;
    } catch (_) {
      return body.length > 2000 ? '${body.substring(0, 2000)}…' : body;
    }
  }

  static Map<String, String> _authHeaders(String apiKey) {
    final cleanKey = apiKey
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    return <String, String>{
      'Authorization': 'Bearer $cleanKey',
      'Accept': 'application/json',
    };
  }

  static String _promptFrom(GenerationRequest request) {
    for (final m in request.messages.reversed) {
      if (m['role'] != 'user') continue;
      final content = m['content'];
      if (content is String) {
        final t = content.trim();
        if (t.isNotEmpty) return t;
      }
      if (content is List) {
        final buf = StringBuffer();
        for (final part in content) {
          if (part is Map && part['type'] == 'text') {
            final t = part['text'];
            if (t is String) buf.write(t);
          }
        }
        final t = buf.toString().trim();
        if (t.isNotEmpty) return t;
      }
    }
    return '';
  }

  /// Рекурсивный поиск ссылки на видео в JSON-ответе провайдера.
  static String? _findVideoUrl(Object? node, int depth) {
    if (node is String) {
      final s = node.trim();
      if (s.isEmpty) return null;
      final isUrl = s.startsWith('http://') ||
          s.startsWith('https://') ||
          s.startsWith('data:video');
      final lower = s.toLowerCase();
      final looksLikeVideo = lower.contains('.mp4') ||
          lower.contains('.webm') ||
          lower.contains('.mov') ||
          lower.contains('video') ||
          lower.contains('media');
      return isUrl && looksLikeVideo ? s : null;
    }
    if (node == null || depth > 8) return null;
    if (node is Map) {
      for (final entry in node.entries) {
        final k = entry.key.toString().toLowerCase();
        final v = entry.value;
        if (v is String) {
          final s = v.trim();
          if (s.isEmpty) continue;
          final isUrl = s.startsWith('http://') ||
              s.startsWith('https://') ||
              s.startsWith('data:video');
          if (isUrl &&
              (k.contains('video') ||
                  k == 'url' ||
                  k.endsWith('_url') ||
                  k.contains('output') ||
                  k.contains('download') ||
                  k.contains('result'))) {
            return s;
          }
          continue;
        }
        final r = _findVideoUrl(v, depth + 1);
        if (r != null) return r;
      }
      return null;
    }
    if (node is List) {
      for (final e in node) {
        final r = _findVideoUrl(e, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// Рекурсивный поиск текстового статуса задачи ('status'/'state').
  static String? _findStatus(Object? node, int depth) {
    if (node is Map && depth <= 8) {
      for (final entry in node.entries) {
        final k = entry.key.toString().toLowerCase();
        if ((k == 'status' || k == 'state') && entry.value is String) {
          return entry.value as String;
        }
      }
      for (final entry in node.entries) {
        final r = _findStatus(entry.value, depth + 1);
        if (r != null) return r;
      }
      return null;
    }
    if (node is List && depth <= 8) {
      for (final e in node) {
        final r = _findStatus(e, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// Рекурсивный поиск числового прогресса.
  static double? _findPercent(Object? node, int depth) {
    if (node is Map && depth <= 8) {
      for (final entry in node.entries) {
        final k = entry.key.toString().toLowerCase();
        if (k == 'progress' || k == 'percent' || k == 'percentage') {
          final v = entry.value;
          double? d;
          if (v is num) {
            d = v.toDouble();
          } else if (v is String) {
            final m = RegExp(r'-?\d+(?:[.,]\d+)?').firstMatch(v);
            if (m != null) {
              d = double.tryParse(m.group(0)!.replaceAll(',', '.'));
            }
          }
          if (d != null && d > 0 && d <= 1) d *= 100;
          if (d != null && d >= 0 && d <= 100) return d;
        }
      }
      for (final entry in node.entries) {
        final r = _findPercent(entry.value, depth + 1);
        if (r != null) return r;
      }
      return null;
    }
    if (node is List && depth <= 8) {
      for (final e in node) {
        final r = _findPercent(e, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// Рекурсивный поиск идентификатора задачи в ответе создания.
  static String? _findJobId(Object? node, int depth) {
    if (node is Map && depth <= 8) {
      const specific = <String>[
        'id', 'job_id', 'jobid', 'task_id', 'taskid', 'request_id',
        'requestid', 'operation_id', 'uuid',
      ];
      for (final k in specific) {
        final v = node[k];
        if (v is String && v.trim().isNotEmpty && v.trim().length <= 128) {
          return v.trim();
        }
        if (v is num) return v.toString();
      }
      for (final entry in node.entries) {
        final r = _findJobId(entry.value, depth + 1);
        if (r != null) return r;
      }
      return null;
    }
    if (node is List && depth <= 8) {
      for (final e in node) {
        final r = _findJobId(e, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  static String _details(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final err = j['error'];
        if (err is Map) {
          final m = err['message'];
          if (m is String && m.trim().isNotEmpty) return _clip(m);
        }
        final m = j['message'];
        if (m is String && m.trim().isNotEmpty) return _clip(m);
      }
    } catch (_) {}
    return _clip(body);
  }

  static String _clip(String s) {
    final t = s.trim();
    return t.length > 300 ? t.substring(0, 300) : t;
  }
}
