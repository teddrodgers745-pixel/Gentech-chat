// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:gentech_downloads/gentech_downloads.dart'
    show GenerationForegroundService;
import 'package:path_provider/path_provider.dart';

import '../app_state.dart';
import '../core/catalog/catalog_entry.dart';
import '../core/finance/finance_ledger.dart';
import '../core/finance/money.dart';
import '../core/finance/usage_cost.dart';
import '../core/security/endpoint_policy.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/auth/polza_auth_service.dart';
import '../core/models/active_model_capabilities.dart';
import '../core/models/model_identity.dart';
import '../core/storage.dart';
import '../models.dart';
import '../models/attachment_draft.dart';
import '../models/model_config.dart';
import '../models/tool.dart';
import '../core/generation/active_jobs_store.dart';
import '../core/generation/active_model_controller.dart';
import '../core/generation/async_job_executor.dart';
import '../core/generation/audio_cost_update.dart';
import '../core/generation/audio_selection_store.dart';
import '../core/generation/audio_send_route.dart';
import '../core/generation/audio_voice_capabilities.dart';
import '../core/generation/search_capability_resolver.dart';
import '../core/generation/generation_event.dart';
import '../core/models/gen_error.dart';
import '../core/models/gen_error_mapper.dart';
import '../core/generation/generation_request.dart';
import '../core/generation/generation_service.dart';
import '../core/generation/images_api_executor.dart';
import '../core/models/cost_estimate.dart';
import '../core/models/message_part.dart';
import '../core/models/tool_media.dart';
import '../core/providers/heuristic_rules.dart';
import '../core/generation/artifact_repository.dart';
import '../core/generation/curated_parameter_catalog.dart';
import '../core/generation/model_type_override_store.dart';
import '../core/models/artifact.dart';
import '../core/utils/file_block_extractor.dart';
import '../core/generation/parameter_translator.dart';
import '../core/generation/parameter_validation_exception.dart';
import '../core/generation/user_param_override_store.dart';
import '../core/models/generation_schema.dart';
import '../core/models/param_spec.dart';
import '../core/search/search_controller.dart';
import '../core/search/search_strategy.dart';
import '../features/composer/modes/image_gen_mode.dart';
import '../core/utils/reasoning_mapper.dart';
import '../core/models/reasoning_capability.dart';
// F4-markdown-root: StreamPacer больше не используется в этом файле —
// пейсинг целиком живёт внутри ChatService._pacedStream, а слушатель
// onPaced (перезапись reply.content из pacer.displayed) удалён как корень
// гонки. Импорт сохранён по правилам проекта (не удалять существующие
// импорты).
// ignore: unused_import
import '../core/utils/stream_pacer.dart';
import '../services/chat_service.dart';
import '../services/local_page_fetcher.dart';
import '../services/research_sources.dart';
import '../services/speech_service.dart';
import '../services/tts_service.dart';
import '../theme.dart';
import '../features/canvas/canvas_document.dart';
import '../features/canvas/canvas_edit.dart';
import '../features/canvas/canvas_screen.dart';
import '../features/canvas/canvas_store.dart';
import '../features/canvas/document_types.dart';
import '../features/canvas/file_intent.dart';
import '../features/canvas/generated_file_service.dart';
import '../features/composer/adaptive_chat_input_bar.dart';
import '../features/chat/continuation_context.dart';
import '../features/composer/chat_tools.dart';
import '../widgets/attachment_strip.dart';
import '../widgets/message_view.dart';
import '../widgets/theme_toggle_action.dart';
import 'history_drawer.dart';
import 'live_screen.dart';
import 'model_catalog_screen.dart';
import 'quick_access_sheet.dart';
import 'settings_screen.dart';

/// Подключение, восстановленное из снимка для повтора: адрес, ключ и
/// модель именно того запроса, а не текущего выбора пользователя.
class _RetryConn {
  final String baseUrl;
  final String apiKey;
  final String model;

  const _RetryConn({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
  });
}

// ---------- V7-2: жизненный цикл видео-задач (чат) ----------

/// Фасад генерации: видео-модели идут через него (асинхронные задачи).
///
/// V7-2: сервис поднят с поля состояния `_ChatScreenState` на верхний
/// уровень библиотеки — авто-возобновление живых задач при возврате
/// приложения из фона, восстановление после перезапуска и генерация
/// в самом чате обязаны использовать один и тот же сервис (и один
/// счётчик отмен), иначе подписка восстановления не видела бы задач,
/// опрашиваемых чатом.
final GenerationService _genService = GenerationService();

/// Подписка на восстановленные/возобновлённые задачи (после
/// перезапуска приложения либо после возврата из фона).
StreamSubscription<GenerationEvent>? _restoreSub;

/// Запускает (перезапускает) подписку на восстановление живых задач.
/// Публичная точка входа: используется состоянием чата (холодный
/// старт) и авто-возобновлением при возврате из фона (V7-2), а также
/// живыми тестами V7-T-*.
void startRestoreSubscription() {
  _restoreSub?.cancel();
  _restoreSub = _genService.restorePendingJobs().listen(_onRestoredEvent);
}

/// Отменяет подписку на восстановление (при закрытии экрана чата).
void cancelRestoreSubscription() {
  _restoreSub?.cancel();
  _restoreSub = null;
}

void _onRestoredEvent(GenerationEvent ev) {
  unawaited(handleRestoredJobEvent(ev));
}

/// V8-video-show-immediately: сообщения чата, чьи ожидающие части были
/// заменены на VideoPart ПО ССЫЛКЕ при GenCompleted. Когда фоновое
/// скачивание донесёт MediaLocalReady, по jobId найдётся это сообщение
/// и та же часть будет заменена на VideoPart из локального файла
/// (без дублей и без нового сообщения).
final Map<String, ChatMessage> _videoMessagesByJob =
    <String, ChatMessage>{};

// ---------- I2-image-restore-chat: вид задачи, прогресс и «Повторить» ----------

/// I2-image-restore-chat: дроссель сохранения прогресса карточки
/// ожидания для восстановленных/возобновлённых задач. Прогресс
/// персистится не чаще раза в [_restoreProgressSaveInterval] ЛИБО при
/// скачке на 10+ пунктов с последнего сохранения — после перезапуска
/// карточка показывает свежий процент, а не застывший.
DateTime _restoreProgressSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
double _restoreProgressSavedValue = -1;
const Duration _restoreProgressSaveInterval = Duration(seconds: 3);

void _persistRestoreProgress(Chat chat, double progress) {
  final now = DateTime.now();
  final due =
      now.difference(_restoreProgressSavedAt) >= _restoreProgressSaveInterval;
  final jumped = _restoreProgressSavedValue >= 0 &&
      progress - _restoreProgressSavedValue >= 10;
  if (!due && !jumped) return;
  _restoreProgressSavedAt = now;
  _restoreProgressSavedValue = progress;
  store.touch(chat);
  unawaited(store.save());
}

/// Вид задачи по записи ActiveJobsStore ('image' | 'video'); ''
/// — записи нет (завершена либо удалена) — смотрят другие источники.
Future<String> _mediaKindFromJobsStore(String jobId) async {
  final id = jobId.trim();
  if (id.isEmpty) return '';
  try {
    final jobs = await ActiveJobsStore.instance.loadAll();
    for (final r in jobs) {
      if (r.jobId.trim() == id) return r.kind;
    }
  } catch (_) {
    // Хранилище задач недоступно — остаётся имя карточки.
  }
  return '';
}

/// Вид задачи по имени карточки ожидания (существующий паттерн):
/// «Создание изображения»/«Генерация изображения»/«картин*» — картинка,
/// остальное — видео.
String _mediaKindFromPendingName(String name) {
  final n = name.trim().toLowerCase();
  if (n.contains('изображен') ||
      n.contains('картин') ||
      n.contains('image')) {
    return AsyncJobRecord.kindImage;
  }
  return AsyncJobRecord.kindVideo;
}

/// Вид завершённой задачи для замены карточки ожидания: из события
/// (executor донесёт kind с I1-image-job-persistence), затем из записи
/// ActiveJobsStore по jobId, затем по имени карточки; по умолчанию —
/// видео (прежнее поведение).
String _completedKindFor(
  String eventKind,
  String storeKind,
  String pendingName,
) {
  final k = eventKind.trim().toLowerCase();
  if (k == AsyncJobRecord.kindImage || k == AsyncJobRecord.kindVideo) return k;
  final s = storeKind.trim().toLowerCase();
  if (s == AsyncJobRecord.kindImage || s == AsyncJobRecord.kindVideo) return s;
  return _mediaKindFromPendingName(pendingName);
}

/// Вид зависшей задачи для ремонта карточки: по записи ActiveJobsStore,
/// затем по имени сохранённой PendingPart, иначе — видео
/// (старое поведение).
Future<String> _mediaKindForRepair(String jobId) async {
  // SQLite-история: сообщения чатов ленивые — догрузить только
  // чаты с этой задачей, а не всю историю.
  await store.ensureChatsWithMarkers(<String>[jobId]);
  final fromStore =
      (await _mediaKindFromJobsStore(jobId)).trim().toLowerCase();
  if (fromStore == AsyncJobRecord.kindImage) return AsyncJobRecord.kindImage;
  if (fromStore == AsyncJobRecord.kindVideo) return AsyncJobRecord.kindVideo;
  for (final chat in store.chats) {
    for (final m in chat.messages) {
      for (final p in m.parts) {
        if (p is PendingPart && p.jobId.trim() == jobId.trim()) {
          return _mediaKindFromPendingName(p.name);
        }
      }
    }
  }
  return AsyncJobRecord.kindVideo;
}

/// I2-image-restore-chat: возобновляет опрос зависшей задачи [jobId]
/// (видео ИЛИ картинки) — GET /v1/media/{id} по сохранённой записи
/// ActiveJobsStore, БЕЗ нового POST /v1/media и без новой оплаты.
/// Используется кнопкой «Повторить» на карточке ожидания и живыми
/// тестами I2-T-*. События применяются через handleRestoredJobEvent.
///
/// L4-routerai-image-restore: для прерванного синхронного запроса
/// картинки RouterAI (kind 'image_sync') ополлить нечего — записи у
/// провайдера нет. Такая запись переадресуется явному «Повторить»
/// ([retryInterruptedSyncImage]): РОВНО ОДИН новый POST /images по
/// сохранённым данным, только по инициативе пользователя.
Future<void> resumePendingJobById(String jobId) async {
  final id = jobId.trim();
  if (id.isEmpty) return;
  // Задача уже опрашивается/исполняется в текущем процессе — второй
  // исполнитель не запускаем (тот же принцип, что и у
  // restorePendingJobs; для L4 это и защита от второго POST при
  // повторном тапе «Повторить» во время уже идущего повтора).
  if (AsyncJobExecutor.isJobActive(id) || ImagesApiExecutor.isJobActive(id)) {
    return;
  }
  // L4-routerai-image-restore: прерванный синхронный запрос картинки
  // (kind 'image_sync') — переадресация явному «Повторить».
  if (await _isImageSyncJob(id)) {
    await retryInterruptedSyncImage(id);
    return;
  }
  await for (final ev in _genService.resumeJob(id)) {
    await handleRestoredJobEvent(ev);
  }
}

/// L4-routerai-image-restore: есть ли в [ActiveJobsStore] запись
/// kind 'image_sync' с идентификатором [jobId]. false — записи нет
/// (выполнена/стёрта) либо она другого вида.
Future<bool> _isImageSyncJob(String jobId) async {
  final id = jobId.trim();
  if (id.isEmpty) return false;
  try {
    for (final r in await ActiveJobsStore.instance.loadAll()) {
      if (r.jobId.trim() == id) {
        return r.kind == AsyncJobRecord.kindImageSync;
      }
    }
  } catch (_) {
    // Хранилище недоступно — считаем, что записи нет.
  }
  return false;
}

// ---------- L4-routerai-image-restore: прерванный синхронный запрос ----------

/// Имя карточки ожидания прерванного синхронного запроса генерации
/// изображения (L4-routerai-image-restore): честное терминальное
/// состояние вместо вечного «Создание изображения…». На карточке
/// доступна явная кнопка «Повторить» (onResumePendingJob ->
/// resumePendingJobById -> retryInterruptedSyncImage).
const String kInterruptedImagePendingName = 'Генерация прервана';

/// Холодный старт: ремонт прерванных синхронных запросов картинок
/// RouterAI (kind 'image_sync' в [ActiveJobsStore]).
///
/// Вызывается при старте чата ДО запуска восстановления асинхронных
/// задач ([GenerationService.restorePendingJobs] записи 'image_sync'
/// пропускают — ополлить нечего):
///  * карточка ожидания прерванного запроса переименовывается в
///    «Генерация прервана» ([kInterruptedImagePendingName]) — промпт
///    виден в сообщении запроса, генерация не исчезает молча, явный
///    «Повторить» доступен;
///  * карточка сетевой ошибки, оставленная ОТВЕТОМ на таймаут/обрыв
///    синхронного запроса, превращается обратно в PendingPart
///    «Генерация прервана» (A2-5-timeout-keep): in-flight запись
///    [AsyncJobRecord.kindImageSync] дожила до честного исхода, значит
///    серверное состояние неизвестно и повтор должен быть явным и
///    ровно один;
///  * устаревшие записи (старше 24 часов) выбрасываются из хранилища —
///    воскрешать нечего, карточка остаётся честно прерванной;
///  * НИ ОДНОГО запроса провайдеру холодный старт не отправляет:
///    новый POST /images возможен только по явному «Повторить»
///    ([retryInterruptedSyncImage]).
Future<void> restoreInterruptedSyncImages() async {
  // SQLite-история: догрузить чаты с прерванными карточками.
  await store.ensureChatsWithMarkers(
      const <String>['"type":"pending"', 'image_sync']);
  List<AsyncJobRecord> records;
  try {
    records = await ActiveJobsStore.instance.loadAll();
  } catch (_) {
    return;
  }
  for (final rec in records) {
    if (rec.kind != AsyncJobRecord.kindImageSync) continue;
    final id = rec.jobId.trim();
    if (id.isEmpty) continue;
    final stale = DateTime.now().difference(rec.createdAt) >
        const Duration(hours: 24);
    // Устаревшая запись (> 24 ч) выбрасывается: задача у провайдера
    // не существует, после такого простоя повтор бессмыслен.
    if (stale) {
      await ActiveJobsStore.instance.remove(id);
    }
    // Карточка ожидания получает честное имя «Генерация прервана».
    // Идентификатор (jobId) сохраняется: по нему явный «Повторить»
    // найдёт запись и отправит новый запрос.
    var touchedAny = false;
    for (final chat in store.chats) {
      var chatChanged = false;
      for (int i = 0; i < chat.messages.length; i++) {
        final m = chat.messages[i];
        for (int j = 0; j < m.parts.length; j++) {
          final p = m.parts[j];
          if (p is PendingPart &&
              p.jobId.trim() == id &&
              p.name != kInterruptedImagePendingName) {
            m.parts[j] = PendingPart(
              name: kInterruptedImagePendingName,
              jobId: p.jobId,
              indeterminate: true,
            );
            chatChanged = true;
          }
        }
        if (m.role != 'user') continue;
        final snap = m.generationSnapshot;
        if (snap == null) continue;
        final snapJob = snap.jobId.trim();
        final matchesJob = snapJob == id;
        // A2-5-timeout-keep: при живом таймауте снимок очищается
        // (см. _generateImage), однако запись image_sync осталась.
        // Ищем запрос пользователя по модели и промпту записи — тот же
        // фоллбэк, что и _restorePendingForJob. Для устаревшей записи
        // ремонт ошибки не делаем: восстанавливать нечего.
        final matchesMeta = !stale &&
            snapJob.isEmpty &&
            rec.model.trim().isNotEmpty &&
            snap.modelId.trim() == rec.model.trim() &&
            snap.prompt.trim() == rec.prompt.trim();
        if (!matchesJob && !matchesMeta) continue;
        if (i + 1 >= chat.messages.length) continue;
        final reply = chat.messages[i + 1];
        if (reply.role != 'assistant') continue;
        final hasPendingForId = reply.parts.any(
          (p) => p is PendingPart && p.jobId.trim() == id,
        );
        if (hasPendingForId) continue;
        // Свежая запись + карточка сетевой ошибки (таймаут) — честно
        // показываем «Генерация прервана» с «Повторить», не оставляя
        // пользователя наедине с непонятной ошибкой после перезапуска.
        if (!stale && reply.errorCode.trim().isNotEmpty) {
          reply.parts.add(PendingPart(
            name: kInterruptedImagePendingName,
            jobId: id,
            indeterminate: true,
          ));
          reply
            ..errorCode = ''
            ..errorText = '';
          chatChanged = true;
        }
      }
      if (chatChanged) {
        store.touch(chat);
        touchedAny = true;
      }
    }
    if (touchedAny) await store.save();
  }
}

/// Явный «Повторить» на карточке «Генерация прервана»
/// (L4-routerai-image-restore): отправляет РОВНО ОДИН новый синхронный
/// POST /images по сохранённым данным записи (адрес, ключ, модель,
/// промпт, параметры) и удаляет запись ДО отправки — повторный тап не
/// создаёт второй POST. Исполнитель создаёт свежую in-flight запись под
/// тем же идентификатором; при таймауте/сетевом исходе она остаётся в
/// хранилище до честного исхода (A2-5-timeout-keep), поэтому после
/// перезапуска карточка снова ремонтируется в «Генерация прервана».
///
/// A2-8-T-REFS: запись повтора хранит референсы ЛОКАЛЬНЫМИ ПУТЯМИ
/// ('images_paths'), а не base64. Исполнитель перекодирует пути в
/// data-URI перед отправкой (GIF — первым кадром), поэтому повтор
/// учитывает референсы и не превращается молча в text-to-image. Если
/// файлы недоступны, предупреждение «повтор без референсов» показывается
/// ДО отправки — в [_resumePendingJobById] (точка входа кнопки
/// «Повторить»).
///
/// При успехе карточка ожидания заменяется ImagePart (фактическая
/// стоимость — из usage ответа), jobId снимка запроса очищается:
/// последующий «Повторить запрос» создаст новую генерацию, а не
/// попытается адресовать несуществующий идентификатор. При ошибке
/// карточка честно превращается в карточку ошибки.
///
/// Исполнитель переиспользует ТОТ ЖЕ локальный идентификатор in-flight
/// записи (ImagesApiExecutor.syncJobId == jobId карточки): если
/// приложение убить во время повторного запроса, холодный старт снова
/// найдёт запись по тому же идентификатору и карточка останется
/// ремонтопригодной.
///
/// Вызов по уже выполненному/стёртому идентификатору — бездействие:
/// ни одного нового запроса.
Future<void> retryInterruptedSyncImage(String jobId) async {
  final id = jobId.trim();
  if (id.isEmpty) return;
  AsyncJobRecord? found;
  try {
    for (final r in await ActiveJobsStore.instance.loadAll()) {
      if (r.jobId.trim() == id) {
        found = r;
        break;
      }
    }
  } catch (_) {}
  final record = found;
  if (record == null ||
      record.kind != AsyncJobRecord.kindImageSync ||
      record.baseUrl.trim().isEmpty ||
      record.apiKey.trim().isEmpty ||
      record.model.trim().isEmpty) {
    return;
  }
  // Запись стирается ДО отправки нового запроса (спека L4: «запись
  // стирается при повторе»). Исполнитель ниже создаст свежую in-flight
  // запись под тем же идентификатором — она описывает уже НОВЫЙ запрос.
  await ActiveJobsStore.instance.remove(id);
  final executor = ImagesApiExecutor(syncJobId: id);
  final request = GenerationRequest(
    baseUrl: record.baseUrl,
    apiKey: record.apiKey,
    model: record.model,
    messages: <Map<String, dynamic>>[
      <String, dynamic>{'role': 'user', 'content': record.prompt},
    ],
    stream: false,
    parameters: Map<String, dynamic>.of(record.parameters),
    routeHint: ModelTypes.image,
  );
  await for (final ev in executor.run(request)) {
    if (ev is GenCompleted) {
      // Завершение адресуется СТАРЫМ идентификатором (он же — идентификатор
      // карточки и снимка): карточка заменяется ImagePart, jobId снимка
      // очищается. Фактическая стоимость — из usage ответа.
      await handleRestoredJobEvent(GenCompleted(
        jobId: id,
        localPath: ev.localPath,
        remoteUrl: ev.remoteUrl,
        cost: ev.cost,
        kind: AsyncJobRecord.kindImage,
      ));
    } else if (ev is GenerationFailure) {
      // Ошибка повтора доходит до карточки: jobId события пуст у
      // ошибок ДО привязки к идентификатору — адресуем старым.
      await handleRestoredJobEvent(
        ev.jobId.trim().isEmpty
            ? GenerationFailure(ev.error, jobId: id)
            : ev,
      );
    } else if (ev is GenProgress) {
      // Прогресс нового запроса адресуется той же карточке
      // (идентификатор сохранён) — применение безопасно.
      await handleRestoredJobEvent(ev);
    }
    // GenerationDelta повтора (markdown-ссылка) не добавляется в чат:
    // результат уже доставлен ImagePart-ом, дубля не должно быть.
  }
}

/// V7-2: авто-возобновление живых видео-задач при возврате приложения
/// на передний план. Вызывается из
/// `_ChatScreenState.didChangeAppLifecycleState(AppLifecycleState.resumed)`
/// и живым тестом V7-T-RESUME-AUTO.
///
/// I2-image-restore-chat: итерация идёт по ВСЕМ записям [ActiveJobsStore]
/// (видео и картинки, у картинок — собственный реестр исполнителя);
/// ремонт карточки выполняется с учётом вида задачи.
///
/// L4-routerai-image-restore: записи kind 'image_sync' (прерванные
/// синхронные запросы картинок) здесь пропускаются — поллить нечего,
/// карточка уже носит честное имя «Генерация прервана» с явным
/// «Повторить», а вид задачи «видео» таким записям не назначается.
///
/// Для каждой записи [ActiveJobsStore], которая сейчас НЕ опрашивается
/// живым исполнителем ([AsyncJobExecutor.isJobActive]):
///  - карточка ошибки `status_unknown` (JobStatusUnknown) в чате
///    автоматически сменяется на PendingPart («Генерация видео» либо
///    «Создание изображения»), errorCode/errorText очищаются и
///    сохраняются в хранилище;
///  - потерянная карточка ожидания (без PendingPart) восстанавливается.
/// Затем подписка восстановления перезапускается — задача продолжает
/// опрос БЕЗ ручного «Повторить» и БЕЗ нового POST /v1/media.
Future<void> resumePendingVideoJobsOnForeground() async {
  List<AsyncJobRecord> jobs;
  try {
    jobs = await ActiveJobsStore.instance.loadAll();
  } catch (_) {
    // Хранилище задач недоступно — ремонтировать нечем; перезапуск
    // подписки всё равно безопасен.
    startRestoreSubscription();
    return;
  }
  for (final record in jobs) {
    final id = record.jobId.trim();
    if (id.isEmpty) continue;
    // L4-routerai-image-restore: прерванный синхронный запрос картинки
    // не ремонтируется как видео — он адресуется явным «Повторить».
    if (record.kind == AsyncJobRecord.kindImageSync) continue;
    // Задача уже опрашивается в текущем процессе — второй поллер не
    // запускаем (V7-1: V7-T-NO-DOUBLE-POLLER).
    if (AsyncJobExecutor.isJobActive(id)) continue;
    await repairStalledVideoJob(id);
  }
  startRestoreSubscription();
}

/// Ремонтирует карточку зависшей задачи [jobId] (видео ИЛИ картинки —
/// I2-image-restore-chat) в чате: карточка ошибки `status_unknown`
/// либо отсутствующая карточка ожидания заменяется PendingPart с jobId
/// (имя — по виду задачи: «Генерация видео» либо «Создание
/// изображения»), код/текст ошибки очищаются, изменения
/// сохраняются в хранилище. false — чат не изменился (задача уже
/// завершена, фатальная ошибка либо карточка уже ожидает).
Future<bool> repairStalledVideoJob(String jobId) async {
  final id = jobId.trim();
  if (id.isEmpty) return false;
  await store.ensureChatsWithMarkers(<String>[id]);
  // I2-image-restore-chat: зависшая картинка чинится так же, как
  // видео — имя карточки соответствует виду задачи.
  final kind = await _mediaKindForRepair(id);
  final pendingName = kind == AsyncJobRecord.kindImage
      ? 'Создание изображения'
      : 'Генерация видео';
  for (final chat in store.chats) {
    for (int i = 0; i < chat.messages.length; i++) {
      final m = chat.messages[i];
      if (m.role != 'user') continue;
      final snap = m.generationSnapshot;
      if (snap == null || snap.jobId.trim() != id) continue;

      final ChatMessage? reply;
      if (i + 1 < chat.messages.length &&
          chat.messages[i + 1].role == 'assistant') {
        reply = chat.messages[i + 1];
      } else {
        reply = null;
      }
      if (reply == null) {
        // Карточки-ответа нет вовсе — восстановит её _restorePendingForJob.
        await _restorePendingForJob(id, (_, __, ___) {});
        return true;
      }

      final hasPending = reply.parts.any((p) => p is PendingPart);
      if (hasPending) {
        // Карточка уже ожидает: возможно, рядом осталась карточка ошибки.
        if (reply.errorCode.trim().isNotEmpty) {
          reply
            ..errorCode = ''
            ..errorText = '';
          store.touch(chat);
          await store.save();
          return true;
        }
        return false;
      }
      // Завершённый результат не трогаем: видео/картинка/аудио/текст
      // уже в чате.
      final finished = reply.parts.any(
            (p) => p is VideoPart || p is ImagePart || p is AudioPart,
          ) ||
          reply.content.trim().isNotEmpty;
      if (finished) return false;
      final code = reply.errorCode.trim();
      // Фатальную карточку ошибки не затираем — она честная.
      if (code.isNotEmpty && code != 'status_unknown') return false;
      reply.parts.add(PendingPart(
        name: pendingName,
        jobId: id,
        indeterminate: true,
      ));
      reply
        ..errorCode = ''
        ..errorText = '';
      store.touch(chat);
      await store.save();
      return true;
    }
  }
  return false;
}

/// События восстановленных/возобновлённых задач применяются к
/// сообщениям чата. Публичная точка входа: её использует и подписка
/// восстановления (startRestoreSubscription), и живые тесты V7-T-*.
///
/// Прогресс доставляется с indeterminate и диагностикой (R6, п.8):
/// придуманный процент не выдаётся за процент провайдера.
///
/// V7-2, ключевые различия с прежней версией:
///  - GenCompleted / GenerationFailure вызывают store.touch для
///    затронутого чата — ListenableBuilder перестраивает чат СРАЗУ
///    при смене PendingPart → VideoPart, а не только после закрытия
///    потока (старый симптом «результат появляется после Настроек»);
///  - GenerationFailure с JobStatusUnknown НЕ превращается в карточку
///    ошибки: задача жива, PendingPart удерживается/восстанавливается,
///    jobId сохраняется в снимке (повтор продолжит опрос той же
///    задачи без нового списания);
///  - фатальная ошибка (и отмена) удаляет jobId из снимка: «Повторить»
///    создаст новую задачу, а не будет опрашивать мёртвую.
///
/// I2-image-restore-chat:
///  - GenCompleted различает вид задачи: картинка становится ImagePart
///    (рендерится изображением и попадает в галерею — как ImagePart
///    живого пути _generateImage), видео — VideoPart как раньше.
///    VideoPart на картинку больше не ставится никогда;
///  - GenProgress персистит прогресс карточки с дросселем — после
///    перезапуска карточка показывает свежий процент, а не застывший.
///
/// V8-video-show-immediately:
///  - GenCompleted видео несёт только remoteUrl (видео показывается
///    сразу по ссылке, файл качается фоном);
///  - MediaLocalReady подменяет VideoPart.fromUrl на VideoPart.fromPath
///    в ТОЙ ЖЕ части ТОГО ЖЕ сообщения — без дублей и без нового
///    сообщения.
///
/// L10-audio-result-cost: GenCompleted с kind 'audio' создаёт AudioPart
/// (аудиокарточка, не видеоплеер); GenCostUpdated идемпотентно
/// применяет позднюю стоимость (итог чата растёт ровно один раз).
Future<void> handleRestoredJobEvent(GenerationEvent ev) async {
  if (ev is GenCompleted) {
    _clearJobIdInSnapshot(ev.jobId);
    final rawKind = ev.kind.trim().toLowerCase();
    if (rawKind == 'audio') {
      var audioMessageId = '';
      final touched = await _applyToJobParts(ev.jobId, (m, idx, part) {
        audioMessageId = m.id;
        final path = ev.localPath.trim();
        final genId = ev.jobId.trim();
        m.parts[idx] = path.isNotEmpty
            ? AudioPart.fromPath(
                path,
                cost: ev.cost,
                generationId: genId,
              )
            : AudioPart.fromUrl(
                ev.remoteUrl,
                cost: ev.cost,
                generationId: genId,
              );
      });
      // Журнал: та же запись по generation id, что и живой путь
      // озвучки; цена ещё не пришла — «уточняется», поздняя цена
      // обновит эту строку, второй charge не создастся.
      _financeRecord(UsageCost.entryFromMessageCost(
        id: 'gen:${ev.jobId.trim()}',
        kind: FinanceKind.tts,
        cost: ev.cost,
        chatId: touched?.id ?? '',
        messageId: audioMessageId,
        generationId: ev.jobId.trim(),
        pendingWhenUnknown: true,
      ));
      if (touched != null) {
        store.touch(touched);
        await store.save();
      }
      return;
    }
    final cost = ev.cost;
    final storeKind = await _mediaKindFromJobsStore(ev.jobId);
    var mediaMessageId = '';
    var mediaKind = '';
    final touched = await _applyToJobParts(ev.jobId, (m, idx, part) {
      mediaMessageId = m.id;
      final kind = _completedKindFor(ev.kind, storeKind, part.name);
      mediaKind = kind;
      final path = ev.localPath.trim();
      // J1-media-cost: фактическая стоимость генерации сохраняется
      // в медиа-части и показывается под изображением/видео.
      if (kind == AsyncJobRecord.kindImage) {
        m.parts[idx] = path.isNotEmpty
            ? ImagePart.fromPath(path, cost: cost)
            : ImagePart.fromUrl(ev.remoteUrl, cost: cost);
      } else {
        m.parts[idx] = path.isNotEmpty
            ? VideoPart.fromPath(path, cost: cost)
            : VideoPart.fromUrl(ev.remoteUrl, cost: cost);
        // V8-video-show-immediately: ссылка показана сразу, локальный
        // путь придёт позже MediaLocalReady — запоминаем сообщение,
        // чтобы подменить ту же часть без дублей.
        if (path.isEmpty && ev.remoteUrl.trim().isNotEmpty) {
          _videoMessagesByJob[ev.jobId.trim()] = m;
        }
      }
    });
    // Журнал: опрос/восстановление существующей задачи — не новый
    // charge. Запись по jobId та же, что создал живой путь; повтор
    // события сумму не задваивает.
    if (ev.jobId.trim().isNotEmpty) {
      _financeRecord(UsageCost.entryFromMessageCost(
        id: 'job:${ev.jobId.trim()}',
        kind: mediaKind == AsyncJobRecord.kindImage
            ? FinanceKind.image
            : FinanceKind.video,
        cost: cost,
        chatId: touched?.id ?? '',
        messageId: mediaMessageId,
        generationId: ev.jobId.trim(),
        pendingWhenUnknown: true,
      ));
    }
    if (touched != null) {
      store.touch(touched);
      await store.save();
    }
  } else if (ev is GenCostUpdated) {
    // L10-audio-result-cost: поздняя стоимость уже доставленного аудио.
    // Применяется идемпотентно; итог чата растёт только при первом
    // переходе стоимости из null в известную.
    final id = ev.jobId.trim();
    for (final chat in store.chats) {
      for (final m in chat.messages) {
        if (_applyAudioCostOnMessage(
          chat,
          m,
          ev.cost,
          generationId: id,
        )) {
          store.touch(chat);
          await store.save();
          return;
        }
      }
    }
  } else if (ev is MediaLocalReady) {
    // V8-video-show-immediately: фоновое скачивание готово — VideoPart
    // по ссылке заменяется на VideoPart из локального файла в той же
    // части того же сообщения; галерея видит локальный путь.
    final touched = await _applyLocalVideoReady(ev);
    if (touched != null) {
      store.touch(touched);
      await store.save();
    }
  } else if (ev is GenProgress) {
    final touched = await _applyToJobParts(ev.jobId, (m, idx, part) {
      m.parts[idx] = PendingPart(
        name: part.name,
        localPath: part.localPath,
        jobId: part.jobId,
        progress: ev.percent,
        indeterminate: ev.indeterminate,
        debugSnippets: ev.debugSnippets ?? part.debugSnippets,
        debugLogPath: ev.debugLogPath ?? part.debugLogPath,
      );
    });
    if (touched != null) {
      // Прогресс (и indeterminate, и диагностика R6, п.8) — сразу в UI.
      store.touch(touched);
      // I2-image-restore-chat: прогресс персистится по ходу опроса —
      // с дросселем, чтобы не сохранять на каждый тик.
      _persistRestoreProgress(touched, ev.percent);
    }
  } else if (ev is SourcesReceived) {
    if (_applySourcesToLatestPending(ev.sources)) {
      await store.save();
    }
  } else if (ev is GenerationFailure) {
    if (ev.error is JobStatusUnknown) {
      // V7-2: транзиентная сетевая ошибка ОПРОСА — задача жива, у
      // провайдера. Карточку ошибки не ставим: PendingPart
      // удерживается/восстанавливается, jobId остаётся в снимке.
      final touched = await _applyToJobParts(ev.jobId, (m, idx, part) {
        m
          ..errorCode = ''
          ..errorText = '';
      });
      if (touched != null) {
        store.touch(touched);
        await store.save();
      }
    } else {
      final cancelled = ev.error.message.contains('отменена');
      final touched = await _applyToJobParts(ev.jobId, (m, idx, part) {
        m.parts.removeAt(idx);
        if (!cancelled) {
          m
            ..errorCode = ev.error.code
            ..errorText = GenErrorMapper.detailsOf(ev.error);
        }
      });
      // V7-2: фатальная ошибка (и отмена) — задача мертва на сервере,
      // запись из ActiveJobsStore удалена исполнителем. jobId из
      // снимка убираем, чтобы «Повторить» создал НОВУЮ задачу, а не
      // опрашивал мёртвую (раньше jobId оставался навсегда).
      _clearJobIdInSnapshot(ev.jobId);
      // V8-video-show-immediately: поток задачи мёртв — ожидающих
      // подмен ссылок больше не будет.
      _videoMessagesByJob.remove(ev.jobId.trim());
      if (touched != null) {
        store.touch(touched);
        await store.save();
      }
    }
  }
}

/// Провайдер для журнала по адресу подключения: Polza/RouterAI по
/// домену, остальные — хост как есть (не выдумываем бренд).
String _financeProviderId(String baseUrl) {
  if (EndpointPolicy.isPolzaUrl(baseUrl)) return 'polza';
  if (EndpointPolicy.isRouterAiUrl(baseUrl)) return 'routerai';
  final host = EndpointPolicy.hostOf(baseUrl);
  return host.isEmpty ? '' : host;
}

/// Запись журнала без блокировки чата: сбой журнала не ломает
/// генерацию, но и не прячется — экран расходов покажет отсутствие
/// записи, а резерв останется открытым и видимым.
void _financeRecord(FinanceEntry entry) {
  unawaited(() async {
    try {
      await store.financeLedger.record(entry);
      await store.refreshFinanceTotals();
    } catch (_) {}
  }());
}

/// Завершение действия в журнале: записи + судьба резерва.
void _financeSettle({
  required List<FinanceEntry> entries,
  String reservationId = '',
  required bool fullyKnown,
}) {
  unawaited(() async {
    try {
      await store.financeLedger.settle(
        entries: entries,
        reservationId: reservationId,
        fullyKnown: fullyKnown,
      );
      await store.refreshFinanceTotals();
    } catch (_) {}
  }());
}

/// L10-audio-result-cost: применяет стоимость к AudioPart конкретного
/// сообщения. Итог чата больше не накапливается в Chat.totalCost:
/// сумма пишется в финансовый журнал по generation id, повтор и
/// поздняя цена обновляют ту же запись, а не задваивают итог.
bool _applyAudioCostOnMessage(
  Chat chat,
  ChatMessage message,
  MessageCost cost, {
  String generationId = '',
  String providerId = '',
  String modelId = '',
}) {
  final genId = generationId.trim();
  _financeRecord(UsageCost.entryFromMessageCost(
    id: genId.isNotEmpty ? 'gen:$genId' : '${message.id}:audio',
    kind: FinanceKind.tts,
    cost: cost,
    providerId: providerId,
    modelId: modelId,
    chatId: chat.id,
    messageId: message.id,
    generationId: genId,
    pendingWhenUnknown: genId.isNotEmpty,
  ));
  final res = applyAudioCostToMessage(
    message,
    cost,
    generationId: generationId,
  );
  return res.changed;
}

/// V8-video-show-immediately: подменяет VideoPart по ссылке на
/// VideoPart из локального файла, когда фоновое скачивание завершилось.
/// Сообщение ищется по jobId среди записанных при GenCompleted;
/// часть заменяется НА МЕСТЕ (без дублей и без нового сообщения).
/// Возвращает затронутый чат либо null (задача/чат не найдена).
Future<Chat?> _applyLocalVideoReady(MediaLocalReady ev) async {
  final local = ev.localPath.trim();
  if (local.isEmpty) return null;
  final id = ev.jobId.trim();
  final target = _videoMessagesByJob.remove(id);
  if (target == null) return null;
  for (int i = 0; i < target.parts.length; i++) {
    if (target.parts[i] is VideoPart) {
      target.parts[i] = VideoPart.fromPath(local, cost: ev.cost);
      break;
    }
  }
  for (final chat in store.chats) {
    if (chat.messages.contains(target)) return chat;
  }
  return null;
}

/// Находит первое PendingPart с данным jobId во всех чатах
/// и применяет к нему [apply]. Возвращает затронутый чат (для
/// store.touch) либо null, если задача не найдена. Если прямого
/// совпадения нет (карточка была сохранена с пустым jobId либо не
/// сохранена вовсе — приложение убито до первого сохранения),
/// карточка восстанавливается fallback-ом [_restorePendingForJob]
/// (F1-seedance-restore): поиск по снимку запроса либо по модели
/// и промпту записи ActiveJobsStore.
Future<Chat?> _applyToJobParts(
  String jobId,
  void Function(ChatMessage m, int idx, PendingPart part) apply,
) async {
  final id = jobId.trim();
  if (id.isEmpty) return null;
  await store.ensureChatsWithMarkers(<String>[id]);
  for (final chat in store.chats) {
    for (final m in chat.messages) {
      for (int i = 0; i < m.parts.length; i++) {
        final part = m.parts[i];
        if (part is PendingPart && part.jobId == id) {
          apply(m, i, part);
          return chat;
        }
      }
    }
  }
  return _restorePendingForJob(id, apply);
}

/// F1-seedance-restore: восстановление потерянной карточки генерации.
/// Прямого PendingPart с jobId нет, поэтому задача ищется по снимку
/// пользователя (generationSnapshot.jobId == id) либо по модели
/// и промпту живой записи [ActiveJobsStore]. В найденном ответе ассистента
/// восстанавливается (либо создаётся) PendingPart с indeterminate
/// (имя — по виду задачи: «Генерация видео» либо «Создание
/// изображения», I2-image-restore-chat), после чего выполняется [apply]
/// (прогресс/замена/снятие). Возвращает затронутый чат либо null.
///
/// V7-2: восстановление снимает карточку ошибки (errorCode/errorText)
/// и гарантирует привязку jobId в снимке — очищенные поля и привязка
/// сохраняются в SharedPreferences через store.save().
Future<Chat?> _restorePendingForJob(
  String id,
  void Function(ChatMessage m, int idx, PendingPart part) apply,
) async {
  await store.ensureChatsWithMarkers(<String>[id]);
  String model = '';
  String prompt = '';
  String kind = '';
  try {
    final jobs = await ActiveJobsStore.instance.loadAll();
    for (final r in jobs) {
      if (r.jobId.trim() == id) {
        model = r.model.trim();
        prompt = r.prompt.trim();
        kind = r.kind;
        break;
      }
    }
  } catch (_) {
    // Хранилище задач недоступно — остаётся только поиск по снимку.
  }

  for (final chat in store.chats) {
    for (int i = 0; i < chat.messages.length; i++) {
      final m = chat.messages[i];
      if (m.role != 'user') continue;
      final snap = m.generationSnapshot;
      if (snap == null) continue;
      final snapJob = snap.jobId.trim();
      final matchesJob = snapJob == id;
      final matchesMeta = snapJob.isEmpty &&
          model.isNotEmpty &&
          snap.modelId.trim() == model &&
          snap.prompt.trim() == prompt;
      if (!matchesJob && !matchesMeta) continue;

      // Ответ ассистента следом за запросом — карточка генерации.
      // F1-seedance-restore-heal1: раньше здесь был цикл
      // `for (int j = i + 1; j < chat.messages.length; j++)`, тело
      // которого ВСЕГДА завершалось break на первой итерации —
      // инкремент j++ был недостижим (анализатор: dead_code).
      // Прямая проверка следующего сообщения сохраняет поведение
      // без мёртвого кода.
      ChatMessage? reply;
      if (i + 1 < chat.messages.length &&
          chat.messages[i + 1].role == 'assistant') {
        reply = chat.messages[i + 1];
      }

      // I2-image-restore-chat: вид задачи — по записи ActiveJobsStore,
      // затем по снимку запроса (route), затем по имени сохранённой
      // карточки ожидания; по умолчанию видео (старое поведение).
      final existingIdx =
          reply?.parts.indexWhere((p) => p is PendingPart) ?? -1;
      var resolvedKind = kind.trim().toLowerCase();
      if (resolvedKind != AsyncJobRecord.kindImage &&
          resolvedKind != AsyncJobRecord.kindVideo) {
        final route = snap.route.trim().toLowerCase();
        if (existingIdx >= 0 && reply != null) {
          resolvedKind =
              _mediaKindFromPendingName((reply.parts[existingIdx]
                      as PendingPart)
                  .name);
          if (resolvedKind != AsyncJobRecord.kindImage &&
              resolvedKind != AsyncJobRecord.kindVideo &&
              route == ModelTypes.image) {
            resolvedKind = AsyncJobRecord.kindImage;
          }
        } else if (route == ModelTypes.image) {
          resolvedKind = AsyncJobRecord.kindImage;
        } else {
          resolvedKind = AsyncJobRecord.kindVideo;
        }
      }
      final pending = PendingPart(
        name: resolvedKind == AsyncJobRecord.kindImage
            ? 'Создание изображения'
            : 'Генерация видео',
        jobId: id,
        indeterminate: true,
      );
      int partIdx;
      if (reply == null) {
        // Карточки нет вовсе: создаём сообщение-ответ с карточкой.
        reply = ChatMessage(id: newId(), role: 'assistant');
        reply.parts.add(pending);
        chat.messages.insert(i + 1, reply);
        partIdx = 0;
      } else {
        // Восстанавливаем существующую карточку: заменяем первую
        // PendingPart (в том числе сохранённую с пустым jobId).
        if (existingIdx >= 0) {
          reply.parts[existingIdx] = pending;
          partIdx = existingIdx;
        } else {
          reply.parts.add(pending);
          partIdx = reply.parts.length - 1;
        }
      }
      if (snapJob.isEmpty) snap.jobId = id;
      // V7-2: восстановленная карточка ожидания несовместима с
      // карточкой ошибки — снимаем её (фатальная ошибка, если она
      // придёт следом, снова выставит код и текст).
      reply
        ..errorCode = ''
        ..errorText = '';
      store.touch(chat);
      unawaited(store.save());
      apply(reply, partIdx, pending);
      return chat;
    }
  }
  return null;
}

/// Добавляет источники в [target], отбрасывая пустые строки и дубликаты.
void _mergeSources(List<String> target, Iterable<String> incoming) {
  for (final raw in incoming) {
    final url = raw.trim();
    if (url.isEmpty) continue;
    if (!target.contains(url)) target.add(url);
  }
}

/// Прикрепляет источники к сообщению [reply] в TextPart.
/// Существующие TextPart (например, со стоимостью) сохраняются,
/// источники объединяются без дублей.
void _attachSourcesToReply(
  ChatMessage reply,
  Iterable<String> sources,
) {
  final merged = <String>[];
  for (final part in reply.parts) {
    if (part is TextPart) _mergeSources(merged, part.sources);
  }
  _mergeSources(merged, sources);
  if (merged.isEmpty) return;

  for (int i = 0; i < reply.parts.length; i++) {
    final part = reply.parts[i];
    if (part is TextPart) {
      reply.parts[i] = TextPart(
        part.text,
        cost: part.cost,
        sources: List<String>.of(merged),
      );
      // Один и тот же URL не должен дублироваться в разных TextPart.
      for (int j = 0; j < reply.parts.length; j++) {
        if (j == i) continue;
        final other = reply.parts[j];
        if (other is TextPart && other.sources.isNotEmpty) {
          reply.parts[j] = TextPart(
            other.text,
            cost: other.cost,
            sources: const <String>[],
          );
        }
      }
      return;
    }
  }
  reply.parts.add(TextPart('', sources: List<String>.of(merged)));
}

/// Источники восстановления не несут jobId, поэтому прикрепляем их
/// к самому свежему сообщению с ожидающей задачей.
bool _applySourcesToLatestPending(Iterable<String> sources) {
  final merged = <String>[];
  _mergeSources(merged, sources);
  if (merged.isEmpty) return false;
  for (final chat in store.chats) {
    for (int i = chat.messages.length - 1; i >= 0; i--) {
      final m = chat.messages[i];
      if (m.role != 'assistant') continue;
      if (m.parts.any((p) => p is PendingPart)) {
        _attachSourcesToReply(m, merged);
        return true;
      }
    }
  }
  return false;
}

/// Сбрасывает jobId в снимке запроса после успешного завершения либо
/// фатальной ошибки: повтор завершённой/мёртвой задачи должен
/// создавать новую, а не возобновлять старую.
void _clearJobIdInSnapshot(String jobId) {
  final id = jobId.trim();
  if (id.isEmpty) return;
  for (final chat in store.chats) {
    for (final m in chat.messages) {
      final snap = m.generationSnapshot;
      if (snap != null && snap.jobId == id) {
        snap.jobId = '';
      }
    }
  }
}

// ---------- L6a-perchat-model-restore: модель чата ----------

/// L6a-perchat-model-restore: восстанавливает активную модель приложения
/// по модели, записанной в чате ([Chat.modelId]). Публичная точка входа:
/// вызывается из `_ChatScreenState` при открытии чата из истории
/// (HistoryDrawer.onChatOpening) и живыми тестами L6a-T-*.
///
/// Модель применяется через тот же путь, что и выбор модели в шторке
/// «Быстрый доступ» — [ActiveModelController.setModel] (PresetStore —
/// единственный источник истины), поэтому шапка быстрого доступа,
/// чипы/параметры панели ввода и тип модели обновляются той же
/// реактивной цепочкой (каталог — источник правды).
///
/// true — активная модель сменилась на модель чата. false — чат без
/// модели ('' — старые чаты до появления поля и новые: миграция,
/// текущая глобальная модель сохраняется, НИЧЕГО не меняется) либо
/// модель чата уже активна.
Future<bool> applyChatModel(
  Chat chat,
  ActiveModelController activeModel,
) async {
  final id = chat.modelId.trim();
  if (id.isEmpty) return false;
  final current = activeModelIdentity();
  final chatConnection = chat.modelConnectionId.trim();
  final chatProvider = chat.modelProviderId.trim();
  if (chatConnection.isNotEmpty || chatProvider.isNotEmpty) {
    // L49-B8: модель чата — тройка, а не строка. Тот же id у
    // другого провайдера не подставляется в текущее подключение.
    if (id == current.modelId &&
        (chatConnection.isEmpty ||
            chatConnection == current.connectionId) &&
        (chatProvider.isEmpty || chatProvider == current.providerId)) {
      return false;
    }
    if (chatConnection.startsWith('preset:')) {
      final preset = presets.byId(chatConnection.substring(7));
      if (preset != null && preset.model.trim() == id) {
        await presets.setActive(preset.id);
        return true;
      }
      return false;
    }
    if ((chatConnection.isNotEmpty &&
            chatConnection != current.connectionId) ||
        (chatProvider.isNotEmpty && chatProvider != current.providerId)) {
      // Подключение чата здесь не переключается (OAuth/настройки —
      // не этот путь): честно остаёмся на текущей модели.
      return false;
    }
  } else if (id == current.modelId) {
    return false;
  }
  await activeModel.setModel(id);
  return true;
}

// ---------- L41: генерации по чатам ----------

/// Одна живая генерация, привязанная к своему чату (L41).
/// Текстовые стримы параллельны: у каждого свой ChatService.
/// Медиа/аудио идут через общий GenerationService с общим
/// счётчиком отмен, поэтому медиа-генерация одна на приложение
/// (второй медиа-запрос честно откладывается сообщением), но
/// навигация по чатам не блокируется никогда.
class _ChatGeneration {
  String kind;
  void Function() cancel;
  bool cancelled = false;

  /// Приложение уходило в фон во время этой генерации: ошибка
  /// соединения после возврата трактуется как прерванный ответ,
  /// а не как «Проблема с сетью» с нуля (L41).
  bool backgrounded = false;
  _ChatGeneration(this.kind, this.cancel);
}

// ---------- экран чата ----------

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  // Щипок двумя пальцами меняет размер шрифта, а не масштаб картинки.
  final Map<int, Offset> _pts = {};
  double _startDist = 0;
  double _startSize = 17;
  bool _pinching = false;

  /// U1-chat-pinch: время последнего события каждого указателя.
  /// Защита от «призрачных» указателей: если up/cancel потерян
  /// (долгое нажатие в SelectionArea, системный жест, сворачивание
  /// приложения), запись из _pts старше [_stalePointerTimeout]
  /// очищается при следующем касании/движении — один палец больше
  /// не «доносит» щипок до мёртвой точки и не блокирует скролл.
  final Map<int, DateTime> _ptLastSeen = {};

  /// Сколько указатель считается живым без событий (up/cancel потерян).
  static const Duration _stalePointerTimeout = Duration(milliseconds: 2500);

  /// L41: живые генерации по id чата. Раньше один глобальный
  /// _streaming блокировал переход в другой чат и создание
  /// нового (баг Tedd), а стрим жил в состоянии экрана.
  final Map<String, _ChatGeneration> _generations =
      <String, _ChatGeneration>{};

  /// Идёт ли генерация в видимом чате (композер, стоп, живые
  /// сообщения именно этого чата).
  bool get _streaming {
    final id = store.current?.id;
    return id != null && _generations.containsKey(id);
  }

  bool _isGenerating(Chat? chat) =>
      chat != null && _generations.containsKey(chat.id);

  /// Есть ли живая медиа/аудио-генерация в другом чате:
  /// GenerationService общий, параллельный медиа-запрос
  /// отменил бы чужой при стопе, поэтому он откладывается.
  bool _mediaBusyElsewhere(String chatId) => _generations.entries
      .any((e) => e.key != chatId && e.value.kind != 'text');

  _ChatGeneration _beginGeneration(
      Chat chat, String kind, void Function() cancel) {
    final gen = _ChatGeneration(kind, cancel);
    _generations[chat.id] = gen;
    // L42: foreground service держит генерацию живой в фоне.
    unawaited(GenerationForegroundService.sync(_generations.length));
    if (mounted) setState(() {});
    return gen;
  }

  void _updateGeneration(
      Chat chat, String kind, void Function() cancel) {
    final gen = _generations[chat.id];
    if (gen == null) {
      _beginGeneration(chat, kind, cancel);
      return;
    }
    gen.kind = kind;
    gen.cancel = cancel;
    unawaited(GenerationForegroundService.sync(_generations.length));
    if (mounted) setState(() {});
  }

  void _endGeneration(Chat chat, [_ChatGeneration? gen]) {
    if (gen != null && !identical(_generations[chat.id], gen)) return;
    if (_generations.remove(chat.id) != null) {
      // L42: последняя генерация завершилась — служба останавливается
      // и уведомление исчезает, в простое ничего не висит.
      unawaited(GenerationForegroundService.sync(_generations.length));
      if (mounted) setState(() {});
    }
  }

  // L41: черновики по чатам — текст, вложения и выбранный
  // инструмент не перетекают между чатами при переключении
  // во время генерации. Ключ '' — новый ещё не созданный чат.
  final Map<String, String> _drafts = <String, String>{};
  final Map<String, List<AttachmentDraft>> _draftAttachments =
      <String, List<AttachmentDraft>>{};
  final Map<String, ChatTool?> _draftTools = <String, ChatTool?>{};
  String _visibleChatId = '';

  void _saveDraft(String chatId) {
    _drafts[chatId] = _input.text;
    _draftAttachments[chatId] = List<AttachmentDraft>.of(_attachments);
    _draftTools[chatId] = selectedChatTool.value;
  }

  void _restoreDraft(String chatId) {
    _visibleChatId = chatId;
    final text = _drafts[chatId] ?? '';
    _input.text = text;
    _input.selection = TextSelection.collapsed(offset: text.length);
    _attachments
      ..clear()
      ..addAll(_draftAttachments[chatId] ?? const <AttachmentDraft>[]);
    selectedChatTool.value = _draftTools[chatId];
    if (mounted) setState(() {});
  }

  /// L41: запрос отправлен из чата [chat] — его ввод и вложения
  /// очищаются, не трогая черновик другого видимого чата.
  void _consumeSentDraft(Chat chat) {
    if (_visibleChatId == chat.id) {
      _input.clear();
      _attachments.clear();
      _atBottom = true;
      _userScrolledUp = false;
      if (mounted) setState(() {});
    } else {
      _drafts[chat.id] = '';
      _draftAttachments[chat.id] = <AttachmentDraft>[];
    }
  }

  /// Переключение видимого чата: черновик прежнего сохраняется,
  /// черновик нового восстанавливается. Генерации при этом
  /// не трогаются вообще.
  void _switchVisibleChat(String toChatId) {
    if (_visibleChatId == toChatId) return;
    _saveDraft(_visibleChatId);
    _restoreDraft(toChatId);
  }

  /// Пользователь у нижнего края списка: автоскролл при стриминге
  /// разрешён, кнопка «Вниз» скрыта.
  bool _atBottom = true;

  /// Пользователь листал вверх: автоскролл стриминга заблокирован,
  /// показывается кнопка «Вниз». Сбрасывается при отправке сообщения,
  /// тапе по «Вниз» либо когда пользователь сам долистал до низа.
  bool _userScrolledUp = false;
  Timer? _uiTimer;

  /// L63: последняя высота списка, к которой автоскролл уже
  /// прижимал экран. Повторный jumpTo к той же высоте на каждый
  /// тик стриминга (60 мс) дёргал список вверх-вниз: maxScrollExtent
  /// ленивого списка — оценка, jumpTo запускал коррекцию вёрстки,
  /// оценка менялась, следующий тик прыгал обратно (живой тест
  /// #1084: сильные дёргания при создании файла, прекращались
  /// после нажатия — жест отменял программные прыжки).
  double? _lastAutoScrollExtent;

  /// L27: кнопка «Вниз» — аккуратная полупрозрачная пилюля внизу по
  /// центру (просьба Tedd вместо большой коричневой плитки справа).
  /// Показывается при прокрутке чата в любую сторону, пока
  /// пользователь не у нижнего края, и прячется сама через
  /// [_scrollBtnHideDelay] после последнего движения.
  bool _scrollBtnVisible = false;
  Timer? _scrollBtnTimer;

  /// L40: такая же полупрозрачная стрелка вверх по центру сверху —
  /// появляется, когда листают вверх и чат прокручен от начала,
  /// тап уносит в начало чата, прячется сама через ту же паузу.
  bool _scrollUpBtnVisible = false;
  Timer? _scrollUpBtnTimer;
  static const Duration _scrollBtnHideDelay =
      Duration(milliseconds: 1400);

  /// Выбранная пропорция изображения/видео. Пустая строка — дефолт
  /// определит каталог модели; панель ввода сразу перезапишет
  /// выбранным значением из каталога.
  String _aspectRatio = '';

  /// Выбранная длительность видео в секундах (режим генерации видео);
  /// null — не выбрана либо у модели нет длительностей (V7-3: панель
  /// сообщает null через onDurationChanged, старое значение предыдущей
  /// модели не остаётся).
  int? _videoDuration;

  /// Выбранное разрешение и качество генерации (чипсы панели ввода);
  /// null — не выбрано (поле в запрос не отправляется).
  String? _mediaResolution;
  String? _mediaQuality;

  /// M1-manual-params-seed: выбранный seed генерации (лист «Свои
  /// параметры модели»); null — не задан: ключ 'seed' в параметры
  /// запроса не добавляется и дефолт не выдумывается.
  int? _mediaSeed;

  /// L10-voice-deadend: возможности озвучки активной модели из каталога
  /// (голоса, контракт voice, клонирование, форматы, документация).
  /// Обновляются при смене модели и синхронизации каталога; передаются
  /// в композер и в снимок запроса TTS.
  AudioVoiceCapabilities? _audioCapabilities;


  /// V7-2: фасад генерации (`_genService`) и подписка восстановления
  /// (`_restoreSub`) подняты на верхний уровень библиотеки (см. начало
  /// файла) — авто-возобновление при возврате из фона и живые тесты
  /// V7-T-* используют те же объекты, что и сам чат.

  /// I2-image-restore-chat: дроссель сохранения прогресса карточки
  /// ожидания живой генерации — не чаще раза в
  /// [_pendingProgressSaveInterval] либо при скачке прогресса на 10+
  /// пунктов с последнего сохранения; на каждый тик опроса
  /// сохранение не выполняется. После перезапуска карточка показывает
  /// свежий процент, а не застывший.
  DateTime _pendingProgressSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
  double _pendingProgressSavedValue = -1;
  static const Duration _pendingProgressSaveInterval = Duration(seconds: 3);

  /// Вложения, ожидающие отправки (файлы и картинки) со статусами
  /// обработки: сжатие изображений выполняется в изоляте.
  final List<AttachmentDraft> _attachments = [];

  ModelConfig get _currentConfig {
    final modelId = effectiveConfig().model.toLowerCase();
    final caps = _activeModel.current;
    if (modelId.contains('live') ||
        modelId.contains('native-audio') ||
        caps.kind == ActiveModelKind.live) {
      return const LiveVoiceModelConfig();
    }
    if (_effectiveModelType == ModelTypes.image) {
      final catalogRatios = caps.params?.aspectRatios ?? const <String>[];
      return ImageGenModelConfig(
        availableAspectRatios: catalogRatios.isNotEmpty
            ? catalogRatios
            : <String>[
                for (final c in ImageGenMode.aspectRatios) c.id,
              ],
      );
    }
    return TextModelConfig(
      supportsAttachments: true,
      supportsWebSearch:
          settings.webSearchMode != 'off' || settings.searchMode != 'off',
    );
  }

  /// Эффективный тип модели для панели ввода: override/каталог из
  /// [_modelType], затем вид из [ActiveModelController]. Ручной «текст»
  /// больше не проигрывает каталожному video/image.
  ///
  /// R6-audio-robustness-3, п.1: служебные типы каталога (music,
  /// embedding, classification и прочие не-'chat/image/video') не
  /// маскируются под текст — панель получает ModelTypes.unknown и может
  /// показать «неподдерживаемый тип» вместо текстового режима. Явные
  /// ручные override 'image'/'video' сохраняют приоритет (осознанный
  /// выбор пользователя), ручной 'text' — нет: маскировку под текст
  /// контроллер уже не делает, здесь тоже.
  ///
  /// L1-tts-send: аудио-типы tts/stt тоже приходят панелью как
  /// ModelTypes.unknown, но панель показывает аудио-режим («Озвучка»)
  /// по caps.kind активной модели (R-AUDIO-1), а отправка маршрутизируется
  /// в аудио-путь ДО guard'а R6 (audioSendRouteFor).
  String get _effectiveModelType {
    if (_modelType == ModelTypes.image || _modelType == ModelTypes.video) {
      return _modelType;
    }
    if (_unsupportedCatalogType(_modelType)) {
      return ModelTypes.unknown;
    }
    if (_modelType == ModelTypes.text) return _modelType;
    switch (_activeModel.current.kind) {
      case ActiveModelKind.video:
        return ModelTypes.video;
      case ActiveModelKind.image:
        return ModelTypes.image;
      default:
        return ModelTypes.text;
    }
  }

  /// Служебные типы каталога (music, embedding, classification и прочие
  /// не-'chat/image/video') не поддерживаются в чате: панель ввода
  /// получает ModelTypes.unknown, отправка блокируется с понятной
  /// ошибкой (R6-audio-robustness-3, п.1). L1-tts-send: аудио-типы
  /// tts/stt маршрутизируются в аудио-отправку ДО этого guard'а
  /// (audioSendRouteFor), поэтому сюда для них уже не доходят. Тип
  /// берётся из того же резолва каталога, что и маршрут отправки.
  static bool _unsupportedCatalogType(String rawType) {
    final t = rawType.trim().toLowerCase();
    return t.isNotEmpty &&
        t != ModelTypes.text &&
        t != ModelTypes.image &&
        t != ModelTypes.video;
  }

  /// Эффективный тип активной модели ('text'/'image'/'video') для панели
  /// ввода; '' — ещё не разрешён. Обновляется при смене модели и override.
  String _modelType = '';

  /// Модель, для которой разрешён [_modelType] (защита от гонки await).
  String _typeFor = '';

  /// Хранилище пользовательских override параметров модели.
  late final UserParamOverrideStore _overrideStore;

  /// Реактивный контроллер «что умеет активная модель».
  late final ActiveModelController _activeModel;

  @override
  void initState() {
    super.initState();
    _visibleChatId = store.current?.id ?? '';
    // V7-2: наблюдаем жизненный цикл приложения — при возврате из фона
    // живые видео-задачи возобновляются автоматически (без карточки
    // ошибки и без ручного «Повторить»).
    WidgetsBinding.instance.addObserver(this);
    // Умный автоскролл: следим, находится ли пользователь у нижнего края.
    _scroll.addListener(_onScroll);
    // F1-seedance-restore: восстановление незавершённых видео-задач
    // запускается ТОЛЬКО после первого кадра — когда store уже отдал
    // загруженные из хранилища чаты в память. Раньше подписка стартовала
    // синхронно в initState: события restorePendingJobs применялись к ещё
    // не загруженному (пустому) store, _applyToJobParts молча выходил,
    // фоновый опрос шёл впустую, а при ошибке/завершении задача удалялась
    // из ActiveJobsStore.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _restoreSub != null) return;
      // L4-routerai-image-restore: прерванные синхронные запросы картинок
      // RouterAI (kind 'image_sync') ремонтируются ДО запуска
      // восстановления асинхронных задач: карточки ожидания получают
      // честное имя «Генерация прервана» с явным «Повторить», устаревшие
      // записи (> 24 ч) выбрасываются. Холодный старт сам по себе НЕ
      // переотправляет ни одного запроса (L4-T-NO-SILENT-RESEND).
      unawaited(restoreInterruptedSyncImages());
      unawaited(_repairInterruptedStreaming());
      // L41: текстовый стрим, убитый вместе с процессом в фоне,
      // остаётся с маркером 'streaming' на сообщении — честно
      // помечаем прерванным, частичный текст уже сохранён.
      startRestoreSubscription();
    });
    // Контроллер возможностей активной модели: параметры, vision, reasoning.
    _overrideStore = UserParamOverrideStore();
    _activeModel = ActiveModelController(
      presetController: presets,
      overrides: _overrideStore,
      supportsNativeSearch: SearchCapabilityResolver.supportsNativeSearch,
    );
    // Смена активной модели (пресет либо общие настройки) -> переопределение
    // эффективного типа модели для панели ввода.
    settings.addListener(_onConfigChanged);
    presets.addListener(_onConfigChanged);
    providerCatalog.addListener(_onCatalogChangedForAudio);
    _onConfigChanged();
  }

  /// L41 + SQLite-история: ремонт прерванных стримов догружает
  /// только чаты с маркером 'streaming', а не всю историю.
  Future<void> _repairInterruptedStreaming() async {
    await store.ensureChatsWithMarkers(
        const <String>['"errorCode":"streaming"']);
    var repaired = false;
    for (final chat in store.chats) {
      for (final m in chat.messages) {
        if (m.errorCode.trim() == 'streaming') {
          m
            ..errorCode = 'interrupted'
            ..errorText = 'Ответ прервался, пока приложение было '
                'свёрнуто. Частичный текст сохранён; '
                '«Продолжить» допишет его с того же места новым '
                'платным запросом.';
          repaired = true;
        }
      }
    }
    if (repaired) await store.flushSave();
  }

  void _onConfigChanged() {
    final modelId = effectiveConfig().model.trim();
    // L49-B8: смена провайдера при той же строке модели — тоже
    // смена модели: выборы/тип/аудио прошлой не перетекают.
    final identityKey = activeModelIdentity().key;
    if (_typeFor != identityKey) {
      // Смена модели: все выбранные медиа-параметры не должны переживать
      // смену модели. Панель ввода заново сообщит дефолты из каталога.
      // Пустая строка означает «пусть тело запроса возьмёт дефолт модели».
      _aspectRatio = '';
      _videoDuration = null;
      _mediaResolution = null;
      _mediaQuality = null;
      // M1-manual-params-seed: seed — выбор пользователя и тоже не
      // переживает смену модели.
      // M3-pure-catalog-reset-and-seed: панель ввода при синхронизации
      // сообщит актуальный seed через onSeedChanged (override новой
      // модели либо null), так что сохранённый seed корректно
      // восстанавливается при возврате к модели A (A → B → A).
      _mediaSeed = null;
      // L10-voice-deadend: возможности озвучки прошлой модели не
      // перетекают на новую — до нового каталога композер честно
      // покажет unknown/ручной ввод.
      _audioCapabilities = null;
      AudioSelectionStore.reset();
    }
    if (ActiveModelController.isHeuristicSearch(modelId) &&
        settings.searchMode == 'off') {
      settings.setSearchMode('native');
    }
    // L5-routerai-search-modes: гейтинг нативного режима — ЕДИНОЕ
    // правило с чатом (тот же вызов ChatService.effectiveSearchMode,
    // что и при сборке тела запроса). Модель без нативного поиска
    // (например anthropic haiku 5.5) НЕ получает «нативный» режим:
    // он заранее откатывается в «провайдера» (реальный серверный поиск)
    // с коротким уведомлением. У модели с нативным поиском выбранный
    // режим и капсула поиска не меняются.
    if (settings.searchMode == 'native' && modelId.isNotEmpty) {
      final eff = ChatService.effectiveSearchMode(
        baseUrl: effectiveConfig().baseUrl,
        model: modelId,
        mode: SearchMode.native,
      );
      if (eff != SearchMode.native) {
        settings.setSearchMode('provider');
        _snack(
          'У этой модели нет нативного поиска — включён поиск провайдера.',
        );
      }
    }
    _resolveType(modelId, force: true);
    _syncActiveModel(modelId);
  }

  /// Реактивная синхронизация контроллера текущей моделью без мутации
  /// PresetStore: при переключении пресета подтягиваются параметры
  /// (aspectRatios, durations) именно модели выбранного пресета.
  ///
  /// V7-3 (п.8): выбранная длительность (_videoDuration) при повторной
  /// синхронизации ТЕЙ ЖЕ модели не теряется — сброс только при смене
  /// модели (в _onConfigChanged) либо когда панель сообщит null.
  Future<void> _syncActiveModel(String modelId) async {
    final id = modelId.trim();
    try {
      await _activeModel.syncModel(id);
    } catch (_) {
      // Каталог недоступен — контроллер останется с пустыми параметрами.
    }
    unawaited(_refreshAudioCapabilities(id));
    if (mounted) setState(() {});
  }

  /// L10-voice-deadend: возможности TTS из каталога подключения.
  /// Каталог — источник правды: голоса/обязательность/клонирование
  /// читаются из записи активной модели; при отсутствии данных
  /// провайдерские правила применяются только к своему провайдеру
  /// (RouterAI/Polza), остальные остаются unknown.
  Future<AudioVoiceCapabilities> _resolveAudioCaps(String modelId) async {
    final id = modelId.trim();
    final cid = _catalogConnectionIdFor(effectiveConfig().baseUrl);
    CatalogEntry? entry;
    if (id.isNotEmpty) {
      try {
        entry = await providerCatalog.lookup(cid, id);
      } catch (_) {
        entry = null;
      }
    }
    return AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: cid,
      modelId: id,
    );
  }

  Future<void> _refreshAudioCapabilities(String modelId) async {
    final id = modelId.trim();
    if (id.isEmpty) return;
    final identityKey = activeModelIdentity().key;
    final caps = await _resolveAudioCaps(id);
    if (!mounted) return;
    if (activeModelIdentity().key != identityKey) return;
    setState(() => _audioCapabilities = caps);
  }

  void _onCatalogChangedForAudio() {
    final id = effectiveConfig().model.trim();
    if (id.isEmpty) return;
    unawaited(_refreshAudioCapabilities(id));
  }

  /// Эффективный тип активной модели для панели ввода.
  Future<void> _resolveType(String modelId, {bool force = false}) async {
    final id = modelId.trim();
    final identity = activeModelIdentity();
    if (!force && identity.key == _typeFor) return;
    _typeFor = identity.key;
    String t;
    try {
      t = await ModelTypeOverrideStore.instance
          .resolveType(id, identity: identity);
    } catch (_) {
      t = ModelTypes.unknown;
    }
    if (!mounted || _typeFor != identity.key) return;
    setState(() => _modelType = t);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_onConfigChanged);
    presets.removeListener(_onConfigChanged);
    providerCatalog.removeListener(_onCatalogChangedForAudio);
    _activeModel.dispose();
    cancelRestoreSubscription();
    _uiTimer?.cancel();
    _scrollBtnTimer?.cancel();
    _scrollUpBtnTimer?.cancel();
    for (final gen in _generations.values) {
      gen.cancelled = true;
      gen.cancel();
    }
    _generations.clear();
    unawaited(GenerationForegroundService.sync(0));
    ttsService.stop();
    _input.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  /// V7-2: возврат приложения на передний план возобновляет живые
  /// видео-задачи без ручного «Повторить»: ремонт карточек ошибок
  /// status_unknown, восстановление PendingPart и перезапуск опроса
  /// через restorePendingJobs (V7-T-RESUME-AUTO).
  ///
  /// U1-chat-pinch: при ЛЮБОМ переходе, кроме resumed (inactive/paused/
  /// hidden), состояние щипка сбрасывается целиком — при уходе
  /// приложения в фон Android/iOS не доставляет up/cancel по пальцам,
  /// и «призрачные» указатели залипали бы в _pts: после возврата
  /// скролл блокировался, а одно касание меняло шрифт.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_resumePendingVideoJobsOnForeground());
      // L41: возврат из фона — стрим, переживший сворачивание,
      // просто продолжается на экране; перерисовка покажет
      // накопленное, пока приложения не было видно.
      if (mounted) setState(() {});
    } else {
      // L41: генерации в фоне НЕ отменяются. Помечаем их: если
      // соединение всё же умрёт в фоне (система заморозила
      // процесс/сокет), ответ станет честно прерванным с
      // частичным текстом и «Продолжить», а не карточкой
      // «Проблема с сетью» (баг Tedd со скрином 37321).
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        for (final gen in _generations.values) {
          gen.backgrounded = true;
        }
        // L55: частичный прогресс на диск сразу при сворачивании,
        // не дожидаясь периодического сохранения по чанку.
        if (_generations.isNotEmpty) unawaited(store.flushSave());
      }
      _resetPinchState();
      // L35-keyboard-resume (живой баг Tedd 2026-12-25): свернули
      // приложение с открытой клавиатурой, вернулись — клавиатуры
      // нет, а окно осталось сжатым под неё: композер висит
      // посреди экрана, внизу пустота на месте клавиатуры, поле
      // всё ещё в фокусе. Android прячет IME при сворачивании, но
      // Flutter не получает сброс bottom inset, пока текстовый
      // ввод формально активен. Снимаем фокус при уходе в фон
      // (paused/hidden, не inactive: inactive бывает от системных
      // диалогов поверх живого экрана): соединение ввода
      // закрывается, inset сбрасывается, после возврата композер
      // прижат к низу. Черновик и выбранный инструмент живут в
      // контроллере/состоянии композера и не теряются; клавиатура
      // сама не открывается — тап по полю, как обычно. Тот же
      // unfocus закрывает клавиатуру у открытой шторки с полем
      // (параметры модели и т.п.): шторка остаётся, её нижний
      // отступ по viewInsets честно становится нулём.
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
    }
  }

  Future<void> _resumePendingVideoJobsOnForeground() async {
    await resumePendingVideoJobsOnForeground();
    if (mounted) setState(() {});
  }

  /// I2-image-restore-chat: кнопка «Повторить» на зависшей карточке
  /// ожидания. Продолжает опрос ТОЙ ЖЕ задачи через
  /// [resumePendingJobById] — без нового POST /v1/media и без новой
  /// оплаты. События применяются к чату так же, как при восстановлении.
  ///
  /// L4-routerai-image-restore: для прерванного синхронного запроса
  /// картинки RouterAI (kind 'image_sync') resumePendingJobById
  /// переадресует вызов retryInterruptedSyncImage — новый POST /images
  /// только по явной инициативе пользователя.
  ///
  /// A2-8-T-REFS: перед явным «Повторить» прерванного синхронного
  /// запроса проверяется доступность сохранённых референсов — если
  /// файлы недоступны, предупреждение «повтор без референсов»
  /// показывается ДО отправки (молчаливого text-to-image нет).
  Future<void> _resumePendingJobById(String jobId) async {
    final chat = store.current;
    if (chat == null || _isGenerating(chat)) return;
    if (_mediaBusyElsewhere(chat.id)) {
      _snack('В другом чате идёт генерация — дождитесь её '
          'завершения, чтобы продолжить эту задачу.');
      return;
    }
    final gen = _beginGeneration(chat, 'media', _genService.cancel);
    try {
      await _warnSyncRetryWithoutRefs(jobId);
      await resumePendingJobById(jobId);
    } finally {
      _endGeneration(chat, gen);
    }
  }

  // ---------- L6a-perchat-model-restore: модель чата ----------

  /// Чат, в который пойдёт генерация, с записанной активной моделью.
  /// L6a: модель фиксируется на чате при КАЖДОМ использовании —
  /// открытие чата из истории восстанавливает модель этого чата.
  Chat _chatForGeneration([Chat? target]) {
    final chat = target ?? store.current ?? store.createChat();
    final identity = activeModelIdentity();
    if (identity.modelId.isNotEmpty &&
        (chat.modelId.trim() != identity.modelId ||
            chat.modelConnectionId.trim() != identity.connectionId ||
            chat.modelProviderId.trim() != identity.providerId)) {
      chat.modelId = identity.modelId;
      chat.modelConnectionId = identity.connectionId;
      chat.modelProviderId = identity.providerId;
      store.touch(chat);
      unawaited(store.save());
    }
    return chat;
  }

  /// L6a: фиксирует текущую активную модель на чате (новый чат либо
  /// миграция старого чата без поля модели — текущая глобальная модель
  /// становится моделью чата). null — чата ещё нет (ленивое создание),
  /// фиксировать не на чем.
  void _recordChatModel(Chat? chat) {
    final c = chat;
    if (c == null) return;
    final identity = activeModelIdentity();
    if (identity.modelId.isEmpty) return;
    if (c.modelId.trim() == identity.modelId &&
        c.modelConnectionId.trim() == identity.connectionId &&
        c.modelProviderId.trim() == identity.providerId) {
      return;
    }
    c.modelId = identity.modelId;
    c.modelConnectionId = identity.connectionId;
    c.modelProviderId = identity.providerId;
    store.touch(c);
    unawaited(store.save());
  }

  /// L6a: чат активирован (открыт из истории либо создан). Чат с моделью
  /// ('' отсутствует) — активная модель восстанавливается в модель
  /// чата (шапка быстрого доступа, чипы и параметры панели следуют за
  /// ней через ту же реактивную цепочку PresetStore → контроллер).
  /// Чат без модели ('' — новые и старые чаты) — на него фиксируется
  /// текущая активная модель (миграция), активная модель не меняется.
  Future<void> _onChatActivated(Chat chat) async {
    // L41: черновики по чатам; генерация прежнего чата живёт
    // дальше в своём чате и навигацию не блокирует.
    _switchVisibleChat(chat.id);
    final id = chat.modelId.trim();
    if (id.isEmpty) {
      _recordChatModel(chat);
      return;
    }
    final current = activeModelIdentity();
    if (id == current.modelId &&
        (chat.modelConnectionId.trim().isEmpty ||
            chat.modelConnectionId.trim() == current.connectionId) &&
        (chat.modelProviderId.trim().isEmpty ||
            chat.modelProviderId.trim() == current.providerId)) {
      return;
    }
    try {
      await applyChatModel(chat, _activeModel);
    } catch (_) {
      // Каталог/хранилище недоступны — модель чата не восстанавливается,
      // чат остаётся на текущей модели (без падения).
      return;
    }
  }

  // ---------- щипок ----------

  double _dist() {
    final v = _pts.values.toList();
    return (v[0] - v[1]).distance;
  }

  void _down(PointerDownEvent e) {
    // Сначала чистим «призрачные» указатели: их up/cancel потерян и
    // они могли бы «достроить» щипок из одного пальца.
    _pruneStalePointers(DateTime.now());
    _pts[e.pointer] = e.position;
    _ptLastSeen[e.pointer] = DateTime.now();
    if (_pts.length == 2) {
      _startDist = _dist();
      _startSize = settings.fontSizeN.value;
      // Щипок начинается только разведёнными пальцами: два касания
      // рядом — не жест смены размера шрифта.
      if (_startDist > 20) {
        setState(() => _pinching = true);
      }
    } else if (_pts.length > 2) {
      // Ладонь/три пальца — не щипок: масштаб не меняется, скролл
      // разблокируется.
      if (_pinching) setState(() => _pinching = false);
    }
  }

  void _move(PointerMoveEvent e) {
    if (!_pts.containsKey(e.pointer)) return;
    _ptLastSeen[e.pointer] = DateTime.now();
    _pts[e.pointer] = e.position;
    _pruneStalePointers(DateTime.now());
    if (_pinching && _pts.length == 2 && _startDist > 20) {
      settings.setFontSize(
        (_startSize * (_dist() / _startDist)).clamp(12.0, 30.0),
      );
    }
  }

  void _up(PointerEvent e) {
    // Отмена касания (системный жест, перехват долгого нажатия):
    // состояние щипка сбрасывается ЦЕЛИКОМ — иначе «мёртвый» указатель
    // залипает в _pts до перезапуска приложения (U1-chat-pinch).
    if (e is PointerCancelEvent) {
      _resetPinchState();
      return;
    }
    _pts.remove(e.pointer);
    _ptLastSeen.remove(e.pointer);
    if (_pinching && _pts.length < 2) {
      setState(() => _pinching = false);
      settings.saveNow();
    }
  }

  /// Полный сброс состояния щипка: очищает карту указателей и метки
  /// их активности; если щипок был активен — выключает его
  /// (с перестроением физики списка и сохранением настроек).
  void _resetPinchState() {
    _pts.clear();
    _ptLastSeen.clear();
    if (_pinching) {
      _pinching = false;
      if (mounted) setState(() {});
      settings.saveNow();
    }
  }

  /// Удаляет указатели, по которым давно не было событий: их
  /// up/cancel потерян («призрачные» указатели). Если после очистки
  /// активный щипок остался меньше чем с двумя пальцами — выключается.
  void _pruneStalePointers(DateTime now) {
    if (_ptLastSeen.isEmpty) return;
    final stale = <int>[];
    _ptLastSeen.forEach((pointer, lastSeen) {
      if (now.difference(lastSeen) > _stalePointerTimeout) {
        stale.add(pointer);
      }
    });
    for (final pointer in stale) {
      _ptLastSeen.remove(pointer);
      _pts.remove(pointer);
    }
    if (_pinching && _pts.length < 2) {
      _pinching = false;
      if (mounted) setState(() {});
      settings.saveNow();
    }
  }

  // ---------- прокрутка ----------

  /// Слушатель ScrollController: в пределах 80 пикселей от нижнего края
  /// пользователь считается «на дне» — автоскролл разрешён; выше —
  /// автоскролл отключается и появляется кнопка «Вниз». setState
  /// вызывается только при изменении значения, чтобы не дёргать
  /// интерфейс на каждый тик прокрутки.
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final atBottom = pos.pixels >= pos.maxScrollExtent - 80;
    if (atBottom != _atBottom) {
      setState(() => _atBottom = atBottom);
    }
    if (atBottom) _hideScrollButton();
    if (pos.pixels <= 80) _hideScrollUpButton();
  }

  /// Слушатель пользовательской прокрутки (UserScrollNotification):
  /// листание вперёд (палец тянется вниз по экрану — список уходит вверх)
  /// блокирует автоскролл; долистывание назад до низа (в пределах
  /// 20 пикселей от maxScrollExtent) снова включает автоскролл.
  bool _onUserScroll(UserScrollNotification notification) {
    switch (notification.direction) {
      case ScrollDirection.forward:
        if (!_userScrolledUp) {
          setState(() => _userScrolledUp = true);
        }
        _pokeScrollButton();
        // Палец вниз — листают вверх по истории к началу:
        // показать стрелку вверх по центру сверху.
        _pokeScrollUpButton();
      case ScrollDirection.reverse:
        if (_userScrolledUp &&
            _scroll.hasClients &&
            _scroll.position.pixels >=
                _scroll.position.maxScrollExtent - 20) {
          setState(() => _userScrolledUp = false);
        }
        _pokeScrollButton();
      case ScrollDirection.idle:
        break;
    }
    return false;
  }

  /// L27: непрерывная прокрутка пальцем (ScrollUpdateNotification с
  /// dragDetails) держит кнопку «Вниз» видимой и отодвигает её
  /// автоскрытие; программный автоскролл стриминга кнопку не будит.
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is UserScrollNotification) {
      return _onUserScroll(notification);
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      _pokeScrollButton();
    }
    return false;
  }

  void _pokeScrollButton() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 80) {
      _hideScrollButton();
      return;
    }
    if (!_scrollBtnVisible && mounted) {
      setState(() => _scrollBtnVisible = true);
    }
    _scrollBtnTimer?.cancel();
    _scrollBtnTimer = Timer(_scrollBtnHideDelay, _hideScrollButton);
  }

  void _hideScrollButton() {
    _scrollBtnTimer?.cancel();
    _scrollBtnTimer = null;
    if (_scrollBtnVisible && mounted) {
      setState(() => _scrollBtnVisible = false);
    }
  }

  void _pokeScrollUpButton() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels <= 80) {
      _hideScrollUpButton();
      return;
    }
    if (!_scrollUpBtnVisible && mounted) {
      setState(() => _scrollUpBtnVisible = true);
    }
    _scrollUpBtnTimer?.cancel();
    _scrollUpBtnTimer = Timer(_scrollBtnHideDelay, _hideScrollUpButton);
  }

  void _hideScrollUpButton() {
    _scrollUpBtnTimer?.cancel();
    _scrollUpBtnTimer = null;
    if (_scrollUpBtnVisible && mounted) {
      setState(() => _scrollUpBtnVisible = false);
    }
  }

  /// Стрелка вверх: в начало чата. Ленивый список: minScrollExtent
  /// всегда 0, анимации хватает; после неё дожимаем до точного 0.
  void _scrollToTop() {
    if (!_scroll.hasClients) return;
    _hideScrollUpButton();
    setState(() => _userScrolledUp = true);
    _scroll
        .animateTo(0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic)
        .then((_) {
      if (mounted && _scroll.hasClients && _scroll.position.pixels > 0) {
        _scroll.jumpTo(0);
      }
    });
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _opened() {
    _atBottom = true;
    _userScrolledUp = false;
    _toEnd();
  }

  void _scheduleUi() {
    if (_uiTimer != null) return;
    _uiTimer = Timer(const Duration(milliseconds: 60), () {
      _uiTimer = null;
      if (!mounted) return;
      setState(() {});
      // Приход новых токенов: если пользователь у дна — держим список
      // прижатым к нижнему краю (после того, как кадр перестроится).
      // Если пользователь листал вверх (_userScrolledUp), автоскролл
      // не выполняется — экран не уносится вниз.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_userScrolledUp) return;
        if (!_atBottom || !_scroll.hasClients) return;
        final pos = _scroll.position;
        final target = pos.maxScrollExtent;
        // Уже у дна и высота не изменилась — не прыгаем: прыжок
        // ради прыжка и есть дёргание. Прыгаем, только когда
        // содержимое реально выросло (новые токены/карточка).
        if ((target - pos.pixels).abs() < 1) {
          _lastAutoScrollExtent = target;
          return;
        }
        if (_lastAutoScrollExtent != null &&
            (target - _lastAutoScrollExtent!).abs() < 1) {
          return;
        }
        _lastAutoScrollExtent = target;
        _scroll.jumpTo(target);
      });
    });
  }

  /// P0: честный режим восстановления истории. Исходные данные не
  /// перезаписываются, пока пользователь не выберет: вернуть читаемые
  /// чаты или начать заново (резервная копия остаётся в любом случае).
  Widget _historyRecoveryBanner(BuildContext context, Palette p) {
    final salvaged = store.salvagedChats.length;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.12),
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'История чатов повреждена и не загрузилась. '
            'Исходные данные сохранены в резервной копии и не '
            'перезаписываются; новые чаты пока не сохраняются.',
            style: TextStyle(fontSize: 13, height: 1.35, color: p.text),
          ),
          Row(
            children: [
              if (salvaged > 0)
                TextButton(
                  onPressed: () =>
                      unawaited(store.restoreSalvagedHistory()),
                  child: Text('Восстановить читаемые ($salvaged)'),
                ),
              TextButton(
                onPressed: () => unawaited(_confirmDiscardHistory(context)),
                child: const Text('Начать заново'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// SQLite-история: честная ошибка миграции/сохранения.
  /// История при этом не потеряна: либо работает исходный JSON,
  /// либо запись заблокирована до восстановления базы.
  Widget _historyErrorBanner(BuildContext context, Palette p) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.12),
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              store.historyError ?? '',
              style: TextStyle(fontSize: 13, height: 1.35, color: p.text),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            tooltip: 'Скрыть',
            onPressed: store.dismissHistoryError,
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDiscardHistory(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Начать с новой истории?'),
        content: const Text(
          'Повреждённая история не будет восстановлена. '
          'Её резервная копия останется на устройстве.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Начать заново'),
          ),
        ],
      ),
    );
    if (ok == true) await store.discardCorruptHistory();
  }

  /// Проверка бюджета и резерв перед платным действием.
  ///
  /// null — журнал недоступен: действие не блокируем молча, но и
  /// резерв не поставлен (экран расходов покажет отсутствие).
  /// Строгий режим при недоступном журнале и заданных лимитах
  /// блокирует честно: гарантировать бюджет без журнала нельзя.
  Future<BudgetGateResult?> _financeGate({
    required String reservationId,
    required String kind,
    required String baseUrl,
    required String modelId,
    String chatId = '',
    int? maxNano,
    bool isAuxiliary = false,
  }) async {
    try {
      final result = await store.financeLedger.reserve(
        reservationId: reservationId,
        kind: kind,
        providerId: _financeProviderId(baseUrl),
        modelId: modelId,
        chatId: chatId,
        maxNano: maxNano,
        isAuxiliary: isAuxiliary,
      );
      if (result.allowed && result.warning.isNotEmpty && mounted) {
        _snack('Бюджет GenTech: ${result.warning}');
      }
      return result;
    } catch (e) {
      try {
        final budgets = await store.financeLedger.budgets();
        if (budgets.strict && budgets.hasAnyLimit) {
          return BudgetGateResult(
            allowed: false,
            blockedReason: 'Журнал расходов недоступен ($e), '
                'строгий бюджет гарантировать нельзя',
          );
        }
      } catch (_) {}
      return null;
    }
  }

  /// Разумный максимум текстового действия из каталога: контекст ×
  /// цена входа + лимит выхода × цена выхода. Нет цен, контекста
  /// или валюты RUB — максимум честно неизвестен (null), а не
  /// выдуманная цифра. Поиск/инструменты добавляют платные раунды
  /// с неизвестным числом — максимум тоже неизвестен.
  int? _financeTextMaxNano(
    CatalogEntry? entry, {
    required String baseUrl,
    required bool searchOrTools,
  }) {
    if (entry == null || searchOrTools) return null;
    final priceIn = entry.priceIn;
    final priceOut = entry.priceOut;
    final context = entry.contextLength;
    if (priceIn == null || priceOut == null || context == null) {
      return null;
    }
    if (!priceIn.isFinite || !priceOut.isFinite || context <= 0) {
      return null;
    }
    final currency = entry.currency.trim().toUpperCase();
    final rubPrices = currency == 'RUB' ||
        (currency.isEmpty &&
            (EndpointPolicy.isPolzaUrl(baseUrl) ||
                EndpointPolicy.isRouterAiUrl(baseUrl)));
    if (!rubPrices) return null;
    final maxOut = entry.maxCompletionTokens ?? context;
    if (maxOut <= 0) return null;
    final rub = (context * priceIn + maxOut * priceOut) / 1000000;
    if (!rub.isFinite || rub < 0) return null;
    return (rub * Money.nanoPerUnit).ceil();
  }

  /// Максимум медиа/аудио-действия — известная оценка каталога в
  /// рублях; неизвестная оценка максимумом не притворяется.
  int? _financeEstimateMaxNano(CostEstimate estimate) {
    final amount = estimate.estimatedUsd;
    if (!estimate.isKnown || amount == null || !amount.isFinite) {
      return null;
    }
    if (estimate.currency.trim().toUpperCase() != 'RUB') return null;
    return Money.nanoFromNum(amount);
  }

  void _snack(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  /// Шторка «Быстрый доступ»: список моделей из пресетов и общих настроек
  /// плюс секция «Тип модели» — ручной override типа активной модели.
  void _openQuickAccess() {
    // U1-settings-guard: фокус снимается до открытия шторки — закрытие
    // клавиатуры не конкурирует с разметкой модального слоя.
    // U1-chat-pinch: щипок сбрасывается, жест не «переезжает» в шторку.
    FocusManager.instance.primaryFocus?.unfocus();
    _resetPinchState();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => QuickAccessSheet(
        onTypeChanged: (_) {
          final id = effectiveConfig().model.trim();
          _resolveType(id, force: true);
          _syncActiveModel(id);
        },
        onOpenCatalog: _openModelCatalog,
      ),
    );
  }

  /// Полный каталог моделей (вход из шторки быстрого доступа; быстрый
  /// выбор из шапки сохраняется). Геометрия остальных экранов не меняется.
  void _openModelCatalog() {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ModelCatalogScreen(),
      ),
    );
  }

  // ---------- голосовой ввод ----------

  Future<void> _toggleMic() async {
    if (speechService.listening.value) {
      await speechService.stop();
      return;
    }
    try {
      await speechService.start(
        localeId: 'ru_RU',
        onText: (text) {
          if (!mounted) return;
          setState(() {
            _input.text = text;
            _input.selection = TextSelection.collapsed(offset: text.length);
          });
        },
        onError: (msg) {
          if (!mounted) return;
          _snack(msg);
        },
      );
    } on SpeechServiceException catch (e) {
      if (mounted) _snack(e.message);
    } catch (_) {
      if (mounted) _snack('Не удалось запустить голосовой ввод');
    }
  }

  // ---------- вложения ----------

  Future<void> _attach() async {
    if (_streaming) return;
    // G2-media-references: в режиме генерации изображения/видео скрепка
    // прикрепляет РЕФЕРЕНСЫ — только изображения (jpg/jpeg/png/webp/gif —
    // A2-8-T-GIF: gif берётся первым кадром) и не больше
    // maxReferenceImages из каталога активной модели. Лимит и типы
    // берутся только из каталога, без списков-исключений. HEIC/HEIF
    // референсом быть не может — честное отклонение с сообщением ДО
    // отправки (A2-8).
    final effType = _effectiveModelType;
    final maxRefs =
        (effType == ModelTypes.image || effType == ModelTypes.video)
            ? (_activeModel.current.maxReferenceImages ?? 0)
            : 0;
    try {
      final res = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (!mounted) return;
      if (res == null) return;
      var fresh =
          res.files.where((f) => f.path != null && f.path!.isNotEmpty).toList();
      if (fresh.isEmpty) {
        _snack('Файлы недоступны для чтения');
        return;
      }
      if (maxRefs > 0) {
        final sel = selectMediaReferenceFiles(
          paths: <String>[for (final f in fresh) f.path!],
          currentCount: _attachments.length,
          maxReferenceImages: maxRefs,
        );
        if (sel.accepted.isEmpty) {
          if (sel.limitAlreadyReached) {
            _snack('Максимум референсов для этой модели: $maxRefs');
          } else {
            // A2-8-T-GIF: честное отклонение с сообщением ДО отправки.
            _snack('Референсы — изображения jpg, jpeg, png, webp, gif '
                '(берётся первый кадр); HEIC/HEIF не поддерживаются');
          }
          return;
        }
        if (sel.rejectedOverLimit > 0) {
          _snack('Максимум референсов для этой модели: $maxRefs — '
              'лишние файлы не добавлены');
        } else if (sel.rejectedWrongType > 0) {
          _snack('Часть файлов пропущена: референсы — изображения '
              'jpg, jpeg, png, webp, gif (первый кадр); '
              'HEIC/HEIF не поддерживаются');
        }
        final accepted = Set<String>.of(sel.accepted);
        fresh = fresh.where((f) => accepted.contains(f.path!)).toList();
      }
      // Каждое вложение проходит обработку: изображения сжимаются
      // в изоляте, статус виден в чипе вложения.
      final drafts = <AttachmentDraft>[
        for (final f in fresh) AttachmentDraft(file: File(f.path!)),
      ];
      setState(() => _attachments.addAll(drafts));
      for (final d in drafts) {
        final done = await processAttachment(d);
        if (!mounted) return;
        final i = _attachments.indexOf(d);
        if (i < 0) continue;
        setState(() => _attachments[i] = done);
        final st = done.status;
        if (st == AttachmentStatus.failed || st == AttachmentStatus.tooLarge) {
          _snack(done.error ?? 'Не удалось обработать файл');
        } else if (done.truncationNotice != null) {
          _snack(done.truncationNotice!);
        } else if (done.documentExtraction?.document?.truncationNotice !=
            null) {
          _snack(done.documentExtraction!.document!.truncationNotice!);
        } else if (done.documentExtraction?.failureShort ==
            'скан без текста') {
          // Скан-PDF не распознаём (решение Tedd 2026-12-24): честная
          // подсказка пользователю вместо молчаливого «не читается».
          _snack(
            'Скан без текстового слоя: распознайте в приложении-сканере '
            'и пришлите текстовый PDF или страницы картинками',
          );
        }
      }
    } catch (_) {
      if (mounted) _snack('Не удалось открыть выбор файлов');
    }
  }

  // ---------- уровень размышлений ----------

  /// Циклическая смена уровня размышлений только по уровням, которые
  /// перечислил каталог активной модели, в исходном порядке каталога.
  /// Если модель заявляет размышления, но каталог не перечисляет уровни —
  /// уровни не выставляются: уровень не меняется, показывается короткое
  /// уведомление (капсула в панели ввода остаётся неактивной).
  void _cycleReasoning() {
    final caps = _activeModel.current;
    // L12-routerai-reasoning-toggle: тумблер RouterAI вкл/выкл.
    if (caps.reasoningToggle) {
      HapticFeedback.lightImpact();
      final on = ReasoningToggle.isOn(settings.reasoningLevel);
      settings.setReasoningLevel(ReasoningToggle.effortFor(!on));
      return;
    }
    if (!caps.reasoning) {
      settings.setReasoningLevel(ReasoningLevel.off.id);
      return;
    }
    final allowed = caps.reasoningLevels;
    if (allowed.isEmpty) {
      // Каталог заявил размышления, но не перечислил уровни:
      // ничего не выдумываем.
      _snack('У этой модели нет размышлений');
      return;
    }
    HapticFeedback.lightImpact();
    final current = settings.reasoningLevel.trim().toLowerCase();
    var idx = -1;
    for (var i = 0; i < allowed.length; i++) {
      if (allowed[i].trim().toLowerCase() == current) {
        idx = i;
        break;
      }
    }
    final next = allowed[(idx + 1) % allowed.length];
    // Значение каталога сохраняется КАК ЕСТЬ: 'none' не превращается
    // в 'off' (иначе блок reasoning не отправился бы вовсе).
    settings.setReasoningLevel(next);
  }

  // ---------- отправка ----------

  /// L41: отправка захватывает контекст запроса в момент нажатия:
  /// чат, подключение/модель, возможности модели, вложения,
  /// инструмент и медиа-параметры. Дальше пользователь свободно
  /// уходит в другой чат или создаёт новый — генерация живёт в
  /// своём чате, ответ и стоимость не перетекают в чужой.
  Future<void> _send() async {
    final txt = _input.text.trim();
    final hasReady =
        _attachments.any((a) => a.status == AttachmentStatus.ready);
    if ((txt.isEmpty && !hasReady) || _streaming) return;
    if (_attachments.any((a) => a.isBusy)) return;
    final cfg = effectiveConfig();
    if (cfg.apiKey.isEmpty) {
      _snack('Создайте и выберите профиль модели в настройках');
      return;
    }
    final target = _chatForGeneration();
    // Контекст модели — по полному чату: догрузить сообщения,
    // если чат был открыт из ленивых метаданных.
    await store.ensureChatLoaded(target);
    if (_visibleChatId.isEmpty) _visibleChatId = target.id;
    final gen = _beginGeneration(target, 'text', () {});
    try {
      await _sendCaptured(
        txt,
        target: target,
        cfg: cfg,
        caps: _activeModel.current,
        attachmentsSnapshot: List<AttachmentDraft>.of(_attachments),
        toolSnapshot: selectedChatTool.value,
        aspectRatio: _aspectRatio,
        videoDuration: _videoDuration,
        mediaResolution: _mediaResolution,
        mediaQuality: _mediaQuality,
        mediaSeed: _mediaSeed,
      );
    } finally {
      _endGeneration(target, gen);
    }
  }

  Future<void> _sendCaptured(
    String txt, {
    required Chat target,
    required EffectiveConfig cfg,
    required ActiveModelCapabilities caps,
    required List<AttachmentDraft> attachmentsSnapshot,
    required ChatTool? toolSnapshot,
    required String aspectRatio,
    required int? videoDuration,
    required String? mediaResolution,
    required String? mediaQuality,
    required int? mediaSeed,
  }) async {
    // L42: поиск фиксируется на момент отправки, а не продолжения.
    final searchEnabledAtSend = chatSearch.enabled;
    final searchModeAtSend = settings.searchMode;
    final searchToolModelAtSend = settings.searchToolModel;
    final webSearchSupportedAtSend = settings.webSearchSupported;
    final reasoningLevelAtSend = settings.reasoningLevel;
    final modelId = cfg.model.trim();
    String genType;
    try {
      genType = await ModelTypeOverrideStore.instance.resolveType(modelId);
    } catch (_) {
      if (!mounted) return;
      await _addGenErrorBubble(
        'Не удалось определить тип модели по каталогу. '
        'Обновите каталог и повторите запрос.',
        target,
      );
      return;
    }
    if (!mounted) return;

    // L1-tts-send: аудио-типы каталога (tts/stt) имеют реальные
    // аудио-маршруты (R-AUDIO-1) и отправляются ДО guard'а R6:
    // tts — озвучка (POST /audio/speech с голосом/форматом из панели),
    // stt — распознавание речи (POST /audio/transcriptions).
    final audioRoute = audioSendRouteFor(genType);
    // L41: медиа/аудио — одна генерация на приложение (общий
    // GenerationService), текстовые стримы параллельны. Второй
    // медиа-запрос не блокирует навигацию и не теряется:
    // черновик остаётся, честное сообщение объясняет.
    if (genType != ModelTypes.text && _mediaBusyElsewhere(target.id)) {
      _snack('В другом чате идёт генерация — дождитесь её '
          'завершения для медиа-запроса. Текстовые чаты работают '
          'параллельно.');
      return;
    }
    if (audioRoute == ModelTypes.tts) {
      await _sendAudioSpeech(txt,
          target: target, cfgSnapshot: cfg, attachmentsSnapshot: attachmentsSnapshot);
      return;
    }
    if (audioRoute == ModelTypes.stt) {
      await _sendAudioTranscription(txt,
          target: target, cfgSnapshot: cfg, attachmentsSnapshot: attachmentsSnapshot);
      return;
    }

    // R6-audio-robustness-3, п.1: служебные типы каталога (music,
    // embedding, classification и прочие) не маскируются под текст.
    // Без явного ручного override типа отправка блокируется с понятной
    // ошибкой; осознанный override пользователя сохраняет прежнее
    // поведение. L1-tts-send: tts/stt выше ушли в аудио-маршруты —
    // guard остался только для по-настоящему неподдерживаемых типов.
    final manualTypeOverride = await _typeOverrideFor(modelId);
    if (manualTypeOverride == null && _unsupportedCatalogType(genType)) {
      await _addGenErrorBubble(unsupportedChatTypeMessage(genType), target);
      return;
    }

    if (genType == ModelTypes.image) {
      if (!await _validateGenParams(
        modelId,
        isVideo: false,
        aspectRatio: aspectRatio,
      )) {
        return;
      }
      await _sendImage(txt,
          target: target,
          cfgSnapshot: cfg,
          capsSnapshot: caps,
          attachmentsSnapshot: attachmentsSnapshot,
          aspectRatio: aspectRatio,
          mediaResolution: mediaResolution,
          mediaQuality: mediaQuality,
          mediaSeed: mediaSeed);
      return;
    }
    if (genType == ModelTypes.video) {
      if (!await _validateGenParams(
        modelId,
        isVideo: true,
        aspectRatio: aspectRatio,
        duration: videoDuration,
      )) {
        return;
      }
      await _sendVideo(txt,
          target: target,
          cfgSnapshot: cfg,
          capsSnapshot: caps,
          attachmentsSnapshot: attachmentsSnapshot,
          aspectRatio: aspectRatio,
          videoDuration: videoDuration,
          mediaResolution: mediaResolution,
          mediaQuality: mediaQuality,
          mediaSeed: mediaSeed);
      return;
    }
    if (genType != ModelTypes.text) {
      await _addGenErrorBubble(
        'Не удалось определить тип модели по каталогу. '
        'Обновите каталог и повторите запрос.',
        target,
      );
      return;
    }

    final picked = <PickedFileRef>[
      for (final a in attachmentsSnapshot)
        if (a.status == AttachmentStatus.ready)
          PickedFileRef(
            attachmentName(a.file.path),
            a.file.path,
            documentExtraction: a.documentExtraction,
          ),
    ];
    // L21-инструменты: скрипт плюсика добавляется к заданию для
    // модели, в видимом сообщении остаётся текст пользователя.
    // L34-file-card: в обычном чате запрос файла («сделай PDF про…»,
    // «подготовь готовый файл…») приложение улавливает правилами и
    // ведёт тем же пайплайном «Создание документа», запоминая формат
    // для карточки готового файла. Явно выбранный инструмент,
    // вложения и медиа-модели не перехватываются: медиа-маршруты
    // ушли выше по _send, здесь уже только текстовая модель.
    // Сомнение правил = обычный ответ, страховка — кнопка «Сделать
    // файлом» под ним.
    final explicitTool = toolSnapshot;
    final fileIntent = explicitTool == null
        ? detectFileIntent(txt, hasAttachments: picked.isNotEmpty)
        : null;
    final tool = explicitTool ??
        (fileIntent == null
            ? null
            : kChatTools.firstWhere((t) => t.id == 'create_document'));
    var requestedFileFormat = fileIntent?.format ??
        (explicitTool?.id == 'create_document'
            ? detectRequestedFileFormat(txt, explicitOnly: true)
            : null);
    // L60: тип содержимого и длина. Явный инструмент — запомненные
    // чипы; обычный запрос файла («сделай пдф про…») — тип из
    // запроса (по умолчанию документ) и длина «Обычно», без
    // лишних нажатий. Тип отделён от формата сохранения.
    final isDocumentTool = tool?.id == 'create_document';
    final documentContentType = !isDocumentTool
        ? ''
        : explicitTool != null
            ? (DocumentContentType.fromId(settings.documentContentType) ??
                    DocumentContentType.document)
                .id
            : (fileIntent?.contentType ?? 'document');
    final documentLength = !isDocumentTool
        ? ''
        : explicitTool != null
            ? DocumentLength.fromId(settings.documentLength).id
            : DocumentLength.normal.id;
    // L62: выбранный тип сам задаёт формат готового файла, если
    // словами другой не назван: документ — PDF, презентация —
    // PPTX, таблица — CSV, HTML — HTML, код — файл с расширением.
    // Раньше тип «Документ» из автосборки выпадал: карточка
    // «Файл ещё не собран» и ручная кнопка (живой тест #1082).
    if (requestedFileFormat == null &&
        explicitTool?.id == 'create_document') {
      requestedFileFormat = documentTypeDefaultFileFormat(
        DocumentContentType.fromId(documentContentType) ??
            DocumentContentType.document,
      );
    }
    var apiTxt = tool == null
        ? txt
        : isDocumentTool
            ? '${buildDocumentInstruction(
                DocumentContentType.fromId(documentContentType) ??
                    DocumentContentType.document,
                DocumentLength.fromId(documentLength),
              )}\n\nЗадание пользователя: $txt'
            : tool.applyTo(txt);
    if (requestedFileFormat != null && tool?.id == 'create_document') {
      // Модель пишет содержание, файл собирает приложение: никаких
      // фейковых ссылок на скачивание и обещаний DOCX/XLSX.
      apiTxt = '$apiTxt${fileIntentInstructionNote(
        requestedFileFormat,
        contentType: documentContentType,
      )}';
    }
    // L24-link-local-fetch: выжимка сначала читает страницу локально
    // с телефона (редиректы share.google провайдерский fetch не
    // проходит — живой тест #954). Успешно прочитанное уходит текстом
    // в задание и провайдерский fetch за него не платится; не
    // прочиталось локально — остаётся прежний провайдерский fallback.
    var localPlan = const LinkSummaryLocalPlan(
      promptSuffix: '',
      providerFetchUrls: <String>[],
    );
    final toolUrls =
        (tool?.needsFetch ?? false) ? extractChatToolUrls(txt) : const <String>[];
    if (tool?.id == 'link_summary' && toolUrls.isNotEmpty) {
      if (store.current?.id == target.id) _snack('Читаю страницу…');
      try {
        final results = await LocalPageFetcher().fetchAll(toolUrls);
        final plan = planLinkSummaryLocalFetch(results);
        localPlan = LinkSummaryLocalPlan(
          promptSuffix: plan.promptSuffix,
          // Ссылки сверх локального лимита не теряем: им остаётся
          // провайдерский web_fetch.
          providerFetchUrls: <String>[
            ...plan.providerFetchUrls,
            ...toolUrls.skip(3),
          ],
        );
        apiTxt = '$apiTxt${localPlan.promptSuffix}';
      } catch (_) {
        // Локальное чтение не должно ломать отправку: fallback ниже
        // оставит провайдерский web_fetch по всем ссылкам.
        localPlan = LinkSummaryLocalPlan(
          promptSuffix: '',
          providerFetchUrls: toolUrls,
        );
      }
      if (!mounted) return;
    }
    // L25/L26-research-sources: исследование дополняется
    // первоисточниками открытых баз (arXiv/OpenAlex/Semantic
    // Scholar, Europe PMC, ClinicalTrials.gov, openFDA). Какие
    // базы нужны теме, решает сама модель коротким роутер-вызовом
    // (решение Tedd 2026-12-24: чипы-переключатели убраны,
    // пользователь может отключить нужное, а вызовы к базам
    // бесплатны); тот же вызов даёт английский запрос. Usage
    // роутера уходит в стоимость сообщения. Сбой роутера или баз
    // отправку не ломает: fallback наука+медицина, дальше обычный
    // веб-поиск провайдера.
    Map<String, dynamic>? preliminaryUsage;
    // L62: научные базы — и при создании документа любого типа,
    // и когда поиск выключен (Tedd, живой тест #1082): тот же
    // роутер-модель выбирает базы по теме, пустой выбор — без
    // баз, usage роутера уходит в стоимость сообщения как в
    // исследовании. Обычный чат без инструмента документа и
    // глубокое исследование не меняются.
    // Журнал: роутер — отдельная платная операция вспомогательной
    // модели со своим резервом и лимитом. Строгий бюджет может
    // запретить именно роутер: тогда базы пропускаются честно, а
    // основной ответ не блокируется чужим лимитом.
    final routerActionId = newId();
    var routerAllowed = true;
    if ((tool?.id == 'deep_research' || isDocumentTool) &&
        txt.trim().isNotEmpty) {
      CatalogEntry? routerEntry;
      try {
        routerEntry = await providerCatalog.lookup(
          _catalogConnectionIdFor(cfg.baseUrl),
          cfg.model.trim(),
        );
      } catch (_) {}
      final gate = await _financeGate(
        reservationId: '$routerActionId:reserve',
        kind: FinanceKind.router,
        baseUrl: cfg.baseUrl,
        modelId: cfg.model.trim(),
        chatId: target.id,
        maxNano: _financeTextMaxNano(
          routerEntry,
          baseUrl: cfg.baseUrl,
          searchOrTools: false,
        ),
        isAuxiliary: true,
      );
      if (gate != null && !gate.allowed) {
        routerAllowed = false;
        _snack('Бюджет GenTech: роутер научных баз пропущен. '
            '${gate.blockedReason}');
      }
    }
    if (routerAllowed &&
        (tool?.id == 'deep_research' || isDocumentTool) &&
        txt.trim().isNotEmpty) {
      if (store.current?.id == target.id) _snack('Выбираю источники…');
      try {
        final result = await ResearchSourcesFetcher().fetchForTopic(
          topic: txt,
          documentMode: isDocumentTool,
          onSourcesChosen: (sources) {
            if (!mounted) return;
            if (sources.isEmpty) {
              _snack(isDocumentTool
                  ? 'Источники: без научных баз'
                  : 'Источники: обычный веб-поиск');
            } else {
              final labels = ResearchSourceGroup.values
                  .where(sources.contains)
                  .map(researchSourceGroupLabel)
                  .join(', ');
              _snack('Источники: $labels');
            }
          },
          router: (topic) async {
            final service = ChatService();
            final buffer = StringBuffer();
            Map<String, dynamic>? usage;
            await for (final chunk in service.sendMessage(
              baseUrl: cfg.baseUrl,
              apiKey: cfg.apiKey,
              model: cfg.model,
              messages: <Map<String, dynamic>>[
                <String, dynamic>{
                  'role': 'system',
                  'content': 'Ты роутер источников исследования. По теме '
                      'верни только JSON вида {"query_en": "...", '
                      '"sources": ["science", "medicine"]}. query_en — '
                      'английский поисковый запрос для научных баз; '
                      'если тема уже английская, верни её как есть. '
                      'Сохрани названия препаратов, организмов и '
                      'термины точно. sources выбирай по смыслу темы: '
                      '"science" (arXiv, OpenAlex, Semantic Scholar) и '
                      '"medicine" (Europe PMC/PubMed) — для научных и '
                      'медицинских тем; "trials" (ClinicalTrials.gov) — '
                      'только если тема про клинические испытания, '
                      'препараты или терапию; "drugs" (openFDA: '
                      'инструкции и побочные эффекты) — только если '
                      'назван препарат или вопрос про лекарства, их '
                      'побочные эффекты и инструкции. Для тем без '
                      'научной и медицинской составляющей верни пустой '
                      'список sources. Никакого текста вне JSON.',
                },
                <String, dynamic>{'role': 'user', 'content': topic},
              ],
              stream: false,
              temperature: 0,
              reasoningEffort: 'none',
              toolSuppressSearch: true,
            )) {
              buffer.write(chunk.content);
              if (chunk.usage != null) usage = chunk.usage;
            }
            final raw = buffer.toString().trim();
            if (raw.isEmpty) return null;
            return ResearchRouterReply(raw, usage: usage);
          },
        );
        apiTxt = '$apiTxt${result.promptSuffix}';
        preliminaryUsage = result.translationUsage;
        // Журнал: цена роутера отдельной записью сразу; в стоимость
        // сообщения она по-прежнему входит через preliminaryUsage,
        // а _runCompletion второй раз её не записывает.
        final routerCost = MessageCost.fromUsage(
          result.translationUsage,
          providerCurrency:
              cfg.baseUrl.toLowerCase().contains('routerai.ru')
                  ? 'RUB'
                  : null,
        );
        _financeSettle(
          entries: <FinanceEntry>[
            UsageCost.entryFromMessageCost(
              id: '$routerActionId:router',
              kind: FinanceKind.router,
              cost: routerCost,
              providerId: _financeProviderId(cfg.baseUrl),
              modelId: cfg.model.trim(),
              chatId: target.id,
              isAuxiliary: true,
              note: 'выбор научных баз',
            ),
          ],
          reservationId: '$routerActionId:reserve',
          fullyKnown: routerCost?.cost != null,
        );
      } catch (_) {
        // Базы — дополнение, а не условие отправки. Резерв роутера
        // при сбое после отправки не освобождается сам: провайдер
        // мог списать, запись честно неизвестна.
        _financeSettle(
          entries: <FinanceEntry>[
            UsageCost.entryFromMessageCost(
              id: '$routerActionId:router',
              kind: FinanceKind.router,
              cost: null,
              providerId: _financeProviderId(cfg.baseUrl),
              modelId: cfg.model.trim(),
              chatId: target.id,
              isAuxiliary: true,
              note: 'роутер не ответил, цена неизвестна',
            ),
          ],
          reservationId: '$routerActionId:reserve',
          fullyKnown: false,
        );
      }
      if (!mounted) return;
    }
    dynamic apiContent;
    try {
      apiContent = await ChatService.buildUserContent(apiTxt, picked);
    } catch (_) {
      apiContent = apiTxt;
    }
    if (!mounted) return;

    // L41: чат запроса захвачен при отправке, а не текущий.
    final chat = target;
    final shown = txt.isEmpty
        ? 'Вложения: ${picked.map((f) => f.name).join(', ')}'
        : txt;
    // L42: снимок текстового запроса на пользовательском сообщении:
    // «Продолжить» после обрыва несёт инструмент, формат файла,
    // поиск и настройки именно этого запроса, а не текущие.
    final requestContext = TextRequestContext(
      chatToolId: tool?.id ?? '',
      requestedFileFormat: requestedFileFormat ?? '',
      documentContentType: documentContentType,
      documentLength: documentLength,
      apiText: apiTxt,
      searchEnabled: searchEnabledAtSend,
      searchMode: searchModeAtSend,
      searchToolModel: searchToolModelAtSend,
      webSearchSupported: webSearchSupportedAtSend,
      reasoningLevel: reasoningLevelAtSend,
      systemPrompt: cfg.systemPrompt,
      temperature: cfg.temperature,
      stream: cfg.stream,
      toolNeedsFetch: tool?.id == 'link_summary'
          ? localPlan.needsProviderFetch
          : (tool?.needsFetch ?? false),
      toolSuppressSearch: tool?.suppressSearch ?? false,
      toolFetchUrls:
          tool?.id == 'link_summary' ? localPlan.providerFetchUrls : toolUrls,
      attachments: <ContinuationAttachment>[
        for (final f in picked)
          ContinuationAttachment(name: f.name, path: f.path),
      ],
      preliminaryUsage: preliminaryUsage,
      capsReasoning: caps.reasoning,
      capsReasoningLevels: caps.reasoningLevels,
      capsReasoningDefault: caps.reasoningDefault,
      capsReasoningToggle: caps.reasoningToggle,
      capsSupportsNativeSearch: caps.supportsNativeSearch,
    );
    chat.messages.add(ChatMessage(
      id: newId(),
      role: 'user',
      content: shown,
      generationSnapshot: GenerationSnapshot(
        route: ModelTypes.text,
        modelId: cfg.model.trim(),
        connectionId: ModelTypeOverrideStore.resolveConnectionId(
              baseUrl: cfg.baseUrl,
              apiKey: cfg.apiKey,
            ) ??
            '',
        connectionBaseUrl: cfg.baseUrl,
        prompt: txt,
        parameters: requestContext.toParameters(),
      ),
    ));
    if (chat.title == 'Новый чат') {
      chat.title = shown.length > 40 ? '${shown.substring(0, 40)}…' : shown;
    }
    // L41: очищаем ввод/вложения/инструмент только видимого чата;
    // если пользователь уже в другом чате, чистится черновик
    // чата запроса, чужой черновик не трогается.
    if (_visibleChatId == chat.id) {
      _input.clear();
      _attachments.clear();
      if (shouldResetChatToolAfterSend(tool)) {
        selectedChatTool.value = null;
      }
      _atBottom = true;
      _userScrolledUp = false;
      if (mounted) setState(() {});
    } else {
      _drafts[chat.id] = '';
      _draftAttachments[chat.id] = <AttachmentDraft>[];
      if (shouldResetChatToolAfterSend(tool)) {
        _draftTools[chat.id] = null;
      }
    }
    final reply = await _runCompletion(
      chat,
      userApiContent: apiContent,
      // L24: провайдерский fetch нужен только ссылкам, которые не
      // прочитались локально; у остальных инструментов — как раньше.
      toolNeedsFetch: tool?.id == 'link_summary'
          ? localPlan.needsProviderFetch
          : (tool?.needsFetch ?? false),
      toolSuppressSearch: tool?.suppressSearch ?? false,
      toolFetchUrls:
          tool?.id == 'link_summary' ? localPlan.providerFetchUrls : toolUrls,
      preliminaryUsage: preliminaryUsage,
      chatToolId: tool?.id ?? '',
      requestedFileFormat: requestedFileFormat ?? '',
      documentContentType: documentContentType,
      documentLength: documentLength,
      cfgSnapshot: cfg,
      capsSnapshot: caps,
      requestContext: requestContext,
    );
    // L34: документ с запрошенным форматом — приложение само
    // собирает файл локально и кладёт карточку под ответ, ещё до
    // авто-открытия Canvas: вернувшись из Canvas, пользователь
    // видит готовый файл в чате. Уточнение/ошибка/прерывание
    // карточки не дают (reply == null или маркер в тексте).
    if (reply != null && requestedFileFormat != null) {
      await _maybeGenerateRequestedFile(chat, reply, requestedFileFormat);
    } else if (reply != null &&
        explicitTool?.id == 'create_document' &&
        documentContentType.isNotEmpty) {
      // L62: любой тип сам по себе файловый, включая документ:
      // карточка в родном формате типа сразу, без ручной кнопки.
      await _maybeGenerateRequestedFile(
        chat,
        reply,
        documentTypeDefaultFileFormat(
          DocumentContentType.fromId(documentContentType) ??
              DocumentContentType.document,
        ),
      );
    }
    // «Создание документа»: готовый документ сам открывается в
    // Canvas по завершении именно этого запроса, даже короткий.
    // Ушёл в другой чат или на другой экран, пока модель писала, —
    // не дёргаем: под ответом останется кнопка «В Canvas».
    // Ошибка/прерывание дают reply == null, уточняющий вопрос
    // отсекает shouldAutoOpenCanvas по маркеру скрипта.
    if (reply != null &&
        shouldAutoOpenCanvas(
          opensCanvas: tool?.opensCanvas ?? false,
          success: true,
          sameChat: mounted &&
              store.current?.id == chat.id &&
              (ModalRoute.of(context)?.isCurrent ?? true),
          content: reply.content,
        )) {
      await _openCanvas(chat, reply);
    }
  }

  /// Текущий тип-переопределение модели (null — «Авто»); пишется в снимок.
  Future<String?> _typeOverrideFor(String modelId) async {
    try {
      return await ModelTypeOverrideStore.instance
          .loadOverride(modelId, identity: activeModelIdentity());
    } catch (_) {
      return null;
    }
  }

  /// Идентификатор активного подключения по той же логике, что
  /// GenerationService._connectionIdFor; пишется в снимок запроса и
  /// сравнивается при повторе.
  String? _snapshotConnectionId() {
    final cfg = effectiveConfig();
    return ModelTypeOverrideStore.resolveConnectionId(
      baseUrl: cfg.baseUrl,
      apiKey: cfg.apiKey,
    );
  }

  /// Восстанавливает подключение из снимка. Возвращает null, если
  /// подключение сменилось и восстановить его нельзя (тогда повтор
  /// показывает понятную ошибку, а не молча уходит в текстовый чат).
  _RetryConn? _retryConnFor(GenerationSnapshot snap) {
    final cfg = effectiveConfig();
    final snapId = snap.connectionId.trim();
    final curId = _snapshotConnectionId();
    final model = snap.modelId.trim().isNotEmpty
        ? snap.modelId.trim()
        : cfg.model.trim();

    // Снимок без id подключения (совместимость) либо совпадение с текущим:
    // используем текущие адрес и ключ.
    if (snapId.isEmpty || snapId == curId) {
      if (cfg.apiKey.trim().isEmpty) return null;
      return _RetryConn(
        baseUrl: cfg.baseUrl.trim(),
        apiKey: cfg.apiKey.trim(),
        model: model,
      );
    }

    // Подключение из снимка отличается от текущего — восстанавливаем его.
    // Polza OAuth восстанавливается независимо от активного пресета.
    if (snapId == 'polza') {
      final token =
          polzaAuth.isAuthenticated ? polzaAuth.accessToken.trim() : '';
      if (token.isEmpty) return null;
      return _RetryConn(
        baseUrl: PolzaAuthService.polzaBaseUrl,
        apiKey: token,
        model: model,
      );
    }
    // Прочие подключения (пресет/global/routerai) при смене недоступны.
    return null;
  }

  /// Понятный текст ошибки, когда подключение из снимка восстановить нельзя.
  String _retryConnectionError(GenerationSnapshot snap) {
    final id = snap.connectionId.trim();
    if (id == 'polza') {
      return 'Сессия Polza истекла. Войдите заново и повторите запрос.';
    }
    return 'Подключение, использованное для этого запроса, больше недоступно. '
        'Выберите его в настройках и повторите.';
  }

  /// Идентификатор подключения для поиска записи каталога по [baseUrl].
  /// Для Polza достаточно адреса; для остальных — текущее подключение.
  String _catalogConnectionIdFor(String baseUrl) {
    // L49-B8: каталог (цены, голоса, параметры) — подключения
    // именно этого адреса: RouterAI не читается из каталога Polza
    // и наоборот. Пресет с совпавшим маршрутом — его каталог.
    if (EndpointPolicy.isPolzaUrl(baseUrl) ||
        EndpointPolicy.isRouterAiUrl(baseUrl)) {
      final snapshot = _snapshotConnectionId();
      final activePreset = presets.active;
      if (snapshot != null &&
          snapshot.startsWith('preset:') &&
          activePreset != null &&
          providerIdForBaseUrl(activePreset.baseUrl,
                  explicit: activePreset.providerId) ==
              providerIdForBaseUrl(baseUrl)) {
        return snapshot;
      }
      return EndpointPolicy.isPolzaUrl(baseUrl) ? 'polza' : 'routerai';
    }
    return _snapshotConnectionId() ?? 'global';
  }

  /// `mediaParams` записи каталога для модели: сырые цены и условия
  /// тиров (resolution, has_video, duration и т.п.).
  Future<Map<String, dynamic>?> _mediaParamsForModel(
    String modelId, {
    String baseUrl = '',
  }) async {
    final id = modelId.trim();
    if (id.isEmpty) return null;
    try {
      final entry = await providerCatalog.lookup(
        _catalogConnectionIdFor(baseUrl),
        id,
      );
      final media = entry.mediaParams;
      if (media.isEmpty) return null;
      return <String, dynamic>{...media};
    } catch (_) {
      return null;
    }
  }

  /// Оценка с учётом сырых цен каталога и фактического выбора пользователя
  /// (resolution/duration/hasVideo), а не дефолта «наугад».
  Future<CostEstimate> _estimateWithCatalog({
    required String modelId,
    required String prompt,
    required Map<String, dynamic> parameters,
    required bool isVideo,
    String baseUrl = '',
  }) async {
    final media = await _mediaParamsForModel(modelId, baseUrl: baseUrl);
    final rawResolution = parameters[ParamKeys.resolution];
    final resolution = rawResolution?.toString().trim() ?? '';
    final rawDuration = parameters[ParamKeys.duration];
    int? duration;
    if (rawDuration is int) {
      duration = rawDuration;
    } else if (rawDuration is num) {
      duration = rawDuration.round();
    } else if (rawDuration is String) {
      duration = int.tryParse(rawDuration.trim());
    }
    return CostEstimator.estimate(
      modelId: modelId,
      prompt: prompt,
      mediaParams: media,
      resolution: resolution.isEmpty ? null : resolution,
      durationSeconds: duration,
      hasVideo: isVideo,
    );
  }

  /// A2-8-T-REFS: собирает референсы из готовых вложений — data-URI
  /// для тела запроса (не более [maxRefs]) и ЛОКАЛЬНЫЕ ПУТИ тех же
  /// файлов для снимка/записи повтора (base64 в хранилище не попадает;
  /// повтор перекодирует пути обратно в data-URI). Неготовые,
  /// нечитаемые и не-изображения пропускаются.
  Future<(List<String>, List<String>)> _mediaReferenceSelection(
    int maxRefs, [
    List<AttachmentDraft>? attachments,
  ]) async {
    final uris = <String>[];
    final paths = <String>[];
    if (maxRefs <= 0) return (uris, paths);
    for (final a in attachments ?? _attachments) {
      if (uris.length >= maxRefs) break;
      if (a.status != AttachmentStatus.ready) continue;
      final uri = await mediaReferenceDataUri(a.file);
      if (uri == null) continue;
      uris.add(uri);
      paths.add(a.file.path);
    }
    return (uris, paths);
  }

  /// A2-8-T-REFS: предупреждение «повтор без референсов» ДО отправки.
  /// Снимок/запись повтора хранит пути референсов ('images_paths');
  /// если ни один файл недоступен, пользователь получает явное
  /// предупреждение — молчаливого text-to-image нет.
  void _warnRetryWithoutRefs(Map<String, dynamic> parameters) {
    final raw = parameters['images_paths'];
    if (raw is! List || raw.isEmpty) return;
    final anyAvailable = raw.any((p) {
      final s = p?.toString() ?? '';
      return s.isNotEmpty && File(s).existsSync();
    });
    if (anyAvailable) return;
    _snack('Повтор без референсов: исходные изображения недоступны — '
        'генерация выполнится только по промпту.');
  }

  /// A2-8-T-REFS: то же предупреждение для явного «Повторить» на
  /// карточке «Генерация прервана» (kind 'image_sync'): пути читаются
  /// из записи ActiveJobsStore ДО отправки нового запроса.
  Future<void> _warnSyncRetryWithoutRefs(String jobId) async {
    try {
      for (final r in await ActiveJobsStore.instance.loadAll()) {
        if (r.jobId.trim() != jobId.trim()) continue;
        if (r.kind == AsyncJobRecord.kindImageSync) {
          _warnRetryWithoutRefs(r.parameters);
        }
        return;
      }
    } catch (_) {
      // Хранилище недоступно — предупреждение не критично.
    }
  }

  /// Генерация изображения: результат попадает в чат как сообщение
  /// ассистента с markdown-ссылкой на изображение.
  Future<void> _sendImage(
    String txt, {
    Chat? target,
    EffectiveConfig? cfgSnapshot,
    ActiveModelCapabilities? capsSnapshot,
    List<AttachmentDraft>? attachmentsSnapshot,
    String? aspectRatio,
    String? mediaResolution,
    String? mediaQuality,
    int? mediaSeed,
  }) async {
    if (txt.isEmpty) {
      _snack('Опишите изображение');
      return;
    }
    // L6a: чат получает активную модель (Flux Klein и т.п.) — переход
    // в этот чат из истории восстановит её.
    final chat = _chatForGeneration(target);
    await store.ensureChatLoaded(chat);
    final cfg = cfgSnapshot ?? effectiveConfig();
    final modelId = cfg.model.trim();
    final ratio = (aspectRatio ?? _aspectRatio).trim();
    // G2-media-references: готовые вложения кодируются в data-URI
    // (data:<mime>;base64,...) и уходят в params['images'] тела
    // POST /v1/media — не больше maxReferenceImages каталога модели.
  // A2-8-T-GIF: GIF — первым кадром в PNG.
    final caps = capsSnapshot ?? _activeModel.current;
    final maxRefs =
        caps.supportsReferenceImages ? (caps.maxReferenceImages ?? 0) : 0;
    final (refs, refPaths) =
        await _mediaReferenceSelection(maxRefs, attachmentsSnapshot);
    final resolution = mediaResolution ?? _mediaResolution;
    final quality = mediaQuality ?? _mediaQuality;
    final seed = mediaSeed ?? _mediaSeed;
    final params = <String, dynamic>{
      if (ratio.isNotEmpty) ParamKeys.aspectRatio: ratio,
      if ((resolution ?? '').trim().isNotEmpty)
        ParamKeys.resolution: resolution!.trim(),
      if ((quality ?? '').trim().isNotEmpty)
        ParamKeys.quality: quality!.trim(),
      // M1-manual-params-seed: seed задаётся листом «Свои параметры
      // модели» и уходит в input.seed Polza Media API как есть.
      if (seed != null) ParamKeys.seed: seed,
    };
    // A2-8-T-REFS: референсы уходят data-URI в тело запроса, а для
    // повтора сохраняются ЛОКАЛЬНЫМИ ПУТЯМИ — в снимке запроса и
    // in-flight записи ('images_paths'); base64 в хранилище не попадает.
    final requestParams = <String, dynamic>{
      ...params,
      if (refs.isNotEmpty) 'images': refs,
      if (refPaths.isNotEmpty) 'images_paths': refPaths,
    };
    final typeOverride = await _typeOverrideFor(modelId);
    final snap = GenerationSnapshot(
      route: ModelTypes.image,
      modelId: modelId,
      connectionId: _snapshotConnectionId() ?? '',
      connectionBaseUrl: cfg.baseUrl.trim(),
      prompt: txt,
      typeOverride: typeOverride,
      parameters: <String, dynamic>{
        ...params,
        if (refPaths.isNotEmpty) 'images_paths': refPaths,
      },
    );
    chat.messages.add(ChatMessage(
      id: newId(),
      role: 'user',
      content: txt,
      generationSnapshot: snap,
    ));
    if (chat.title == 'Новый чат') {
      chat.title = txt.length > 40 ? '${txt.substring(0, 40)}…' : txt;
    }
    _consumeSentDraft(chat);
    await _generateImage(
      chat: chat,
      prompt: txt,
      conn: _RetryConn(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: modelId,
      ),
      parameters: requestParams,
      snapshot: snap,
    );
  }

  /// Общий путь генерации изображения (используется и при отправке,
  /// и при повторе из снимка).
  Future<void> _generateImage({
    required Chat chat,
    required String prompt,
    required _RetryConn conn,
    required Map<String, dynamic> parameters,
    GenerationSnapshot? snapshot,
  }) async {
    // A2-8-T-REFS: повтор из снимка — если референсы были сохранены,
    // но файлы недоступны, предупреждение ДО отправки.
    _warnRetryWithoutRefs(parameters);
    // L2-image-pending-indicator: карточка ожидания появляется СРАЗУ
    // после отправки промпта (по образцу _generateVideo) — во время
    // генерации картинки (30-60 с у Flux) пользователь видит спиннер
    // «Создание изображения…», а не пустое место. Карточка видна весь
    // период генерации, включая скачивание результата через
    // _toDisplayUri.
    final reply = ChatMessage(
      id: newId(),
      role: 'assistant',
      parts: <MessagePart>[
        PendingPart(
          name: 'Создание изображения',
          jobId: snapshot?.jobId ?? '',
          indeterminate: true,
        ),
      ],
    );
    chat.messages.add(reply);
    _updateGeneration(chat, 'media', () {});
    store.touch(chat);
    if (store.current?.id == chat.id) _toEnd();

    final model = conn.model.trim();
    final rawRatio = parameters[ParamKeys.aspectRatio]?.toString().trim() ?? '';
    final aspectRatio = rawRatio.isNotEmpty ? rawRatio : '1:1';
    final estimate = await _estimateWithCatalog(
      modelId: model,
      prompt: prompt,
      parameters: parameters,
      isVideo: false,
      baseUrl: conn.baseUrl,
    );
    final resumeJobId = snapshot?.jobId.trim() ?? '';
    // Журнал: новая задача — резерв по оценке каталога; опрос уже
    // существующей задачи (resume) нового charge не создаёт и
    // резерв не ставит.
    final financeActionId = newId();
    var financeJobId = resumeJobId;
    if (resumeJobId.isEmpty) {
      final gate = await _financeGate(
        reservationId: '$financeActionId:reserve',
        kind: FinanceKind.image,
        baseUrl: conn.baseUrl,
        modelId: model,
        chatId: chat.id,
        maxNano: _financeEstimateMaxNano(estimate),
      );
      if (gate != null && !gate.allowed) {
        reply.parts.removeWhere((p) => p is PendingPart);
        reply
          ..errorCode = 'budget'
          ..errorText = 'Бюджет GenTech: картинка не отправлена. '
              '${gate.blockedReason}';
        _endGeneration(chat);
        store.touch(chat);
        await store.save();
        return;
      }
    }
    final executor = ImagesApiExecutor(
      aspectRatio: aspectRatio,
      resumeJobId: resumeJobId.isEmpty ? null : resumeJobId,
    );
    _updateGeneration(chat, 'media', executor.cancel);
    final request = GenerationRequest(
      baseUrl: conn.baseUrl,
      apiKey: conn.apiKey,
      model: model,
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': prompt},
      ],
      stream: false,
      parameters: parameters,
      estimatedUsd: estimate.estimatedUsd,
      routeHint: ModelTypes.image,
    );
    GenError? genError;
    // J1-media-cost: фактическая стоимость генерации из usage задачи
    /// (GenCompleted.cost) — приоритетнее предварительной оценки каталога.
    MessageCost? mediaUsageCost;
    final sources = <String>[];
    try {
      await for (final ev in executor.run(request)) {
        if (ev is GenerationDelta) {
          // L2-image-pending-indicator: первый контент (markdown-ссылка
          // на картинку либо текстовый ответ вместо картинки —
          // A5-media-content и A2-8-T-TEXT) снимает карточку ожидания
          // ДО добавления контента — «Создание изображения…» не висит
          // рядом с результатом, дублей нет.
          _clearPendingParts(reply);
          reply.content += ev.content;
          if (snapshot != null) snapshot.jobId = '';
        } else if (ev is SourcesReceived) {
          _mergeSources(sources, ev.sources);
        } else if (ev is GenProgress) {
          if (ev.jobId.isNotEmpty) financeJobId = ev.jobId.trim();
          if (ev.jobId.isNotEmpty && snapshot != null) {
            if (snapshot.jobId.trim() != ev.jobId.trim()) {
              snapshot.jobId = ev.jobId;
              // F1-seedance-restore (как у видео): jobId известен —
              // немедленно сохраняем чат, чтобы повтор после убийства
              // приложения продолжил опрос той же задачи без новой оплаты.
              unawaited(store.save());
            }
          }
          // Прогресс опроса обновляет карточку ожидания. Пока реальный
          // процент от провайдера не пришёл (percent <= 0 и не
          // indeterminate), остаётся неопределённая индикация —
          // «0%» не выдумывается (R6, п.8).
          _updatePending(
            reply,
            jobId: ev.jobId,
            progress: ev.percent,
            indeterminate: ev.indeterminate || ev.percent <= 0,
            debugSnippets: ev.debugSnippets,
            debugLogPath: ev.debugLogPath,
          );
          // I2-image-restore-chat: прогресс персистится по ходу опроса
          // (троттл) — перезапуск показывает свежий процент, а не
          // застывшие 10%.
          _persistPendingProgress(chat, ev.percent);
        } else if (ev is GenCompleted) {
          // J1-media-cost: фактическая стоимость из usage задачи.
          mediaUsageCost = ev.cost;
          if (ev.jobId.isNotEmpty) financeJobId = ev.jobId.trim();
        } else if (ev is GenerationFailure) {
          // F1-retry-resume: различаем две принципиально разные ошибки.
          // 1) Транзиентная сетевая ошибка ОПРОСА
          //    (JobStatusUnknown):
          //    картинка УЖЕ сгенерирована у провайдера, задача жива,
          //    запись не удалена — «Повторить» продолжает опрос ТОЙ ЖЕ
          //    задачи (resumeJobId в ImagesApiExecutor пропускает POST)
          //    без новой генерации и без нового списания.
          // 2) Фатальная ошибка (failed/404/отмена/ошибка создания):
          //    задача мертва на сервере — jobId из снимка убираем,
          //    повтор честно создаёт новую задачу.
          if (snapshot != null) {
            if (ev.error is JobStatusUnknown) {
              if (ev.jobId.isNotEmpty) snapshot.jobId = ev.jobId;
            } else {
              snapshot.jobId = '';
            }
          }
          genError = ev.error;
        }
        _scheduleUi();
      }
    } catch (e) {
      genError = GenErrorMapper.fromException(e);
    }

    _uiTimer?.cancel();
    _uiTimer = null;
    if (genError != null) {
      // L2-image-pending-indicator: карточка ожидания снимается —
      // вместо неё рендерится карточка ошибки (errorCode/errorText).
      reply.parts.removeWhere((p) => p is PendingPart);
      reply
        ..errorCode = genError.code
        ..errorText = GenErrorMapper.detailsOf(genError);
    } else if (reply.content.isEmpty) {
      chat.messages.remove(reply);
    } else {
      // L2-image-pending-indicator: страховка от висячей карточки —
      // в сохранённый чат PendingPart изображений не попадает ни в
      // каком исходе (картинка/текст уже в контенте, стоимость — ниже).
      reply.parts.removeWhere((p) => p is PendingPart);
      // L10-money-format: фактический usage провайдера (из GenCompleted)
      // имеет приоритет над оценкой каталога — оценка это прогноз,
      // а не списание. Если usage не пришёл, строка собирается ИЗ
      // ОЦЕНКИ: она помечается «(оценка)» (isEstimate) и НЕ прибавляется
      // к фактическому итогу чата (факта нет — итог не растёт, R4).
      // Неизвестная оценка не превращается в 1,5 ₽, USD не переводится
      // фиксированным курсом — оценка и списание раздельны.
      MessageCost? lineCost = mediaUsageCost;
      if (lineCost == null) {
        final amount = estimate.estimatedUsd;
        final currency = estimate.currency.trim().toUpperCase();
        if (estimate.isKnown &&
            amount != null &&
            amount.isFinite &&
            currency == 'RUB') {
          lineCost = MessageCost(
            cost: amount,
            currency: 'RUB',
            isEstimate: true,
          );
        }
      }
      if (lineCost != null) {
        reply.parts.add(TextPart('', cost: lineCost));
      }
      // Журнал: факт — подтверждённая запись, оценка каталога —
      // предварительная (в фактический итог не входит, резерв
      // остаётся уточняющимся: провайдер списал неизвестное).
      _financeSettle(
        entries: <FinanceEntry>[
          UsageCost.entryFromMessageCost(
            id: financeJobId.isNotEmpty
                ? 'job:$financeJobId'
                : '$financeActionId:image',
            kind: FinanceKind.image,
            cost: lineCost,
            providerId: _financeProviderId(conn.baseUrl),
            modelId: model,
            chatId: chat.id,
            messageId: reply.id,
            generationId: financeJobId,
          ),
        ],
        reservationId:
            resumeJobId.isEmpty ? '$financeActionId:reserve' : '',
        fullyKnown: lineCost != null &&
            lineCost.cost != null &&
            !lineCost.isEstimate,
      );
    }
    if (genError != null && resumeJobId.isEmpty) {
      // Ошибка/отмена после отправки: резерв не освобождается сам.
      _financeSettle(
        entries: <FinanceEntry>[
          UsageCost.entryFromMessageCost(
            id: financeJobId.isNotEmpty
                ? 'job:$financeJobId'
                : '$financeActionId:image',
            kind: FinanceKind.image,
            cost: mediaUsageCost,
            providerId: _financeProviderId(conn.baseUrl),
            modelId: model,
            chatId: chat.id,
            messageId: reply.id,
            generationId: financeJobId,
            note: 'генерация не завершилась, цена уточняется',
          ),
        ],
        reservationId: '$financeActionId:reserve',
        fullyKnown: false,
      );
    }
    if (genError == null &&
        chat.messages.contains(reply) &&
        sources.isNotEmpty) {
      _attachSourcesToReply(reply, sources);
    }
    if (!mounted) {
      await store.save();
      return;
    }
    _endGeneration(chat);
    store.touch(chat);
    await store.save();
  }

  /// Генерация видео: асинхронная задача с PendingPart и прогрессом.
  Future<void> _sendVideo(
    String txt, {
    Chat? target,
    EffectiveConfig? cfgSnapshot,
    ActiveModelCapabilities? capsSnapshot,
    List<AttachmentDraft>? attachmentsSnapshot,
    String? aspectRatio,
    int? videoDuration,
    String? mediaResolution,
    String? mediaQuality,
    int? mediaSeed,
  }) async {
    if (txt.isEmpty) {
      _snack('Опишите видео');
      return;
    }
    // L6a: чат получает активную модель — переход в этот чат из истории
    // восстановит её.
    final chat = _chatForGeneration(target);
    await store.ensureChatLoaded(chat);
    final cfg = cfgSnapshot ?? effectiveConfig();
    final modelId = cfg.model.trim();
    final ratio = (aspectRatio ?? _aspectRatio).trim();
    // G2-media-references: референсы image-to-video — готовые вложения
    // в data-URI, params['images'] тела POST /v1/media, не больше
    // maxReferenceImages каталога (например, 7 у grok-imagine-video-1-5).
    // A2-8-T-GIF: GIF — первым кадром в PNG.
    final caps = capsSnapshot ?? _activeModel.current;
    final maxRefs =
        caps.supportsReferenceImages ? (caps.maxReferenceImages ?? 0) : 0;
    final (refs, refPaths) =
        await _mediaReferenceSelection(maxRefs, attachmentsSnapshot);
    final duration = videoDuration ?? _videoDuration;
    final resolution = mediaResolution ?? _mediaResolution;
    final quality = mediaQuality ?? _mediaQuality;
    final seed = mediaSeed ?? _mediaSeed;
    final params = <String, dynamic>{
      if (ratio.isNotEmpty) ParamKeys.aspectRatio: ratio,
      if (duration != null) ParamKeys.duration: duration,
      if ((resolution ?? '').trim().isNotEmpty)
        ParamKeys.resolution: resolution!.trim(),
      if ((quality ?? '').trim().isNotEmpty)
        ParamKeys.quality: quality!.trim(),
      // M1-manual-params-seed: seed задаётся листом «Свои параметры
      // модели» и уходит в input.seed Polza Media API как есть.
      if (seed != null) ParamKeys.seed: seed,
    };
    // A2-8-T-REFS: референсы уходят data-URI в тело запроса, а для
    // повтора сохраняются ЛОКАЛЬНЫМИ ПУТЯМИ — в снимке запроса и
    // in-flight записи ('images_paths'); base64 в хранилище не попадает.
    final requestParams = <String, dynamic>{
      ...params,
      if (refs.isNotEmpty) 'images': refs,
      if (refPaths.isNotEmpty) 'images_paths': refPaths,
    };
    final typeOverride = await _typeOverrideFor(modelId);
    final snap = GenerationSnapshot(
      route: ModelTypes.video,
      modelId: modelId,
      connectionId: _snapshotConnectionId() ?? '',
      connectionBaseUrl: cfg.baseUrl.trim(),
      prompt: txt,
      typeOverride: typeOverride,
      parameters: <String, dynamic>{
        ...params,
        if (refPaths.isNotEmpty) 'images_paths': refPaths,
      },
    );
    chat.messages.add(ChatMessage(
      id: newId(),
      role: 'user',
      content: txt,
      generationSnapshot: snap,
    ));
    if (chat.title == 'Новый чат') {
      chat.title = txt.length > 40 ? '${txt.substring(0, 40)}…' : txt;
    }
    _consumeSentDraft(chat);
    await _generateVideo(
      chat: chat,
      prompt: txt,
      conn: _RetryConn(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: modelId,
      ),
      parameters: requestParams,
      snapshot: snap,
    );
  }

  /// Общий путь генерации видео (/v1/media через AsyncJobExecutor,
  /// тот же, что и при обычной отправке; используется и при повторе).
  ///
  /// F1-retry-resume: при непустом `snapshot.jobId` повтор НЕ создаёт
  /// новую задачу — GenerationService.resumeJob возобновляет опрос
  /// сохранённого jobId (только GET /media/{id}, без POST /v1/media
  /// и без новой резервации).
  ///
  /// F1-seedance-restore: начальная карточка создаётся с
  /// `indeterminate: true` (не «0%»), а первый известный jobId
  /// немедленно сохраняется в чат (`store.save()` до конца генерации),
  /// чтобы задача пережила убийство приложения во время processing.
  ///
  /// V8-video-show-immediately: GenCompleted приходит СРАЗУ после
  /// completed с remoteUrl — видео появляется в чате и стримится по
  /// ссылке, пока файл докачивается фоном; локальный путь доносится
  /// отдельным событием MediaLocalReady и подменяет ту же часть.
  Future<void> _generateVideo({
    required Chat chat,
    required String prompt,
    required _RetryConn conn,
    required Map<String, dynamic> parameters,
    GenerationSnapshot? snapshot,
  }) async {
    // A2-8-T-REFS: повтор из снимка — если референсы были сохранены,
    // но файлы недоступны, предупреждение ДО отправки.
    _warnRetryWithoutRefs(parameters);
    final reply = ChatMessage(
      id: newId(),
      role: 'assistant',
      parts: <MessagePart>[
        PendingPart(
          name: 'Генерация видео',
          jobId: snapshot?.jobId ?? '',
          indeterminate: true,
        ),
      ],
    );
    chat.messages.add(reply);
    _updateGeneration(chat, 'media', _genService.cancel);
    store.touch(chat);
    unawaited(store.save());
    _toEnd();

    final model = conn.model.trim();
    final resumeJobId = snapshot?.jobId.trim() ?? '';
    final estimate = await _estimateWithCatalog(
      modelId: model,
      prompt: prompt,
      parameters: parameters,
      isVideo: true,
      baseUrl: conn.baseUrl,
    );
    // Журнал: новая задача — резерв по оценке каталога; опрос уже
    // существующей задачи нового charge не создаёт.
    final financeActionId = newId();
    var financeJobId = resumeJobId;
    MessageCost? financeCost;
    if (resumeJobId.isEmpty) {
      final gate = await _financeGate(
        reservationId: '$financeActionId:reserve',
        kind: FinanceKind.video,
        baseUrl: conn.baseUrl,
        modelId: model,
        chatId: chat.id,
        maxNano: _financeEstimateMaxNano(estimate),
      );
      if (gate != null && !gate.allowed) {
        reply.parts.clear();
        reply
          ..errorCode = 'budget'
          ..errorText = 'Бюджет GenTech: видео не отправлено. '
              '${gate.blockedReason}';
        _endGeneration(chat);
        store.touch(chat);
        await store.save();
        return;
      }
    }
    GenError? genError;
    var cancelled = false;
    final sources = <String>[];
    try {
      final Stream<GenerationEvent> events;
      if (resumeJobId.isNotEmpty) {
        // Повтор живой задачи: продолжаем опрос ТОГО ЖЕ jobId.
        events = _genService.resumeJob(
          resumeJobId,
          baseUrl: conn.baseUrl,
          apiKey: conn.apiKey,
          model: model,
          prompt: prompt,
        );
      } else {
        final request = GenerationRequest(
          baseUrl: conn.baseUrl,
          apiKey: conn.apiKey,
          model: model,
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': prompt},
          ],
          stream: false,
          parameters: parameters,
          estimatedUsd: estimate.estimatedUsd,
          routeHint: ModelTypes.video,
        );
        events = _genService.generate(request);
      }

      await for (final ev in events) {
        if (ev is GenProgress) {
          if (ev.jobId.isNotEmpty) financeJobId = ev.jobId.trim();
          if (snapshot != null && ev.jobId.isNotEmpty) {
            if (snapshot.jobId.trim() != ev.jobId.trim()) {
              snapshot.jobId = ev.jobId;
              // F1-seedance-restore: jobId впервые известен (сменился
              // с пустого на реальный) — немедленно сохраняем чат в
              // SharedPreferences. Раньше store.save() вызывался только
              // в самом конце генерации, и при убийстве приложения во
              // время processing снимок с jobId терялся вместе с деньгами.
              unawaited(store.save());
            }
          }
          // Диагностика и indeterminate доставляются до UI (R6, п.8):
          // PendingPart хранит и то, и другое; придуманный процент не
          // выдаётся за процент провайдера.
          _updatePending(
            reply,
            jobId: ev.jobId,
            progress: ev.percent,
            indeterminate: ev.indeterminate,
            debugSnippets: ev.debugSnippets,
            debugLogPath: ev.debugLogPath,
          );
          // I2-image-restore-chat: прогресс персистится по ходу опроса
          // (троттл) — перезапуск показывает свежий процент, а не
          // застывшие 10%.
          _persistPendingProgress(chat, ev.percent);
        } else if (ev is SourcesReceived) {
          _mergeSources(sources, ev.sources);
        } else if (ev is GenCompleted) {
          if (snapshot != null) snapshot.jobId = '';
          final path = ev.localPath.trim();
          final cost = ev.cost;
          financeCost = cost;
          if (ev.jobId.isNotEmpty) financeJobId = ev.jobId.trim();
          // J1-media-cost: фактическая стоимость генерации — в
          // медиа-части (строка под видео) и в журнале по jobId.
          reply.parts
            ..clear()
            ..add(
              path.isNotEmpty
                  ? VideoPart.fromPath(path, cost: cost)
                  : VideoPart.fromUrl(ev.remoteUrl, cost: cost),
            );
          // V7-2: смена PendingPart → VideoPart должна мгновенно
          // перестроить чат — store.touch уведомляет ListenableBuilder,
          // не дожидаясь закрытия потока и финального save()
          // (старый симптом «результат появляется только после Настроек»).
          store.touch(chat);
        } else if (ev is MediaLocalReady) {
          // V8-video-show-immediately: фоновое скачивание завершилось —
          // VideoPart по ссылке заменяется на VideoPart из локального
          // файла в ТОЙ ЖЕ части (без дублей, без нового сообщения,
          // без сброса jobId/снимка — снимок уже очищен GenCompleted).
          final local = ev.localPath.trim();
          if (local.isNotEmpty) {
            for (int i = 0; i < reply.parts.length; i++) {
              if (reply.parts[i] is VideoPart) {
                reply.parts[i] = VideoPart.fromPath(local, cost: ev.cost);
                // V7-2: подмена сразу перестраивает чат и галерею.
                store.touch(chat);
                break;
              }
            }
          }
        } else if (ev is GenerationFailure) {
          // F1-retry-resume: различаем две принципиально разные ошибки.
          // 1) Транзиентная сетевая ошибка ОПРОСА (JobStatusUnknown):
          //    задача ЖИВА у провайдера, запись сохранена в ActiveJobsStore
          //    (restorePendingJobs подхватит её и после перезапуска) —
          //    jobId остаётся в снимке, «Повторить» продолжит опрос ТОЙ ЖЕ
          //    задачи без нового POST /v1/media и без новой резервации.
          // 2) Фатальная ошибка (failed/404/таймаут лимита/отмена):
          //    задача мертва на сервере, запись удалена — jobId из
          //    снимка убираем, повтор создаёт новую задачу.
          if (snapshot != null) {
            if (ev.error is JobStatusUnknown) {
              if (ev.jobId.isNotEmpty) snapshot.jobId = ev.jobId;
            } else if (ev.jobId.isNotEmpty || snapshot.jobId.isNotEmpty) {
              snapshot.jobId = '';
            }
          }
          if (ev.error.message.contains('отменена')) {
            cancelled = true;
          } else {
            genError = ev.error;
          }
        }
        _scheduleUi();
      }
    } catch (e) {
      genError = GenErrorMapper.fromException(e);
    }

    _uiTimer?.cancel();
    _uiTimer = null;
    if (cancelled || genError != null) {
      reply.parts.clear();
    }
    if (genError != null) {
      reply
        ..errorCode = genError.code
        ..errorText = GenErrorMapper.detailsOf(genError);
    }
    // Журнал: завершённая задача — запись по jobId (та же, что при
    // восстановлении/опросе); отмена и ошибка после отправки резерв
    // не освобождают, цена честно уточняется.
    if (resumeJobId.isEmpty || financeCost != null) {
      _financeSettle(
        entries: <FinanceEntry>[
          UsageCost.entryFromMessageCost(
            id: financeJobId.isNotEmpty
                ? 'job:$financeJobId'
                : '$financeActionId:video',
            kind: FinanceKind.video,
            cost: financeCost,
            providerId: _financeProviderId(conn.baseUrl),
            modelId: model,
            chatId: chat.id,
            messageId: reply.id,
            generationId: financeJobId,
            pendingWhenUnknown: financeJobId.isNotEmpty,
          ),
        ],
        reservationId:
            resumeJobId.isEmpty ? '$financeActionId:reserve' : '',
        fullyKnown: !cancelled &&
            genError == null &&
            financeCost != null &&
            financeCost!.cost != null &&
            !financeCost!.isEstimate,
      );
    }
    if (!cancelled && genError == null && sources.isNotEmpty) {
      _attachSourcesToReply(reply, sources);
    }
    if (reply.parts.isEmpty &&
        reply.content.isEmpty &&
        reply.errorCode.isEmpty &&
        chat.messages.isNotEmpty &&
        identical(chat.messages.last, reply)) {
      chat.messages.removeLast();
    }
    if (!mounted) {
      await store.save();
      return;
    }
    _endGeneration(chat);
    store.touch(chat);
    await store.save();
  }

  // ---------- L1-tts-send: аудио-отправка (tts / stt) ----------

  /// Отправка озвучки (тип каталога 'tts'): текст (и при клонировании
  /// голоса — прикреплённый аудиофайл) уходят в POST /audio/speech
  /// через GenerationService -> AudioSpeechExecutor (R-AUDIO-1).
  ///
  /// L10-voice-deadend: голос/формат/образец фиксируются в СНИМКЕ
  /// запроса (GenerationSnapshot.parameters) и уходят в
  /// GenerationRequest; исполнитель читает снимок, а не изменяемую
  /// глобальную сессию. Голос/контракт берутся из каталога активной
  /// модели; при обязательном voice без списка — понятное объяснение
  /// ДО отправки (ручной ID из документации / образец / другая модель).
  /// Образец кодируется отдельным путём (не зависит от глобального
  /// ChatService.activeModelAcceptsAudioInput); в снимок хранятся только
  /// безопасные ЛОКАЛЬНЫЕ ПУТИ, не base64.
  Future<void> _sendAudioSpeech(
    String txt, {
    Chat? target,
    EffectiveConfig? cfgSnapshot,
    List<AttachmentDraft>? attachmentsSnapshot,
  }) async {
    if (txt.isEmpty) {
      _snack('Введите текст для озвучки');
      return;
    }
    // L6a: чат получает активную модель — переход в этот чат из истории
    // восстановит её.
    final chat = _chatForGeneration(target);
    await store.ensureChatLoaded(chat);
    final cfg = cfgSnapshot ?? effectiveConfig();
    final modelId = cfg.model.trim();
    final audioCaps = await _resolveAudioCaps(modelId);
    if (!mounted) return;
    _audioCapabilities = audioCaps;

    // Образец клонирования — только если каталог/документация модели
    // это подтвердили. Готовые вложения — локальные файлы-образцы.
    final samplePaths = <String>[
      if (audioCaps.supportsVoiceClone)
        for (final a in attachmentsSnapshot ?? _attachments)
          if (a.status == AttachmentStatus.ready &&
              a.file.path.trim().isNotEmpty)
            a.file.path,
    ];

    var voice = (AudioSelectionStore.voice ?? '').trim();
    if (audioCaps.voices.isNotEmpty && !audioCaps.voices.contains(voice)) {
      voice = '';
    }
    // L12-polza-tts-catalog: формат и язык — только из каталога
    // модели. Каталог формат не дал (Polza Gemini/MAI/Deepgram) —
    // format пустой, поле response_format в запрос не уйдёт.
    final storedFormat =
        (AudioSelectionStore.responseFormat ?? '').trim().toLowerCase();
    var format = audioCaps.formats.contains(storedFormat)
        ? storedFormat
        : (audioCaps.formatDefault.isNotEmpty
            ? audioCaps.formatDefault
            : (audioCaps.formats.isNotEmpty ? audioCaps.formats.first : ''));
    final storedLanguage =
        (AudioSelectionStore.languageCode ?? '').trim();
    final language = audioCaps.languages.contains(storedLanguage)
        ? storedLanguage
        : '';

    // До отправки объясняем, что делать, — тупика «голос нужен, но
    // выбрать негде» больше нет.
    if (samplePaths.isEmpty && voice.isEmpty) {
      if (audioCaps.requirement == AudioVoiceRequirement.required) {
        _snack('Выберите голос для озвучки: введите ID голоса из '
            'документации модели, прикрепите образец клонирования '
            'или выберите другую модель.');
        return;
      }
      if (audioCaps.requirement == AudioVoiceRequirement.unknown) {
        _snack('Не удалось подтвердить, обязателен ли голос для этой '
            'модели. Укажите ID голоса из документации или выберите '
            'модель с подтверждённым контрактом.');
        return;
      }
    }

    // Кодирование образца — независимо от глобального флага активной
    // модели (ChatService.activeModelAcceptsAudioInput).
    final dynamic apiContent = samplePaths.isNotEmpty
        ? await AudioVoiceCapabilities.buildUserContentWithAudioSample(
            txt,
            samplePaths,
          )
        : txt;
    if (!mounted) return;

    // Снимок выбора: голос/формат/контракт/локальные пути образца.
    final params = audioCaps.requestParameters(
      voice: voice,
      format: format,
      language: language,
      samplePaths: samplePaths,
    );
    final typeOverride = await _typeOverrideFor(modelId);
    final snap = GenerationSnapshot(
      route: ModelTypes.tts,
      modelId: modelId,
      connectionId: _snapshotConnectionId() ?? '',
      connectionBaseUrl: cfg.baseUrl.trim(),
      prompt: txt,
      typeOverride: typeOverride,
      parameters: params,
    );
    chat.messages.add(ChatMessage(
      id: newId(),
      role: 'user',
      content: txt,
      generationSnapshot: snap,
    ));
    if (chat.title == 'Новый чат') {
      chat.title = txt.length > 40 ? '${txt.substring(0, 40)}…' : txt;
    }
    _consumeSentDraft(chat);
    await _generateAudioSpeech(
      chat: chat,
      prompt: txt,
      apiContent: apiContent,
      conn: _RetryConn(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: modelId,
      ),
      snapshot: snap,
      parameters: params,
    );
  }

  /// Общий путь озвучки (используется и при отправке, и при повторе
  /// из снимка): карточка «Озвучка» появляется сразу; GenCompleted
  /// (kind 'audio', локальный файл в Documents/GenTech/audio — контракт
  /// R-AUDIO-1) заменяет её на AudioPart (аудиокарточка, не видеоплеер);
  /// стоимость приходит по X-Generation-Id (J1-media-cost), а если GET
  /// стоимости задержался/упал — аудио уже доставлено, поздняя сумма
  /// приходит GenCostUpdated и применяется идемпотентно.
  ///
  /// L10-voice-deadend: [parameters] — снимок выбора голоса/формата/
  /// контракта, ушедший в GenerationRequest.parameters; исполнитель
  /// читает его, не глобальную сессию.
  Future<void> _generateAudioSpeech({
    required Chat chat,
    required String prompt,
    required dynamic apiContent,
    required _RetryConn conn,
    GenerationSnapshot? snapshot,
    Map<String, dynamic> parameters = const <String, dynamic>{},
  }) async {
    final reply = ChatMessage(
      id: newId(),
      role: 'assistant',
      parts: <MessagePart>[
        PendingPart(
          name: 'Озвучка',
          jobId: snapshot?.jobId ?? '',
          indeterminate: true,
        ),
      ],
    );
    chat.messages.add(reply);
    _updateGeneration(chat, 'media', _genService.cancel);
    store.touch(chat);
    _toEnd();

    // Журнал: резерв озвучки по оценке каталога за символы, если
    // каталог её дал; токенная цена максимумом не притворяется.
    final financeActionId = newId();
    MessageCost? financeCost;
    var financeGenId = '';
    final ttsEstimate = await _estimateWithCatalog(
      modelId: conn.model.trim(),
      prompt: prompt,
      parameters: parameters,
      isVideo: false,
      baseUrl: conn.baseUrl,
    );
    final gate = await _financeGate(
      reservationId: '$financeActionId:reserve',
      kind: FinanceKind.tts,
      baseUrl: conn.baseUrl,
      modelId: conn.model.trim(),
      chatId: chat.id,
      maxNano: _financeEstimateMaxNano(ttsEstimate),
    );
    if (gate != null && !gate.allowed) {
      reply.parts.removeWhere((p) => p is PendingPart);
      reply
        ..errorCode = 'budget'
        ..errorText = 'Бюджет GenTech: озвучка не отправлена. '
            '${gate.blockedReason}';
      _endGeneration(chat);
      store.touch(chat);
      await store.save();
      return;
    }

    final request = GenerationRequest(
      baseUrl: conn.baseUrl,
      apiKey: conn.apiKey,
      model: conn.model.trim(),
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': apiContent},
      ],
      stream: false,
      parameters: parameters,
      routeHint: ModelTypes.tts,
    );
    GenError? genError;
    var audioDelivered = false;
    try {
      await for (final ev in _genService.generate(request)) {
        if (ev is GenCompleted) {
          // genId провайдера не становится jobId задачи: озвучка не
          // опрашивается и не возобновляется — снимок остаётся чистым.
          if (snapshot != null) snapshot.jobId = '';
          final path = ev.localPath.trim();
          final url = ev.remoteUrl.trim();
          if (path.isNotEmpty || url.isNotEmpty) {
            _clearPendingParts(reply);
            final genId = ev.jobId.trim();
            // Сначала часть без стоимости: фактическую сумму применяет
            // идемпотентный helper (сейчас, если она уже пришла, либо
            // позже из GenCostUpdated). Итог чата растёт ровно один раз.
            final part = path.isNotEmpty
                ? AudioPart.fromPath(path, generationId: genId)
                : AudioPart.fromUrl(url, generationId: genId);
            _upsertAudioPart(reply, part);
            audioDelivered = true;
            financeGenId = genId;
            financeCost = ev.cost;
            if (ev.cost != null &&
                _applyAudioCostOnMessage(
                  chat,
                  reply,
                  ev.cost!,
                  generationId: genId,
                  providerId: _financeProviderId(conn.baseUrl),
                  modelId: conn.model.trim(),
                )) {
              store.touch(chat);
            }
            // Аудио видно в чате сразу, не дожидаясь конца потока.
            store.touch(chat);
          }
        } else if (ev is GenCostUpdated) {
          // L10-audio-result-cost: поздняя стоимость уже показанного
          // аудио. Повтор безопасен: applyAudioCostToMessage не меняет
          // часть и не прибавляет итог второй раз.
          financeGenId = ev.jobId.trim();
          financeCost = ev.cost;
          if (_applyAudioCostOnMessage(
            chat,
            reply,
            ev.cost,
            generationId: ev.jobId.trim(),
            providerId: _financeProviderId(conn.baseUrl),
            modelId: conn.model.trim(),
          )) {
            store.touch(chat);
          }
        } else if (ev is GenerationDelta) {
          // Текстовый ответ вместо аудио (ошибка провайдера в тексте).
          _clearPendingParts(reply);
          reply.content += ev.content;
        } else if (ev is GenProgress) {
          _updatePending(
            reply,
            jobId: ev.jobId,
            progress: ev.percent,
            indeterminate: ev.indeterminate,
            debugSnippets: ev.debugSnippets,
            debugLogPath: ev.debugLogPath,
          );
        } else if (ev is GenerationFailure) {
          genError = ev.error;
        }
        _scheduleUi();
      }
    } catch (e) {
      genError = GenErrorMapper.fromException(e);
    }

    _uiTimer?.cancel();
    _uiTimer = null;
    if (genError != null && !audioDelivered) {
      reply.parts.removeWhere((p) => p is PendingPart);
      reply
        ..errorCode = genError.code
        ..errorText = GenErrorMapper.detailsOf(genError);
    } else if (audioDelivered) {
      // уже созданное и оплаченное аудио не прячем за карточкой ошибки.
      _clearPendingParts(reply);
    } else if (reply.content.trim().isEmpty) {
      chat.messages.remove(reply);
    } else {
      reply.parts.removeWhere((p) => p is PendingPart);
    }
    // Журнал: запись по generation id та же, что применил helper
    // выше и что обновит поздняя цена; резерв закрывается только
    // при известной цене, иначе остаётся «уточняется».
    _financeSettle(
      entries: <FinanceEntry>[
        UsageCost.entryFromMessageCost(
          id: financeGenId.isNotEmpty
              ? 'gen:$financeGenId'
              : '$financeActionId:tts',
          kind: FinanceKind.tts,
          cost: financeCost,
          providerId: _financeProviderId(conn.baseUrl),
          modelId: conn.model.trim(),
          chatId: chat.id,
          messageId: reply.id,
          generationId: financeGenId,
          pendingWhenUnknown: financeGenId.isNotEmpty,
        ),
      ],
      reservationId: '$financeActionId:reserve',
      fullyKnown: genError == null &&
          financeCost != null &&
          financeCost!.cost != null,
    );
    if (!mounted) {
      await store.save();
      return;
    }
    _endGeneration(chat);
    store.touch(chat);
    await store.save();
  }

  /// Заменяет/добавляет AudioPart в ответе: часть с тем же
  /// X-Generation-Id заменяется на месте (без дублей), иначе
  /// добавляется одна аудио-часть.
  void _upsertAudioPart(ChatMessage reply, AudioPart part) {
    final gen = part.generationId.trim();
    if (gen.isNotEmpty) {
      for (int i = 0; i < reply.parts.length; i++) {
        final p = reply.parts[i];
        if (p is AudioPart && p.generationId.trim() == gen) {
          reply.parts[i] = part;
          return;
        }
      }
    }
    for (int i = 0; i < reply.parts.length; i++) {
      if (reply.parts[i] is AudioPart && gen.isEmpty) {
        reply.parts[i] = part;
        return;
      }
    }
    reply.parts.add(part);
  }

  /// Отправка распознавания речи (тип каталога 'stt'): прикреплённый
  /// аудиофайл уходит в POST /audio/transcriptions через
  /// GenerationService -> AudioTranscriptionExecutor (R-AUDIO-1);
  /// текст транскрипции появляется в чате ответом модели.
  Future<void> _sendAudioTranscription(
    String capturedTxt, {
    Chat? target,
    EffectiveConfig? cfgSnapshot,
    List<AttachmentDraft>? attachmentsSnapshot,
  }) async {
    final ready = <AttachmentDraft>[
      for (final a in attachmentsSnapshot ?? _attachments)
        if (a.status == AttachmentStatus.ready) a,
    ];
    if (ready.isEmpty) {
      _snack('Прикрепите аудиофайл для распознавания речи');
      return;
    }
    final txt = capturedTxt;
    final picked = <PickedFileRef>[
      for (final a in ready)
        PickedFileRef(attachmentName(a.file.path), a.file.path),
    ];
    // STT-модель принимает аудио по определению: кодируем вложения в
    // input_audio-части независимо от состояния флага контроллера
    // (флаг мог не установиться, если каталог был недоступен).
    ChatService.activeModelAcceptsAudioInput = true;
    dynamic apiContent;
    try {
      apiContent = await ChatService.buildUserContent(txt, picked);
    } catch (_) {
      apiContent = txt;
    }
    if (!mounted) return;

    // L6a: чат получает активную модель — переход в этот чат из истории
    // восстановит её.
    final chat = _chatForGeneration(target);
    await store.ensureChatLoaded(chat);
    final cfg = cfgSnapshot ?? effectiveConfig();
    final modelId = cfg.model.trim();
    final shown = txt.isEmpty
        ? 'Аудио: ${picked.map((f) => f.name).join(', ')}'
        : txt;
    final typeOverride = await _typeOverrideFor(modelId);
    final snap = GenerationSnapshot(
      route: ModelTypes.stt,
      modelId: modelId,
      connectionId: _snapshotConnectionId() ?? '',
      connectionBaseUrl: cfg.baseUrl.trim(),
      prompt: shown,
      typeOverride: typeOverride,
      parameters: const <String, dynamic>{},
    );
    chat.messages.add(ChatMessage(
      id: newId(),
      role: 'user',
      content: shown,
      generationSnapshot: snap,
    ));
    if (chat.title == 'Новый чат') {
      chat.title = shown.length > 40 ? '${shown.substring(0, 40)}…' : shown;
    }
    _consumeSentDraft(chat);
    await _generateAudioTranscription(
      chat: chat,
      apiContent: apiContent,
      conn: _RetryConn(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: modelId,
      ),
      snapshot: snap,
    );
  }

  /// Общий путь распознавания речи: текст транскрипции приходит
  /// [GenerationDelta] и накапливается в контенте ответа.
  Future<void> _generateAudioTranscription({
    required Chat chat,
    required dynamic apiContent,
    required _RetryConn conn,
    GenerationSnapshot? snapshot,
  }) async {
    final reply = ChatMessage(
      id: newId(),
      role: 'assistant',
      parts: <MessagePart>[
        PendingPart(
          name: 'Распознавание речи',
          jobId: snapshot?.jobId ?? '',
          indeterminate: true,
        ),
      ],
    );
    chat.messages.add(reply);
    _updateGeneration(chat, 'media', _genService.cancel);
    store.touch(chat);
    _toEnd();

    // Журнал: максимум распознавания каталог честно не ограничивает
    // (цена за длительность/токены) — резерв без максимума.
    final financeActionId = newId();
    final gate = await _financeGate(
      reservationId: '$financeActionId:reserve',
      kind: FinanceKind.stt,
      baseUrl: conn.baseUrl,
      modelId: conn.model.trim(),
      chatId: chat.id,
    );
    if (gate != null && !gate.allowed) {
      reply.parts.removeWhere((p) => p is PendingPart);
      reply
        ..errorCode = 'budget'
        ..errorText = 'Бюджет GenTech: распознавание не отправлено. '
            '${gate.blockedReason}';
      _endGeneration(chat);
      store.touch(chat);
      await store.save();
      return;
    }

    final request = GenerationRequest(
      baseUrl: conn.baseUrl,
      apiKey: conn.apiKey,
      model: conn.model.trim(),
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': apiContent},
      ],
      stream: false,
      routeHint: ModelTypes.stt,
    );
    GenError? genError;
    // A2-6: фактическая стоимость распознавания (usage.cost либо
    // X-Generation-Id -> GET /generation) приходит GenCompleted и
    // попадает в строку стоимости под текстом ответа.
    MessageCost? transcriptionCost;
    try {
      await for (final ev in _genService.generate(request)) {
        if (ev is GenerationDelta) {
          // Текст транскрипции: карточка ожидания снимается.
          _clearPendingParts(reply);
          reply.content += ev.content;
          if (snapshot != null) snapshot.jobId = '';
        } else if (ev is GenCompleted) {
          // Стоимость распознавания приходит ПОСЛЕ текста.
          transcriptionCost = ev.cost;
        } else if (ev is GenProgress) {
          _updatePending(
            reply,
            jobId: ev.jobId,
            progress: ev.percent,
            indeterminate: ev.indeterminate,
          );
        } else if (ev is GenerationFailure) {
          genError = ev.error;
        }
        _scheduleUi();
      }
    } catch (e) {
      genError = GenErrorMapper.fromException(e);
    }

    _uiTimer?.cancel();
    _uiTimer = null;
    if (genError != null) {
      reply.parts.removeWhere((p) => p is PendingPart);
      reply
        ..errorCode = genError.code
        ..errorText = GenErrorMapper.detailsOf(genError);
    } else if (reply.content.trim().isEmpty) {
      chat.messages.remove(reply);
    } else {
      reply.parts.removeWhere((p) => p is PendingPart);
      // A2-6: стоимость распознавания — в строке стоимости под
      // ответом и в журнале. Неизвестная сумма не выдумывается.
      if (transcriptionCost != null) {
        reply.parts.add(TextPart('', cost: transcriptionCost));
      }
    }
    _financeSettle(
      entries: <FinanceEntry>[
        UsageCost.entryFromMessageCost(
          id: '$financeActionId:stt',
          kind: FinanceKind.stt,
          cost: transcriptionCost,
          providerId: _financeProviderId(conn.baseUrl),
          modelId: conn.model.trim(),
          chatId: chat.id,
          messageId: reply.id,
        ),
      ],
      reservationId: '$financeActionId:reserve',
      fullyKnown: genError == null &&
          transcriptionCost != null &&
          transcriptionCost!.cost != null,
    );
    if (!mounted) {
      await store.save();
      return;
    }
    _endGeneration(chat);
    store.touch(chat);
    await store.save();
  }

  /// Обновляет ожидающую часть асинхронной медиа-задачи (видео либо
  /// изображение) в сообщении [reply]. Уже накопленная диагностика
  /// части сохраняется, если событие не принесло новую; indeterminate
  /// фиксируется в PendingPart (R6, п.8).
  void _updatePending(
    ChatMessage reply, {
    required String jobId,
    required double progress,
    bool indeterminate = false,
    List<String>? debugSnippets,
    String? debugLogPath,
  }) {
    for (int i = 0; i < reply.parts.length; i++) {
      final part = reply.parts[i];
      if (part is PendingPart) {
        reply.parts[i] = PendingPart(
          name: part.name,
          localPath: part.localPath,
          jobId: jobId.isNotEmpty ? jobId : part.jobId,
          progress: progress,
          indeterminate: indeterminate,
          debugSnippets: debugSnippets ?? part.debugSnippets,
          debugLogPath: debugLogPath ?? part.debugLogPath,
        );
        return;
      }
    }
  }

  /// I2-image-restore-chat: персистит прогресс карточки ожидания по
  /// ходу опроса — не чаще раза в [_pendingProgressSaveInterval] либо
  /// при скачке прогресса на 10+ пунктов с последнего сохранения.
  /// На каждый тик опроса сохранение не выполняется; после перезапуска
  /// карточка показывает свежий процент, а не застывший.
  void _persistPendingProgress(Chat chat, double progress) {
    final now = DateTime.now();
    final due = now.difference(_pendingProgressSavedAt) >=
        _pendingProgressSaveInterval;
    final jumped = _pendingProgressSavedValue >= 0 &&
        progress - _pendingProgressSavedValue >= 10;
    if (!due && !jumped) return;
    _pendingProgressSavedAt = now;
    _pendingProgressSavedValue = progress;
    store.touch(chat);
    unawaited(store.save());
  }

  /// Убирает карточки ожидания из сообщения [reply]: результат
  /// (изображение, видео либо текст) или ошибка пришли — «Создание
  /// изображения…»/«Генерация видео» больше не нужна. Idempotent:
  /// повторные вызовы безопасны.
  static void _clearPendingParts(ChatMessage reply) {
    reply.parts.removeWhere((p) => p is PendingPart);
  }

  /// Материализует файлы из блоков ответа модели.
  Future<void> _materializeResponseFiles(
    ChatMessage reply,
    String modelId,
  ) async {
    final files = FileBlockExtractor.extract(reply.content);
    for (final f in files) {
      try {
        final docs = await getApplicationDocumentsDirectory();
        final dir = Directory('${docs.path}/GenTech/files');
        await dir.create(recursive: true);
        final safe = FileBlockExtractor.sanitizeFileName(f.filename);
        if (safe.isEmpty) continue;
        var file = File('${dir.path}/$safe');
        if (await file.exists()) {
          final dot = safe.lastIndexOf('.');
          final base = dot > 0 ? safe.substring(0, dot) : safe;
          final ext = dot > 0 ? safe.substring(dot) : '';
          file = File(
            '${dir.path}/${base}_${DateTime.now().millisecondsSinceEpoch}$ext',
          );
        }
        await file.writeAsString(f.content, flush: true);
        await ArtifactRepository.instance.register(Artifact(
          id: newId(),
          kind: Artifact.kindFile,
          localPath: file.path,
          prompt: safe,
          modelId: modelId,
        ));
      } catch (_) {
        // Диск недоступен — ответ не ломается.
      }
    }
  }

  /// Добавляет в чат сообщение-ошибку для ErrorBubble.
  Future<void> _addGenErrorBubble(String text, [Chat? target]) async {
    // L6a: и карточка ошибки фиксирует активную модель на чате —
    // переход в чат с ошибкой восстановит модель того запроса.
    // L41: ошибка уходит в чат запроса, даже если пользователь
    // уже перешёл в другой чат.
    final chat = _chatForGeneration(target);
    await store.ensureChatLoaded(chat);
    chat.messages.add(ChatMessage(
      id: newId(),
      role: 'assistant',
      errorCode: 'bad_request',
      errorText: text,
    ));
    store.touch(chat);
    if (mounted) setState(() {});
    if (store.current?.id == chat.id) _toEnd();
    await store.save();
  }

  /// Валидация отправки для генеративных моделей.
  ///
  /// M3-pure-catalog-reset-and-seed: спецификация берётся ПРИОРИТЕТНО из
  /// merged-параметров контроллера ([ActiveModelController.mergedParamsFor]
  /// — пере-резолвятся немедленно после сохранения override), затем из
  /// caps.params; resolveParams (курированный каталог) — только фоллбэк,
  /// когда ни merged, ни caps не дали спецификации. Выбранное разрешение
  /// (_mediaResolution) участвует в валидации комбинаций наравне с
  /// длительностью (например «1080p только с 6с»).
  Future<bool> _validateGenParams(
    String modelId, {
    required bool isVideo,
    String? aspectRatio,
    int? duration,
  }) async {
    try {
      if (!CuratedParameterCatalog.isLoaded) {
        await CuratedParameterCatalog.load();
      }
    } catch (_) {}
    ModelParameters? spec = ActiveModelController.mergedParamsFor(modelId) ??
        _activeModel.current.params;
    if (spec == null || !spec.hasAny) {
      try {
        spec = await ParameterTranslator.resolveParams(
          modelId,
          userParamOverrideStore,
          identity: activeModelIdentity(),
        );
      } catch (_) {
        spec = null;
      }
    }
    spec ??= ActiveModelController.defaultMediaParams(
      isVideo ? ActiveModelKind.video : ActiveModelKind.image,
      HeuristicRules.normalize(modelId),
      null,
    );
    try {
      final p = UniversalParams.fromRaw(<String, dynamic>{
        if (aspectRatio != null && aspectRatio.isNotEmpty)
          ParamKeys.aspectRatio: aspectRatio,
        if (duration != null) ParamKeys.duration: duration,
        if ((_mediaResolution ?? '').trim().isNotEmpty)
          ParamKeys.resolution: _mediaResolution!.trim(),
      });
      if (isVideo) {
        ParameterTranslator.toVideoBody(p, spec);
      } else {
        ParameterTranslator.toImageBody(p, spec);
      }
    } on ParameterValidationException catch (e) {
      await _addGenErrorBubble(e.message);
      return false;
    }
    return true;
  }

  ChatTool? _chatToolById(String id) {
    for (final tool in kChatTools) {
      if (tool.id == id) return tool;
    }
    return null;
  }

  /// L42: контекст прерванного/повторяемого текстового запроса.
  /// Новый снимок несёт всё сам; старая история без снимка честно
  /// восстанавливается из полей ответа и текста пользователя
  /// (инструмент и формат на ответе уже сохранялись с L34).
  TextRequestContext? _textContextFor(
    Chat chat,
    ChatMessage userMessage,
    ChatMessage? reply,
  ) {
    final snap = userMessage.generationSnapshot;
    final fromSnapshot = snap == null
        ? null
        : TextRequestContext.fromParameters(snap.parameters);
    if (fromSnapshot != null) return fromSnapshot;
    final txt = userMessage.content.trim();
    if (txt.isEmpty) return null;
    var toolId = reply?.chatToolId.trim() ?? '';
    var format = reply?.requestedFileFormat.trim() ?? '';
    var docType = reply?.documentContentType.trim() ?? '';
    var docLength = reply?.documentLength.trim() ?? '';
    if (toolId.isEmpty && format.isEmpty) {
      final intent = detectFileIntent(txt);
      if (intent != null) {
        toolId = 'create_document';
        format = intent.format;
        docType = intent.contentType;
        docLength = DocumentLength.normal.id;
      }
    }
    final tool = _chatToolById(toolId);
    var apiText = tool == null
        ? txt
        : toolId == 'create_document'
            ? '${buildDocumentInstruction(
                DocumentContentType.fromId(docType) ??
                    DocumentContentType.document,
                DocumentLength.fromId(docLength),
              )}\n\nЗадание пользователя: $txt'
            : tool.applyTo(txt);
    if (format.isNotEmpty && toolId == 'create_document') {
      apiText = '$apiText${fileIntentInstructionNote(format,
          contentType: docType)}';
    }
    final cfg = effectiveConfig();
    final caps = _activeModel.current;
    return TextRequestContext(
      chatToolId: toolId,
      requestedFileFormat: format,
      documentContentType: docType,
      documentLength: docLength,
      apiText: apiText,
      searchEnabled: chatSearch.enabled,
      searchMode: settings.searchMode,
      searchToolModel: settings.searchToolModel,
      webSearchSupported: settings.webSearchSupported,
      reasoningLevel: settings.reasoningLevel,
      systemPrompt: cfg.systemPrompt,
      temperature: cfg.temperature,
      stream: cfg.stream,
      toolNeedsFetch: tool?.needsFetch ?? false,
      toolSuppressSearch: tool?.suppressSearch ?? false,
      toolFetchUrls: (tool?.needsFetch ?? false)
          ? extractChatToolUrls(txt)
          : const <String>[],
      capsReasoning: caps.reasoning,
      capsReasoningLevels: caps.reasoningLevels,
      capsReasoningDefault: caps.reasoningDefault,
      capsReasoningToggle: caps.reasoningToggle,
      capsSupportsNativeSearch: caps.supportsNativeSearch,
    );
  }

  /// L42: завершение документа после обычной генерации,
  /// продолжения и повтора — один путь: карточка готового файла
  /// сама, затем авто-открытие Canvas, если пользователь в чате.
  Future<void> _postProcessDocumentReply(
    Chat chat,
    ChatMessage reply,
    TextRequestContext ctx,
  ) async {
    if (ctx.requestedFileFormat.isNotEmpty) {
      await _maybeGenerateRequestedFile(
        chat,
        reply,
        ctx.requestedFileFormat,
      );
    } else if (ctx.chatToolId == 'create_document') {
      // L62: продолжение/повтор документа любого типа, включая
      // документ-PDF, собирает файл сам (старые снимки без
      // формата — формат по типу).
      await _maybeGenerateRequestedFile(
        chat,
        reply,
        documentTypeDefaultFileFormat(
          DocumentContentType.fromId(ctx.documentContentType) ??
              DocumentContentType.document,
        ),
      );
    }
    final tool = _chatToolById(ctx.chatToolId);
    if (shouldAutoOpenCanvas(
      opensCanvas: tool?.opensCanvas ?? false,
      success: true,
      sameChat: mounted &&
          store.current?.id == chat.id &&
          (ModalRoute.of(context)?.isCurrent ?? true),
      content: reply.content,
    )) {
      await _openCanvas(chat, reply);
    }
  }

  /// L42: запуск текстового запроса по снимку контекста.
  /// [existingReply] задан — продолжение прерванного ответа в то же
  /// сообщение; null — повтор целиком новым сообщением.
  Future<ChatMessage?> _runTextFromContext(
    Chat chat,
    ChatMessage userMessage,
    TextRequestContext context, {
    ChatMessage? existingReply,
  }) async {
    final snap = userMessage.generationSnapshot;
    final EffectiveConfig cfg;
    if (snap != null && snap.route.trim().toLowerCase() == ModelTypes.text) {
      final conn = _retryConnFor(snap);
      if (conn == null) {
        _snack(_retryConnectionError(snap));
        return null;
      }
      cfg = EffectiveConfig(
        baseUrl: conn.baseUrl,
        apiKey: conn.apiKey,
        model: conn.model,
        systemPrompt: context.systemPrompt,
        stream: context.stream,
        temperature: context.temperature,
      );
    } else {
      cfg = effectiveConfig();
      if (cfg.apiKey.isEmpty) {
        _snack('Создайте и выберите профиль модели в настройках');
        return null;
      }
    }
    final caps = ActiveModelCapabilities(
      modelId: cfg.model,
      normalizedId: HeuristicRules.normalize(cfg.model),
      kind: ActiveModelKind.text,
      reasoning: context.capsReasoning,
      reasoningLevels: context.capsReasoningLevels,
      reasoningDefault: context.capsReasoningDefault,
      reasoningToggle: context.capsReasoningToggle,
      supportsNativeSearch: context.capsSupportsNativeSearch,
    );
    dynamic apiContent;
    try {
      apiContent = await ChatService.buildUserContent(
        context.apiText,
        <PickedFileRef>[
          for (final a in context.attachments)
            PickedFileRef(a.name, a.path),
        ],
      );
    } catch (_) {
      apiContent = context.apiText;
    }
    final reply = await _runCompletion(
      chat,
      userApiContent: apiContent,
      toolNeedsFetch: context.toolNeedsFetch,
      toolSuppressSearch: context.toolSuppressSearch,
      toolFetchUrls: context.toolFetchUrls,
      preliminaryUsage: context.preliminaryUsage,
      chatToolId: context.chatToolId,
      requestedFileFormat: context.requestedFileFormat,
      documentContentType: context.documentContentType,
      documentLength: context.documentLength,
      cfgSnapshot: cfg,
      capsSnapshot: caps,
      existingReply: existingReply,
      continuationText: existingReply == null
          ? null
          : continuationInstruction(
              context,
              hasPartial: existingReply.content.trim().isNotEmpty,
            ),
      requestContext: context,
    );
    if (reply != null) {
      await _postProcessDocumentReply(chat, reply, context);
    }
    return reply;
  }

  /// L42: «Продолжить» прерванный ответ. Частичный текст остаётся
  /// в том же сообщении и дописывается; контекст — снимок исходного
  /// запроса (инструмент, формат, поиск, модель), а не текущие
  /// настройки экрана. Обычный чат без документа работает так же,
  /// просто без карточки файла в конце.
  Future<void> _continueInterrupted(Chat chat, ChatMessage reply) async {
    if (_isGenerating(chat)) return;
    final idx = chat.messages.indexOf(reply);
    if (idx < 0) return;
    ChatMessage? userMessage;
    for (var i = idx - 1; i >= 0; i--) {
      if (chat.messages[i].role == 'user') {
        userMessage = chat.messages[i];
        break;
      }
    }
    if (userMessage == null) {
      _snack('Исходный запрос не найден, отправьте его заново.');
      return;
    }
    final context = _textContextFor(chat, userMessage, reply);
    if (context == null) {
      _snack('Исходный запрос не найден, отправьте его заново.');
      return;
    }
    final gen = _beginGeneration(chat, 'text', () {});
    try {
      await _runTextFromContext(
        chat,
        userMessage,
        context,
        existingReply: reply,
      );
    } finally {
      _endGeneration(chat, gen);
    }
  }

  /// Повтор последнего запроса. Читает снимок из user-сообщения и
  /// воспроизводит ИСХОДНЫЙ маршрут: видео -> /v1/media, картинка ->
  /// images API, текст -> _runCompletion, озвучка -> /audio/speech
  /// (L1-tts-send), распознавание -> /audio/transcriptions.
  /// Без снимка (старая история) — ведёт себя как раньше (текстовый
  /// повтор), без падения.
  Future<void> _regenerate() async {
    final chat = store.current;
    if (chat == null || chat.messages.isEmpty || _isGenerating(chat)) {
      return;
    }
    final gen = _beginGeneration(chat, 'text', () {});
    try {
      await _regenerateInner(chat);
    } finally {
      _endGeneration(chat, gen);
    }
  }

  Future<void> _regenerateInner(Chat chat) async {
    ChatMessage? removedReply;
    if (chat.messages.last.role == 'assistant') {
      removedReply = chat.messages.removeLast();
    }
    if (chat.messages.isEmpty) return;
    _atBottom = true;
    _userScrolledUp = false;

    final last = chat.messages.last;
    final snap = last.role == 'user' ? last.generationSnapshot : null;

    // Старая история без снимка: контекст восстанавливается из
    // полей удалённого ответа и текста запроса (L42).
    if (snap == null) {
      if (effectiveConfig().apiKey.isEmpty) {
        _snack('Создайте и выберите профиль модели в настройках');
        return;
      }
      final context = _textContextFor(chat, last, removedReply);
      if (context == null) {
        await _runCompletion(chat);
      } else {
        await _runTextFromContext(chat, last, context);
      }
      return;
    }

    final route = snap.route.trim().toLowerCase();
    if (route != ModelTypes.text && _mediaBusyElsewhere(chat.id)) {
      _snack('В другом чате идёт генерация — дождитесь её '
          'завершения для медиа-запроса.');
      return;
    }
    if (route.isEmpty) {
      await _addGenErrorBubble(
        'Не удалось восстановить маршрут запроса из снимка. '
        'Отправьте запрос заново.',
      );
      return;
    }
    if (route == ModelTypes.text) {
      // L42: повтор текстового запроса несёт тот же контекст, что
      // и «Продолжить»: инструмент, формат файла и поиск снимка.
      final context = _textContextFor(chat, last, removedReply);
      if (context == null) {
        if (effectiveConfig().apiKey.isEmpty) {
          _snack('Создайте и выберите профиль модели в настройках');
          return;
        }
        await _runCompletion(chat);
      } else {
        await _runTextFromContext(chat, last, context);
      }
      return;
    }

    // A2-6: tts/stt — реальные аудио-маршруты: повтор перезапускает
    // соответствующий исполнитель, а не выбрасывает «Отправьте запрос
    // заново». STT без повторно прикреплённого аудио честно завершится
    // локальной ошибкой «Прикрепите аудиофайл…» от исполнителя.
    if (route == ModelTypes.tts || route == ModelTypes.stt) {
      if (snap.prompt.trim().isEmpty) {
        await _addGenErrorBubble(
          'В снимке запроса нет промпта — отправьте запрос заново.',
        );
        return;
      }
      final conn = _retryConnFor(snap);
      if (conn == null) {
        await _addGenErrorBubble(_retryConnectionError(snap));
        return;
      }
      if (route == ModelTypes.tts) {
        // L10-voice-deadend: повтор идёт по СНИМКУ выбора (голос/формат/
        // контракт/локальные пути образца), а не по текущему выбору
        // другой модели. Если образец пропал — платный запрос молча не
        // повторяется: пользователь получает понятное объяснение ДО POST.
        final params = Map<String, dynamic>.of(snap.parameters);
        final rawPaths = params['audio_sample_paths'] ?? params['audio_sample_path'];
        final samplePaths = <String>[];
        if (rawPaths is List) {
          for (final e in rawPaths) {
            final s = e?.toString().trim() ?? '';
            if (s.isNotEmpty) samplePaths.add(s);
          }
        } else if (rawPaths is String && rawPaths.trim().isNotEmpty) {
          samplePaths.add(rawPaths.trim());
        }
        if (samplePaths.isNotEmpty) {
          final missing = samplePaths
              .where((p) => !File(p).existsSync())
              .toList();
          if (missing.isNotEmpty) {
            await _addGenErrorBubble(
              'Повтор озвучки остановлен: образец голоса недоступен '
              '(${missing.length} файл(ов)). Прикрепите образец заново '
              'и отправьте запрос.',
            );
            return;
          }
        }
        final dynamic retryContent = samplePaths.isNotEmpty
            ? await AudioVoiceCapabilities.buildUserContentWithAudioSample(
                snap.prompt,
                samplePaths,
              )
            : snap.prompt;
        await _generateAudioSpeech(
          chat: chat,
          prompt: snap.prompt,
          apiContent: retryContent,
          conn: conn,
          snapshot: snap,
          parameters: params,
        );
      } else {
        await _generateAudioTranscription(
          chat: chat,
          apiContent: snap.prompt,
          conn: conn,
          snapshot: snap,
        );
      }
      return;
    }

    if (route != ModelTypes.image && route != ModelTypes.video) {
      await _addGenErrorBubble(
        'Не удалось восстановить маршрут запроса из снимка. '
        'Отправьте запрос заново.',
      );
      return;
    }
    if (snap.prompt.trim().isEmpty) {
      await _addGenErrorBubble(
        'В снимке запроса нет промпта — отправьте запрос заново.',
      );
      return;
    }

    // Восстановление подключения из снимка: если сменилось или OAuth истёк —
    // понятная ошибка в карточке, не молчаливый текстовый чат.
    final conn = _retryConnFor(snap);
    if (conn == null) {
      await _addGenErrorBubble(_retryConnectionError(snap));
      return;
    }

    // F1-retry-resume: повтор после сетевой ошибки ОПРОСА возвращается
    // к ТОЙ ЖЕ задаче. Если jobId в снимке нет (например, приложение было
    // завершено до первого события прогресса), живая задача ищется в
    // ActiveJobsStore по модели и промпту. Живая запись означает: задача
    // создана у провайдера и не завершена/не провалена — повтор
    // продолжает её опрос, БЕЗ нового POST /v1/media и БЕЗ новой
    // резервации. Проваленные на сервере задачи из хранилища удаляются
    // при фатальной ошибке, поэтому повтор честно создаёт новую задачу.
    if (snap.jobId.trim().isEmpty) {
      final liveId = await _genService.findLiveJobId(
        model: snap.modelId,
        prompt: snap.prompt,
      );
      if (liveId != null && liveId.isNotEmpty) {
        snap.jobId = liveId;
      }
    }

    // A2-8-T-REFS: параметры снимка содержат локальные пути референсов
    // ('images_paths') — исполнитель перекодирует их в data-URI перед
    // отправкой (GIF — первым кадром), поэтому повтор учитывает
    // референсы и не превращается молча в text-to-image.
    final params = Map<String, dynamic>.of(snap.parameters);
    if (route == ModelTypes.video) {
      await _generateVideo(
        chat: chat,
        prompt: snap.prompt,
        conn: conn,
        parameters: params,
        snapshot: snap,
      );
    } else {
      await _generateImage(
        chat: chat,
        prompt: snap.prompt,
        conn: conn,
        parameters: params,
        snapshot: snap,
      );
    }
  }

  /// L41: стоп останавливает генерацию только видимого чата,
  /// стримы других чатов продолжают жить.
  void _stop() {
    final id = store.current?.id;
    if (id == null) return;
    final gen = _generations[id];
    if (gen == null) return;
    gen.cancelled = true;
    gen.cancel();
  }

  Future<List<Tool>> _activeTools() async {
    try {
      final pr = presets.active;
      if (pr == null || pr.enabledToolIds.isEmpty) return const <Tool>[];
      final all = await storage.getTools();
      return [
        for (final t in all)
          if (pr.enabledToolIds.contains(t.id)) t,
      ];
    } catch (_) {
      return const <Tool>[];
    }
  }

  /// История диалога для API: полная упорядоченная цепочка вызовов
  /// инструментов сохраняется и в следующих ходах — assistant-сообщение
  /// получает `tool_calls`, следом идёт tool-ответ с `tool_call_id`.
  /// Карточки предзапроса поиска (это только UI: результат уже был
  /// встроен в system-контекст того запроса) и карточки без результата
  /// в историю не попадают.
  List<Map<String, dynamic>> _buildHistoryMessages(
    Chat chat,
    ChatMessage reply,
    EffectiveConfig cfg,
  ) {
    final msgs = <Map<String, dynamic>>[
      if (cfg.systemPrompt.trim().isNotEmpty)
        <String, dynamic>{
          'role': 'system',
          'content': '${cfg.systemPrompt.trim()}\n\n$kFileBlockInstruction',
        },
    ];
    for (final m in chat.messages) {
      if (identical(m, reply)) continue;
      if (m.isToolCall) {
        // Карточка предзапроса поиска: сам предзапрос уже встроил
        // результаты в system-контекст того запроса; tool-сообщение
        // без соответствующих tool_calls было бы некорректной историей.
        if (m.toolName == ChatService.preQueryToolName) continue;
        final result = m.toolResult.trim();
        if (m.toolName.trim().isEmpty || result.isEmpty) continue;
        final assistantIdx =
            msgs.lastIndexWhere((x) => x['role'] == 'assistant');
        if (assistantIdx < 0) continue;
        final callId = 'call_${m.id}';
        final assistant = msgs[assistantIdx];
        final rawCalls = assistant['tool_calls'];
        final calls = rawCalls is List<Map<String, dynamic>>
            ? rawCalls
            : <Map<String, dynamic>>[];
        calls.add(<String, dynamic>{
          'id': callId,
          'type': 'function',
          'function': <String, dynamic>{
            'name': m.toolName.trim(),
            'arguments':
                m.toolArgs.trim().isEmpty ? '{}' : m.toolArgs.trim(),
          },
        });
        assistant['tool_calls'] = calls;
        msgs.add(<String, dynamic>{
          'role': 'tool',
          'tool_call_id': callId,
          'content': result,
        });
        continue;
      }
      if (m.content.isEmpty) continue;
      // F1-retry-resume-heal1: литерал КАРТЫ (Map<String, dynamic>) —
      // `<String, dynamic>{...}`, а НЕ `<Map<String, dynamic>>{...}`
      // (один тип-аргумент перед `{` = SET-литерал: Set<Map<String,
      // dynamic>> не присваивается элементу List<Map<String, dynamic>>).
      msgs.add(<String, dynamic>{'role': m.role, 'content': m.content});
    }
    return msgs;
  }

  /// Добавляет/обновляет ожидающую медиа-часть инструмента (jobId
  /// виден для восстановления задачи после перезапуска без новой оплаты).
  /// F1-seedance-restore: пока реальный процент от сервера не пришёл
  /// (прогресс <= 0), часть помечается indeterminate — карточка показывает
  /// «в процессе…», а не выдуманные 0%.
  void _upsertPendingToolMedia(
    ChatMessage reply,
    String jobId,
    double progress,
  ) {
    for (int i = 0; i < reply.parts.length; i++) {
      final p = reply.parts[i];
      if (p is PendingPart && p.jobId == jobId) {
        reply.parts[i] = PendingPart(
          name: p.name,
          localPath: p.localPath,
          jobId: jobId,
          progress: progress,
          indeterminate: progress <= 0,
          debugSnippets: p.debugSnippets,
          debugLogPath: p.debugLogPath,
        );
        return;
      }
    }
    reply.parts.add(PendingPart(
      name: 'Медиа инструмента',
      jobId: jobId,
      progress: progress,
      indeterminate: progress <= 0,
    ));
  }

  /// Убирает ожидающую медиа-часть [jobId] — инструмент завершился ошибкой.
  void _removePendingToolMedia(ChatMessage reply, String jobId) {
    for (int i = 0; i < reply.parts.length; i++) {
      final p = reply.parts[i];
      if (p is PendingPart && p.jobId == jobId) {
        reply.parts.removeAt(i);
        return;
      }
    }
  }

  /// Материализует медиа-результат инструмента в ImagePart/VideoPart/
  /// AudioPart в том же ответе [reply]: локальный путь — как файл,
  /// http(s)/data — как ссылка. Ожидающая часть с [pendingJobId]
  /// замещается результатом.
  void _attachToolMedia(
    ChatMessage reply,
    List<ToolMedia> media,
    String? pendingJobId,
  ) {
    final pending = pendingJobId?.trim() ?? '';
    for (final m in media) {
      final url = m.url.trim();
      if (url.isEmpty) continue;
      final kind = m.kind.trim().toLowerCase();
      final clean = url.startsWith('file://')
          ? url.substring('file://'.length)
          : url;
      final isLocal = clean.startsWith('/');
      final MessagePart part;
      if (kind == 'video') {
        part = isLocal ? VideoPart.fromPath(clean) : VideoPart.fromUrl(url);
      } else if (kind == 'audio') {
        part = isLocal ? AudioPart.fromPath(clean) : AudioPart.fromUrl(url);
      } else {
        part = isLocal ? ImagePart.fromPath(clean) : ImagePart.fromUrl(url);
      }
      var replaced = false;
      if (pending.isNotEmpty) {
        for (int i = 0; i < reply.parts.length; i++) {
          final p = reply.parts[i];
          if (p is PendingPart && p.jobId == pending) {
            reply.parts[i] = part;
            replaced = true;
            break;
          }
        }
      }
      if (!replaced) reply.parts.add(part);
    }
  }

  /// Возвращает ответ при успешном завершении (не ошибка, не
  /// прерывание, не пустой) — вызывающий по нему решает, например,
  /// авто-открытие Canvas для «Создания документа». Остальные
  /// вызывающие результат игнорируют, как раньше.
  Future<ChatMessage?> _runCompletion(
    Chat chat, {
    dynamic userApiContent,
    bool toolNeedsFetch = false,
    bool toolSuppressSearch = false,
    List<String> toolFetchUrls = const <String>[],
    Map<String, dynamic>? preliminaryUsage,
    String chatToolId = '',
    String requestedFileFormat = '',
    String documentContentType = '',
    String documentLength = '',
    EffectiveConfig? cfgSnapshot,
    ActiveModelCapabilities? capsSnapshot,
    // L42: продолжение прерванного ответа дописывает то же
    // сообщение, а не создаёт новое и не теряет частичный текст.
    ChatMessage? existingReply,
    String? continuationText,
    TextRequestContext? requestContext,
  }) async {
    final reply = existingReply ??
        ChatMessage(
          id: newId(),
          role: 'assistant',
          chatToolId: chatToolId,
          requestedFileFormat: requestedFileFormat,
          documentContentType: documentContentType,
          documentLength: documentLength,
          // L41: маркер живого стрима; снимается при завершении.
          errorCode: 'streaming',
        );
    if (existingReply != null) {
      reply
        ..chatToolId = chatToolId
        ..requestedFileFormat = requestedFileFormat
        ..documentContentType = documentContentType
        ..documentLength = documentLength
        ..errorCode = 'streaming'
        ..errorText = '';
      if (!chat.messages.contains(reply)) chat.messages.add(reply);
    } else {
      chat.messages.add(reply);
    }
    // L41: у каждого текстового стрима свой ChatService — стримы
    // разных чатов параллельны и останавливаются по отдельности.
    final service = ChatService();
    _updateGeneration(chat, 'text', service.cancel);
    store.touch(chat);
    if (store.current?.id == chat.id) _toEnd();
    unawaited(store.save());

    final cfg = cfgSnapshot ?? effectiveConfig();
    // F2-search-provider: признак «модель принимает вызов инструментов»
    // для режима поиска «провайдер» — supportsTools каталога активной
    // модели. Данных нет (null) либо каталог недоступен — инструмент
    // НЕ блокируется: отсутствие данных не запрещает polza:web_search;
    // блокируем только явное supportsTools == false.
    bool modelAcceptsTools = true;
    // L59: лимит вывода каталога для документального запроса.
    int? catalogMaxCompletionTokens;
    var catalogSupportedParams = const <String>[];
    CatalogEntry? catalogEntry;
    try {
      final entry = await providerCatalog.lookup(
        _catalogConnectionIdFor(cfg.baseUrl),
        cfg.model.trim(),
      );
      catalogEntry = entry;
      modelAcceptsTools = entry.supportsTools != false;
      catalogMaxCompletionTokens = entry.maxCompletionTokens;
      catalogSupportedParams = entry.supportedParams;
    } catch (_) {
      modelAcceptsTools = true;
    }
    ChatService.toolSupportProbe =
        (m) => m.trim().toLowerCase() == cfg.model.trim().toLowerCase()
            ? modelAcceptsTools
            : true;
    // Уровень размышлений перечисляет только каталог активной модели:
    // выбранный уровень уходит провайдеру КАК ЕСТЬ, без ремапа (low не
    // превращается в medium, xhigh/max — в high). Выключенный уровень
    // ('off') для Polza — ЯВНЫЙ effort: none, а не отсутствие блока
    // (отсутствие блока означает поведение модели по умолчанию, не
    // обязательно «выключено»). Модель без заявленных размышлений —
    // блок не отправляется вовсе. Адаптивный reasoning (type/
    // effort_level) каталог не выражает — ничего не выдумываем.
    final caps = capsSnapshot ?? _activeModel.current;
    // L12-routerai-reasoning-toggle: у RouterAI-модели без уровней
    // каталога effort даёт тумблер (вкл — medium, выкл — none);
    // 'none' уходит как есть, а не через ReasoningMapper (он
    // превратил бы его в 'off' и блок reasoning не отправился бы).
    // Уровень каталога уходит как есть: значения вне enum
    // ReasoningLevel (например 'minimal' у amazon/ergo-1.0 на Polza)
    // нельзя пропускать через ReasoningMapper.fromId — он превращал
    // их в 'off' и блок reasoning не отправлялся вовсе.
    final String? reasoningEffort = caps.reasoningToggle
        ? ReasoningToggle.effortForSaved(
            requestContext?.reasoningLevel ?? settings.reasoningLevel)
        : ChatService.resolveReasoningEffort(
            supported: caps.reasoning,
            levels: caps.reasoningLevels,
            savedLevel: requestContext?.reasoningLevel ?? settings.reasoningLevel,
            defaultEffort: caps.reasoningDefault,
          );
    final msgs = _buildHistoryMessages(chat, reply, cfg);
    if (userApiContent != null) {
      for (int i = msgs.length - 1; i >= 0; i--) {
        if (msgs[i]['role'] == 'user') {
          msgs[i]['content'] = userApiContent;
          break;
        }
      }
    }
    // L42: частичный текст уходит модели как её собственный
    // оборванный ответ, следом — явная инструкция дописать его
    // по исходному заданию, а не начать документ заново.
    if (existingReply != null && continuationText != null) {
      if (reply.content.trim().isNotEmpty) {
        msgs.add(<String, dynamic>{
          'role': 'assistant',
          'content': reply.content,
        });
      }
      msgs.add(<String, dynamic>{
        'role': 'user',
        'content': continuationText,
      });
    }

    ChatMessage? toolMsg;
    GenError? genError;
    // L59: вид неполного ответа провайдера ('length' и т.п.), если
    // поток завершился неполно; '' — обычная ошибка либо успех.
    var incompleteKind = '';
    var lastPartialSave = DateTime.now();
    /// jobId последнего прогресса медиа-инструмента: по нему ожидающая
    /// часть замещается результатом (или снимается при ошибке).
    String? pendingMediaJobId;
    // Стоимость каждого раунда (usage провайдера): раундов может быть
    // несколько (вызовы инструментов), итог собирается из всех.
    // L25: сюда же usage короткого перевода темы для научных баз —
    // он не прячется вне показанной суммы.
    final roundCosts = <MessageCost>[
      if (preliminaryUsage != null)
        if (MessageCost.fromUsage(
              preliminaryUsage,
              providerCurrency:
                  cfg.baseUrl.toLowerCase().contains('routerai.ru')
                      ? 'RUB'
                      : null,
            )
            case final preliminaryCost?)
          preliminaryCost,
    ];
    final sources = <String>[];
    // L42: стоимость и источники уже полученных раундов прерванного
    // ответа не теряются и не дублируются: старые TextPart с
    // метаданными снимаются, итог пересобирается одной частью.
    if (existingReply != null) {
      for (final part in List<MessagePart>.of(reply.parts)) {
        if (part is TextPart && part.text.isEmpty) {
          if (part.cost != null) {
            // L51/журнал: эта сумма уже оплачена и записана при
            // прерывании (или входит в исторический итог до
            // журнала) — в показанный итог входит, в журнал второй
            // раз не пишется.
            roundCosts.add(part.cost!);
          }
          _mergeSources(sources, part.sources);
          reply.parts.remove(part);
        }
      }
    }
    // F4-markdown-root: слушатель onPaced (перезапись reply.content из
    // pacer.displayed) и подписка pacer?.displayed.addListener(onPaced)
    // удалены — это был КОРЕНЬ потери/дублирования пар `**`. Взаимодействие
    // было таким: ChatService._pacedStream сам пропускает каждый
    // chunk.content через pacer.add(...) и выдаёт наружу ТОЛЬКО порции
    // pacer.onTick (2-3 символа) и остаток pacer.flush() в onDone. При
    // этом Ticker пейсера на очередном кадре синхронно обновлял displayed
    // и выполнял onPaced: reply.content = pacer.shown. Чанк-порция,
    // положенная в StreamController в тот же момент, доезжала до цикла
    // await for ниже на следующем микротаске и конкатенировалась
    // (reply.content += ch.content) — длина становилась БОЛЬШЕ pacer.shown,
    // условие `shown.length > reply.content.length` переставало
    // срабатывать, и на стыках куски текста (порции по 2-3 символа —
    // как раз половинки `**слово**`) дублировались или рассинхронизировались.
    // Теперь единственный источник reply.content — цикл await for ниже:
    // контент собирается строго последовательно из StreamChunk (порции
    // пейсера + flush-остаток), без гонки между Ticker и контроллером.

    // Журнал и бюджеты: резерв перед отправкой одной транзакцией с
    // проверкой лимитов. Раунды именно этого запуска записываются
    // отдельными операциями; оплаченное до «Продолжить» и цена
    // роутера уже в журнале и второй раз не записываются.
    final financeActionId = newId();
    final searchAtRun =
        requestContext?.searchEnabled ?? chatSearch.enabled;
    final gate = await _financeGate(
      reservationId: '$financeActionId:reserve',
      kind: FinanceKind.answer,
      baseUrl: cfg.baseUrl,
      modelId: cfg.model.trim(),
      chatId: chat.id,
      maxNano: _financeTextMaxNano(
        catalogEntry,
        baseUrl: cfg.baseUrl,
        searchOrTools: searchAtRun ||
            toolNeedsFetch ||
            chatToolId == 'deep_research',
      ),
    );
    if (gate != null && !gate.allowed) {
      reply
        ..errorCode = 'budget'
        ..errorText = 'Бюджет GenTech: запрос не отправлен. '
            '${gate.blockedReason}. Лимиты меняются в настройках: '
            '«ЭКОНОМИКА» → «Расходы и бюджеты».';
      _endGeneration(chat);
      store.touch(chat);
      await store.save();
      return null;
    }
    final newRoundCosts = <MessageCost>[];
    var sawToolCall = false;

    try {
      final tools = await _activeTools();
      await for (final ch in service.sendMessage(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: cfg.model,
        messages: msgs,
        stream: cfg.stream,
        temperature: cfg.temperature,
        reasoningEffort: reasoningEffort,
        tools: tools,
        toolNeedsFetch: toolNeedsFetch,
        toolSuppressSearch: toolSuppressSearch,
        toolFetchUrls: toolFetchUrls,
        searchEnabledOverride: requestContext?.searchEnabled,
        searchModeOverride: requestContext?.searchMode,
        searchToolModelOverride: requestContext?.searchToolModel,
        webSearchSupportedOverride: requestContext?.webSearchSupported,
        // L59: документу — весь лимит вывода из каталога модели,
        // чтобы размышления и поиск не съели умолчание провайдера
        // до начала текста (finish_reason length на скрине Tedd).
        // Обычному ответу поле не добавляется.
        maxTokens: ChatService.maxTokensForRequest(
          documentRequest: chatToolId == 'create_document' ||
              requestedFileFormat.isNotEmpty,
          catalogMaxCompletionTokens: catalogMaxCompletionTokens,
          supportedParams: catalogSupportedParams,
        ),
      )) {
        if (ch.toolName != null) {
          sawToolCall = true;
          final jobId = (ch.toolJobId ?? '').trim();
          if (ch.toolStatus == toolStatusRunning) {
            if (jobId.isNotEmpty) {
              // Прогресс медиа-задачи инструмента: карточка ожидания
              // в том же ответе; jobId сохраняется в PendingPart для
              // возобновления после перезапуска (не новая платная задача).
              pendingMediaJobId = jobId;
              _upsertPendingToolMedia(reply, jobId, ch.toolProgress ?? 0);
            } else {
              // Начало вызова инструмента: карточка в чате.
              toolMsg = ChatMessage(
                id: newId(),
                role: 'tool_call',
                toolName: ch.toolName ?? '',
                toolArgs: ch.toolArgs ?? '',
                toolStatus: toolStatusRunning,
              );
              chat.messages.add(toolMsg);
            }
          } else {
            if (toolMsg != null) {
              toolMsg
                ..toolResult = ch.toolResult ?? ''
                ..toolStatus = ch.toolStatus ?? toolStatusDone;
            }
            // Типизированный медиа-результат инструмента: материализация
            // в ImagePart/VideoPart/AudioPart в том же ответе; при ошибке
            // инструмента ожидающая часть снимается, а не висит вечно.
            final media = ch.toolMedia;
            final pending = pendingMediaJobId;
            if (media != null && media.isNotEmpty) {
              _attachToolMedia(reply, media, pending);
            } else if (pending != null && pending.isNotEmpty) {
              _removePendingToolMedia(reply, pending);
            }
            pendingMediaJobId = null;
          }
          _scheduleUi();
          continue;
        }
        reply.content += ch.content;
        reply.reasoning += ch.reasoning;
        // L41: частичный ответ периодически на диск — смерть
        // процесса в фоне не теряет уже полученный текст.
        final now = DateTime.now();
        if (now.difference(lastPartialSave) >
            const Duration(seconds: 5)) {
          lastPartialSave = now;
          unawaited(store.save());
        }
        if (ch.usage != null) {
          final roundCost = MessageCost.fromUsage(
            ch.usage,
            // L22: RouterAI считает в рублях и currency в usage не шлёт.
            providerCurrency:
                cfg.baseUrl.toLowerCase().contains('routerai.ru')
                    ? 'RUB'
                    : null,
          );
          if (roundCost != null) {
            roundCosts.add(roundCost);
            newRoundCosts.add(roundCost);
          }
        }
        _mergeSources(sources, ch.sources);
        _scheduleUi();
      }
    } catch (e) {
      if (!service.wasCancelled) {
        genError = GenErrorMapper.fromException(e);
        if (e is ChatServiceException) incompleteKind = e.incompleteKind;
      }
    }

    _uiTimer?.cancel();
    _uiTimer = null;
    final err = genError;
    // L41: соединение умерло, пока приложение было в фоне
    // (система заморозила процесс/сокет) — это прерванный ответ,
    // а не «Проблема с сетью» с нуля: частичный текст остаётся,
    // под ним честная плашка с «Продолжить». Настоящая сетевая
    // ошибка в активном приложении показывается как раньше.
    final gen = _generations[chat.id];
    final interruptedInBackground = err != null &&
        (gen?.backgrounded ?? false) &&
        (err.code == 'network' || err.code == 'timeout');
    // L59: лимит длины вывода и оборванный поток — прерванный ответ,
    // а не «Ошибка генерации»: частичный текст (если успел прийти)
    // остаётся на экране, «Продолжить» дописывает его новым платным
    // запросом, авто-повтора нет. length приходит от провайдера
    // штатным завершением потока: сворачивание приложения его не
    // создаёт, генерация в фоне дожила до лимита (размышления и
    // поиск съели умолчание провайдера) — текст плашки честно про
    // лимит, а не про фон. Без текста объясняем, куда мог уйти
    // лимит, и что «Продолжить» — новый платный запрос.
    final incompleteInterrupted =
        incompleteKind == 'length' || incompleteKind == 'broken_stream';
    if (incompleteInterrupted) {
      final hasPartial = reply.content.trim().isNotEmpty;
      reply
        ..errorCode = 'interrupted'
        ..errorText = switch ((incompleteKind, hasPartial)) {
          ('length', true) => 'Модель достигла лимита длины ответа и '
              'не успела закончить. Частичный текст сохранён; '
              '«Продолжить» допишет его с того же места новым '
              'платным запросом.',
          ('length', false) => 'Модель достигла лимита длины ответа, '
              'не успев написать текст: лимит мог уйти на '
              'размышления и поиск. «Продолжить» отправит новый '
              'платный запрос; если повторится, отключите '
              'размышления или поиск либо попросите документ короче.',
          (_, true) => 'Соединение оборвалось до конца ответа. '
              'Частичный текст сохранён; «Продолжить» допишет его '
              'с того же места новым платным запросом.',
          (_, false) => 'Соединение оборвалось до начала ответа. '
              '«Продолжить» отправит новый платный запрос.',
        };
    } else if (interruptedInBackground) {
      reply
        ..errorCode = 'interrupted'
        ..errorText = 'Ответ прервался, пока приложение было '
            'свёрнуто. Частичный текст сохранён; «Продолжить» '
            'допишет его с того же места новым платным запросом.';
    } else if (err != null) {
      reply
        ..errorCode = err.code
        ..errorText = GenErrorMapper.detailsOf(err);
    } else if (reply.content.isEmpty &&
        reply.reasoning.isEmpty &&
        reply.parts.isEmpty) {
      chat.messages.remove(reply);
    }
    if (err == null) {
      reply
        ..errorCode = ''
        ..errorText = '';
    }
    // L51: стоимость оплаченных раундов не теряется при сетевой
    // ошибке/прерывании/отмене — итог прикрепляется и при err.
    // L59: неполный ответ (length/обрыв) оплачен заведомо: usage не
    // пришёл — честное «Стоимость неизвестна», а не молчание.
    if (chat.messages.contains(reply) &&
        (err == null ||
            roundCosts.isNotEmpty ||
            incompleteKind.isNotEmpty)) {
      // Итоговая стоимость всех раундов: токены суммируются всегда,
      // суммы — только при одной известной валюте у всех раундов.
      final usageCost = _sumRoundCosts(roundCosts) ??
          // L51: провайдер не прислал usage — честно «стоимость
          // неизвестна», а не молчание и не ноль.
          const MessageCost(diagnostic: 'usage отсутствует в ответе');
      reply.parts.add(TextPart(
        '',
        cost: usageCost,
        sources: List<String>.of(sources),
      ));
    }
    // Журнал: каждый раунд этого запуска — отдельная запись;
    // родительский usage уже включает серверный поиск провайдера,
    // отдельной суммой поиск не прибавляется. Прерывание/отмена/
    // ошибка сохраняют уже оплаченные раунды, резерв при неполной
    // цене остаётся «уточняется», а не освобождается.
    {
      final entries = <FinanceEntry>[
        for (var i = 0; i < newRoundCosts.length; i++)
          UsageCost.entryFromMessageCost(
            id: '$financeActionId:round:$i',
            kind: sawToolCall
                ? FinanceKind.toolModel
                : FinanceKind.answer,
            cost: newRoundCosts[i],
            providerId: _financeProviderId(cfg.baseUrl),
            modelId: cfg.model.trim(),
            chatId: chat.id,
            messageId: reply.id,
            note: searchAtRun
                ? 'включая серверный поиск провайдера, если был'
                : '',
          ),
      ];
      if (entries.isEmpty) {
        entries.add(UsageCost.entryFromMessageCost(
          id: '$financeActionId:round:0',
          kind: FinanceKind.answer,
          cost: null,
          providerId: _financeProviderId(cfg.baseUrl),
          modelId: cfg.model.trim(),
          chatId: chat.id,
          messageId: reply.id,
          note: 'usage отсутствует в ответе',
        ));
      }
      final fullyKnown = err == null &&
          !service.wasCancelled &&
          incompleteKind.isEmpty &&
          newRoundCosts.isNotEmpty &&
          newRoundCosts.every(
            (c) => c.cost != null && c.cost!.isFinite && !c.isPartial,
          );
      _financeSettle(
        entries: entries,
        reservationId: '$financeActionId:reserve',
        fullyKnown: fullyKnown,
      );
    }
    if (err == null &&
        chat.messages.contains(reply) &&
        reply.content.trim().isNotEmpty) {
      await _materializeResponseFiles(reply, cfg.model.trim());
    }
    final success = err == null &&
        !service.wasCancelled &&
        chat.messages.contains(reply) &&
        reply.content.trim().isNotEmpty;
    _endGeneration(chat);
    if (!mounted) {
      await store.save();
      return success ? reply : null;
    }
    store.touch(chat);
    await store.save();
    if (err == null &&
        store.current?.id == chat.id &&
        settings.autoTts &&
        reply.content.trim().isNotEmpty) {
      ttsService.speakAuto(reply.id, reply.content);
    }
    return success ? reply : null;
  }

  // Итог чата больше не накапливается в Chat.totalCost: каждая
  // платная операция пишется в финансовый журнал (finance_* в той
  // же SQLite-базе), totalCost заморожен как исторический итог до
  // журнала. Оценка (isEstimate) в фактический итог не входит —
  // в журнале она предварительная запись.

  /// Итоговая стоимость раундов одного ответа: счётчики токенов
  /// складываются всегда; суммы — только когда все раунды с суммой
  /// сообщили одну и ту же известную валюту. Разные валюты (итоговая
  /// сумма не выдумывается: cost остаётся null, валюта пустая) и суммы
  /// без валюты в итоговую сумму не складываются.
  static MessageCost? _sumRoundCosts(List<MessageCost> rounds) {
    if (rounds.isEmpty) return null;
    var prompt = 0;
    var completion = 0;
    double? amount;
    var currency = '';
    var sawAmount = false;
    var missingAmount = false;
    var conflicting = false;
    var diagnostic = '';
    for (final c in rounds) {
      prompt += c.promptTokens;
      completion += c.completionTokens;
      if (diagnostic.isEmpty && c.diagnostic.isNotEmpty) {
        diagnostic = c.diagnostic;
      }
      // «Суммы нет» — это null cost и/или пустая валюта (R6: откат
      // non-nullable адаптации, где ноль выдавался за отсутствие данных).
      final sum = c.cost;
      final cur = c.currency.trim().toUpperCase();
      if (sum == null || cur.isEmpty) {
        // L51: раунд без суммы делает итог частичным («от X ₽»).
        missingAmount = true;
        continue;
      }
      sawAmount = true;
      if (currency.isEmpty) {
        currency = cur;
        amount = sum;
      } else if (currency == cur) {
        amount = (amount ?? 0) + sum;
      } else {
        conflicting = true;
      }
    }
    if (conflicting) {
      // Суммы противоречат друг другу: итоговую сумму не выдумываем —
      // остаются только счётчики токенов (cost null, валюта пустая).
      return MessageCost(
        promptTokens: prompt,
        completionTokens: completion,
        diagnostic: diagnostic,
      );
    }
    if (!sawAmount) {
      // Ни один раунд не сообщил сумму: только токены, ничего не нулём.
      return MessageCost(
        promptTokens: prompt,
        completionTokens: completion,
        diagnostic: diagnostic,
      );
    }
    return MessageCost(
      cost: amount,
      currency: currency,
      promptTokens: prompt,
      completionTokens: completion,
      isPartial: missingAmount,
      diagnostic: diagnostic,
    );
  }

  // ---------- интерфейс ----------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[store, settings, presets]),
      builder: (context, _) {
        final chat = store.current;
        final p = settings.palette;
        final cfg = effectiveConfig();
        final activeModel = cfg.model
            .trim()
            .replaceFirst(RegExp(r'^models/', caseSensitive: false), '');
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 76,
            // U1-chat-pinch: собственная кнопка шторки — щипок сбрасывается
            // ДО открытия HistoryDrawer, состояние жеста не переживает
            // переход экрана. Builder нужен, чтобы Scaffold.of(ctx)
            // нашёл этот Scaffold.
            leading: Builder(
              builder: (ctx) => IconButton(
                tooltip: 'История чатов',
                icon: const Icon(Icons.menu),
                onPressed: () {
                  _resetPinchState();
                  Scaffold.of(ctx).openDrawer();
                },
              ),
            ),
            title: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  chat?.title ?? 'Новый чат',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: _openQuickAccess,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                      border:
                          Border.all(color: p.accent.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.speed, size: 15, color: p.accent),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            activeModel.isEmpty
                                ? 'Быстрый доступ'
                                : activeModel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            softWrap: false,
                            style: fontStyle(
                              activeModel.isEmpty
                                  ? settings.bodyFont
                                  : settings.codeFont,
                              size: 12,
                              height: 1.2,
                              weight: FontWeight.w600,
                              color: p.accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.expand_more, size: 15, color: p.accent),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              const ThemeToggleAction(),
              IconButton(
                tooltip: 'Новый чат',
                icon: const Icon(Icons.add_comment_outlined),
                // L41: новый чат доступен и во время генерации —
                // стрим живёт в своём чате.
                onPressed: () {
                  _switchVisibleChat('');
                  store.startNew();
                  _recordChatModel(store.current);
                  _opened();
                },
              ),
              IconButton(
                tooltip: 'Настройки',
                icon: const Icon(Icons.tune_rounded),
                onPressed: () {
                  // U1-settings-guard: фокус клавиатуры снимается ДО
                  // навигации — закрытие клавиатуры не конкурирует с
                  // разметкой нижней части SettingsScreen (тяжёлый
                  // RichMarkdown + sync каталога при открытии).
                  // U1-chat-pinch: щипок сбрасывается перед переходом.
                  FocusManager.instance.primaryFocus?.unfocus();
                  _resetPinchState();
                  ttsService.stop();
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  );
                },
              ),
            ],
          ),
          drawer: HistoryDrawer(
            // L41: история всегда доступна; чаты с живой
            // генерацией помечены индикатором.
            enabled: true,
            generatingChatIds: _generations.keys.toSet(),
            onNewChat: () => _switchVisibleChat(''),
            onOpened: _opened,
            // L6a-perchat-model-restore: открытие чата из истории
            // восстанавливает модель этого чата (шапка быстрого доступа,
            // чипы и параметры панели следуют за ней сразу, без лишнего
            // тапа); новый/старый чат без модели фиксирует текущую.
            onChatOpening: (chat) => unawaited(_onChatActivated(chat)),
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (store.historyRecoveryNeeded)
                  _historyRecoveryBanner(context, p),
                if (!store.historyRecoveryNeeded &&
                    store.historyError != null)
                  _historyErrorBanner(context, p),
                Expanded(child: _messages(chat, p)),
                _attachmentActions(p),
                ListenableBuilder(
                  listenable: _activeModel,
                  builder: (ctx, _) {
                    final caps = _activeModel.current;
                    final effType = _effectiveModelType;
                    final effectiveLevel = caps.reasoningToggle
                        ? (ReasoningToggle.isOn(settings.reasoningLevel)
                            ? ReasoningLevel.medium
                            : ReasoningLevel.off)
                        : (caps.reasoning && caps.reasoningLevels.isNotEmpty)
                            ? ReasoningMapper.fromId(settings.reasoningLevel)
                            : ReasoningLevel.off;
                    // L10-voice-deadend: композер TTS/STT получает
                    // вложения (образец голоса/аудио) даже когда
                    // supportsReferenceImages == false — иначе образец
                    // клонирования был не виден и не удалялся.
                    final audioComposer = caps.kind == ActiveModelKind.tts ||
                        caps.kind == ActiveModelKind.stt;
                    final passComposerAttachments =
                        caps.supportsReferenceImages || audioComposer;
                    return AdaptiveChatInputBar(
                      key: ValueKey('${caps.identity.key}|$effType'),
                      config: _currentConfig,
                      capabilities: caps,
                      controller: _input,
                      modelType: effType,
                      audioCapabilities: _audioCapabilities,
                      attachmentsBusy: _attachments.any((a) => a.isBusy),
                      onAspectRatioChanged: (r) => _aspectRatio = r,
                      // V7-3 (Б3/п.8): длительность — nullable-канал;
                      // null означает «у модели нет длительностей» —
                      // старое значение предыдущей модели не остаётся.
                      onDurationChanged: (d) => _videoDuration = d,
                      onResolutionChanged: (r) => _mediaResolution = r,
                      onQualityChanged: (q) => _mediaQuality = q,
                      // M1-manual-params-seed: seed из листа «Свои
                      // параметры модели» — тот же канал, что и duration.
                      onSeedChanged: (s) => _mediaSeed = s,
                      // V7-3: панель сохранила override параметров —
                      // контроллер активной модели немедленно
                      // пере-резолвится: mergedParamsFor и caps.params
                      // обновятся без ожидания следующего события.
                      onParamsOverrideSaved: () {
                        unawaited(_syncActiveModel(effectiveConfig().model));
                      },
                      streaming: _streaming,
                      reasoningLevel: effectiveLevel.index,
                      onCycleReasoning: _cycleReasoning,
                      onToggleMic: _toggleMic,
                      onAttach: _attach,
                      onSend: _send,
                      onStop: _stop,
                      // G2-media-references + L10-voice-deadend: референсы
                      // и образец голоса/аудио + их удаление.
                      mediaAttachments: passComposerAttachments
                          ? List<AttachmentDraft>.of(_attachments)
                          : const <AttachmentDraft>[],
                      onRemoveMediaAttachment: passComposerAttachments
                          ? (i) => setState(() {
                                if (i >= 0 && i < _attachments.length) {
                                  _attachments.removeAt(i);
                                }
                              })
                          : null,
                      onStartLive: () {
                        // U1-chat-pinch: щипок сбрасывается перед
                        // переходом на LiveScreen.
                        _resetPinchState();
                        ttsService.stop();
                        final key = googleLiveApiKey();
                        Navigator.push(
                          ctx,
                          MaterialPageRoute(
                            builder: (_) => LiveScreen(apiKey: key),
                          ),
                        );
                      },
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// L34: собрать файл запрошенного формата из готового документа
  /// и повесить метаданные на сообщение (карточка в чате, переживает
  /// перезапуск). Несобираемый формат (DOCX/XLSX, PDF из HTML)
  /// здесь молча пропускается: MessageView покажет честную карточку
  /// с доступными форматами по requestedFileFormat на сообщении.
  Future<void> _maybeGenerateRequestedFile(
    Chat chat,
    ChatMessage reply,
    String requestedFormat,
  ) async {
    if (reply.content.trim().isEmpty ||
        isCanvasClarification(reply.content)) {
      return;
    }
    final candidate = canvasCandidateFor(reply.content,
        force: true, contentType: reply.documentContentType);
    if (candidate == null) return;
    if (!isSupportedGeneratedFormat(
        requestedFormat, candidate.type, candidate.language,
        contentType: candidate.contentType)) {
      return;
    }
    try {
      final source = resolveGeneratedFileSource(candidate: candidate);
      if (source == null) return;
      reply.generatedFile = await generateAndStoreFile(
        messageId: reply.id,
        source: source,
        requestedFormat: requestedFormat,
      );
      store.touch(chat);
      await store.save();
      if (mounted) setState(() {});
    } catch (_) {
      // Документ готов и откроется в Canvas как раньше; файл можно
      // сделать кнопкой под ответом. Молча не теряем и не изображаем
      // готовую карточку.
      if (mounted && store.current?.id == chat.id) {
        _snack('Документ готов, но файл собрать не удалось. '
            'Можно сделать файл кнопкой «Сделать файлом» под ответом.');
      }
    }
  }

  /// L34: «Сделать файлом» под ответом и «Пересобрать» на карточке.
  /// Источник — текущий документ Canvas с правками, если он есть,
  /// иначе текст ответа. Нового запроса к модели нет: сборка
  /// полностью локальная существующим генератором.
  Future<void> _makeFileForMessage(
    Chat chat,
    ChatMessage message,
    String format, {
    bool rebuild = false,
  }) async {
    if (isCanvasClarification(message.content)) return;
    // L60: оборванная генерация в файл не оформляется и платного
    // повтора не запускает: сначала «Продолжить» в чате.
    if (message.errorCode.trim() == 'interrupted' ||
        message.errorCode.trim() == 'streaming') {
      _snack('Ответ не закончен. Сначала продолжите его в чате, '
          'потом файл соберётся из готового документа.');
      return;
    }
    CanvasDocument? doc;
    try {
      doc = await CanvasStore()
          .load(CanvasDocument.idFor(chat.id, message.id));
    } catch (_) {
      doc = null;
    }
    final candidate = canvasCandidateFor(
      message.content,
      force: message.chatToolId == 'create_document',
      contentType: message.documentContentType,
    );
    final source =
        resolveGeneratedFileSource(document: doc, candidate: candidate);
    if (source == null) {
      _snack('Из этого ответа документ не собирается.');
      return;
    }
    if (!isSupportedGeneratedFormat(format, source.type, source.language,
        contentType: source.contentType)) {
      _snack('Формат ${format.toUpperCase()} из этого документа '
          'пока не собирается.');
      return;
    }
    try {
      final meta = await generateAndStoreFile(
        messageId: message.id,
        source: source,
        requestedFormat: format,
      );
      message.generatedFile = meta;
      // L49-B7: ручное «Сделать файлом»/пересборка не помечает
      // ответ как сразу запрошенный файлом — иначе обычный
      // длинный ответ сворачивался в карточку с повторением.
      store.touch(chat);
      await store.save();
      if (mounted) setState(() {});
      _snack(rebuild
          ? 'Файл пересобран: ${meta.fileName}'
          : 'Файл готов: ${meta.fileName}');
    } catch (_) {
      _snack('Не удалось собрать файл, документ не изменён.');
    }
  }

  /// Canvas v1: открыть ответ модели документом. Повторное открытие
  /// того же сообщения даёт тот же документ с его версиями
  /// (CanvasStore.openOrCreate по паре чат+сообщение).
  Future<void> _openCanvas(Chat chat, ChatMessage message) async {
    // Документ инструмента «Создание документа» открывается в обход
    // порога длины (намерение явно, в том числе короткий документ и
    // повторное открытие кнопкой); уточняющий вопрос вместо
    // документа в Canvas не открывается никогда.
    final toolDocument = message.chatToolId == 'create_document';
    if (toolDocument && isCanvasClarification(message.content)) return;
    final candidate = canvasCandidateFor(message.content,
        force: toolDocument,
        contentType: message.documentContentType);
    if (candidate == null) return;
    final canvasStore = CanvasStore();
    final doc = await canvasStore.openOrCreate(
      chatId: chat.id,
      messageId: message.id,
      candidate: candidate,
    );
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CanvasScreen(
          document: doc,
          store: canvasStore,
          editRunner: _canvasEdit,
          // Открыли из карточки готового файла (или авто-открытие
          // после запроса файла): формат в шапке Canvas тот же,
          // что у файла, «Поделиться»/«Сохранить» дают его же.
          initialExportFormat: message.generatedFile?.format,
          // L49-B7: полный готовый файл, а не только формат.
          generatedFile: message.generatedFile,
          // L46: смена формата в Canvas пересобирает файл —
          // карточка под ответом показывает новый формат.
          onMetaChanged: (meta) {
            message.generatedFile = meta;
            store.touch(chat);
            store.save();
            if (mounted) setState(() {});
          },
        ),
      ),
    );
    // L34: документ могли отредактировать в Canvas — карточка файла
    // под ответом должна перепроверить устаревание по возвращении.
    if (mounted) setState(() {});
  }

  /// Canvas v1: правка документа текущей моделью/подключением чата
  /// существующим ChatService. Уровень размышлений резолвится так же,
  /// как в обычном ответе: каталог активной модели, значение как есть;
  /// у RouterAI без уровней — тумблер. Стоимость форматируется как
  /// строка под ответом в чате, с учётом тумблера showCost.
  Future<CanvasEditOutcome> _canvasEdit(CanvasEditRequest request) async {
    final cfg = effectiveConfig();
    if (cfg.model.trim().isEmpty) {
      throw Exception('Модель не выбрана.');
    }
    final caps = _activeModel.current;
    final String? reasoningEffort = caps.reasoningToggle
        ? ReasoningToggle.effortForSaved(settings.reasoningLevel)
        : ChatService.resolveReasoningEffort(
            supported: caps.reasoning,
            levels: caps.reasoningLevels,
            savedLevel: settings.reasoningLevel,
            defaultEffort: caps.reasoningDefault,
          );
    // Журнал: правка документа — отдельная платная операция со
    // своим резервом; строгий бюджет блокирует до отправки.
    final financeActionId = newId();
    CatalogEntry? canvasEntry;
    try {
      canvasEntry = await providerCatalog.lookup(
        _catalogConnectionIdFor(cfg.baseUrl),
        cfg.model.trim(),
      );
    } catch (_) {}
    final gate = await _financeGate(
      reservationId: '$financeActionId:reserve',
      kind: FinanceKind.canvasEdit,
      baseUrl: cfg.baseUrl,
      modelId: cfg.model.trim(),
      chatId: store.current?.id ?? '',
      maxNano: _financeTextMaxNano(
        canvasEntry,
        baseUrl: cfg.baseUrl,
        searchOrTools: false,
      ),
    );
    if (gate != null && !gate.allowed) {
      throw Exception(
          'Бюджет GenTech: правка не отправлена. ${gate.blockedReason}');
    }
    final ChatResult result;
    try {
      result = await ChatService().sendMessageResult(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: cfg.model,
        messages: buildCanvasEditMessages(request),
        temperature: cfg.temperature,
        reasoningEffort: reasoningEffort,
      );
    } catch (e) {
      // Отключение/ошибка после отправки: резерв не освобождается,
      // цена честно неизвестна.
      _financeSettle(
        entries: <FinanceEntry>[
          UsageCost.entryFromMessageCost(
            id: '$financeActionId:canvas',
            kind: FinanceKind.canvasEdit,
            cost: null,
            providerId: _financeProviderId(cfg.baseUrl),
            modelId: cfg.model.trim(),
            chatId: store.current?.id ?? '',
            note: 'правка не завершилась: ${request.title}',
          ),
        ],
        reservationId: '$financeActionId:reserve',
        fullyKnown: false,
      );
      rethrow;
    }
    final text = normalizeCanvasEditResult(request, result.text);
    if (text.trim().isEmpty) {
      throw Exception('Модель вернула пустой текст.');
    }
    final cost = MessageCost.fromUsage(
      result.usage,
      providerCurrency:
          cfg.baseUrl.toLowerCase().contains('routerai.ru') ? 'RUB' : null,
    );
    _financeSettle(
      entries: <FinanceEntry>[
        UsageCost.entryFromMessageCost(
          id: '$financeActionId:canvas',
          kind: FinanceKind.canvasEdit,
          cost: cost,
          providerId: _financeProviderId(cfg.baseUrl),
          modelId: cfg.model.trim(),
          chatId: store.current?.id ?? '',
          note: request.title,
        ),
      ],
      reservationId: '$financeActionId:reserve',
      fullyKnown: cost?.cost != null,
    );
    var costLabel = settings.showCost ? 'Стоимость неизвестна' : '';
    if (cost != null) {
      final hasAmount = settings.showCost &&
          cost.cost != null &&
          cost.currency.trim().isNotEmpty;
      if (hasAmount) {
        costLabel = cost.totalTokens > 0
            ? '${cost.isEstimate ? '≈ ' : ''}${cost.formatted} · ${cost.totalTokens} ток.'
            : '${cost.isEstimate ? '≈ ' : ''}${cost.formatted}';
      } else if (settings.showCost && cost.cost == null) {
        costLabel = cost.totalTokens > 0
            ? 'Стоимость неизвестна · ${cost.totalTokens} ток.'
            : 'Стоимость неизвестна';
      } else if (cost.totalTokens > 0) {
        costLabel = '${cost.totalTokens} ток.';
      } else {
        costLabel = '';
      }
    }
    return CanvasEditOutcome(text: text, costLabel: costLabel);
  }

  Widget _messages(Chat? chat, Palette p) {
    if (chat == null || chat.messages.isEmpty) return _empty(p);
    final msgs = chat.messages;
    return Stack(
      children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: _up,
            child: SelectionArea(
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: ListView.builder(
                  controller: _scroll,
                  // L63: высоты соседних сообщений известны заранее,
                  // оценка maxScrollExtent не плавает при листании
                  // (дёргания и артефакты, живой тест #1084).
                  cacheExtent: 1200,
                  physics: _pinching
                      ? const NeverScrollableScrollPhysics()
                      : const ClampingScrollPhysics(),
                  padding: const EdgeInsets.only(top: 4, bottom: 88),
                  itemCount: msgs.length,
                  itemBuilder: (context, i) {
                    final m = msgs[i];
                    final isLast = i == msgs.length - 1;
                    final chatGenerating = _isGenerating(chat);
                    final live =
                        chatGenerating && isLast && m.role == 'assistant';
                    final canRegenerate =
                        !chatGenerating && isLast && m.role == 'assistant';
                    final view = MessageView(
                      key: ValueKey(m.id),
                      message: m,
                      streaming: live,
                      onRegenerate: canRegenerate ? _regenerate : null,
                      onContinueInterrupted: canRegenerate &&
                              m.errorCode.trim() == 'interrupted'
                          ? () => _continueInterrupted(chat, m)
                          : null,
                      // I2-image-restore-chat: кнопка «Повторить» на
                      // зависшей карточке ожидания — возобновление опроса
                      // той же задачи без нового POST.
                      onResumePendingJob: _resumePendingJobById,
                      // Canvas v1: длинный ответ/код/HTML — документом
                      // отдельным экраном, привязка к чату и сообщению.
                      onOpenCanvas: () => _openCanvas(chat, m),
                      // L34: карточка готового файла и «Сделать файлом»
                      // под ответом, сборка локально без модели.
                      chatId: chat.id,
                      onMakeFile: (format) =>
                          _makeFileForMessage(chat, m, format),
                      onRebuildFile: () => _makeFileForMessage(
                        chat,
                        m,
                        m.generatedFile?.format ?? 'pdf',
                        rebuild: true,
                      ),
                      // L36-viewer: Canvas из просмотрщика с
                      // ожиданием возврата; конвертация формата в
                      // просмотрщике обновляет карточку и чат.
                      onOpenCanvasAsync: () => _openCanvas(chat, m),
                      onFileMetaChanged: (meta) {
                        m.generatedFile = meta;
                        store.touch(chat);
                        unawaited(store.save());
                        if (mounted) setState(() {});
                      },
                    );
                    if (isLast && !_isGenerating(chat) && m.role == 'user') {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          view,
                          Padding(
                            padding: const EdgeInsets.only(left: 12),
                            child: TextButton.icon(
                              onPressed: _regenerate,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить запрос'),
                            ),
                          ),
                        ],
                      );
                    }
                    return view;
                  },
                ),
              ),
            ),
          ),
        ),
        // L27+L40: полупрозрачные стрелки прокрутки по центру:
        // вниз — внизу по центру как была до сдвига вправо
        // (Tedd вернул её к середине), вверх — такая же по
        // центру сверху, появляется при листании вверх. Пилюли
        // чуть уже и выше, более вертикальные, чтобы меньше
        // закрывали текст; прячутся сами после паузы.
        Positioned(
          left: 0,
          right: 0,
          bottom: 14,
          child: Center(
            child: _scrollArrow(
              p,
              key: const ValueKey('l27_scroll_to_bottom'),
              icon: Icons.arrow_downward_rounded,
              visible: _scrollBtnVisible,
              onTap: _scrollToBottom,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 8,
          child: Center(
            child: _scrollArrow(
              p,
              key: const ValueKey('l40_scroll_to_top'),
              icon: Icons.arrow_upward_rounded,
              visible: _scrollUpBtnVisible,
              onTap: _scrollToTop,
            ),
          ),
        ),
      ],
    );
  }

  /// Полупрозрачная вертикальная пилюля-стрелка прокрутки
  /// (L40): узкая и высокая, по центру экрана; невидимая не
  /// перехватывает жесты списка.
  Widget _scrollArrow(
    Palette p, {
    required Key key,
    required IconData icon,
    required bool visible,
    required VoidCallback onTap,
  }) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        key: key,
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Material(
          color: p.surface.withValues(alpha: 0.72),
          shape: StadiumBorder(
            side: BorderSide(color: p.accent.withValues(alpha: 0.45)),
          ),
          elevation: 2,
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 34,
              height: 46,
              child: Icon(icon, size: 20, color: p.accent),
            ),
          ),
        ),
      ),
    );
  }

  /// Кнопка «Вниз»: возвращает список к нижнему краю.
  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    _hideScrollButton();
    setState(() {
      _atBottom = true;
      _userScrolledUp = false;
    });
    _scroll
        .animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        )
        .then((_) {
      // L27: у ленивого списка maxScrollExtent — оценка, она растёт
      // по мере построения сообщений внизу; после анимации дожимаем
      // до настоящего низа, иначе тап останавливался за ~300 px.
      if (!mounted || !_scroll.hasClients) return;
      final pos = _scroll.position;
      if (pos.pixels < pos.maxScrollExtent - 1) {
        _scroll.jumpTo(pos.maxScrollExtent);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final pos2 = _scroll.position;
          if (pos2.pixels < pos2.maxScrollExtent - 1) {
            _scroll.jumpTo(pos2.maxScrollExtent);
          }
        });
      }
    });
  }

  Widget _empty(Palette p) {
    // L15: простые стартеры сеткой 2x2 — только подставляют начало
    // запроса в поле ввода, режимы не переключают.
    const starters = <(IconData, String, String)>[
      (Icons.lightbulb_outline_rounded, 'Объясни простыми словами', 'Объясни простыми словами '),
      (Icons.mail_outline_rounded, 'Напиши письмо', 'Напиши письмо '),
      (Icons.checklist_rounded, 'Составь план', 'Составь план '),
      (Icons.auto_awesome_outlined, 'Придумай идеи', 'Придумай идеи '),
    ];
    Widget starterCard((IconData, String, String) item) {
      return Expanded(
        child: Material(
          color: p.surface,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              _input.text = item.$3;
              _input.selection =
                  TextSelection.collapsed(offset: _input.text.length);
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.$1, size: 20, color: p.accent),
                  const SizedBox(height: 10),
                  Text(
                    item.$2,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: p.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.speed, size: 40, color: p.accent),
            const SizedBox(height: 16),
            Text(
              'GenTech Chat',
              style: fontStyle(
                settings.bodyFont,
                size: 26,
                weight: FontWeight.w600,
                color: p.text,
              ),
            ),
            ListenableBuilder(
              listenable: polzaAuth,
              builder: (context, _) {
                if (effectiveConfig().apiKey.trim().isNotEmpty ||
                    polzaAuth.isAuthenticated) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: FilledButton.icon(
                    onPressed: polzaAuth.isAuthenticating
                        ? null
                        : polzaAuth.startOAuthPkceFlow,
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    label: Text(
                      polzaAuth.isAuthenticating
                          ? 'Ожидание браузера…'
                          : 'Войти через Polza AI в 1 клик',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: Colors.white,
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 28),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                starterCard(starters[0]),
                const SizedBox(width: 10),
                starterCard(starters[1]),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                starterCard(starters[2]),
                const SizedBox(width: 10),
                starterCard(starters[3]),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _attachmentActions(Palette p) {
    // L10-voice-deadend: в TTS-композере с клонированием полоса образца
    // рисуется ВНУТРИ композера (с удалением через
    // onRemoveMediaAttachment), здесь не дублируем.
    final currentKind = _activeModel.current.kind;
    if (currentKind == ActiveModelKind.tts &&
        (_audioCapabilities?.supportsVoiceClone ?? false)) {
      return const SizedBox.shrink();
    }
    // G2-media-references: в режиме генерации с поддержкой референсов
    // полоса миниатюр рисуется внутри медиа-композера (со счётчиком
    // «N / max»), здесь её не дублируем.
    final effType = _effectiveModelType;
    if ((effType == ModelTypes.image || effType == ModelTypes.video) &&
        _activeModel.current.supportsReferenceImages) {
      return const SizedBox.shrink();
    }
    return AttachmentStrip(
      attachments: _attachments,
      onRemove: (i) => setState(() {
        if (i >= 0 && i < _attachments.length) {
          _attachments.removeAt(i);
        }
      }),
    );
  }
}
