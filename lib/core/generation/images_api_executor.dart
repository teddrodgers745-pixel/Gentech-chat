// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../app_state.dart' show settings;
import '../../models/attachment_draft.dart' show mediaReferenceDataUri;
import '../models/gen_error.dart';
import '../models/gen_error_mapper.dart';
import '../models/generation_schema.dart';
import '../models/message_part.dart';
import '../providers/model_catalog_adapter.dart';
import '../providers/model_info_resolver.dart';
// ignore: unused_import
import '../settings/provider_sort_ext.dart';
import 'active_jobs_store.dart';
import 'artifact_materializer.dart';
import 'generation_event.dart';
import 'generation_executor.dart';
import 'generation_request.dart';
import 'image_dialect.dart';
import '../models/model_identity.dart';
import 'media_status_poller.dart';
import 'model_type_override_store.dart';
import 'parameter_translator.dart';
import 'parameter_validation_exception.dart';

/// Состояние одного опроса статуса генерации изображения.
class _ImagePollState {
  /// Готовая ссылка на изображение (null — ещё генерируется).
  final String? url;

  /// Текущий процент (0..100).
  final double percent;

  /// Текстовый статус провайдера ('pending'/'processing'/...).
  final String status;

  /// Фактическая стоимость генерации из usage ответа задачи
  /// (J1-media-cost); null — usage в ответе нет.
  final MessageCost? cost;

  /// Текстовый ответ модели (MediaStatusPresenter.content,
  /// api-reference/media/status.md): провайдер может завершить задачу
  /// текстом вместо изображения; '' — текста нет (A5-media-content).
  final String content;

  const _ImagePollState({
    this.url,
    this.percent = 0,
    this.status = 'processing',
    this.cost,
    this.content = '',
  });
}

/// Исполнитель генерации изображений (HTTP через dio).
///
/// Для Polza используется только POST {baseUrl}/media и опрос
/// GET {baseUrl}/media/{id}. Для RouterAI — строго один СИНХРОННЫЙ
/// POST {baseUrl}/images (R-MEDIA-1): ответ содержит data[0].b64_json
/// и usage.cost, задач и поллинга нет. Другие диалекты сохраняют
/// прежние маршруты.
/// Опрос выполняется общим каркасом [MediaStatusPoller] (единый с видео);
/// HTTP-коды сводятся к общей типизированной функции
/// GenErrorMapper.fromStatusCode (расхождение 403/402 устранено).
/// Глобальный blacklist неподдерживаемых параметров убран (R6, п.5):
/// каталог не подменяется эвристически выученным состоянием.
///
/// J1-media-cost: usage из ответа задачи (cost_rub/cost,
/// input_tokens/output_tokens) извлекается и прикрепляется к GenCompleted —
/// фактическое списание доходит до UI, а не только оценка каталога.
///
/// A5-media-poll-warnings-and-input:
///  * фатальные коды опроса (400/401/402/403/404/405/429) бросаются
///    немедленно — мёртвая задача не опрашивается все 90 попыток (~6 мин);
///  * `error.metadata.raw` (MediaErrorPresenter) включается в текст
///    карточки ошибки рядом с русским сообщением;
///  * `warnings` (MediaStatusPresenter.warnings) пишутся в отладочный лог;
///  * `content` (текстовый ответ модели) показывается в чате, когда
///    провайдер завершил задачу без ссылки на изображение.
///
/// I1-image-job-persistence: асинхронная задача картинки при создании
/// (jobId впервые известен) сохраняется в [ActiveJobsStore] с
/// kind == 'image' и возобновляется после перезапуска приложения БЕЗ
/// нового POST /v1/media: прогресс пишется по ходу опроса, запись
/// удаляется при завершении, фатальной ошибке и отмене (как у видео).
/// POST /v1/media при этом не меняется.
///
/// A2-3-cancel-keep: локальная отмена (PollCancelled) НЕ удаляет запись —
/// задача на сервере жива и оплачена. Запись помечается cancelled=true и
/// ждёт явного «Возобновить» (ImagesApiExecutor(resumeJobId: ...)), которое
/// опрашивает ТУ ЖЕ задачу без нового POST /media.
///
/// L4-routerai-image-restore: синхронный RouterAI-запрос НЕ создаёт
/// задачи у провайдера — если приложение убить во время POST /images,
/// генерация раньше исчезала молча (карточка и снимок запроса вообще
/// не сохранялись в чат). Теперь ДО отправки запроса исполнитель
/// сохраняет in-flight запись (kind == 'image_sync', ЛОКАЛЬНЫЙ
/// идентификатор 'imgsync-...') в [ActiveJobsStore] и отдаёт GenProgress
/// с этим идентификатором — карточка ожидания и снимок запроса привязы
/// ваются и сохраняются в чате.
///
/// A2-5-timeout-keep: запись НЕ стирается при исходе с неизвестным
/// серверным состоянием (таймаут, обрыв соединения, DioException.unknown).
/// Ответ сервера не получен — задача могла быть создана и оплачена,
/// поэтому молчаливое удаление записи позволило бы повторить запрос новой
/// платной задачей, а старую потерять. Запись `image_sync` живёт до
/// честного исхода: либо новый ответ по явному «Повторить», либо
/// холодный старт показывает карточку «Генерация прервана» с повтором.
/// Терминальные исходы (успех, HTTP-ошибка 400/402/429/500, отмена)
/// по-прежнему стирают запись: там серверное состояние известно.
///
/// A2-8 (картинки):
///  * повтор image-to-image сохраняет референсы ЛОКАЛЬНЫМИ ПУТЯМИ
///    ('images_paths') — base64 ('images') в запись повтора не попадает;
///    при повторе пути перекодируются в data-URI (GIF — первым кадром),
///    поэтому повтор учитывает референсы и не превращается молча в
///    text-to-image;
///  * 200 с пустым `data` — ошибка называет причину (`error.message`
///    из тела, если провайдер её прислал) и показывает фактически
///    оплаченную сумму из usage (раньше usageCost пустого ответа
///    терялся);
///  * текстовый ответ диалоговой image-модели /chat/completions
///    (id `chatcmpl-…`) возвращается в чат как текст — бессмысленный
///    опрос GET /media/chatcmpl-… не начинается (раньше приводил к
///    ошибке «Модель не найдена» по 404).
///
/// A2-10: медиа-стоимость RouterAI — валюта. Синхронный POST /images и
/// опрос media-задач получают usage.cost БЕЗ валюты (все цены RouterAI —
/// в рублях, R-COST-1), поэтому слой, знающий подключение, передаёт
/// providerCurrency: 'RUB' в MessageCost.fromUsage. Подстановка
/// применяется ТОЛЬКО когда usage сам не сообщил ни cost_rub, ни
/// currency: Polza (cost_rub) и другие провайдеры не затронуты.
///
/// A2-11: исходы повторяемых ошибок приведены к контракту видео:
///  * исчерпание опроса (90 попыток) без сообщения о провале задачи —
///    [JobTimeout] С jobId (раньше — UnknownGenError без jobId:
///    «Повторить» не знал, какую задачу опрашивать). Запись сохранена,
///    повтор резюмит ТУ ЖЕ задачу без нового POST /media;
///  * `_extractAsyncJobId` принимает статусы 'created'/'submitted'/
///    'running'/'generating' — задача в этих статусах не теряет id;
///  * 401 фатального исхода закрывает OAuth-сессию своего подключения —
///    единый механизм в [GenerationService] (A2-11-LOGOUT), как в чате.
class ImagesApiExecutor extends GenerationExecutor {
  /// Выбранная пропорция изображения ('1:1', '16:9', '9:16').
  final String aspectRatio;

  /// Идентификатор уже созданной media-задачи. При непустом значении
  /// POST не выполняется, исполнитель сразу переходит к опросу.
  final String? resumeJobId;

  /// L4-fix-build: локальный идентификатор in-flight записи синхронного
  /// запроса картинки, который нужно ПЕРЕИСПОЛЬЗОВАТЬ вместо нового
  /// 'imgsync-...'. Задаётся явным «Повторить» прерванного запроса
  /// (retryInterruptedSyncImage в чате): карточка в чате привязана к
  /// этому идентификатору, и если приложение убить во время повторного
  /// запроса, холодный старт снова найдёт запись по тому же
  /// идентификатору. null/пусто — генерируется новый идентификатор.
  final String? syncJobId;

  static const Duration _timeout = Duration(seconds: 180);
  static const Duration _pollInterval = Duration(seconds: 4);
  static const int _maxPollAttempts = 90;

  /// A5-media-poll: фатальные коды опроса GET /v1/media/{id} —
  /// документированные ответы Polza (api-reference/media/status.md):
  /// 400/401/402/403/404/408/409/413/429/5xx. Фатальным считается
  /// подмножество, при котором дальнейший опрос бессмыслен:
  /// некорректный запрос, авторизация, баланс, доступ, отсутствующая
  /// задача и лимит запросов. 408/409/413 и 5xx остаются транзиентными.
  static const Set<int> _fatalPollCodes = <int>{
    400, 401, 402, 403, 404, 405, 429,
  };

  /// J4-dns-poll: бюджет транзиентных повторов опроса. Сетевой сбой
  /// (DNS «Failed host lookup», обрыв, таймаут) длительностью до ~1.5
  /// минуты больше НЕ убивает задачу: 13 запросов подряд с паузами
  /// 2..8 с (кап 8 с) дают суммарную выдержку ~84 с. Раньше бюджет
  /// из 3 повторов (~12 с) исчерпывался одним коротким DNS-сбоем, и
  /// живая на сервере задача получала карточку «Статус задачи
  /// неизвестен» — пользователю приходилось вручную нажимать
  /// «Повторить» (F1-retry-resume), чтобы досмотреть результат.
  /// Фатальные исходы (failed-статус задачи, 401/402/403/429/404/405)
  /// повторами не проглатываются — карточки ошибок показываются как
  /// раньше.
  static const int _maxTransientRetries = 12;
  static const Duration _transientBackoffBase = Duration(seconds: 2);

  /// Верхняя граница паузы между транзиентными повторами: большой
  /// бюджет без линейного взрыва пауз (J4-dns-poll).
  static const Duration _transientBackoffCap = Duration(seconds: 8);

  /// Активные исполнители картинок по jobId — для отмены из интерфейса
  /// и предотвращения двойного опроса (единый с видео паттерн
  /// AsyncJobExecutor._active, V7-video-lifecycle).
  static final Map<String, ImagesApiExecutor> _active =
      <String, ImagesApiExecutor>{};

  /// Текущий jobId исполнителя ('' — задача ещё не создана).
  String _jobId = '';

  /// L4-routerai-image-restore: идентификатор ОТКРЫТОЙ in-flight записи
  /// синхронного запроса картинки ('' — записи нет). Запись стирается
  /// при терминальном исходе в живом процессе (успех, HTTP-ошибка,
  /// отмена) и остаётся только при жёстком убийстве приложения во время
  /// запроса либо при исходе с неизвестным серверным состоянием
  /// (A2-5-timeout-keep: таймаут/обрыв).
  String _syncJobId = '';

  /// Счётчик локальных идентификаторов синхронных запросов.
  static int _syncSeq = 0;

  bool _cancelled = false;
  CancelToken? _cancelToken;

  /// V7-video-lifecycle / I1: выполняется ли опрос задачи в текущем
  /// процессе. [GenerationService.restorePendingJobs] обязан пропускать
  /// задачи, чей исполнитель ещё жив (например, после возврата
  /// приложения из фона), — иначе на один jobId работают два
  /// параллельных поллера.
  static bool isJobActive(String jobId) =>
      _active.containsKey(jobId.trim());

  /// L4-routerai-image-restore (тесты): имитация убийства процесса —
  /// реестр активных исполнителей очищается, как при перезапуске
  /// приложения (после перезапуска ни один исполнитель не активен).
  @visibleForTesting
  static void resetActiveForTesting() => _active.clear();

  Dio? _dio;

  ImagesApiExecutor({
    this.aspectRatio = '1:1',
    this.resumeJobId,
    this.syncJobId,
  });

  /// Размер холста для пропорции; неизвестные значения -> квадрат.
  static String sizeForRatio(String ratio) {
    switch (ratio.trim()) {
      case '16:9':
        return '1792x1024';
      case '9:16':
        return '1024x1792';
      default:
        return '1024x1024';
    }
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

  /// Локальный идентификатор in-flight синхронного запроса картинки
  /// (L4-routerai-image-restore): у синхронного RouterAI /images нет
  /// job id провайдера, запись хранилища адресуется этим идентификатором.
  static String _newSyncJobId() =>
      'imgsync-${DateTime.now().microsecondsSinceEpoch}-${_syncSeq++}';

  /// Стирает открытую in-flight запись синхронного запроса (если была).
  ///
  /// A2-5-timeout-keep: вызывается ТОЛЬКО для терминальных исходов
  /// (успех, HTTP-ошибка, отмена). Таймаут/обрыв/unknown вызывают
  /// НЕ стирание, а обнуление поля `_syncJobId` (запись остаётся в
  /// [ActiveJobsStore] до честного исхода — см. finally в run).
  Future<void> _clearSyncRecord() async {
    final id = _syncJobId;
    if (id.isEmpty) return;
    _syncJobId = '';
    await ActiveJobsStore.instance.remove(id);
  }

  @override
  Stream<GenerationEvent> run(GenerationRequest request) async* {
    _cancelled = false;
    final prompt = _promptFrom(request);
    if (prompt.isEmpty) {
      yield const GenerationFailure(
        BadRequestError(details: 'Промпт пуст — опишите изображение.'),
      );
      return;
    }
    final base = request.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final providerId =
        ModelCatalogAdapter.providerIdFromBaseUrl(base) ?? '';
    final dialect = ImageDialectResolver.resolve(
      baseUrl: base,
      providerId: providerId,
    );
    final dio = Dio(
      BaseOptions(
        connectTimeout: _timeout,
        receiveTimeout: _timeout,
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
    _dio = dio;
    final token = CancelToken();
    _cancelToken = token;
    final resumeId = (resumeJobId ?? '').trim();
    // J1-media-cost: фактическая стоимость генерации (usage задачи либо
    // синхронного ответа) — прикрепляется к GenCompleted.
    MessageCost? usageCost;
    // A5-media-content: текстовый ответ модели, если задача завершилась
    // без изображения, но с текстом (MediaStatusPresenter.content).
    // A2-8-T-TEXT: сюда же попадает текстовый ответ диалоговой
    // image-модели из синхронного /chat/completions.
    String pollContent = '';
    // A2-8-T-EMPTY: причина пустого успешного ответа — error.message
    // из тела, если провайдер прислал её рядом с пустым data.
    var emptyReason = '';
    // A2-5-timeout-keep: исход без ответа сервера (таймаут/обрыв/unknown)
    // означает неизвестное серверное состояние. В этом случае in-flight
    // запись image_sync НЕ стирается в finally — она доживает до
    // честного исхода (явный «Повторить» либо ремонт карточки при
    // холодном старте).
    var preserveSyncRecord = false;
    try {
      String? asyncJobId;
      List<String> sources = <String>[];
      if (resumeId.isNotEmpty) {
        // F1-retry-resume: повтор после сетевой ошибки опроса НЕ создаёт
        // новую задачу — POST пропускается, идём сразу к опросу той же.
        // I1: запись задачи уже лежит в ActiveJobsStore — её обновляет
        // цикл опроса ниже.
        // A2-3-cancel-keep: снимаем флаг отмены перед возобновлением.
        asyncJobId = resumeId;
        _jobId = asyncJobId;
        _active[_jobId] = this;
        await ActiveJobsStore.instance.markActive(_jobId);
        yield GenProgress(jobId: asyncJobId, percent: 10);
      } else {
        // L4-routerai-image-restore: синхронный запрос картинки
        // (RouterAI /images) не создаёт задачи у провайдера — данных
        // для возобновления нет. ДО отправки запроса in-flight запись
        // сохраняется в [ActiveJobsStore] (kind 'image_sync', локальный
        // идентификатор 'imgsync-...'), а GenProgress с этим
        // идентификатором привязывает карточку ожидания и снимок запроса
        // в чате. Если приложение убить во время запроса, генерация
        // больше не исчезает молча: после перезапуска чат покажет
        // карточку «Генерация прервана» с явным «Повторить» (новый
        // запрос по инициативе пользователя). Перезапуск сам по себе
        // запрос не переотправляет.
        if (base.toLowerCase().contains('routerai.ru')) {
          // L4-fix-build: явный «Повторить» (retryInterruptedSyncImage)
          // переиспользует ТОТ ЖЕ локальный идентификатор in-flight
          // записи, под которым карточка уже привязана в чате; обычный
          // запрос получает новый 'imgsync-...'.
          final reuse = (syncJobId ?? '').trim();
          final syncId = reuse.isNotEmpty ? reuse : _newSyncJobId();
          _syncJobId = syncId;
          _jobId = syncId;
          _active[_jobId] = this;
          // A2-8-T-REFS: base64-референсы ('images') в хранилище не
          // идут — они раздували бы запись. Локальные пути референсов
          // ('images_paths') СОХРАНЯЮТСЯ: повтор перекодирует их в
          // data-URI и переотправляет (GIF — первым кадром).
          final persistedParams = Map<String, dynamic>.of(request.parameters)
            ..remove('images');
          await ActiveJobsStore.instance.save(AsyncJobRecord(
            kind: AsyncJobRecord.kindImageSync,
            jobId: syncId,
            baseUrl: base,
            apiKey: request.apiKey,
            model: request.model,
            prompt: prompt,
            progress: 0,
            parameters: persistedParams,
          ));
          yield GenProgress(jobId: syncId, percent: 0, indeterminate: true);
          if (_cancelled) return;
        }
        final resp = await _requestImage(
          dio,
          token,
          base,
          providerId,
          dialect,
          request,
          prompt,
        );
        if (_cancelled) return;
        final status = resp.statusCode ?? 0;
        final body = resp.data ?? '';
        if (status < 200 || status >= 300) {
          yield GenerationFailure(GenErrorMapper.fromStatusCode(status, body));
          return;
        }
        // A5-media-warnings: предупреждения провайдера в ответе создания
        // (MediaStatusPresenter.warnings) не теряются молча.
        _logWarningsFromBody(body);
        // J1-media-cost: usage может прийти уже в ответе создания
        // (мгновенная генерация без задачи).
        // A2-10: синхронный RouterAI /images сообщает cost БЕЗ валюты —
        // подключение передаёт RUB (все цены RouterAI в рублях,
        // R-COST-1). Подстановка применяется только когда usage сам
        // не сообщил cost_rub/currency.
        usageCost = _usageFromBody(
          body,
          providerCurrency:
              base.toLowerCase().contains('routerai.ru') ? 'RUB' : null,
        );
        sources = _extractImageSourcesFromResponse(body);
        if (sources.isEmpty) {
          // A2-8-T-TEXT: текстовый ответ диалоговой image-модели
          // (/chat/completions, modalities image+text) запоминается —
          // если изображения нет, он будет показан в чате.
          final syncText = _textContentFromBody(body);
          if (syncText.isNotEmpty) pollContent = syncText;
          // A2-8-T-EMPTY: причина — error.message из тела успешного
          // ответа с пустым data.
          emptyReason = _errorReasonFromBody(body);
          asyncJobId = _extractAsyncJobId(body);
          if (asyncJobId != null && asyncJobId.isNotEmpty) {
            _jobId = asyncJobId;
            _active[_jobId] = this;
            // I1-image-job-persistence: задача картинки сохраняется в
            // ActiveJobsStore сразу при создании — после перезапуска
            // приложения опрос продолжится той же задачей без нового
            // POST /v1/media (повторного списания).
            await ActiveJobsStore.instance.save(
              AsyncJobRecord(
                kind: AsyncJobRecord.kindImage,
                jobId: asyncJobId,
                baseUrl: base,
                apiKey: request.apiKey,
                model: request.model,
                prompt: prompt,
                progress: 10,
              ),
            );
            yield GenProgress(jobId: asyncJobId, percent: 10);
          }
        }
      }

      if (sources.isEmpty && asyncJobId != null && asyncJobId.isNotEmpty) {
        try {
          await for (final st in _pollMediaStatus(
            dio: dio,
            token: token,
            base: base,
            apiKey: request.apiKey,
            jobId: asyncJobId,
          )) {
            if (_cancelled) return;
            final url = st.url;
            if (url != null && url.isNotEmpty) {
              sources = <String>[url];
              // J1-media-cost: фактическая стоимость задачи имеет
              // приоритет над usage из синхронного ответа.
              if (st.cost != null) usageCost = st.cost;
              break;
            }
            if (st.content.isNotEmpty) pollContent = st.content;
            // I1-image-job-persistence: прогресс задачи пишется в
            // хранилище (перезапуск приложения продолжит с него).
            await ActiveJobsStore.instance.updateProgress(
              asyncJobId,
              st.percent,
            );
            yield GenProgress(jobId: asyncJobId, percent: st.percent);
          }
        } on GenError catch (e) {
          // F1-retry-resume: jobId прикрепляется только к транзиентной
          // сетевой ошибке ОПРОСА (JobStatusUnknown) — задача жива,
          // повтор продолжит её опрос. Фатальные ошибки jobId не несут:
          // проваленная на сервере задача повторяется новой.
          // I1: при фатальной ошибке запись удаляется из хранилища
          // (задача мертва на сервере), при JobStatusUnknown — остаётся.
          if (!_cancelled && e is! JobStatusUnknown) {
            await ActiveJobsStore.instance.remove(_jobId);
          }
          yield GenerationFailure(
            e,
            jobId: e is JobStatusUnknown ? e.jobId : '',
          );
          return;
        }
      }

      if (_cancelled) return;
      if (sources.isEmpty) {
        // A5-media-content: провайдер завершил задачу текстовым ответом
        // (MediaStatusPresenter.content либо синхронный /chat/completions
        // — A2-8-T-TEXT) — показываем текст в чате вместо ошибки
        // «Провайдер не вернул изображение.»
        final text = pollContent.trim();
        if (text.isNotEmpty) {
          if (_jobId.isNotEmpty) {
            // I1: задача завершена — запись больше не нужна.
            await ActiveJobsStore.instance.remove(_jobId);
          }
          yield GenCompleted(
            jobId: (asyncJobId ?? '').trim().isEmpty
                ? 'direct'
                : asyncJobId!.trim(),
            localPath: '',
            remoteUrl: '',
            cost: usageCost,
            kind: AsyncJobRecord.kindImage,
          );
          yield GenerationDelta(content: text);
          return;
        }
        // A2-11-TIMEOUT: исчерпание опроса (90 попыток) без сообщения
        // о провале задачи — задача, возможно, ещё выполняется у
        // провайдера и оплачена. Отдаём JobTimeout С jobId (контраст —
        // видео, async_job_executor._watch отдавал JobTimeout с jobId
        // всегда): запись СОХРАНЕНА в ActiveJobsStore, «Повторить»
        // продолжит опрос ТУ ЖЕ задачи без нового POST /media.
        final pollJobId = (asyncJobId ?? '').trim();
        if (pollJobId.isNotEmpty) {
          yield GenerationFailure(
            const JobTimeout(
              details: 'Задача не завершилась за отведённое время.',
            ),
            jobId: pollJobId,
          );
          return;
        }
        // I1: истощение опроса без результата (например, после
        // JobStatusUnknown и повторов) — запись СОХРАНЯЕТСЯ: задача,
        // возможно, ещё жива у провайдера и будет возобновлена
        // «Повторить»/restorePendingJobs без новой оплаты (как у видео).
        // A2-8-T-EMPTY: ошибка называет причину (error.message из тела)
        // и показывает фактически оплаченную сумму из usage — раньше
        // пустой ответ терял usageCost, и оплаченная, но пустая
        // генерация показывалась без стоимости.
        yield GenerationFailure(
          UnknownGenError(
            details: _noImageDetails(emptyReason, usageCost),
          ),
        );
        return;
      }
      if (_jobId.isNotEmpty) {
        // I1: задача завершена с результатом — запись удаляется.
        await ActiveJobsStore.instance.remove(_jobId);
      }
      final display = await _toDisplayUri(sources.first, request);
      if (_cancelled) return;
      // Типизированное завершение: локальный путь и/или удалённая ссылка.
      // Потребители, которым нужен только markdown (карточка в чате),
      // событие свободно игнорируют; модели-инструменту оно даёт адрес
      // результата для ToolMedia (медиа появляется в чате, а не «текст
      // вместо картинки»).
      // I1: kind == 'image' — событие возобновлённой картинки донесёт до
      // чата вид задачи.
      yield GenCompleted(
        jobId: (asyncJobId ?? '').trim().isEmpty
            ? 'direct'
            : asyncJobId!.trim(),
        localPath: display.startsWith('file://')
            ? display.substring('file://'.length)
            : '',
        remoteUrl: display.startsWith('file://') ? '' : display,
        cost: usageCost,
        kind: AsyncJobRecord.kindImage,
      );
      yield GenerationDelta(content: '![изображение]($display)');
    } on GenError catch (g) {
      if (!_cancelled) {
        // I1: фатальная ошибка задачи — запись удаляется; транзиентная
        // (JobStatusUnknown) — остаётся для возобновления.
        if (g is! JobStatusUnknown && _jobId.isNotEmpty) {
          await ActiveJobsStore.instance.remove(_jobId);
        }
        yield GenerationFailure(
          g,
          jobId: g is JobStatusUnknown ? g.jobId : '',
        );
      }
    } on DioException catch (e) {
      if (_cancelled || e.type == DioExceptionType.cancel) return;
      // A2-5-timeout-keep: сервер не ответил — исход неизвестен. Запрос
      // мог быть создан и оплачен, поэтому открытую in-flight запись
      // image_sync НЕ стираем: после перезапуска карточка честно станет
      // «Генерация прервана» с «Повторить», а повтор не создаст вторую
      // платную задачу вслепую.
      preserveSyncRecord = true;
      final t = e.type;
      if (t == DioExceptionType.connectionTimeout ||
          t == DioExceptionType.receiveTimeout ||
          t == DioExceptionType.sendTimeout) {
        yield const GenerationFailure(
          NetworkError(details: 'Провайдер не ответил за 180 секунд.'),
        );
      } else {
        yield GenerationFailure(
          NetworkError(details: 'Ошибка соединения: ${e.message ?? e}'),
        );
      }
    } on ParameterValidationException catch (e) {
      if (!_cancelled) {
        yield GenerationFailure(BadRequestError(details: e.message));
      }
    } catch (e) {
      if (!_cancelled) {
        yield GenerationFailure(
          NetworkError(details: 'Ошибка соединения: $e'),
        );
      }
    } finally {
      if (identical(_dio, dio)) _dio = null;
      if (identical(_cancelToken, token)) _cancelToken = null;
      _active.remove(_jobId);
      // A2-3-cancel-keep: локальная отмена сохраняет запись с
      // cancelled=true, а не удаляет её: оплаченная задача на сервере
      // остаётся доступной для «Возобновить». Без отмены явные удаления
      // уже выполнены выше; ниже для image_sync запись стирается штатно.
      if (_cancelled && _jobId.isNotEmpty) {
        await ActiveJobsStore.instance.markCancelled(_jobId);
      }
      // L4-routerai-image-restore: in-flight запись синхронного запроса
      // стирается при терминальном исходе в живом процессе — успехе,
      // HTTP-ошибке (статус уже известен), отмене.
      // A2-5-timeout-keep: исход с неизвестным серверным состоянием
      // (таймаут/обрыв/unknown) запись НЕ стирает: она доживает до
      // честного исхода — либо явный «Повторить» отправит новый запрос,
      // либо холодный старт покажет «Генерация прервана» с повтором.
      if (preserveSyncRecord) {
        _syncJobId = '';
      } else {
        await _clearSyncRecord();
      }
      _jobId = '';
    }
  }

  /// Опрос GET {baseUrl}/media/{id} каждые 4 секунды (каркас общий
  /// с видео — [MediaStatusPoller]).
  Stream<_ImagePollState> _pollMediaStatus({
    required Dio dio,
    required CancelToken token,
    required String base,
    required String apiKey,
    required String jobId,
  }) async* {
    final cleanKey = apiKey
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    final headers = <String, String>{
      'Authorization': 'Bearer $cleanKey',
      'Accept': 'application/json',
    };
    final poller = MediaStatusPoller<_ImagePollState>(
      interval: _pollInterval,
      maxAttempts: _maxPollAttempts,
      maxTransientRetries: _maxTransientRetries,
      transientBackoffBase: _transientBackoffBase,
      transientBackoffCap: _transientBackoffCap,
      isCancelled: () => _cancelled,
    );
    try {
      await for (final st in poller.poll(
        (attempt) => _pollAttempt(dio, token, base, headers, jobId, attempt),
      )) {
        if (_cancelled) return;
        yield st;
        final url = st.url;
        if ((url != null && url.isNotEmpty) || st.percent >= 100) return;
      }
    } on PollCancelled {
      return;
    } on PollTransientFailure catch (e) {
      // F1-retry-resume: сеть недоступна — задача жива у провайдера,
      // это транзиентная ошибка, а не провал задачи.
      throw JobStatusUnknown(
        jobId: jobId,
        details: 'Не удалось получить статус: ${e.message}',
      );
    }
  }

  /// Одна логическая попытка опроса статуса изображения. Фатальные
  /// коды (400/401/402/403/404/405/429 — [_fatalPollCodes]) сводятся к
  /// общей типизированной функции GenErrorMapper.fromStatusCode и
  /// бросаются немедленно: раньше 400/404/405/429 молча возвращали
  /// «processing», и мёртвая задача опрашивалась все 90 попыток
  /// (A5-media-poll). Остальные коды — «ещё не готово».
  Future<_ImagePollState> _pollAttempt(
    Dio dio,
    CancelToken token,
    String base,
    Map<String, String> headers,
    String jobId,
    int attempt,
  ) async {
    final double fallbackPct =
        (10.0 + attempt * 2.0).clamp(10.0, 92.0);
    Response<String> resp;
    try {
      resp = await dio.get<String>(
        '$base/media/$jobId',
        options: Options(headers: headers, followRedirects: false),
        cancelToken: token,
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) throw const PollCancelled();
      throw PollTransientFailure('status: ${e.message ?? e}');
    }
    final code = resp.statusCode ?? 0;
    final body = resp.data ?? '';
    if (code < 200 || code >= 300) {
      // A5-media-poll: фатальные коды опроса не проглатываются —
      // типизированный GenError доходит до карточки ошибки немедленно
      // (401 → AuthError, 402 → InsufficientFunds, 429 → RateLimited,
      // 404/400/403/405 — по карте GenErrorMapper).
      if (_fatalPollCodes.contains(code)) {
        throw GenErrorMapper.fromStatusCode(code, body);
      }
      return _ImagePollState(percent: fallbackPct, status: 'processing');
    }
    Object? json;
    try {
      json = jsonDecode(body);
    } catch (_) {
      return _ImagePollState(percent: fallbackPct, status: 'processing');
    }
    if (json is! Map) {
      return _ImagePollState(percent: fallbackPct, status: 'processing');
    }
    // A5-media-warnings: предупреждения провайдера в ответе статуса
    // (например «Параметр isEnhance не поддерживается и будет
    // проигнорирован») — в отладочный лог.
    _logWarnings(json);
    // J1-media-cost: usage задачи (cost_rub/cost, токены) — в MessageCost.
    // A2-10: usage RouterAI не сообщает валюту — известное подключение
    // передаёт RUB (все цены RouterAI в рублях, R-COST-1). Подстановка
    // применяется только когда usage сам не сообщил cost_rub/currency.
    final usageCost = MessageCost.fromUsage(
      MessageCost.findUsageIn(json),
      providerCurrency:
          base.toLowerCase().contains('routerai.ru') ? 'RUB' : null,
    );
    final status = (json['status'] ?? json['state'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (status == 'failed' ||
        status == 'error' ||
        status == 'cancelled' ||
        status == 'canceled') {
      throw UnknownGenError(details: _errorDetails(body));
    }
    final extracted = _extractImageSourcesFromResponse(body);
    if (extracted.isNotEmpty) {
      return _ImagePollState(
        url: extracted.first,
        percent: 100,
        status: status,
        cost: usageCost,
      );
    }
    if (status == 'completed' ||
        status == 'succeeded' ||
        status == 'success' ||
        status == 'done') {
      // A5-media-content: текстовый ответ модели запоминается — run()
      // покажет его в чате, если ссылки на изображение нет.
      return _ImagePollState(
        percent: 100,
        status: status,
        cost: usageCost,
        content: _contentFrom(json),
      );
    }
    return _ImagePollState(
      percent: fallbackPct,
      status: status.isEmpty ? 'processing' : status,
      cost: usageCost,
    );
  }

  /// Стоимость из usage в теле ответа провайдера; null — usage нет
  /// либо тело не разбирается (J1-media-cost).
  ///
  /// A2-10: [providerCurrency] — валюта подключения, штампуется, когда
  /// usage не сообщает её сам (RouterAI — 'RUB', R-COST-1).
  static MessageCost? _usageFromBody(
    String body, {
    String? providerCurrency,
  }) {
    try {
      return MessageCost.fromUsage(
        MessageCost.findUsageIn(jsonDecode(body)),
        providerCurrency: providerCurrency,
      );
    } catch (_) {
      return null;
    }
  }

  /// A5-media-warnings: предупреждения провайдера
  /// (MediaStatusPresenter.warnings, массив строк) — в отладочный лог.
  /// Раньше они нигде не читались: неподдерживаемые параметры сервера
  /// игнорировал молча, и при диагностике было не видно, почему модель
  /// сгенерировала «не то».
  static void _logWarningsFromBody(String body) {
    try {
      _logWarnings(jsonDecode(body));
    } catch (_) {}
  }

  static void _logWarnings(Object? json) {
    if (json is! Map) return;
    final w = json['warnings'];
    if (w is! List || w.isEmpty) return;
    final items = <String>[
      for (final e in w)
        if (e != null && e.toString().trim().isNotEmpty) e.toString().trim(),
    ];
    if (items.isEmpty) return;
    debugPrint('[MediaExec] Provider warnings: ${items.join('; ')}');
  }

  /// Текстовый ответ модели из ответа статуса (поле `content`); '' — нет.
  static String _contentFrom(Object? json) {
    if (json is Map) {
      final c = json['content'];
      if (c is String) return c.trim();
    }
    return '';
  }

  /// A2-8-T-TEXT: текстовый ответ диалоговой модели из тела
  /// /chat/completions (choices[].message.content); '' — текста нет.
  /// Нужен, когда image-модель (modalities image,text) ответила ТОЛЬКО
  /// текстом: текст показывается в чате, опрос не начинается.
  static String _textContentFromBody(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['choices'] is List) {
        for (final c in (j['choices'] as List)) {
          if (c is Map) {
            final msg = c['message'];
            if (msg is Map) {
              final t = (msg['content'] ?? '').toString().trim();
              if (t.isNotEmpty) return t;
            }
          }
        }
      }
    } catch (_) {}
    return '';
  }

  /// A2-8-T-EMPTY: причина из error.message тела успешного ответа
  /// (провайдер может прислать её рядом с пустым data); '' — причины нет.
  static String _errorReasonFromBody(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is Map) {
        final m = ((j['error'] as Map)['message'] ?? '').toString().trim();
        if (m.isNotEmpty) return m;
      }
    } catch (_) {}
    return '';
  }

  /// A2-8-T-EMPTY: формулирует ошибку «изображения нет»: причина
  /// провайдера ([reason]) либо общий текст, плюс фактически
  /// оплаченная сумма из usage ([cost]) — сумма оплаченной, но пустой
  /// генерации больше не теряется.
  static String _noImageDetails(String reason, MessageCost? cost) {
    final r = reason.trim();
    final base = r.isEmpty ? 'Провайдер не вернул изображение.' : r;
    return '$base${_paidCostSuffix(cost)}';
  }

  /// Дописка о фактически оплаченной сумме: ' Оплачено: 3.4 ₽.';
  /// '' — usage не пришёл либо сумма неизвестна.
  static String _paidCostSuffix(MessageCost? cost) {
    if (cost == null) return '';
    final amount = cost.cost;
    if (amount == null || !amount.isFinite) return '';
    final cur = cost.currency.trim().toUpperCase();
    final unit = cur == 'RUB' ? '₽' : cur;
    return ' Оплачено: $amount${unit.isEmpty ? '' : ' $unit'}.';
  }

  static String? _extractAsyncJobId(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        // A2-8-T-TEXT: ответ диалоговой модели /chat/completions
        // (есть choices) — это НЕ асинхронная media-задача. Раньше
        // 'id: chatcmpl-…' с пустым статусом отправлял исполнителя
        // в бессмысленный опрос GET /media/chatcmpl-…, который
        // заканчивался ошибкой «Модель не найдена» (404).
        if (j['choices'] is List) return null;
        final status = (j['status'] ?? j['state'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final id = (j['id'] ?? j['job_id'] ?? j['task_id'] ?? '')
            .toString()
            .trim();
        if (id.isEmpty) return null;
        // Идентификатор chat-completions не адресует media-задачу.
        if (id.startsWith('chatcmpl')) return null;
        if (status.isEmpty ||
            status == 'pending' ||
            status == 'processing' ||
            status == 'queued' ||
            status == 'starting' ||
            status == 'in_progress' ||
            // A2-11-CREATED: статусы «задача принята и выполняется» —
            // раньше задача в этих статусах теряла id и не сохранялась:
            // повтор/restore не могли найти и опросить оплаченную задачу.
            status == 'created' ||
            status == 'submitted' ||
            status == 'running' ||
            status == 'generating') {
          return id;
        }
      }
    } catch (_) {}
    return null;
  }

  /// A2-11-CREATED: тестовый доступ к извлечению идентификатора
  /// асинхронной задачи из ответа создания.
  @visibleForTesting
  static String? extractAsyncJobIdForTest(String body) =>
      _extractAsyncJobId(body);

  /// A2-11-fix: второй тестовый хук, который вызывает тест
  /// (test/a2_11_errors_repeats_test.dart — проверка терминального
  /// статуса 'failed'); алиас [extractAsyncJobIdForTest]. Сигнатура
  /// совпадает с приватным [_extractAsyncJobId] — приём статусов
  /// проверяется напрямую.
  @visibleForTesting
  static String? extractAsyncJobIdTest(String body) =>
      _extractAsyncJobId(body);

  /// A2-8-T-REFS: референсы запроса. Приоритет — готовые data-URI
  /// ('images'); иначе локальные пути ('images_paths') перекодируются
  /// в data-URI (GIF — первым кадром). Пустой список — референсов нет
  /// либо файлы недоступны (UI предупреждает об этом до отправки).
  static Future<List<String>> _resolveReferenceImages(
    Map<String, dynamic> params,
  ) async {
    final direct = params['images'];
    if (direct is List && direct.isNotEmpty) {
      return <String>[for (final e in direct) e.toString()];
    }
    final paths = params['images_paths'];
    if (paths is! List || paths.isEmpty) return const <String>[];
    final out = <String>[];
    for (final p in paths) {
      final s = p?.toString() ?? '';
      if (s.isEmpty) continue;
      final uri = await mediaReferenceDataUri(File(s));
      if (uri != null) out.add(uri);
    }
    return out;
  }

  /// Один запрос картинки с учётом диалекта.
  /// Для Polza 404/405 возвращаются вызывающему коду без fallback.
  Future<Response<String>> _requestImage(
    Dio dio,
    CancelToken token,
    String base,
    String providerId,
    ImageApiDialect dialect,
    GenerationRequest request,
    String prompt,
  ) async {
    final cleanKey = request.apiKey
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $cleanKey',
    };
    final info = ModelInfoResolver.resolveModel(providerId, request.model);
    final rawParams = <String, dynamic>{
      ParamKeys.aspectRatio: aspectRatio,
      ...request.parameters,
    };
    // A2-8-T-REFS: референсы приходят либо готовыми data-URI ('images'),
    // либо локальными путями ('images_paths') — повтор хранит пути,
    // а не base64. Пути перекодируются в data-URI перед отправкой;
    // сырые ключи в тело провайдера не идут.
    final refs = await _resolveReferenceImages(rawParams);
    rawParams
      ..remove('images')
      ..remove('images_paths');
    if (refs.isNotEmpty) rawParams['images'] = refs;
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
    // R-MEDIA-1: RouterAI проверяется ПЕРЕД isPolza: старый fallback-слой
    // ModelCatalogAdapter.providerIdFromBaseUrl отвечает 'polza' и для
    // routerai.ru (см. комментарий к ChatService._isPolza), поэтому
    // «Polza-классификация по адаптеру» здесь недостаточна — RouterAI
    // определяется строго по адресу.
    if (base.toLowerCase().contains('routerai.ru')) {
      // Синхронный POST {base}/images (БЕЗ /generations): ответ —
      // data[0].b64_json + usage.cost; задачи и поллинга нет.
      // Fallback-перебор путей отключён: неизвестный путь даёт честную
      // ошибку вместо двойного списания на другом эндпоинте.
      return dio.post<String>(
        '$base/images',
        data: ParameterTranslator.toRouterAiImageBody(
          request.model,
          prompt,
          translated,
        ),
        options: Options(headers: headers, followRedirects: false),
        cancelToken: token,
      );
    }
    final isPolza = providerId == 'polza' ||
        base.toLowerCase().contains('polza.ai');
    if (isPolza) {
      final res = translated[ParamKeys.resolution];
      if (res is String && res.trim().isNotEmpty) {
        translated['image_resolution'] = res.trim();
      }
      final mediaBody = <String, dynamic>{
        'model': request.model,
        'input': ParameterTranslator.toPolzaMediaInput(
          prompt,
          translated,
          isVideo: false,
        ),
        'async': true,
        // Выбор провайдера из настроек (по умолчанию sort: price) —
        // конкретный провайдер не закрепляется.
        ..._providerSelectionBody(),
      };
      // Содержит промпт пользователя; ключ и заголовки не логируются.
      if (kDebugMode) {
        debugPrint('[MediaExec] Request body: ${jsonEncode(mediaBody)}');
      }
      return dio.post<String>(
        '$base/media',
        data: mediaBody,
        options: Options(headers: headers, followRedirects: false),
        cancelToken: token,
      );
    }
    if (dialect == ImageApiDialect.openRouterChatImages) {
      return dio.post<String>(
        '$base${ImageDialectResolver.primaryPath(dialect)}',
        data: _openRouterBody(request.model, prompt, translated),
        options: Options(headers: headers, followRedirects: false),
        cancelToken: token,
      );
    }
    final body = _restBody(request.model, prompt, translated);
    final fallback = ImageDialectResolver.fallbackRestPath(dialect);
    final first = await dio.post<String>(
      '$base${ImageDialectResolver.primaryPath(dialect)}',
      data: body,
      options: Options(headers: headers, followRedirects: false),
      cancelToken: token,
    );
    final code = first.statusCode ?? 0;
    if (fallback != null && (code == 404 || code == 405)) {
      return dio.post<String>(
        '$base$fallback',
        data: body,
        options: Options(headers: headers, followRedirects: false),
        cancelToken: token,
      );
    }
    return first;
  }

  /// Тело REST-запроса: базовые поля плюс нормализованные параметры модели.
  Map<String, dynamic> _restBody(
    String model,
    String prompt,
    Map<String, dynamic> translated,
  ) {
    final params = Map<String, dynamic>.of(translated)
      ..remove('image_config');
    return <String, dynamic>{
      'model': model,
      'prompt': prompt,
      'n': 1,
      ...params,
    };
  }

  /// Тело запроса OpenRouter.
  Map<String, dynamic> _openRouterBody(
    String model,
    String prompt,
    Map<String, dynamic> translated,
  ) {
    final body = <String, dynamic>{
      'model': model,
      'messages': <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': prompt},
      ],
      'modalities': <String>['image', 'text'],
    };
    final cfg = <String, dynamic>{};
    final direct = translated['image_config'];
    if (direct is Map) {
      cfg.addAll(Map<String, dynamic>.from(direct));
    }
    for (final key in const <String>['aspect_ratio', 'size', 'quality']) {
      final v = translated[key];
      if (v != null && !cfg.containsKey(key)) cfg[key] = v;
    }
    if (cfg.isNotEmpty) body['image_config'] = cfg;
    return body;
  }

  @override
  void cancel() {
    _cancelled = true;
    final t = _cancelToken;
    final d = _dio;
    _cancelToken = null;
    _dio = null;
    try {
      t?.cancel();
    } catch (_) {}
    try {
      d?.close();
    } catch (_) {}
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

  /// Универсальный парсер ответа провайдера.
  static List<String> _extractImageSourcesFromResponse(String body) {
    Object? json;
    try {
      json = jsonDecode(body);
    } catch (_) {
      return const <String>[];
    }
    final out = <String>[];
    _walkForSources(json, out, 0);
    return out;
  }

  static void _walkForSources(Object? node, List<String> out, int depth) {
    if (node == null || depth > 10 || out.length >= 8) return;
    if (node is Map) {
      node.forEach((key, value) {
        final k = key.toString().toLowerCase();
        if (value is String && value.trim().isNotEmpty) {
          final s = value.trim();
          if (k == 'b64_json') {
            out.add(s.startsWith('data:') ? s : 'data:image/png;base64,$s');
            return;
          }
          if ((k == 'url' || k == 'image_url' || k == 'output') &&
              (s.startsWith('http://') ||
                  s.startsWith('https://') ||
                  s.startsWith('data:image'))) {
            out.add(s);
          }
          return;
        }
        if (k == 'output' && value is List) {
          for (final item in value) {
            if (item is String) {
              final s = item.trim();
              if (s.startsWith('http://') ||
                  s.startsWith('https://') ||
                  s.startsWith('data:image')) {
                out.add(s);
              }
            } else {
              _walkForSources(item, out, depth + 1);
            }
          }
          return;
        }
        _walkForSources(value, out, depth + 1);
      });
      return;
    }
    if (node is List) {
      for (final e in node) {
        _walkForSources(e, out, depth + 1);
      }
    }
  }

  static Future<String> _toDisplayUri(
    String source,
    GenerationRequest request,
  ) async {
    final s = source.trim();
    final prompt = _promptFrom(request);
    final modelId = request.model;
    final cost = request.estimatedUsd;
    if (s.startsWith('data:')) {
      final local = await ArtifactMaterializer.materializeDataUrl(
        s,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      if (local != null) return 'file://$local';
      return s;
    }
    if (s.startsWith('http://') || s.startsWith('https://')) {
      final local = await ArtifactMaterializer.materialize(
        s,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      if (local != null) return 'file://$local';
      return s;
    }
    final local = await ArtifactMaterializer.materializeDataUrl(
      'data:image/png;base64,$s',
      prompt: prompt,
      modelId: modelId,
      cost: cost,
    );
    if (local != null) return 'file://$local';
    return s;
  }

  /// Текст ошибки задачи из тела ответа (A5-3-T-ERROR-RAW).
  ///
  /// Помимо русского `error.message` Polza отдаёт причину апстрима в
  /// `error.metadata.raw` (MediaErrorPresenter, api-reference/media/status.md)
  /// — она включается в карточку ошибки, если не дублирует сообщение:
  /// «Ошибка генерации медиа контента (content policy violation)».
  static String _errorDetails(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is Map) {
        final err = j['error'] as Map;
        final m = err['message'];
        final msg = (m == null) ? '' : m.toString().trim();
        final raw = _metadataRaw(err);
        final combined = _combineMessageAndRaw(msg, raw);
        if (combined != null) return combined;
      }
      if (j is Map && j['message'] != null) return j['message'].toString();
    } catch (_) {}
    return body.length > 300 ? body.substring(0, 300) : body;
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
}
