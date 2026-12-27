// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/foundation.dart';

import '../../app_state.dart';
import '../../services/chat_service.dart';
import '../auth/polza_auth_service.dart';
import '../auth/routerai_auth_service.dart';
import '../catalog/catalog_entry.dart';
import '../catalog/provider_catalog_service.dart';
import '../models/active_model_capabilities.dart';
import '../models/model_id_normalizer.dart';
import '../models/model_identity.dart';
import '../models/model_info.dart';
import '../models/model_presets.dart';
import '../models/param_spec.dart';
import '../models/reasoning_capability.dart';
import '../models/learned_reasoning.dart';
import '../providers/heuristic_rules.dart';
import 'curated_parameter_catalog.dart';
import 'generation_capability_resolver.dart';
import 'model_type_override_store.dart';
import 'search_capability_resolver.dart';
import 'user_param_override_store.dart';

/// Реактивный контроллер «что умеет активная модель».
///
/// Модель принадлежит [PresetStore] — единственному источнику истины:
/// геттер [currentModelId] читает модель активного пресета, запись
/// ([setModel]) делегирует PresetStore.updateActivePresetModel.
///
/// Источник данных о возможностях — каталог подключения
/// ([ProviderCatalogService.lookup]); при отсутствии данных работают
/// прежние резолверы (кэш OpenRouter, курированный каталог, эвристика).
///
/// R6-audio-robustness-2:
///  - события каталога/пресета во время разрешения модели не теряются:
///    пропуск записывается и после [_resolve] выполняется повторный
///    пересчёт ([_resolveGuarded]);
///  - служебные типы каталога (music, embedding, classification)
///    помечаются как «неподдерживаемый тип», а не маскируются под текст
///    ([isCurrentTypeUnsupported]); аудио-типы tts/stt — полноценные
///    маршруты (R-AUDIO-1): при добавлении нового типа маршрутизация,
///    событие, сохранение и UI обновлять совместно;
///  - публикация merged-параметров индексируется ПОЛНЫМ id (сырой и
///    нормализованный); короткий id без префикса провайдера
///    больше не используется — одноимённые модели не перезаписывают
///    друг друга в общем кэше.
///
/// H3-reasoning-catalog: уровни мышления приходят ТОЛЬКО из каталога
/// (CatalogEntry.reasoning.levels, в исходном порядке). Если каталог
/// уровней не перечислил (reasoning:null, reasoning:true без списка,
/// только default_effort) — supportsReasoning = false, уровней нет,
/// капсула «Мышление» остаётся видимой как DISABLED. Никаких базовых
/// наборов ['off', 'low', 'medium', 'high'] больше не существует.
///
/// M1-manual-params-seed: seed — параметр, задаваемый пользователем
/// (лист «Свои параметры модели»); хранится как статика [selectedSeed]
/// по образцу остальных выбранных медиа-параметров.
/// M2-flow-catalog-chips-and-seed-restore: при разрешении модели
/// выбранный seed СИНХРОНИЗИРУЕТСЯ из merged-параметров (params.seed —
/// туда его слил [_mergeFieldLevel] из UserParamOverrideStore):
/// сохранённый override с seed переживает смену модели и перезапуск
/// приложения, а не затирается молча.
///
/// M3-pure-catalog-reset-and-seed: рядом с merged-параметрами контроллер
/// вычисляет и публикует ЧИСТЫЕ параметры каталога (та же
/// [_mergeFieldLevel], но с user: null) — статический
/// [catalogParamsFor] и поле ActiveModelCapabilities.catalogParams.
/// Лист «Свои параметры модели» и панель строят чипсы и «Сбросить к
/// значениям каталога» по чистому каталогу, а не по слитому набору,
/// урезанному до сохранённого override.
///
/// R-CAT-1-catalog: строгий каталожный режим медиа-моделей распространён
/// с Polza на RouterAI (isStrictCatalogMedia): чипы панели ТОЛЬКО из
/// каталога подключения — никаких curatedParams и выдуманных дефолтов.
///
/// R-AUDIO-1: типы каталога 'tts' и 'stt' резолвятся в
/// [ActiveModelKind.tts] / [ActiveModelKind.stt] (маршруты
/// AudioSpeechExecutor / AudioTranscriptionExecutor) и выставляют
/// [ChatService.activeModelAcceptsAudioInput] — кодирование
/// прикреплённых аудиофайлов в input_audio-части.
///
/// A2-9:
///  - кэш merged/чистых параметров keyed по (connectionId, modelId):
///    параметры одного подключения НЕ утекают в другое
///    (A2-9-T-CONN); идентификатор активного подключения —
///    [_lastConnectionId], обновляется в каждом [_resolve];
///  - синхронизация выборов из каталога дополнена size (пиксельные
///    размеры холста), output_format и background (только когда
///    каталог модели их объявил, A2-9-T-GIF);
///  - [fallbackSelectionsBelongTo] — защита транслятора от отправки
///    устаревших значений другой модели (A2-9-T-SWITCH);
///  - A2-9-heal2: [hasNotResolvedAnyModel] — признак «контроллер ещё
///    не разрешал НИ ОДНОЙ модели». В этом состоянии «чужих»
///    устаревших значений существовать не может (значения selected*
///    установлены панелью для ТЕКУЩЕЙ модели), поэтому транслятор
///    применяет фоллбэк для модели БЕЗ каталога-спецификации
///    (V7-T-DUR-CHIP). Для модели С каталогом-спецификацией работает
///    прежний контракт A2-9-T-SWITCH ([fallbackSelectionsBelongTo]).
class ActiveModelController extends ChangeNotifier {
  /// [SearchCapabilityResolver] пробрасывается снаружи (main.dart /
  /// место создания контроллера); по умолчанию — статический резолвер.
  ActiveModelController({
    required PresetStore presetController,
    UserParamOverrideStore? overrides,
    bool Function(String modelId)? supportsNativeSearch,
  })  : _presetController = presetController,
        _overrides = overrides ?? userParamOverrideStore,
        _supportsNativeSearch =
            supportsNativeSearch ?? SearchCapabilityResolver.supportsNativeSearch {
    _presetController.addListener(_onPresetChanged);
    providerCatalog.addListener(_onCatalogChanged);
    // Задача 4: прокидываем признак mandatory в ChatService, чтобы
    // _buildReasoningPayload корректно обрабатывал none/off.
    // H3-reasoning-catalog: для mandatory-моделей none/off больше не
    // означает «пропустить блок reasoning» — блок обязателен, вместо
    // none/off подставляется default_effort каталога
    // (ChatService.reasoningDefaultProbe).
    ChatService.reasoningMandatoryProbe = _probeReasoningMandatory;
    ChatService.reasoningDefaultProbe = _probeReasoningDefault;
  }

  static const List<String> _videoNameHints = <String>[
    'seedance',
    'kling',
    'sora',
    'veo',
    'runway',
    'wan',
    'hailuo',
  ];

  static const List<String> _imageNameHints = <String>[
    'flux',
    'dall-e',
    'dalle',
    'midjourney',
    'stable-diffusion',
    'stablediffusion',
  ];

  /// Типы каталога, которые чат умеет выполнять (панель ввода и фасад
  /// генерации поддерживают ровно эти маршруты).
  ///
  /// R-AUDIO-1: добавлены аудио-маршруты 'tts' (POST /audio/speech) и
  /// 'stt' (POST /audio/transcriptions) RouterAI.
  static const Set<String> _supportedRouteTypes = <String>{
    'chat', 'image', 'video', 'tts', 'stt',
  };

  /// Служебные типы каталога, для которых панель показывает
  /// «неподдерживаемый тип». R-AUDIO-1: аудио-типы 'tts'/'stt' выведены
  /// из этого списка — они маршрутизируются как полноценные виды
  /// генерации ([ActiveModelKind.tts] / [ActiveModelKind.stt]).
  static const Set<String> unsupportedCatalogTypes = <String>{
    'embedding', 'music', 'classification',
  };

  /// Нормализованный id активной модели, для которой в последний раз
  /// выполнился [_resolve]. Используется [_probeReasoningMandatory] и
  /// [fallbackSelectionsBelongTo] (A2-9).
  static String? _activeReasoningNorm;

  /// Значение reasoningNoneAllowed для активной модели.
  /// false — mandatory: каталог запрещает отключать reasoning.
  static bool _activeReasoningNoneAllowed = true;

  /// H3-reasoning-catalog: default_effort каталога для активной модели
  /// (канонический уровень из reasoningLevels; '' — уровней нет).
  /// Используется [_probeReasoningDefault] для ChatService.
  static String _activeReasoningDefault = '';

  /// A2-9: сырой id модели, последней разрешённой контроллером.
  /// Совместно с [_activeReasoningNorm] определяет, относятся ли
  /// статические выборы (selected*) к запрошенной модели.
  static String? _lastResolvedRawId;

  /// A2-9-T-CONN: идентификатор подключения, для которого в последний
  /// раз выполнился [_resolve] (результат [_catalogConnectionId]).
  /// Префикс кэшей merged/чистых параметров: параметры одного
  /// подключения не утекают в другое. null — подключение не определено
  /// (ключ в кэше — служебный '__none__').
  static String? _lastConnectionId;

  /// L49-B8: провайдер последнего резолва и полная идентичность
  /// (connectionId+providerId+modelId): кэш параметров и выборы
  /// панели не перетекают между провайдерами одной строки модели.
  static String? _lastProviderId;
  static ModelIdentity? _lastResolvedIdentity;

  /// Проверка «reasoning обязателен» для активной модели (задача 4).
  ///
  /// Вызывается из [ChatService] через
  /// [ChatService.reasoningMandatoryProbe] при построении payload
  /// reasoning. true — mandatory (блок reasoning не отправляется).
  /// Сравниваем по нормализованному id и по id без префикса провайдера,
  /// чтобы не зависеть от того, в каком виде идентификатор пришёл в
  /// запрос.
  static bool _probeReasoningMandatory(String model) {
    final active = _activeReasoningNorm;
    if (active == null || active.isEmpty) return false;
    final norm = ModelIdNormalizer.normalize(model);
    if (norm.isEmpty) return false;
    if (norm == active) return !_activeReasoningNoneAllowed;
    final short = ModelIdNormalizer.withoutProviderPrefix(norm);
    final shortActive = ModelIdNormalizer.withoutProviderPrefix(active);
    if (short.isNotEmpty && short == shortActive) {
      return !_activeReasoningNoneAllowed;
    }
    return false;
  }

  /// H3-reasoning-catalog: default_effort каталога для активной модели.
  ///
  /// Вызывается из [ChatService] через [ChatService.reasoningDefaultProbe]
  /// при построении payload reasoning для mandatory-моделей: пропуск блока
  /// reasoning недопустим, вместо none/off подставляется дефолт каталога.
  /// '' — дефолт неизвестен (уровней у модели нет).
  static String _probeReasoningDefault(String model) {
    final active = _activeReasoningNorm;
    if (active == null || active.isEmpty) return '';
    final norm = ModelIdNormalizer.normalize(model);
    if (norm.isEmpty) return '';
    if (norm == active) return _activeReasoningDefault;
    final short = ModelIdNormalizer.withoutProviderPrefix(norm);
    final shortActive = ModelIdNormalizer.withoutProviderPrefix(active);
    if (short.isNotEmpty && short == shortActive) {
      return _activeReasoningDefault;
    }
    return '';
  }

  /// A2-9-T-SWITCH: относятся ли статические выборы контроллера
  /// (selectedAspectRatio, selectedDuration, ..., selectedSeed,
  /// selectedOutputFormat, selectedBackground) к модели [modelId].
  ///
  /// true — выборы можно применять как фоллбэк для [modelId]:
  /// модель [modelId] последней разрешалась контроллером (совпадение
  /// по сырому id, нормализованному id или короткому id без префикса
  /// провайдера).
  ///
  /// false — выборы принадлежат другой модели/подключению, ЛИБО
  /// контроллер ещё не разрешал ни одной модели: в обоих случаях
  /// транслятор НЕ подставляет статические выборы как фоллбэк для
  /// модели С каталогом-спецификацией (A2-9-T-SWITCH).
  ///
  /// A2-9-heal2: случай «контроллер ещё не разрешал НИ ОДНОЙ модели +
  /// модель БЕЗ каталога-спецификации» обрабатывается ОТДЕЛЬНО в
  /// [ParameterTranslator.translateWithCatalog] через [hasNotResolvedAnyModel]
  /// — там «чужих» устаревших значений существовать не может
  /// (V7-T-DUR-CHIP), и фоллбэк выборов панели работает прежним
  /// контрактом. Здесь (для модели С каталогом) прежнее поведение
  /// A2-9 сохранено: false — фоллбэк не применяется.
  static bool fallbackSelectionsBelongTo(
    String modelId, {
    ModelIdentity? identity,
  }) {
    final raw = modelId.trim();
    if (raw.isEmpty) return false;
    if (identity != null && identity.isComplete) {
      final last = _lastResolvedIdentity;
      if (last == null ||
          last.connectionId != identity.connectionId ||
          last.providerId != identity.providerId) {
        return false;
      }
    }
    final lastRaw = _lastResolvedRawId;
    if (lastRaw != null && lastRaw.isNotEmpty && lastRaw == raw) return true;
    final activeNorm = _activeReasoningNorm;
    if (activeNorm == null || activeNorm.isEmpty) {
      // A2-9-heal2: вернули поведение A2-9 (false) — heal1 возвращал
      // здесь true, что ломало контракт A2-9-T-SWITCH для модели
      // С каталогом-спецификацией при неразрешённом контроллере
      // (CI run 48927726403: 2 упавших теста). Случай «модель без
      // каталога + контроллер не разрешал ни одной модели»
      // (V7-T-DUR-CHIP) обрабатывается ОТДЕЛЬНО в трансляторе через
      // [hasNotResolvedAnyModel].
      return false;
    }
    final norm = ModelIdNormalizer.normalize(raw);
    if (norm.isNotEmpty && norm == activeNorm) return true;
    final shortActive = ModelIdNormalizer.withoutProviderPrefix(activeNorm);
    final shortQuery =
        ModelIdNormalizer.withoutProviderPrefix(norm.isNotEmpty ? norm : raw);
    if (shortActive.isNotEmpty &&
        shortQuery.isNotEmpty &&
        shortActive == shortQuery) {
      return true;
    }
    return false;
  }

  /// A2-9-heal2: true — контроллер ещё НЕ разрешал НИ ОДНОЙ модели
  /// (ни один [_resolve] не выполнялся в текущем процессе).
  ///
  /// В этом состоянии статические выборы (selected*) не могут быть
  /// «чужими»: они либо пусты (начальное состояние), либо установлены
  /// панелью ввода для ТЕКУЩЕЙ модели (тап по чипсу, лист параметров).
  /// Транслятор применяет фоллбэк выборов панели для модели БЕЗ
  /// каталога-спецификации ([hasNotResolvedAnyModel] == true —
  /// V7-T-DUR-CHIP) и блокирует его, когда активный резолв указывает
  /// на ДРУГУЮ модель (значения могли устареть — A2-9-T-SWITCH).
  static bool get hasNotResolvedAnyModel =>
      _activeReasoningNorm == null || _activeReasoningNorm!.isEmpty;

  final PresetStore _presetController;
  final UserParamOverrideStore _overrides;

  /// Проверка поддержки нативного веб-поиска (по умолчанию —
  /// [SearchCapabilityResolver.supportsNativeSearch]).
  final bool Function(String modelId) _supportsNativeSearch;

  ActiveModelCapabilities _current = ActiveModelCapabilities.empty;

  bool _resolving = false;
  int _resolveToken = 0;

  /// Был ли запрос на пересчёт во время [_resolving]. События каталога
  /// и пресетов во время разрешения не теряются: после завершения
  /// [_resolveGuarded] пропущенное изменение пересчитывается (R6, п.2).
  bool _pendingRefresh = false;

  /// Модель, для которой в последний раз выполнился [_resolve].
  /// Нужна, чтобы отличить «смену модели» (сброс пресетов на дефолты
  /// новой модели) от повторного резолва той же модели (сохранить выбор).
  String? _lastResolvedModelId;

  /// Каталожный тип активной модели ('chat', 'tts', ...) из последнего
  /// [_resolve]; '' — тип не определён каталогом (и ручной override).
  String _lastCatalogType = '';

  ActiveModelCapabilities get current => _current;

  /// Каталожный тип активной модели; '' — не определён каталогом.
  String get currentCatalogType => _lastCatalogType;

  /// true — каталог отнёс активную модель к типу, который приложение
  /// не поддерживает в чате (embedding, music, classification и прочие
  /// не-'chat/image/video/tts/stt' типы). Панель ввода показывает
  /// «неподдерживаемый тип», а не текстовый режим (R6, п.1).
  /// R-AUDIO-1: 'tts'/'stt' поддерживаются и сюда НЕ попадают.
  bool get isCurrentTypeUnsupported =>
      _lastCatalogType.isNotEmpty &&
      !_supportedRouteTypes.contains(_lastCatalogType);

  /// Stage 2c-3: реестр итоговых merged-параметров (field-level:
  /// UserParamOverrideStore > CatalogEntry/кэш OpenRouter > curated),
  /// опубликованных [_resolve]. [ParameterTranslator.translateWithCatalog]
  /// читает их как базовый источник спецификации — GenerationRequest и
  /// исполнители при этом не меняются (минимальный канал передачи без
  /// правки UI).
  ///
  /// A2-9-T-CONN: ключ — `connectionId` + '\u001F' + ПОЛНЫЙ id модели
  /// (сырой и нормализованный): параметры одного подключения не
  /// перезаписывают и не «протекают» в другое. Короткий id без префикса
  /// провайдера не используется (R6, п.2): одноимённые модели разных
  /// подключений не сводятся к одной записи.
  static final Map<String, ModelParameters> _publishedMerged =
      <String, ModelParameters>{};

  /// M3-pure-catalog-reset-and-seed: реестр ЧИСТЫХ каталоговых параметров
  /// (без userOverride), опубликованных [_resolve]. Ключи — как в
  /// [_publishedMerged] (A2-9: с префиксом подключения).
  static final Map<String, ModelParameters> _publishedPureCatalog =
      <String, ModelParameters>{};

  /// Выбранные пользователем в UI медиа-пресеты (aspect_ratio, duration,
  /// resolution, size, quality, seed, output_format, background). Служат
  /// надёжным резервным источником для [ParameterTranslator] для ТОЙ
  /// модели, которая последней разрешалась контроллером
  /// ([fallbackSelectionsBelongTo]); если вызывающий код не положил их в
  /// GenerationRequest.parameters — они применяются, иначе запрос уже
  /// несёт явные значения.
  static String? _selectedAspectRatio;
  static int? _selectedDuration;
  static String? _selectedResolution;

  /// A2-9-T-SIZE: выбранный ПИКСЕЛЬНЫЙ размер холста ('1024x1024') —
  /// отдельный параметр 'size', не смешивается с тиром разрешения.
  static String? _selectedSize;
  static String? _selectedQuality;
  static int? _selectedSeed;

  /// A2-9-T-GIF: формат выходного файла и фон. Синхронизируются ТОЛЬКО
  /// из mediaParams каталога ('output_formats' / 'backgrounds' RouterAI):
  /// каталог не объявил — выбора нет, ключи в тело не создаются.
  static String? _selectedOutputFormat;
  static String? _selectedBackground;

  static String? get selectedAspectRatio => _selectedAspectRatio;
  static int? get selectedDuration => _selectedDuration;
  static String? get selectedResolution => _selectedResolution;

  /// A2-9-T-SIZE: выбранный пиксельный размер холста; null — не задан.
  static String? get selectedSize => _selectedSize;
  static String? get selectedQuality => _selectedQuality;

  /// M1-manual-params-seed: выбранный пользователем seed генерации;
  /// null — seed не задан (в запрос ключ 'seed' не отправляется).
  static int? get selectedSeed => _selectedSeed;

  /// A2-9-T-GIF: выбранный формат выходного файла; null — каталог модели
  /// его не объявил либо пользователь не выбрал.
  static String? get selectedOutputFormat => _selectedOutputFormat;

  /// A2-9: выбранный фон; null — каталог модели его не объявил.
  static String? get selectedBackground => _selectedBackground;

  /// Выбранные медиа-параметры единой картой (aspect_ratio — String
  /// "16:9", duration — int, resolution — String-тир, size — пиксели,
  /// quality — String, seed — int, output_format/background — String).
  /// Пустые значения не попадают в карту — исполнитель их просто не отправит.
  static Map<String, dynamic> get selectedMediaParams {
    final out = <String, dynamic>{};
    final ratio = _selectedAspectRatio;
    if (ratio != null && ratio.trim().isNotEmpty) {
      out['aspect_ratio'] = ratio.trim();
    }
    final dur = _selectedDuration;
    if (dur != null) out['duration'] = dur;
    final res = _selectedResolution;
    if (res != null && res.trim().isNotEmpty) {
      out['resolution'] = res.trim();
    }
    final size = _selectedSize;
    if (size != null && size.trim().isNotEmpty) {
      out['size'] = size.trim();
    }
    final q = _selectedQuality;
    if (q != null && q.trim().isNotEmpty) {
      out['quality'] = q.trim();
    }
    final sd = _selectedSeed;
    if (sd != null) out['seed'] = sd;
    final of = _selectedOutputFormat;
    if (of != null && of.trim().isNotEmpty) {
      out['output_format'] = of.trim();
    }
    final bg = _selectedBackground;
    if (bg != null && bg.trim().isNotEmpty) {
      out['background'] = bg.trim();
    }
    return out;
  }

  /// Обновляет выбранные медиа-пресеты из панели ввода.
  static void updateSelectedMediaParams({
    String? aspectRatio,
    int? duration,
    String? resolution,
    String? size,
    String? quality,
    int? seed,
    String? outputFormat,
    String? background,
    bool clearNulls = false,
  }) {
    if (aspectRatio != null || clearNulls) {
      final clean = aspectRatio?.trim();
      _selectedAspectRatio =
          (clean != null && clean.isNotEmpty) ? clean : null;
    }
    if (duration != null || clearNulls) {
      _selectedDuration = duration;
    }
    if (resolution != null || clearNulls) {
      final clean = resolution?.trim();
      _selectedResolution =
          (clean != null && clean.isNotEmpty) ? clean : null;
    }
    if (size != null || clearNulls) {
      // A2-9-T-SIZE: пиксельный размер холста — отдельный выбор 'size'.
      final clean = size?.trim();
      _selectedSize = (clean != null && clean.isNotEmpty) ? clean : null;
    }
    if (quality != null || clearNulls) {
      // R6-leftover-6-heal1: в блоке quality локальная clean не была
      // объявлена (осталась от шаблона двух других блоков) — фикс.
      final clean = quality?.trim();
      _selectedQuality =
          (clean != null && clean.isNotEmpty) ? clean : null;
    }
    if (seed != null || clearNulls) {
      // M1-manual-params-seed: seed задаётся листом «Свои параметры
      // модели»; clearNulls из листа и при смене модели затирает его.
      _selectedSeed = (seed != null && seed >= 0) ? seed : null;
    }
    if (outputFormat != null || clearNulls) {
      // A2-9-T-GIF: формат выходного файла — из чипов каталога модели.
      final clean = outputFormat?.trim();
      _selectedOutputFormat =
          (clean != null && clean.isNotEmpty) ? clean : null;
    }
    if (background != null || clearNulls) {
      final clean = background?.trim();
      _selectedBackground =
          (clean != null && clean.isNotEmpty) ? clean : null;
    }
  }

  /// Итоговые merged-параметры для модели (результат Stage 2b (c));
  /// null — контроллер ещё не разрешал модель либо параметров нет.
  ///
  /// A2-9-T-CONN: поиск только В РАМКАХ текущего подключения
  /// ([_lastConnectionId]): параметры, опубликованные другим
  /// подключением, не возвращаются. Поиск по ПОЛНЫМ id: сырой, затем
  /// нормализованный. Короткий id без префикса провайдера не ищется
  /// (R6, п.2).
  static ModelParameters? mergedParamsFor(String modelId) {
    final raw = modelId.trim();
    if (raw.isEmpty || _publishedMerged.isEmpty) return null;
    final prefix = _publishedKeyPrefix();
    final norm = ModelIdNormalizer.normalize(raw);
    return _publishedMerged['$prefix$raw'] ??
        _publishedMerged['$prefix$norm'];
  }

  /// M3-pure-catalog-reset-and-seed: ЧИСТЫЕ параметры каталога для модели
  /// (БЕЗ пользовательского override; тот же путь слияния, что у
  /// [mergedParamsFor], но с user: null). null — контроллер ещё не
  /// разрешал модель либо каталог не дал ни одного поля генерации.
  /// A2-9-T-CONN: как и merged — только в рамках текущего подключения.
  static ModelParameters? catalogParamsFor(String modelId) {
    final raw = modelId.trim();
    if (raw.isEmpty || _publishedPureCatalog.isEmpty) return null;
    final prefix = _publishedKeyPrefix();
    final norm = ModelIdNormalizer.normalize(raw);
    return _publishedPureCatalog['$prefix$raw'] ??
        _publishedPureCatalog['$prefix$norm'];
  }

  /// A2-9-T-CONN: префикс ключа кэша публикаций — идентификатор
  /// подключения + разделитель (unit separator, в id моделей не
  /// встречается).
  static String _publishedKeyPrefix() =>
      '${_lastConnectionId?.trim().isEmpty ?? true ? '__none__' : _lastConnectionId!.trim()}'
      '\u001F${_lastProviderId?.trim().isEmpty ?? true ? '__none__' : _lastProviderId!.trim()}\u001F';

  /// A2-9: тестовый доступ — публикация merged-параметров от имени
  /// конкретного подключения (проверка изоляции кэша A2-9-T-CONN).
  @visibleForTesting
  static void debugPublishFor(
    String connectionId,
    String modelId,
    ModelParameters? params, {
    String providerId = '',
  }) =>
      _publishParams(_publishedMerged, connectionId, modelId, params,
          providerId: providerId);

  /// A2-9: тестовый доступ — подмена идентификатора активного
  /// подключения («переключение подключения» в A2-9-T-CONN).
  @visibleForTesting
  static void debugSetConnectionId(String? id,
      {String? providerId}) {
    _lastConnectionId = id;
    _lastProviderId = providerId;
  }

  /// A2-9: тестовый доступ — полная очистка кэшей публикаций.
  @visibleForTesting
  static void debugResetPublishedParams() {
    _publishedMerged.clear();
    _publishedPureCatalog.clear();
    _lastConnectionId = null;
    _lastProviderId = null;
    _lastResolvedIdentity = null;
    _lastResolvedRawId = null;
  }

  /// A2-9-T-SIZE: тестовый доступ к [_paramsFromCatalog] — проверка
  /// пути mediaParams каталога -> ModelParameters (sizes -> size).
  @visibleForTesting
  static ModelParameters? paramsFromCatalogForTest(CatalogEntry entry) =>
      _paramsFromCatalog(entry);

  /// Публикует КОПИЮ [params] в [target] под сырым и нормализованным
  /// ПОЛНЫМ идентификатором модели В РАМКАХ подключения [connectionId];
  /// прежние записи этой модели ЭТОГО подключения снимаются, пустые
  /// параметры регистрацию отменяют.
  static void _publishParams(
    Map<String, ModelParameters> target,
    String connectionId,
    String rawModelId,
    ModelParameters? params, {
    String providerId = '',
  }) {
    final conn = connectionId.trim().isEmpty ? '__none__' : connectionId.trim();
    final prov = providerId.trim().isEmpty ? '__none__' : providerId.trim();
    final raw = rawModelId.trim();
    final norm = ModelIdNormalizer.normalize(rawModelId);
    target
      ..remove('$conn\u001F$prov\u001F$raw')
      ..remove('$conn\u001F$prov\u001F$norm');
    final p = params;
    if (p == null || !p.hasAny) return;
    final d = p.durations;
    final copy = ModelParameters(
      aspectRatios: List<String>.of(p.aspectRatios),
      durations: d == null
          ? null
          : DurationRange(
              min: d.min,
              max: d.max,
              defaultValue: d.defaultValue,
              discrete:
                  d.discrete == null ? null : List<int>.of(d.discrete!),
            ),
      resolutions: List<String>.of(p.resolutions),
      sizes: List<String>.of(p.sizes),
      qualities: List<String>.of(p.qualities),
      constraints: List<String>.of(p.constraints),
      seed: p.seed,
      type: p.type,
      confidence: p.confidence,
      isUserDefined: p.isUserDefined,
    );
    if (raw.isNotEmpty) target['$conn\u001F$prov\u001F$raw'] = copy;
    if (norm.isNotEmpty && norm != raw) {
      target['$conn\u001F$prov\u001F$norm'] = copy;
    }
  }

  /// Публикует merged-параметры модели (см. [_publishParams]).
  static void _publishMergedParams(
    String connectionId,
    String rawModelId,
    ModelParameters? params, {
    String providerId = '',
  }) =>
      _publishParams(_publishedMerged, connectionId, rawModelId, params,
          providerId: providerId);

  /// M3: публикует чистые каталоговые параметры модели
  /// (см. [_publishParams]).
  static void _publishPureCatalogParams(
    String connectionId,
    String rawModelId,
    ModelParameters? params, {
    String providerId = '',
  }) =>
      _publishParams(_publishedPureCatalog, connectionId, rawModelId,
          params,
          providerId: providerId);

  String get currentModelId => _presetController.activePreset?.model ?? '';

  /// Выполняет [body] под флагом [_resolving]. Если за это время пришли
  /// события каталога/пресетов ([_pendingRefresh]), после завершения
  /// пересчёт повторяется — пропущенное изменение не теряется (R6, п.2).
  Future<void> _resolveGuarded(Future<void> Function() body) async {
    while (true) {
      _pendingRefresh = false;
      _resolving = true;
      try {
        await body();
      } finally {
        _resolving = false;
      }
      if (!_pendingRefresh) return;
    }
  }

  Future<void> setModel(
    String modelId, {
    bool vision = false,
    bool reasoning = false,
  }) async {
    await _resolveGuarded(() async {
      final owned = currentModelId.trim();
      final incoming = modelId.trim();
      if (incoming.isNotEmpty && incoming != owned) {
        await _presetController.updateActivePresetModel(incoming);
        notifyListeners();
      }
      final target = currentModelId.isNotEmpty ? currentModelId : incoming;
      await _resolve(target);
    });
  }

  Future<void> syncModel(String modelId) async {
    final id = modelId.trim();
    await _resolveGuarded(() => _resolve(id));
  }

  Future<void> _onPresetChanged() async {
    if (_resolving) {
      // Событие пресета во время разрешения не пропускается: после
      // завершения текущего пересчёта оно будет пересчитано.
      _pendingRefresh = true;
      return;
    }
    await _resolveGuarded(() async {
      final presetModel = _presetController.active?.model.trim() ?? '';
      final id = presetModel.isNotEmpty ? presetModel : settings.model.trim();
      await _resolve(id);
    });
  }

  /// Каталог подключения обновился (sync завершился): пересчитываем
  /// возможности выбранной модели и уведомляем интерфейс. Событие во
  /// время разрешения не теряется — см. [_resolveGuarded].
  Future<void> _onCatalogChanged() async {
    if (_resolving) {
      _pendingRefresh = true;
      return;
    }
    await _resolveGuarded(() async {
      final presetModel = _presetController.active?.model.trim() ?? '';
      final id = presetModel.isNotEmpty ? presetModel : settings.model.trim();
      if (id.isEmpty) return;
      await _resolve(id);
    });
  }

  static bool isHeuristicVideo(String rawId) {
    final lower = HeuristicRules.normalize(rawId).toLowerCase();
    if (lower.isEmpty) return false;
    if (lower.contains('wanx')) return false;
    for (final h in _videoNameHints) {
      if (lower.contains(h)) return true;
    }
    return HeuristicRules.inferRoute(lower) == GenerationRoute.asyncJob;
  }

  static bool isHeuristicImage(String rawId) {
    final lower = HeuristicRules.normalize(rawId).toLowerCase();
    if (lower.isEmpty) return false;
    if (isHeuristicVideo(lower) && !lower.contains('wanx')) return false;
    for (final h in _imageNameHints) {
      if (lower.contains(h)) return true;
    }
    return HeuristicRules.inferRoute(lower) == GenerationRoute.imageGeneration;
  }

  static bool isHeuristicSearch(String rawId) {
    final lower = HeuristicRules.normalize(rawId).toLowerCase();
    return lower.contains('sonar');
  }

  /// Идентификатор подключения для [ProviderCatalogService.lookup].
  ///
  /// R-AUTH-1-switch: резолв согласован с [effectiveConfig] — каталог
  /// берётся ТОГО провайдера, куда реально уйдёт запрос. Раньше
  /// контроллер собирал пару адрес/ключ из пресета и настроек независимо
  /// от effectiveConfig(): после переключения подключения (settings.baseUrl
  /// -> routerai.ru) контроллер продолжал резолвить модель из каталога
  /// 'polza' по застоявшемуся адресу системного пресета. Теперь пара
  /// адрес/ключ читается из effectiveConfig() и сравнивается с реквизитами
  /// активного пресета ('preset:<id>'), адрес провайдера даёт 'polza' /
  /// 'routerai', пустая пара — OAuth-сессия, иначе 'global'.
  String? _catalogConnectionId() {
    final cfg = effectiveConfig();
    final url = cfg.baseUrl.trim();
    final key = cfg.apiKey.trim();
    final pr = _presetController.active;
    final presetFull = pr != null &&
        pr.id != PresetStore.defaultPresetId &&
        pr.baseUrl.trim().isNotEmpty &&
        pr.apiKey.trim().isNotEmpty;
    if (presetFull &&
        url == pr.baseUrl.trim() &&
        key == pr.apiKey.trim()) {
      return 'preset:${pr.id}';
    }
    if (url.isEmpty || key.isEmpty) {
      // Подключение не заполнено: если жива OAuth-сессия — её каталог.
      if (polzaAuth.isAuthenticated) return 'polza';
      if (routerAiAuth.isAuthenticated) return 'routerai';
      return null;
    }
    // Определение подключения по адресу провайдера: polza.ai -> 'polza',
    // routerai -> 'routerai' — каталог того же провайдера, что и запрос.
    final lower = url.toLowerCase();
    if (lower.contains('polza.ai')) return 'polza';
    if (lower.contains('routerai')) return 'routerai';
    return 'global';
  }

  /// R-AUTH-1-switch: тестовый доступ к резолву подключения каталога.
  @visibleForTesting
  String? catalogConnectionIdForTest() => _catalogConnectionId();

  /// Кандидаты идентификаторов для поиска параметров: нормализованный id,
  /// сырой id и id без префикса провайдера.
  static Set<String> _paramCandidates(String rawModelId, String norm) {
    final trimmed = rawModelId.trim();
    final shortId = ModelIdNormalizer.withoutProviderPrefix(
      norm.isNotEmpty ? norm : trimmed,
    );
    return <String>{
      if (norm.isNotEmpty) norm,
      if (trimmed.isNotEmpty) trimmed,
      if (shortId.isNotEmpty) shortId,
    };
  }

  /// Пользовательский override параметров — приоритет 1 (Stage 2b (c)):
  /// читается ВСЕГДА, поверх любых catalog/curated. null — override нет.
  Future<ModelParameters?> _loadUserOverride(
    String rawModelId,
    String norm, {
    ModelIdentity? identity,
  }) async {
    for (final c in _paramCandidates(rawModelId, norm)) {
      try {
        final ov = await _overrides.load(c, identity: identity);
        if (ov != null && ov.hasAny) return ov;
      } catch (_) {}
    }
    return null;
  }

  /// Параметры из курированного каталога и пресетов моделей — приоритет 3
  /// (Stage 2b (c)); используется только для полей, не заполненных
  /// override и каталогом подключения. Без пользовательского override:
  /// он учитывается отдельно с высшим приоритетом в _mergeFieldLevel.
  Future<ModelParameters?> _loadCuratedParams(
    String rawModelId,
    String norm,
  ) async {
    final candidates = _paramCandidates(rawModelId, norm);
    try {
      if (!CuratedParameterCatalog.isLoaded) {
        await CuratedParameterCatalog.load();
      }
      for (final c in candidates) {
        final found = CuratedParameterCatalog.byId(c);
        if (found != null && (found.hasAny || found.confidence == 'skip')) {
          return found;
        }
      }
    } catch (_) {}
    try {
      final ps = await ModelPresets.load();
      ModelPreset? preset;
      for (final c in candidates) {
        preset = ps.forModel(c);
        if (preset != null) break;
      }
      if (preset == null) {
        final shortId = ModelIdNormalizer.withoutProviderPrefix(
          norm.isNotEmpty ? norm : rawModelId.trim(),
        );
        if (shortId.isNotEmpty) {
          for (final item in ps.all) {
            final itemShort = ModelIdNormalizer.withoutProviderPrefix(item.id);
            if (itemShort == shortId ||
                shortId.contains(itemShort) ||
                itemShort.contains(shortId)) {
              if (item.isMedia) {
                preset = item;
                break;
              }
            }
          }
        }
      }
      if (preset != null && preset.isMedia) {
        return ModelParameters(
          type: preset.type,
          aspectRatios: List<String>.of(preset.aspectRatios),
          durations: preset.durations.isEmpty
              ? null
              : DurationRange(discrete: List<int>.of(preset.durations)),
          resolutions: List<String>.of(preset.resolutions),
          confidence: 'auto',
          isUserDefined: false,
        );
      }
    } catch (_) {}
    return null;
  }

  /// Слияние источников параметров ПО КАЖДОМУ ПОЛЮ отдельно (Stage 2b (c)).
  /// Приоритет: [user] (UserParamOverrideStore, SharedPreferences) ->
  /// [fromCatalog] (CatalogEntry подключения / кэш OpenRouter) ->
  /// [curated] (курированный каталог + пресеты). Непустое значение более
  /// приоритетного источника всегда побеждает; пустое поле источника
  /// просто пропускается. Ограничения (constraints) объединяются из всех
  /// источников. Seed приходит только от пользователя (каталог его не
  /// сообщает списком — M1). null — ни один источник не дал полей
  /// генерации (кроме SKIP-спецификации: модель не генератор).
  static ModelParameters? _mergeFieldLevel({
    ModelParameters? user,
    ModelParameters? fromCatalog,
    ModelParameters? curated,
  }) {
    final out = ModelParameters.unknown();
    String? type;
    var confidence = 'low';
    var userContributed = false;
    var anyField = false;

    void take(ModelParameters? src, bool isUserSrc, String srcConfidence) {
      final s = src;
      if (s == null) return;
      void claim() {
        anyField = true;
        if (isUserSrc) userContributed = true;
        confidence = srcConfidence;
      }

      if (out.aspectRatios.isEmpty && s.aspectRatios.isNotEmpty) {
        out.aspectRatios = List<String>.of(s.aspectRatios);
        claim();
      }
      final d = s.durations;
      if ((out.durations == null || out.durations!.isEmpty) &&
          d != null &&
          !d.isEmpty) {
        out.durations = DurationRange(
          min: d.min,
          max: d.max,
          defaultValue: d.defaultValue,
          discrete: d.discrete == null ? null : List<int>.of(d.discrete!),
        );
        claim();
      }
      if (out.resolutions.isEmpty && s.resolutions.isNotEmpty) {
        out.resolutions = List<String>.of(s.resolutions);
        claim();
      }
      if (out.sizes.isEmpty && s.sizes.isNotEmpty) {
        out.sizes = List<String>.of(s.sizes);
        claim();
      }
      if (out.qualities.isEmpty && s.qualities.isNotEmpty) {
        out.qualities = List<String>.of(s.qualities);
        claim();
      }
      if (out.seed == null && s.seed != null) {
        out.seed = s.seed;
        claim();
      }
      final t = s.type?.trim() ?? '';
      if (t.isNotEmpty && (type == null || type!.isEmpty)) type = t;
      for (final c in s.constraints) {
        if (!out.constraints.contains(c)) out.constraints.add(c);
      }
    }

    take(user, true, 'user');
    take(fromCatalog, false, fromCatalog?.confidence ?? 'low');
    take(curated, false, curated?.confidence ?? 'low');

    if (!anyField) {
      if (curated != null && curated.confidence == 'skip') {
        return ModelParameters.unknown(confidence: 'skip');
      }
      return null;
    }
    out
      ..type = type
      ..confidence = userContributed ? 'user' : confidence
      ..isUserDefined = userContributed;
    return out;
  }

  /// Принудительный поиск параметров модели в пользовательских override,
  /// курированном каталоге и ModelPresets (включая поиск без префикса
  /// провайдера и по совпадению семейства).
  Future<ModelParameters?> _lookupCatalogParams(
    String rawModelId,
    String norm, {
    ModelIdentity? identity,
  }) async {
    if (norm.isEmpty && rawModelId.trim().isEmpty) return null;
    final trimmed = rawModelId.trim();
    final shortId = ModelIdNormalizer.withoutProviderPrefix(
      norm.isNotEmpty ? norm : trimmed,
    );
    final candidates = <String>{
      if (norm.isNotEmpty) norm,
      if (trimmed.isNotEmpty) trimmed,
      if (shortId.isNotEmpty) shortId,
    };

    for (final c in candidates) {
      try {
        final ov = await _overrides.load(c, identity: identity);
        if (ov != null && ov.hasAny) return ov;
      } catch (_) {}
    }

    try {
      if (!CuratedParameterCatalog.isLoaded) {
        await CuratedParameterCatalog.load();
      }
      for (final c in candidates) {
        final found = CuratedParameterCatalog.byId(c);
        if (found != null && (found.hasAny || found.confidence == 'skip')) {
          return found;
        }
      }
    } catch (_) {}

    try {
      final ps = await ModelPresets.load();
      ModelPreset? preset;
      for (final c in candidates) {
        preset = ps.forModel(c);
        if (preset != null) break;
      }
      if (preset == null && shortId.isNotEmpty) {
        for (final item in ps.all) {
          final itemShort = ModelIdNormalizer.withoutProviderPrefix(item.id);
          if (itemShort == shortId ||
              shortId.contains(itemShort) ||
              itemShort.contains(shortId)) {
            if (item.isMedia) {
              preset = item;
              break;
            }
          }
        }
      }
      if (preset != null && preset.isMedia) {
        return ModelParameters(
          type: preset.type,
          aspectRatios: List<String>.of(preset.aspectRatios),
          durations: preset.durations.isEmpty
              ? null
              : DurationRange(discrete: List<int>.of(preset.durations)),
          resolutions: List<String>.of(preset.resolutions),
          confidence: 'auto',
          isUserDefined: false,
        );
      }
    } catch (_) {}

    return null;
  }

  /// Гарантирует дефолтные параметры для медиа-моделей (видео/картинки),
  /// если в каталоге точной записи не нашлось или в ней нет пропорций/длительностей.
  static ModelParameters defaultMediaParams(
    ActiveModelKind kind,
    String normalizedId,
    ModelParameters? existing,
  ) {
    final lower = normalizedId.toLowerCase();
    if (kind == ActiveModelKind.video) {
      final ratios = (existing != null && existing.aspectRatios.isNotEmpty)
          ? existing.aspectRatios
          : (lower.contains('veo') || lower.contains('sora')
              ? const <String>['16:9', '9:16']
              : const <String>['16:9', '9:16', '1:1']);
      // Выдуманные секунды не подставляем: у Seedance в каталоге Polza
      // нет списка duration (только min/max и default), поэтому панель
      // показывает диапазон из каталога. Наборы прочих семейств прежние.
      final known = existing?.durations;
      final DurationRange? durations = (known != null && !known.isEmpty)
          ? known
          : (lower.contains('seedance')
              ? null
              : DurationRange(
                  discrete: lower.contains('sora')
                      ? const <int>[4, 8, 12]
                      : lower.contains('veo')
                          ? const <int>[5, 8]
                          : const <int>[5, 10],
                ));
      final resolutions = (existing != null && existing.resolutions.isNotEmpty)
          ? existing.resolutions
          : const <String>['720p', '1080p'];
      return ModelParameters(
        type: 'video',
        aspectRatios: List<String>.of(ratios),
        durations: durations,
        resolutions: List<String>.of(resolutions),
        sizes: existing?.sizes ?? const <String>[],
        qualities: existing?.qualities ?? const <String>[],
        constraints: existing?.constraints ?? const <String>[],
        seed: existing?.seed,
        confidence: existing?.confidence ?? 'auto',
        isUserDefined: existing?.isUserDefined ?? false,
      );
    }
    if (kind == ActiveModelKind.image) {
      final ratios = (existing != null && existing.aspectRatios.isNotEmpty)
          ? existing.aspectRatios
          : (lower.contains('flux')
              ? const <String>['1:1', '16:9', '9:16', '4:3', '3:4']
              : const <String>['1:1', '16:9', '9:16']);
      return ModelParameters(
        type: 'image',
        aspectRatios: List<String>.of(ratios),
        durations: null,
        resolutions: existing?.resolutions ?? const <String>[],
        sizes: existing?.sizes ?? const <String>[],
        qualities: existing?.qualities ?? const <String>[],
        constraints: existing?.constraints ?? const <String>[],
        seed: existing?.seed,
        confidence: existing?.confidence ?? 'auto',
        isUserDefined: existing?.isUserDefined ?? false,
      );
    }
    return existing ?? ModelParameters.unknown();
  }

  /// Согласование сохранённого уровня reasoning с возможностями модели
  /// (H3-reasoning-catalog):
  ///  - levels.isEmpty (каталог не перечислил уровни) — возвращается ''
  ///    (НЕ 'off'): у модели нет reasoning, в запрос ключ не уходит;
  ///  - сохранённый пользователем уровень для ЭТОЙ модели, если он входит
  ///    в levels (регистронезависимо), — каноническая строка из levels;
  ///  - иначе default_effort каталога, если он входит в levels;
  ///  - иначе первый уровень каталога.
  /// 'off' больше никогда не возвращается: уровни даёт только каталог.
  static String _resolveReasoningLevel({
    required List<String> levels,
    required String? saved,
    required String defaultEffort,
  }) {
    if (levels.isEmpty) return '';
    String? match(String? value) {
      final v = (value ?? '').trim().toLowerCase();
      if (v.isEmpty) return null;
      for (final l in levels) {
        if (l.trim().toLowerCase() == v) return l;
      }
      return null;
    }

    return match(saved) ?? match(defaultEffort) ?? levels.first.trim();
  }

  Future<void> _resolve(String modelId) async {
    final token = ++_resolveToken;
    final norm = ModelIdNormalizer.normalize(modelId);
    // A2-9: сырой id последней разрешённой модели — для
    // [fallbackSelectionsBelongTo] (защита от устаревших выборов
    // другой модели).
    _lastResolvedRawId = modelId.trim();

    // ---- Приоритет 0: каталог подключения (ProviderCatalogService) ----
    String? cid;
    CatalogEntry? entry;
    try {
      cid = _catalogConnectionId();
      if (cid != null && modelId.trim().isNotEmpty) {
        entry = await providerCatalog.lookup(cid, modelId);
      }
    } catch (_) {
      entry = null;
    }
    // A2-9-T-CONN: идентификатор активного подключения — префикс кэша
    // merged/чистых параметров. Параметры, опубликованные другим
    // подключением, при новом резолве больше не читаются.
    _lastConnectionId = cid;
    // L49-B8: полная идентичность резолва. Смена провайдера при той
    // же строке модели — смена модели для выборов панели и кэшей.
    final activeIdentity = activeModelIdentity();
    final identity = ModelIdentity(
      connectionId: cid ?? activeIdentity.connectionId,
      providerId: activeIdentity.providerId,
      modelId: modelId.trim(),
    );
    _lastProviderId = identity.providerId;
    _lastResolvedIdentity = identity;
    final identityKey =
        '${identity.connectionId}|${identity.providerId}|$norm';
    final modelChanged = _lastResolvedModelId != identityKey;
    _lastResolvedModelId = identityKey;
    if (token != _resolveToken) return;

    String? typeOverride;
    try {
      typeOverride = await ModelTypeOverrideStore.instance
          .loadOverride(modelId, identity: identity);
      if (typeOverride == null && norm.isNotEmpty && norm != modelId.trim()) {
        typeOverride = await ModelTypeOverrideStore.instance
            .loadOverride(norm, identity: identity);
      }
    } catch (_) {
      typeOverride = null;
    }
    if (token != _resolveToken) return;

    final (kind, kindSource) = _kindWithCatalog(entry, typeOverride);

    // R-CAT-1-catalog: строгий каталожный режим для медиа-моделей Polza
    // и RouterAI. Для таких моделей чипы панели собираются ТОЛЬКО из
    // каталога подключения: никаких curatedParams, ModelPresets и
    // выдуманных дефолтов медиа-параметров.
    final isStrictCatalogMedia = (cid == 'polza' || cid == 'routerai') &&
        (kind == ActiveModelKind.image || kind == ActiveModelKind.video);

    // ---- Параметры генерации (Stage 2b (c): merge по каждому полю) ----
    ModelParameters? params;
    String paramsSource = 'нет';
    final userOverride =
        await _loadUserOverride(modelId, norm, identity: identity);
    if (token != _resolveToken) return;

    ModelParameters? dynamicParams = _paramsFromCatalog(entry);
    var dynSource = 'каталог (${entry?.capabilitiesSource ?? 'нет'})';
    if (dynamicParams == null) {
      try {
        await GenerationCapabilityResolver.loadCache();
      } catch (_) {}
      final genCap = _genCapabilityQuietly(norm);
      if (genCap != null) {
        dynamicParams = _withConfidence(genCap, 'openrouter');
        dynSource = 'кэш OpenRouter';
      }
    }

    ModelParameters? curatedParams;
    if (!isStrictCatalogMedia) {
      curatedParams = await _loadCuratedParams(modelId, norm);
      if (token != _resolveToken) return;
    }

    final merged = _mergeFieldLevel(
      user: userOverride,
      fromCatalog: dynamicParams,
      curated: curatedParams,
    );
    if (merged != null) {
      params = merged;
      paramsSource =
          userOverride != null ? 'user > $dynSource > curated' : dynSource;
    }
    if (token != _resolveToken) return;

    if (kind == ActiveModelKind.video || kind == ActiveModelKind.image) {
      // RouterAI: выдуманные дефолты медиа-параметров (пропорции,
      // разрешения, длительности) не применяются — панель показывает
      // только то, что реально сообщил каталог RouterAI. Для остальных
      // подключений (включая Polza) поведение прежнее.
      final allowFallbackMediaDefaults = cid != 'routerai';
      if (params == null ||
          !params.hasAny ||
          (kind == ActiveModelKind.video &&
              (params.durations == null || params.durations!.isEmpty))) {
        final catalogFallback = isStrictCatalogMedia
            ? null
            : await _lookupCatalogParams(modelId, norm, identity: identity);
        if (catalogFallback != null &&
            catalogFallback.hasAny &&
            !(kind == ActiveModelKind.video &&
                (catalogFallback.durations == null ||
                    catalogFallback.durations!.isEmpty) &&
                (params != null && params.hasAny))) {
          params = _mergeFieldLevel(
                user: userOverride,
                fromCatalog: params,
                curated: catalogFallback,
              ) ??
              catalogFallback;
        }
        if (allowFallbackMediaDefaults &&
            (params == null ||
                !params.hasAny ||
                (kind == ActiveModelKind.video &&
                    (params.durations == null ||
                        params.durations!.isEmpty)) ||
                (kind == ActiveModelKind.video &&
                    params.resolutions.isEmpty))) {
          params = defaultMediaParams(kind, norm, params);
          paramsSource = 'дефолт медиа';
        }
      } else if (allowFallbackMediaDefaults &&
          kind == ActiveModelKind.video &&
          params.resolutions.isEmpty) {
        params = defaultMediaParams(kind, norm, params);
      }
    }

    // ---- M3-pure-catalog-reset-and-seed: чистые параметры каталога ----
    // Тот же путь слияния, что у merged, но БЕЗ пользовательского
    // override (user: null). Источник правды для чипсов листа «Свои
    // параметры модели», кнопки «Сбросить к значениям каталога» и
    // панельных чипсов при одиночном override-значении. Для строгого
    // каталожного режима (Polza/RouterAI медиа) дефолты не подмешиваются.
    var pureCatalogParams = _mergeFieldLevel(
      user: null,
      fromCatalog: dynamicParams,
      curated: curatedParams,
    );
    if ((kind == ActiveModelKind.video || kind == ActiveModelKind.image) &&
        !isStrictCatalogMedia &&
        (pureCatalogParams == null || !pureCatalogParams.hasAny)) {
      pureCatalogParams = defaultMediaParams(kind, norm, pureCatalogParams);
    }

    if (isHeuristicSearch(norm) && settings.searchMode == 'off') {
      settings.setSearchMode('native');
    }

    try {
      await SearchCapabilityResolver.loadCache();
    } catch (_) {}
    final nativeSearch = _supportsNativeSearch(norm);

    // ---- Reasoning (H3-reasoning-catalog) ----
    // Уровни мышления ТОЛЬКО из каталога. Если каталог не перечислил
    // supported_efforts (reasoning:null, reasoning:true без списка,
    // только default_effort без перечня) — supportsReasoning = false,
    // уровней нет, капсула «Мышление» остаётся видимой как DISABLED.
    // Никаких выдуманных наборов ['off', 'low', 'medium', 'high'].
    final isText = kind == ActiveModelKind.text;
    var supportsReasoning = false;
    var reasoningLevels = const <String>[];
    var reasoningDefault = '';
    var reasoningNoneAllowed = true;
    var reasoningToggle = false;
    var reasoningSource = 'каталог уровней не перечислил';

    if (isText && entry != null) {
      final r = entry.reasoning;
      if (r != null) {
        final levels = <String>[...r.levels];
        if (r.mandatory) {
          // mandatory: отключать reasoning нельзя — 'none'/'off' не
          // предлагаются пользователю вовсе.
          levels.removeWhere((l) => l == 'none' || l == 'off');
        }
        if (levels.isNotEmpty) {
          supportsReasoning = true;
          reasoningLevels = levels;
          // Дефолт — default_effort каталога, если он входит в уровни
          // (регистронезависимо), иначе первый уровень каталога.
          final def = r.defaultEffort.trim();
          String defCanonical = '';
          for (final l in levels) {
            if (l.trim().toLowerCase() == def.toLowerCase()) {
              defCanonical = l;
              break;
            }
          }
          reasoningDefault =
              defCanonical.isNotEmpty ? defCanonical : levels.first;
          reasoningNoneAllowed = !r.mandatory;
          reasoningSource =
              'каталог (${entry.capabilitiesSource})'
              '${r.mandatory ? ', mandatory' : ''}';
        }
      }
    }
    // L12-routerai-reasoning-toggle: RouterAI уровней не отдаёт
    // (специалист, 2026-12-18) — модель, заявившая reasoning в
    // supported_parameters и не имеющая уровней в каталоге, получает
    // тумблер вкл/выкл (medium/none) вместо disabled-капсулы.
    // Модели с уровнями (Polza) и без reasoning не затрагиваются.
    // Провайдер определяется по адресу запроса (effectiveConfig),
    // а не по cid: у пресета RouterAI cid равен 'preset:<id>'.
    if (isText && entry != null && !supportsReasoning) {
      final baseUrl = effectiveConfig().baseUrl.trim().toLowerCase();
      if (ReasoningToggle.appliesTo(
        isRouterAi: baseUrl.contains('routerai'),
        supportedParams: entry.supportedParams,
        hasCatalogLevels: reasoningLevels.isNotEmpty,
      )) {
        supportsReasoning = true;
        reasoningToggle = true;
        reasoningNoneAllowed = true;
        reasoningSource = 'тумблер RouterAI (supported_parameters)';
      }
    }
    // L43: запомненные уровни из ошибки провайдера (RouterAI):
    // настоящие уровни вместо тумблера, «По умолчанию» вместо
    // честного «Выкл», если none провайдер не поддерживает.
    var learnedLevels = const <String>[];
    if (isText && entry != null && reasoningToggle) {
      final baseUrl = effectiveConfig().baseUrl;
      learnedLevels = settings.learnedLevelsFor(baseUrl, modelId,
            identity: identity);
      if (learnedLevels.isNotEmpty) {
        reasoningToggle = false;
        reasoningLevels = learnedReasoningUiLevels(learnedLevels);
        reasoningDefault = nearestSupportedEffort(
                ReasoningToggle.onEffort, learnedLevels) ??
            reasoningLevels.first;
        reasoningNoneAllowed = learnedLevels.contains('none');
        reasoningSource = 'уровни из ошибки провайдера (запомнены)';
      }
    }
    if (token != _resolveToken) return;

    // Vision только из каталога.
    final vision = entry != null &&
        entry.modalities.any((m) => m.toLowerCase() == 'image');

    // R-AUDIO-1: признак «модель принимает аудио на вход» — чат-модели
    // с модальностью 'audio' в каталоге (например openai/gpt-audio) и
    // STT/TTS-модели (аудио для распознавания, образец голоса для
    // клонирования). ChatService.buildUserContent кодирует прикреплённые
    // аудиофайлы в input_audio-части ТОЛЬКО при true — поведение чата
    // для моделей без аудио-входа не меняется.
    ChatService.activeModelAcceptsAudioInput =
        (entry != null &&
            entry.modalities.any((m) => m.toLowerCase() == 'audio')) ||
        kind == ActiveModelKind.stt ||
        kind == ActiveModelKind.tts;

    final savedReasoning =
        settings.reasoningForModel(modelId, identity: identity);
    // Тумблер: сохранённый выбор модели ('none' — выкл), по умолчанию
    // включён (medium). Уровней каталога у таких моделей нет, поэтому
    // _resolveReasoningLevel вернул бы '' и блок не ушёл бы вовсе.
    final resolvedReasoningLevel = reasoningToggle
        ? ReasoningToggle.effortForSaved(savedReasoning)
        : learnedLevels.isNotEmpty
            ? _resolveLearnedLevel(
                saved: savedReasoning,
                learned: learnedLevels,
                uiLevels: reasoningLevels,
                defaultEffort: reasoningDefault,
              )
            : _resolveReasoningLevel(
                levels: reasoningLevels,
                saved: savedReasoning,
                defaultEffort: reasoningDefault,
              );

    // Синхронизируем дефолты выбранных медиа-параметров для активной модели.
    // Смена модели (modelChanged) — жёсткий сброс на дефолты новой модели,
    // даже если застоявшееся значение попадает в её диапазон.
    if (kind == ActiveModelKind.video || kind == ActiveModelKind.image) {
      final ratios = params?.aspectRatios ?? const <String>[];
      if (ratios.isNotEmpty) {
        if (modelChanged ||
            _selectedAspectRatio == null ||
            !ratios.contains(_selectedAspectRatio)) {
          _selectedAspectRatio = ratios.first;
        }
      } else {
        _selectedAspectRatio = null;
      }

      if (kind == ActiveModelKind.video) {
        final range = params?.durations;
        final disc = range?.discrete ?? const <int>[];
        final current = _selectedDuration;
        final valid = current != null &&
            (disc.isNotEmpty
                ? disc.contains(current)
                : _inDurationRange(current, range));
        if (modelChanged || !valid) {
          // Дефолт из каталога (duration_default) важнее первого элемента
          // списка: у Seedance это 15 с при диапазоне 4..15.
          final catalogDefault = _catalogDurationDefault(entry) ??
              (range?.defaultValue);
          if (catalogDefault != null) {
            _selectedDuration = catalogDefault;
          } else if (disc.isNotEmpty) {
            _selectedDuration = disc.first;
          } else if (range != null && !range.isEmpty) {
            _selectedDuration = range.min ?? range.max;
          } else {
            _selectedDuration = null;
          }
        }
      } else {
        _selectedDuration = null;
      }

      final resList = params?.resolutions ?? const <String>[];
      if (resList.isNotEmpty) {
        if (modelChanged ||
            _selectedResolution == null ||
            !resList.contains(_selectedResolution)) {
          _selectedResolution = resList.first;
        }
      } else {
        _selectedResolution = null;
      }

      // A2-9-T-SIZE: пиксельные размеры холста (sizes каталога, например
      // supported_image_sizes RouterAI) — отдельный выбор 'size'.
      final sizeList = params?.sizes ?? const <String>[];
      if (sizeList.isNotEmpty) {
        if (modelChanged ||
            _selectedSize == null ||
            !sizeList.contains(_selectedSize)) {
          _selectedSize = sizeList.first;
        }
      } else {
        _selectedSize = null;
      }

      final qList = params?.qualities ?? const <String>[];
      if (qList.isNotEmpty) {
        if (modelChanged ||
            _selectedQuality == null ||
            !qList.contains(_selectedQuality)) {
          _selectedQuality = qList.first;
        }
      } else {
        _selectedQuality = null;
      }

      // A2-9-T-GIF: output_format и background синхронизируются ТОЛЬКО
      // когда каталог модели их объявил (mediaParams RouterAI
      // 'output_formats' / 'backgrounds'). Каталог не объявил — выбора
      // нет, ключи в тело запроса не создаются (не «мёртвые», а честно
      // отсутствующие).
      final ofList = _strListFromCatalog(entry?.mediaParams['output_formats']);
      if (ofList.isNotEmpty) {
        if (modelChanged ||
            _selectedOutputFormat == null ||
            !ofList.contains(_selectedOutputFormat)) {
          _selectedOutputFormat = ofList.first;
        }
      } else {
        _selectedOutputFormat = null;
      }

      final bgList = _strListFromCatalog(entry?.mediaParams['backgrounds']);
      if (bgList.isNotEmpty) {
        if (modelChanged ||
            _selectedBackground == null ||
            !bgList.contains(_selectedBackground)) {
          _selectedBackground = bgList.first;
        }
      } else {
        _selectedBackground = null;
      }

      // M2-flow-catalog-chips-and-seed-restore: seed больше не теряется
      // молча. При смене модели выбранный seed синхронизируется из
      // merged-параметров (params.seed — туда его уже слил
      // _mergeFieldLevel из UserParamOverrideStore), поэтому сохранённый
      // override с seed переживает смену модели и перезапуск приложения.
      // При повторном резолве той же модели пустой seed подтягивается из
      // параметров, непустой — не затирается.
      if (modelChanged) {
        _selectedSeed = params?.seed;
      } else if (_selectedSeed == null && params?.seed != null) {
        _selectedSeed = params?.seed;
      }
    } else {
      // Текстовая/аудио модель: медиа-параметры не применяются —
      // сбрасываем выбранные значения, чтобы они не утекли в следующий
      // запрос.
      _selectedAspectRatio = null;
      _selectedDuration = null;
      _selectedResolution = null;
      _selectedSize = null;
      _selectedQuality = null;
      _selectedSeed = null;
      _selectedOutputFormat = null;
      _selectedBackground = null;
    }

    _publishMergedParams(cid ?? '__none__', modelId, params,
        providerId: identity.providerId);
    // M3-pure-catalog-reset-and-seed: чистые каталоговые параметры
    // публикуются рядом с merged — ActiveModelController.catalogParamsFor
    // и ActiveModelCapabilities.catalogParams.
    _publishPureCatalogParams(
        cid ?? '__none__', modelId, pureCatalogParams,
        providerId: identity.providerId);
    // Задача 4 + H3: фиксируем «mandatory» и default_effort для активной
    // модели, чтобы ChatService.reasoningMandatoryProbe и
    // ChatService.reasoningDefaultProbe отвечали корректно.
    _activeReasoningNorm = norm;
    _activeReasoningNoneAllowed = reasoningNoneAllowed;
    _activeReasoningDefault = reasoningDefault;
    // G2-media-references: лимит референсов из каталога — единственный
    // источник правды. R-CAT-1-catalog: для RouterAI лимит читается и из
    // mediaParams['max_image_references'] (формат RouterAI).
    final maxRefs = _maxReferenceImagesFromCatalog(entry);
    _current = ActiveModelCapabilities(
      modelId: modelId,
      normalizedId: norm,
      connectionId: identity.connectionId,
      providerId: identity.providerId,
      kind: kind,
      params: params,
      catalogParams: pureCatalogParams,
      vision: vision,
      reasoning: supportsReasoning,
      reasoningLevels: reasoningLevels,
      reasoningDefault: reasoningDefault,
      reasoningNoneAllowed: reasoningNoneAllowed,
      reasoningToggle: reasoningToggle,
      supportsNativeSearch: nativeSearch,
      maxReferenceImages: maxRefs,
    );
    debugPrint(
      '[caps] $modelId (conn: ${cid ?? 'нет'}): '
      'type=${(entry?.type.isNotEmpty ?? false) ? entry!.type : '?'}, '
      'kind=${kind.name} [$kindSource], '
      'params=${params == null ? 'нет' : params.confidence} [$paramsSource], '
      'pure=${pureCatalogParams == null ? 'нет' : pureCatalogParams.confidence}, '
      'maxRefs=${maxRefs ?? '-'} '
      'reasoning=[${reasoningLevels.join(',')}] '
      'default=${reasoningDefault.isEmpty ? '-' : reasoningDefault} '
      'noneAllowed=$reasoningNoneAllowed toggle=$reasoningToggle '
      'resolved=$resolvedReasoningLevel [$reasoningSource]',
    );
    notifyListeners();

    // H3: применяем уровень ВСЕГДА, включая пустой. При переключении на
    // модель без reasoning активный уровень сбрасывается в '' и в
    // GenerationRequest.reasoningEffort уходит null — ключ "reasoning"
    // в тело POST /v1/chat/completions не добавляется.
    settings.applyReasoningLevel(resolvedReasoningLevel);
  }

  /// L43: сохранённый выбор для запомненной модели: точное
  /// совпадение — как есть; medium тумблера — ближайший уровень
  /// сверху (high при low/high/max); none без поддержки — 'default'
  /// (параметр не шлётся); выбора нет — дефолт включённого тумблера.
  static String _resolveLearnedLevel({
    required String? saved,
    required List<String> learned,
    required List<String> uiLevels,
    required String defaultEffort,
  }) {
    final s = (saved ?? '').trim().toLowerCase();
    if (s.isEmpty) return defaultEffort;
    if (uiLevels.contains(s)) return s;
    if (s == 'none' || s == 'off') {
      return uiLevels.contains('default') ? 'default' : defaultEffort;
    }
    return nearestSupportedEffort(s, learned) ?? defaultEffort;
  }

  /// Параметры генерации из записи каталога подключения
  /// ([CatalogEntry]): пропорции, разрешения, длительности, качества,
  /// пиксельные размеры холста (mediaParams['sizes'], A2-9-T-SIZE).
  /// null — у записи нет медиа-данных.
  static ModelParameters? _paramsFromCatalog(CatalogEntry? e) {
    final en = e;
    if (en == null) return null;
    final durs = en.durations;
    // Длительность: сначала дискретные значения каталога, затем — только
    // диапазон min..max (mediaParams duration_min/duration_max). Диапазон
    // НЕ разворачивается в выдуманный список секунд.
    final defaultValue = _catalogDurationDefault(en);
    final durationRange = durs.isNotEmpty
        ? DurationRange(
            discrete: List<int>.of(durs),
            defaultValue: defaultValue,
          )
        : _durationRangeFromCatalog(en);
    final sizes = _entrySizes(en);
    final hasAny = en.aspectRatios.isNotEmpty ||
        en.resolutions.isNotEmpty ||
        durationRange != null ||
        en.qualities.isNotEmpty ||
        sizes.isNotEmpty;
    if (!hasAny) return null;
    return ModelParameters(
      type: en.type.isEmpty ? null : en.type,
      aspectRatios: List<String>.of(en.aspectRatios),
      durations: durationRange,
      resolutions: List<String>.of(en.resolutions),
      sizes: sizes,
      qualities: List<String>.of(en.qualities),
      constraints: const <String>[],
      confidence: en.capabilitiesSource,
      isUserDefined: false,
    );
  }

  /// Размеры холста из записи каталога, если провайдер их сообщил
  /// (mediaParams['sizes'] — A2-9-T-SIZE: пиксельные размеры
  /// supported_image_sizes RouterAI); пустой список — данных нет.
  static List<String> _entrySizes(CatalogEntry e) {
    final raw = e.mediaParams['sizes'];
    if (raw is! List) return const <String>[];
    return <String>[
      for (final v in raw)
        if (v != null && v.toString().trim().isNotEmpty) v.toString().trim(),
    ];
  }

  /// Список строк из mediaParams каталога ('output_formats' /
  /// 'backgrounds' RouterAI, A2-9-T-GIF). Пустой список — данных нет.
  static List<String> _strListFromCatalog(Object? raw) {
    if (raw is! List) return const <String>[];
    return <String>[
      for (final v in raw)
        if (v != null && v.toString().trim().isNotEmpty) v.toString().trim(),
    ];
  }

  /// Диапазон duration из mediaParams каталога (duration_min/duration_max):
  /// провайдер не перечислил значения, но задал границы. null — границ нет.
  static DurationRange? _durationRangeFromCatalog(CatalogEntry e) {
    final min = _intFromCatalog(e.mediaParams['duration_min']);
    final max = _intFromCatalog(e.mediaParams['duration_max']);
    final def = _intFromCatalog(e.mediaParams['duration_default']);
    if (min == null && max == null && def == null) return null;
    return DurationRange(min: min, max: max, defaultValue: def);
  }

  /// Значение duration по умолчанию из каталога (duration_default).
  static int? _catalogDurationDefault(CatalogEntry? e) =>
      _intFromCatalog(e?.mediaParams['duration_default']);

  /// Терпимое приведение числового значения каталога к int.
  static int? _intFromCatalog(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.round();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  /// Максимум референсных изображений медиа-модели (G2-media-references):
  /// параметры.images.max каталога Polza («Входные изображения
  /// (image-to-video)», например 7 у grok-imagine-video-1-5). null —
  /// каталог не сообщил лимит: скрепка референсов скрыта. Запасные
  /// пути — карта `images` в mediaParams (max/maxImages) и
  /// mediaParams['max_image_references'] (формат RouterAI,
  /// R-CAT-1-catalog).
  static int? _maxReferenceImagesFromCatalog(CatalogEntry? e) {
    final en = e;
    if (en == null) return null;
    if (en.maxReferenceImages != null) return en.maxReferenceImages;
    final directRefs = _intFromCatalog(en.mediaParams['max_image_references']);
    if (directRefs != null) return directRefs;
    final raw = en.mediaParams['images'];
    if (raw is Map) {
      final max = raw['max'] ?? raw['maxImages'] ?? raw['maximum'];
      if (max is int) return max;
      if (max is num) return max.round();
      if (max is String) return int.tryParse(max.trim());
    }
    return null;
  }

  /// Попадает ли значение в диапазон min..max (границы необязательны).
  static bool _inDurationRange(int? value, DurationRange? range) {
    if (value == null || range == null || range.isEmpty) return false;
    final min = range.min;
    final max = range.max;
    if (min != null && value < min) return false;
    if (max != null && value > max) return false;
    return true;
  }

  /// Вид модели: ручной override, затем каталог с
  /// [CatalogTypeSources.catalog]. Эвристики и параметры не используются.
  ///
  /// Каталожный тип запоминается в [_lastCatalogType], чтобы панель
  /// ввода могла отличить служебные типы (embedding, music, ...)
  /// от поддерживаемых (R6, п.1).
  ///
  /// R-AUDIO-1: 'tts' и 'stt' — полноценные виды модели
  /// [ActiveModelKind.tts] / [ActiveModelKind.stt] (маршруты
  /// AudioSpeechExecutor / AudioTranscriptionExecutor).
  (ActiveModelKind, String) _kindWithCatalog(
    CatalogEntry? entry,
    String? typeOverride,
  ) {
    if (typeOverride != null) {
      // Ручной override решает тип сам: каталожная метка сбрасывается.
      _lastCatalogType = '';
      return (
        switch (typeOverride) {
          'image' => ActiveModelKind.image,
          'video' => ActiveModelKind.video,
          'tts' => ActiveModelKind.tts,
          'stt' => ActiveModelKind.stt,
          _ => ActiveModelKind.text,
        },
        'override типа',
      );
    }
    final e = entry;
    if (e != null && e.typeSource == CatalogTypeSources.catalog) {
      final type = e.type.trim().toLowerCase();
      _lastCatalogType = type;
      switch (type) {
        case 'image':
          return (ActiveModelKind.image, 'каталог (${e.capabilitiesSource})');
        case 'video':
          return (ActiveModelKind.video, 'каталог (${e.capabilitiesSource})');
        case 'chat':
          return (ActiveModelKind.text, 'каталог (${e.capabilitiesSource})');
        case 'tts':
          return (ActiveModelKind.tts, 'каталог (${e.capabilitiesSource})');
        case 'stt':
          return (ActiveModelKind.stt, 'каталог (${e.capabilitiesSource})');
        case 'embedding':
        case 'music':
        case 'classification':
          // Служебные типы не выглядят как текст:
          // см. isCurrentTypeUnsupported.
          return (ActiveModelKind.text,
              'каталог: служебный тип $type (не выглядит как текст в панели)');
        default:
          return (ActiveModelKind.text, 'каталог: неизвестный тип $type');
      }
    }
    _lastCatalogType = '';
    return (ActiveModelKind.text, 'тип неизвестен');
  }

  /// Копия [ModelParameters] с заменённой достоверностью данных.
  static ModelParameters _withConfidence(
    ModelParameters p,
    String confidence,
  ) {
    return ModelParameters(
      aspectRatios: List<String>.of(p.aspectRatios),
      durations: p.durations,
      resolutions: List<String>.of(p.resolutions),
      sizes: List<String>.of(p.sizes),
      qualities: List<String>.of(p.qualities),
      constraints: List<String>.of(p.constraints),
      seed: p.seed,
      type: p.type,
      confidence: confidence,
      isUserDefined: p.isUserDefined,
    );
  }

  /// Данные кэша Generation для модели; null — записи нет либо резолвер
  /// недоступен. Ошибки не роняют разрешение модели.
  static ModelParameters? _genCapabilityQuietly(String normId) {
    try {
      return GenerationCapabilityResolver.getCapability(normId);
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _presetController.removeListener(_onPresetChanged);
    providerCatalog.removeListener(_onCatalogChanged);
    super.dispose();
  }
}
