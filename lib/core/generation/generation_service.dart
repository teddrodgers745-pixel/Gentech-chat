// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../auth/polza_auth_service.dart';
import '../auth/routerai_auth_service.dart';
import '../models/gen_error.dart';
import '../models/model_identity.dart';
import 'active_jobs_store.dart';
import 'async_job_executor.dart';
import 'audio_executors.dart';
import 'chat_completions_executor.dart';
import 'generation_event.dart';
import 'generation_executor.dart';
import 'generation_request.dart';
import 'images_api_executor.dart';
import 'model_type_override_store.dart';

/// Фасад генерации. Ручной выбор типа имеет приоритет над каталогом.
///
/// A2-11-LOGOUT: 401 в медиа и аудио закрывает OAuth-сессию СВОЕГО
/// подключения — единый механизм в [_with401SessionClose] (поток
/// GenerationFailure с AuthError), как в чате (chat_service._round):
/// ключ запроса сравнивается с токенами обеих сессий, совпавший
/// logout() закрывает сессию, и настройки предлагают повторный вход.
class GenerationService {
  final GenerationExecutor? _customExecutor;

  /// Исполнители запросов текущей сессии. Восстановленные в фоне задачи
  /// сюда не входят: кнопка остановки не должна останавливать их все.
  final Set<GenerationExecutor> _running = <GenerationExecutor>{};
  int _cancelEpoch = 0;

  /// A2-7-double-resume: повторный вход [resumeJob] по одному jobId
  /// блокируется ещё до регистрации исполнителя в статическом реестре
  /// `_active`: между проверкой `isJobActive` и фактическим запуском
  /// поллера есть асинхронное окно (загрузка записи, markActive), в
  /// которое второй быстрый тап успевал поднять дублирующий поллер.
  static final Set<String> _resuming = <String>{};

  /// A2-11-LOGOUT: тестовый перехват закрытия сессии по 401. null —
  /// используется реальное закрытие [_closeSessionOn401] (сравнение
  /// ключа запроса с токенами Polza/RouterAI OAuth-сессий).
  @visibleForTesting
  static Future<void> Function(String apiKey)? closeSessionHookForTest;

  /// Исполнитель можно подменить, например, в тестах.
  GenerationService({GenerationExecutor? executor})
      : _customExecutor = executor;

  String? _connectionIdFor(GenerationRequest request) {
    return ModelTypeOverrideStore.resolveConnectionId(
      baseUrl: request.baseUrl,
      apiKey: request.apiKey,
    );
  }

  Future<GenerationExecutor?> _executorFor(
    GenerationRequest request,
  ) async {
    final custom = _customExecutor;
    if (custom != null) return custom;

    final modelId = request.model.trim();
    if (modelId.isEmpty) return null;

    // Маршрут из снимка повтора: воспроизводим исходный исполнитель,
    // не полагаясь на текущее состояние каталога или ручного override.
    // Так повтор видео гарантированно идёт в /v1/media, а не в текстовый
    // чат, даже если каталог/override с тех пор изменились.
    final hint = (request.routeHint ?? '').trim().toLowerCase();
    if (hint == ModelTypes.image) return ImagesApiExecutor();
    if (hint == ModelTypes.video) return AsyncJobExecutor();
    if (hint == ModelTypes.text) return ChatCompletionsExecutor();
    // R-AUDIO-1: аудио-маршруты RouterAI — озвучка и распознавание речи.
    if (hint == ModelTypes.tts) return AudioSpeechExecutor();
    if (hint == ModelTypes.stt) return AudioTranscriptionExecutor();

    final connectionId = _connectionIdFor(request);
    if (connectionId == null) return null;

    final type = await ModelTypeOverrideStore.instance.resolveType(
      modelId,
      connectionId: connectionId,
      identity: modelIdentityForRoute(
        baseUrl: request.baseUrl,
        modelId: modelId,
        connectionId: connectionId,
      ),
    );
    switch (type) {
      case ModelTypes.image:
        return ImagesApiExecutor();
      case ModelTypes.video:
        return AsyncJobExecutor();
      case ModelTypes.text:
        return ChatCompletionsExecutor();
      case ModelTypes.tts:
        return AudioSpeechExecutor();
      case ModelTypes.stt:
        return AudioTranscriptionExecutor();
      default:
        return null;
    }
  }

  /// A2-11-LOGOUT: закрывает OAuth-сессию, чей ключ ушёл в запрос,
  /// получивший 401 (как в чате, chat_service._round). Ключ запроса
  /// (без префикса Bearer) сравнивается с токенами обеих OAuth-сессий;
  /// ключ из пресета/настроек, не совпадающий ни с одной сессией,
  /// сессии не закрывает — та же семантика доказана в A2-2.
  static Future<void> _closeSessionOn401(String apiKey) async {
    final usedKey = apiKey
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    if (usedKey.isEmpty) return;
    final routerToken = routerAiAuth.accessToken.trim();
    if (usedKey == routerToken) {
      debugPrint('[auth] 401 (медиа): в запросе ушёл ключ '
          'RouterAI-сессии — logout, нужен повторный вход');
      try {
        await routerAiAuth.logout();
      } catch (_) {}
      return;
    }
    final polzaToken = polzaAuth.accessToken.trim();
    if (usedKey == polzaToken) {
      debugPrint('[auth] 401 (медиа): в запросе ушёл ключ '
          'Polza-сессии — logout, нужен повторный вход');
      try {
        await polzaAuth.logout();
      } catch (_) {}
    }
    // Иначе: ключ — ручной (пресет/настройки), OAuth-сессии не трогаем.
  }

  /// A2-11-LOGOUT: оборачивает поток событий исполнителя: после
  /// GenerationFailure с AuthError (401/403) закрывает сессию
  /// подключения, чей ключ ушёл в запрос, ДО доставки события в UI —
  /// как в чате: пользователь видит карточку AuthError (401) при уже
  /// закрытой сессии, и настройки предлагают повторный вход.
  Stream<GenerationEvent> _with401SessionClose(
    Stream<GenerationEvent> source,
    String apiKey,
  ) async* {
    await for (final ev in source) {
      if (ev is GenerationFailure && ev.error is AuthError) {
        final hook = closeSessionHookForTest;
        if (hook != null) {
          await hook(apiKey);
        } else {
          await _closeSessionOn401(apiKey);
        }
      }
      yield ev;
    }
  }

  /// Запускает генерацию по [request] и отдаёт поток событий.
  Stream<GenerationEvent> generate(GenerationRequest request) async* {
    final epoch = _cancelEpoch;
    GenerationExecutor? executor;
    try {
      executor = await _executorFor(request);
    } catch (_) {
      executor = null;
    }

    if (epoch != _cancelEpoch) return;
    if (executor == null) {
      yield const GenerationFailure(
        BadRequestError(
          details: 'Не удалось определить тип модели по каталогу. '
              'Обновите каталог и повторите запрос.',
        ),
      );
      return;
    }

    _running.add(executor);
    try {
      // A2-11-LOGOUT: 401 в медиа/аудио закрывает сессию подключения.
      yield* _with401SessionClose(executor.run(request), request.apiKey);
    } finally {
      _running.remove(executor);
    }
  }

  /// Продолжает опрос сохранённых асинхронных задач (видео и картинки)
  /// без повторного создания.
  ///
  /// I1-image-job-persistence: записи kind == 'image' возобновляются
  /// через [ImagesApiExecutor] с resumeJobId — БЕЗ нового POST /v1/media
  /// (как F1-retry-resume); записи kind == 'video' — как раньше через
  /// [AsyncJobExecutor.resume]. Уже опрашиваемые задачи (поллер жив
  /// в текущем процессе) вторым исполнителем не запускаются.
  ///
  /// L4-routerai-image-restore: записи kind == 'image_sync' (прерванные
  /// синхронные запросы RouterAI-картинки) здесь НЕ возобновляются и НЕ
  /// переотправляются — у провайдера нет задачи, которую можно ополлить.
  /// Карточку «Генерация прервана» ставит чат
  /// (restoreInterruptedSyncImages), явный «Повторить» отправляет новый
  /// запрос (retryInterruptedSyncImage) — и только по инициативе
  /// пользователя.
  ///
  /// A2-3-cancel-keep: записи cancelled==true по умолчанию пропускаются:
  /// пользователь сам нажал «стоп», автоматически возобновлять оплаченную
  /// задачу после перезапуска не нужно. Явное «Возобновить» идёт через
  /// [resumeJob]; при необходимости включить такие записи в массовое
  /// восстановление вызывающий код может передать [includeCancelled].
  ///
  /// A2-7-parallel-restore: отфильтрованные записи возобновляются
  /// параллельно — одна медленная задача больше не блокирует прогресс
  /// другой. События всех поллеров смерживаются в общий поток.
  ///
  /// A2-7-fix-stale-visibility: [ActiveJobsStore.loadAll] удаляет
  /// stale-записи (> 24 ч) из хранилища, но включает их в последний
  /// снимок. Здесь stale-записи выбрасываются: не опрашиваются
  /// и не воскрешаются — карточку закрывает restore-путь чата.
  Stream<GenerationEvent> restorePendingJobs({
    bool includeCancelled = false,
  }) async* {
    if (_customExecutor != null) return;
    final jobs = await ActiveJobsStore.instance.loadAll();
    final pending = <AsyncJobRecord>[];
    final now = DateTime.now();
    for (final record in jobs) {
      // L4-routerai-image-restore: прерванный синхронный запрос картинки
      // ('image_sync') задачи у провайдера не имеет — опрашивать нечего.
      if (record.kind == AsyncJobRecord.kindImageSync) continue;
      // A2-7-fix-stale-visibility: устаревшая запись выбрасывается,
      // а не воскрешается — опросу не подлежит.
      if (ActiveJobsStore.isStale(record, now: now)) continue;
      if (record.cancelled && !includeCancelled) continue;
      // V7-video-lifecycle: задача, УЖЕ опрашиваемая в текущем процессе
      // (поллер запущен этим же запуском приложения), не возобновляется
      // вторым исполнителем — иначе при возврате приложения из фона на
      // один jobId работали бы два параллельных поллера. Для картинок —
      // собственный реестр ImagesApiExecutor.isJobActive.
      if (AsyncJobExecutor.isJobActive(record.jobId) ||
          ImagesApiExecutor.isJobActive(record.jobId)) {
        continue;
      }
      final activeRecord = record.cancelled
          ? record.copyWith(cancelled: false)
          : record;
      if (record.cancelled) {
        await ActiveJobsStore.instance.markActive(record.jobId);
      }
      pending.add(activeRecord);
    }
    if (pending.isEmpty) return;

    // A2-7-parallel-restore: все eligible-записи стартуют одновременно,
    // их события сливаются в один поток. Завершение — когда закрылись
    // все дочерние поллеры.
    final controller = StreamController<GenerationEvent>();
    var remaining = pending.length;
    for (final record in pending) {
      _resumeRecord(record, trackInRunning: false).listen(
        controller.add,
        onError: (Object error, StackTrace stackTrace) {
          controller.addError(error, stackTrace);
        },
        onDone: () {
          remaining--;
          if (remaining == 0 && !controller.isClosed) {
            unawaited(controller.close());
          }
        },
      );
    }
    yield* controller.stream;
  }

  /// Общее тело возобновления записи (video/image) для [resumeJob] и
  /// [restorePendingJobs]. Если [trackInRunning] — исполнитель
  /// регистрируется в [_running] (явный «Повторить» останавливается
  /// кнопкой «стоп»); фоновые восстановленные задачи — нет.
  Stream<GenerationEvent> _resumeRecord(
    AsyncJobRecord record, {
    required bool trackInRunning,
  }) async* {
    if (record.kind == AsyncJobRecord.kindImage) {
      // I1-image-job-persistence: картинка возобновляется опросом той
      // же задачи — POST /v1/media не выполняется.
      final executor = ImagesApiExecutor(resumeJobId: record.jobId);
      if (trackInRunning) _running.add(executor);
      try {
        // A2-11-LOGOUT: 401 при опросе сохранённой задачи тоже
        // закрывает сессию подключения задачи.
        yield* _with401SessionClose(
          executor.run(GenerationRequest(
            baseUrl: record.baseUrl,
            apiKey: record.apiKey,
            model: record.model,
            messages: <Map<String, dynamic>>[
              <String, dynamic>{
                'role': 'user',
                'content': record.prompt,
              },
            ],
          )),
          record.apiKey,
        );
      } catch (_) {
        // Запись остаётся в хранилище для следующего восстановления.
      } finally {
        if (trackInRunning) _running.remove(executor);
      }
      return;
    }
    final executor = AsyncJobExecutor();
    if (trackInRunning) _running.add(executor);
    try {
      // A2-11-LOGOUT: 401 при опросе сохранённой задачи тоже
      // закрывает сессию подключения задачи.
      yield* _with401SessionClose(executor.resume(record), record.apiKey);
    } catch (_) {
      // Запись остаётся в хранилище для следующего восстановления.
    } finally {
      if (trackInRunning) _running.remove(executor);
    }
  }

  /// Ищет живую (сохранённую в [ActiveJobsStore]) асинхронную задачу
  /// (видео или картинку) по модели и промпту — F1-retry-resume.
  /// Повтор после сетевой ошибки ОПРОСА должен возобновить опрос той же
  /// задачи, а не создавать новую с новой резервацией; если jobId по
  /// какой-либо причине не попал в снимок (приложение завершено до первого
  /// события прогресса), живая задача находится здесь. Проваленные на
  /// сервере задачи из хранилища удаляются при фатальной ошибке — живой
  /// записи не остается, и повтор честно создаёт новую задачу.
  /// null — задачи не найдено.
  ///
  /// L4-routerai-image-restore: записи kind == 'image_sync' живыми
  /// задачами провайдера НЕ являются (это локальный идентификатор
  /// прерванного синхронного запроса) — здесь они пропускаются:
  /// «повтор» обязан создать НОВУЮ генерацию, а не попытаться ополлить
  /// несуществующий у провайдера идентификатор.
  ///
  /// A2-3-cancel-keep: остановленные записи тоже пропускаются: повтор
  /// должен создавать новую задачу по явной воле пользователя, а не
  /// молча воскрешать старую по совпадению модель+промпт.
  ///
  /// A2-7-fix-stale-visibility: устаревшие (> 24 ч) записи живыми
  /// задачами не считаются — выброшенная stale-запись не воскрешается.
  Future<String?> findLiveJobId({
    required String model,
    required String prompt,
  }) async {
    final m = model.trim();
    final p = prompt.trim();
    if (m.isEmpty || p.isEmpty) return null;
    try {
      final jobs = await ActiveJobsStore.instance.loadAll();
      for (final r in jobs) {
        if (r.kind == AsyncJobRecord.kindImageSync) continue;
        if (r.cancelled) continue;
        if (ActiveJobsStore.isStale(r)) continue;
        if (r.model.trim() == m && r.prompt.trim() == p) {
          final id = r.jobId.trim();
          if (id.isNotEmpty) return id;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Возобновляет ранее созданную задачу по её jobId. Если запись
  /// отсутствует в ActiveJobsStore, используется переданный fallback.
  ///
  /// I1-image-job-persistence: вид задачи берётся из записи — картинки
  /// возобновляются через [ImagesApiExecutor] (опрос той же задачи,
  /// без нового POST), видео — через [AsyncJobExecutor.resume].
  ///
  /// L4-routerai-image-restore: для kind == 'image_sync' (прерванный
  /// синхронный запрос картинки) опрос невозможен — задачи у провайдера
  /// нет. Явный повтор выполняет новый запрос (retryInterruptedSyncImage
  /// в чате); прямой resumeJob по такой записи даёт честную ошибку,
  /// а не опрос несуществующего taskId.
  ///
  /// A2-3-cancel-keep: для cancelled-записи метод снимает флаг отмены и
  /// продолжает опрос ТОЙ ЖЕ живой задачи у провайдера; нового POST
  /// /media или /videos не выполняется.
  ///
  /// A2-7-double-resume: если задача уже опрашивается живым исполнителем
  /// ([AsyncJobExecutor.isJobActive] / [ImagesApiExecutor.isJobActive])
  /// либо уже возобновляется этим сервисом, второй вызов игнорируется —
  /// дублирующий поллер не поднимается.
  Stream<GenerationEvent> resumeJob(
    String jobId, {
    String baseUrl = '',
    String apiKey = '',
    String model = '',
    String prompt = '',
  }) async* {
    final id = jobId.trim();
    if (id.isEmpty) {
      yield const GenerationFailure(
        UnknownGenError(details: 'Не указан идентификатор задачи.'),
      );
      return;
    }
    if (_resuming.contains(id)) return;
    _resuming.add(id);
    try {
      yield* _resumeJobInner(id, baseUrl, apiKey, model, prompt);
    } finally {
      _resuming.remove(id);
    }
  }

  Stream<GenerationEvent> _resumeJobInner(
    String id,
    String baseUrl,
    String apiKey,
    String model,
    String prompt,
  ) async* {
    // A2-7-double-resume: задача, уже опрашиваемая поллером текущего
    // процесса, не запускается вторым исполнителем.
    if (AsyncJobExecutor.isJobActive(id) ||
        ImagesApiExecutor.isJobActive(id)) {
      return;
    }
    AsyncJobRecord? record;
    try {
      final jobs = await ActiveJobsStore.instance.loadAll();
      for (final r in jobs) {
        if (r.jobId == id) {
          record = r;
          break;
        }
      }
    } catch (_) {}
    // A2-7-fix-stale-visibility: устаревшая запись не воскрешается даже
    // явным resume — задача выброшена, опросу не подлежит.
    if (record != null && ActiveJobsStore.isStale(record)) {
      yield GenerationFailure(
        const UnknownGenError(
          details: 'Задача устарела (старше 24 часов) и не возобновляется.',
        ),
        jobId: id,
      );
      return;
    }
    final rec = record ??
        AsyncJobRecord(
          jobId: id,
          baseUrl: baseUrl,
          apiKey: apiKey,
          model: model,
          prompt: prompt,
        );
    if (rec.kind == AsyncJobRecord.kindImageSync) {
      yield GenerationFailure(
        const UnknownGenError(
          details: 'Синхронный запрос генерации не возобновляется: '
              'задачи у провайдера нет. Отправьте запрос заново.',
        ),
        jobId: id,
      );
      return;
    }
    if (rec.baseUrl.trim().isEmpty || rec.apiKey.trim().isEmpty) {
      yield GenerationFailure(
        const UnknownGenError(
          details: 'Не удалось восстановить исходное подключение задачи. '
              'Восстановите его для продолжения опроса. Новая генерация '
              'может привести к повторному списанию.',
        ),
        jobId: id,
      );
      return;
    }
    final activeRec = rec.cancelled ? rec.copyWith(cancelled: false) : rec;
    if (rec.cancelled) {
      await ActiveJobsStore.instance.markActive(id);
    }
    yield* _resumeRecord(activeRec, trackInRunning: true);
  }

  /// Прерывает исполнителей текущей сессии, включая запросы до получения
  /// jobId. Фоновые восстановленные задачи в эту область не входят.
  ///
  /// Это локальная остановка, а не подтверждённая серверная отмена.
  /// A2-3-cancel-keep: исполнители при этом помечают запись задачи
  /// отменённой, но НЕ удаляют её — оплаченная серверная задача остаётся
  /// доступной для «Возобновить».
  void cancel() {
    _cancelEpoch++;
    for (final executor in List<GenerationExecutor>.of(_running)) {
      executor.cancel();
    }
  }
}
