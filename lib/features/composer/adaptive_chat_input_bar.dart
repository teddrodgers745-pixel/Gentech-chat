// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_state.dart';
import '../../core/generation/active_model_controller.dart';
import '../../core/generation/audio_selection_store.dart';
import '../../core/generation/audio_voice_capabilities.dart';
import '../../core/generation/model_type_override_store.dart' show ModelTypes;
import '../../core/generation/routerai_voice_page_service.dart';
import '../../core/generation/user_param_override_store.dart';
import 'widgets/manual_params_sheet.dart';
import '../../core/models/active_model_capabilities.dart';
import '../../core/models/model_identity.dart';
import '../../core/models/param_spec.dart';
import '../../models/attachment_draft.dart';
import '../../models/model_config.dart';
import '../../theme.dart';
import '../../widgets/attachment_strip.dart';
import '../../widgets/inputs/live_voice_input.dart';
import '../../widgets/inputs/text_chat_input.dart';

/// Адаптивная панель ввода чата. Мгновенно перестраивается при смене
/// пресета или модели:
///  - Live -> панель голосового режима;
///  - Video / Image -> композитор промпта с интерактивными чипсами
///    пропорций, длительности и разрешения из каталога активной модели;
///  - TTS -> композитор озвучки: выбор голоса и формата, скрепка
///    образца голоса для моделей с клонированием (R-AUDIO-1);
///  - STT -> композитор распознавания речи: скрепка аудиофайла
///    (R-AUDIO-1);
///  - Text (и любые остальные по умолчанию) -> полный [TextChatInput]
///    с капсулами «Мышление», «Поиск», скрепкой, микрофоном и отправкой.
/// Поле ввода никогда не исчезает: у каждой рабочей модели есть панель.
///
/// G2-media-references: в медиа-композере скрепка референсов и полоса
/// миниатюр показываются ТОЛЬКО когда каталог активной модели сообщил
/// maxReferenceImages > 0 (ActiveModelCapabilities.supportsReferenceImages).
///
/// M1-manual-params-seed: лист «Свои параметры модели» предзаполняется
/// параметрами каталога (когда сохранённого override нет), показывает
/// чипсы по каждому полю и поле Seed; выбранный seed уходит в
/// [ActiveModelController] и через [onSeedChanged] в ChatScreen.
///
/// M2-flow-catalog-chips-and-seed-restore:
///  - чипсы ЛИСТА — всегда КАТАЛОГОВЫЕ списки (не урезанные до
///    сохранённого override); пользовательские значения добавляются
///    в конец без дублей;
///  - для диапазона длительностей без discrete чипсы — ЯРЛЫКИ
///    min / defaultValue / max каталога (никакого разворачивания
///    диапазона с выдуманным шагом); дефолт — defaultValue каталога;
///  - сохранение листа не сбрасывает выбранный чипс молча: значение
///    меняется только когда его нет в новом списке;
///  - если результат совпал с каталогом, а override был сохранён —
///    override УДАЛЯЕТСЯ из UserParamOverrideStore (панель возвращается
///    к каталогу), seed сбрасывается.
///
/// M3-pure-catalog-reset-and-seed:
///  - чипсы листа и «Сбросить к значениям каталога» строятся по ЧИСТЫМ
///    параметрам каталога ([_pureCatalogParams] =
///    ActiveModelCapabilities.catalogParams ?? params), а не по слитому
///    набору, урезанному до сохранённого override;
///  - одиночное значение override, входящее в чистый каталог, НЕ съедает
///    остальные чипсы панели: показывается полный ряд каталога, а
///    override-значение подсвечено как выбранное; 2+ значений или
///    кастомное значение вне каталога — пользовательские чипсы;
///  - seed панели — [_override?.seed ?? caps.params?.seed] и сообщается
///    в ChatScreen через [onSeedChanged] при каждой синхронизации
///    (null тоже): сохранённый seed переживает смену модели A → B → A;
///  - пустой результат листа (полная очистка/сброс у модели без
///    каталога) УДАЛЯЕТ override вместо навсегда блокирующего снекбара.
///
/// V7-3-video-duration-pipeline: сквозной путь длительности.
///  - сохранённый override подгружается в [_override] при initState и
///    при смене модели (панель пересоздаётся по key: normalizedId+тип —
///    без загрузки выбранная длительность стирали на дефолт каталога);
///  - после сохранения override вызывается [onParamsOverrideSaved] —
///    ChatScreen пере-резолвит контроллер, mergedParamsFor/caps.params
///    обновляются немедленно;
///  - для диапазона min..max после сохранения выбранная длительность
///    не сбрасывается на min: она остаётся внутри границ, иначе —
///    defaultValue каталога/override;
///  - [onDurationChanged] теперь принимает null (модель без
///    длительностей — ChatScreen не держит старое значение).
///
/// R-AUDIO-1: выбор голоса/формата TTS хранится в AudioSelectionStore
/// (статика сессии — тот же паттерн, что выбранные медиа-параметры),
/// исполнитель читает её при POST /audio/speech. Значения чипсов —
/// только документированные RouterAI (голоса eve/Kore/Charon/
/// en-US-Harper:MAI-Voice-2; форматы mp3/pcm с принудительным pcm
/// у google/*-tts и heygen-voice-1*). Локальная озвучка ответов чата
/// (динамик, settings.autoTts) — отдельный on-device путь
/// (TtsService) и этой панелью не управляется.
///
/// L7-composer-chips-icons:
///  - область чипсов медиа-композера ограничена капом высоты
///    ([kChipsMaxHeight]) и прокручивается ВЕРТИКАЛЬНО внутри панели:
///    лишние чипсы уходят за край и листаются пальцем (свайп
///    вверх/вниз);
///  - при наборе текста (поле в фокусе, клавиатура открыта) область
///    чипсов сворачивается сильнее ([kChipsCollapsedHeight]), чат
///    остаётся виден, а чипсы продолжают листаться БЕЗ выхода из
///    набора текста — прокрутка не снимает фокус;
///  - суммарный кап панели (поле + чипсы + кнопки) — [kPanelMaxHeight]:
///    держится по построению (при показанной полосе референсов кап
///    чипсов уменьшается);
///  - иконки увеличены: значки в чипсах 14 -> 17, иконка заголовка
///    «Видео»/«Изображение» 15 -> 18 (pending-карточка в чате —
///    18 -> 24, см. message_view.dart).
///
/// A2-12-chips-typing-rows: коллапс при наборе — не «узкая полоска»
/// в один ряд, а 2 полных ряда чипсов + край третьего (подсказка
/// скролла): [kChipsCollapsedHeight] 44 -> 76. Панель по-прежнему
/// не превышает [kPanelMaxHeight] ни в одном состоянии (с полосой
/// референсов кап чипсов уменьшается), прокрутка чипсов при наборе
/// не снимает фокус — работает как в L7, не трогается.
///
/// L10-chip-summary:
///  - полный список пресетов по умолчанию СВЁРНУТ в постоянную строку
///    сводки «[Видео/Изображение] [выбранные значения] [▲/▼]»
///    ([_summaryRow]): сначала заголовок типа, затем фактические
///    выбранные значения (пропорция, длительность, разрешение,
///    качество) и кнопка-стрелочка, доступная screen reader (Semantics),
///    которая раскрывает полный список пресетов и сворачивает обратно,
///    освобождая поле ввода;
///  - раскрытие/сворачивание НЕ меняет выбор: значения чипсов и
///    отправляемые параметры (ActiveModelController.selected*) остаются
///    как есть, текст и фокус поля не теряются;
///  - в раскрытом состоянии чипсы панели строятся по-прежнему внутри
///    капа высоты с вертикальной прокруткой (L7/A2-12 — не тронуто);
///  - иконки параметров увеличены и стали яснее: чипсы 17 -> 19,
///    заголовок 18 -> 20; пропорции — aspect_ratio, разрешения — hd,
///    качество — звезда; иконка длительности (будильник,
///    timer_outlined) сохранена как есть;
///  - захардкоженные запасные пропорции (видео-набор '16:9/9:16/1:1'
///    и ImageGenMode.aspectRatios) удалены из [_availableAspectRatios]
///    и [_catalogAspectRatios]: пустой каталог — честное отсутствие
///    данных и доступная ручная настройка («Указать параметры
///    вручную» / кнопка «Параметры»).
///
/// L7-fix-runtests (лог CI run 47948103325, шаг Run tests): область
/// чипсов первоначально строилась на SingleChildScrollView — и в
/// дереве медиа-композера появился ВТОРОЙ виджет этого типа (первый —
/// скролл модальной шторки параметров). Это сломало ровно 2 живых
/// теста test/m2_manual_params_flow_test.dart, которые скоупят чипсы
/// ЛИСТА глобальным `find.byType(SingleChildScrollView)` и прямо
/// документируют инвариант «шторка — единственный SingleChildScrollView
/// в дереве»: M2-T-CATALOG-CHIPS-KEPT (findsOneWidget нашёл 2) и
/// M2-T-RESET-CLEARS-STORE (tap по finder'у с 2 элементами). Скролл
/// области чипсов обязателен по приёмке L7, поэтому она строится на
/// shrinkWrap [ListView] — поведение идентично (кап + вертикальный
/// скролл + коллапс при фокусе), а инвариант тестов восстановлен.
///
/// L10-voice-deadend:
///  - голоса TTS берутся ТОЛЬКО из [AudioVoiceCapabilities] (каталог
///    подключения + проверенная документация выбранного провайдера),
///    захардкоженные наборы 'eve'/'Kore'/'Charon' удалены;
///  - обязательный voice без списка голосов — ручной ввод ID голоса с
///    пояснением и ссылкой на документацию (тупика «выберите голос,
///    но выбрать негде» нет); ложного «Голос: авто» нет;
///  - необязательный voice можно не выбирать — поле voice тогда не
///    отправляется, дефолт UI не выдумывает;
///  - модель с клонированием показывает прикреплённый образец и даёт
///    его удалить; при наличии образца voice не отправляется;
///  - панель получает снимок возможностей через [audioCapabilities]
///    из ChatScreen (каталог → модель → композер → GenerationRequest →
///    исполнитель).
///
/// L11-voices-from-page:
///  - для TTS-модели RouterAI с пустым списком голосов каталога голоса
///    подтягиваются со страницы модели routerai.ru/models/{id} (GET
///    HTML, строка voice «Доступные значения: ...») и показываются
///    чипами выбора; ручной ввод ID остаётся запасным вариантом, если
///    страница недоступна или голосов на ней нет;
///  - кэш по modelId — память + SharedPreferences (TTL 24 часа);
///    сетевой сбой не ломает экран и не стирает прежний кэш;
///  - голоса НЕ выдумываются: нет данных страницы — честный ручной
///    ввод, как в L10-voice-deadend. Polza-путь не затрагивается.
class AdaptiveChatInputBar extends StatefulWidget {
  /// L7-composer-chips-icons: капы высоты панели ввода с чипсами.
  ///
  /// - [kChipsMaxHeight] — максимальная высота ОБЛАСТИ ЧИПСОВ в
  ///   спокойном состоянии (панель открыта, поле без фокуса). Лишние
  ///   чипсы уходят за край области и листаются пальцем (свайп
  ///   вверх/вниз) внутри самой панели.
  /// - [kChipsCollapsedHeight] — кап области чипсов при наборе текста
  ///   (поле в фокусе, клавиатура открыта): панель сворачивается
  ///   сильнее, чат остаётся виден, чипсы продолжают листаться БЕЗ
  ///   выхода из набора текста (прокрутка не снимает фокус).
  ///   A2-12-chips-typing-rows: 76 — это 2 полных ряда чипсов
  ///   (чип ≈ 29px + runSpacing 6) + край третьего ряда — подсказка,
  ///   что чипсы листаются свайпом; при этом панель остаётся
  ///   в пределах [kPanelMaxHeight] (при полосе референсов кап чипсов
  ///   уменьшается).
  /// - [kPanelMaxHeight] — суммарный кап панели (поле + чипсы + кнопки):
  ///   держится по построению, в том числе с полосой референсов
  ///   (кап чипсов в этом случае уменьшается).
  static const double kChipsMaxHeight = 132;

  /// A2-12-chips-typing-rows: 44 было ≈ 1,5 ряда — «узкая полоска»
  /// при наборе; 76 = 2 полных ряда + край третьего (подсказка скролла).
  static const double kChipsCollapsedHeight = 76;
  static const double kPanelMaxHeight = 340;

  final ModelConfig config;
  final ActiveModelCapabilities capabilities;
  final TextEditingController? controller;

  /// Эффективный тип модели ('text', 'image', 'video', 'tts', 'stt').
  final String modelType;
  final bool streaming;
  final bool attachmentsBusy;

  /// L10-voice-deadend: возможности озвучки активной модели из каталога
  /// (голоса, контракт voice, клонирование, форматы, документация).
  /// null — ChatScreen ещё не доставил снимок; панель не выдумывает
  /// голоса и предлагает ручной ввод ID.
  final AudioVoiceCapabilities? audioCapabilities;

  /// Устаревшее поле (H3-reasoning-catalog): бинарный/интовый уровень
  /// больше НЕ используется — капсула «Мышление» в [TextChatInput] берёт
  /// уровни напрямую из [ActiveModelCapabilities.reasoningLevels] (список
  /// строк каталога в исходном порядке). Поле оставлено для совместимости
  /// вызова из chat_screen.
  final int reasoningLevel;

  final ValueChanged<String>? onAspectRatioChanged;

  /// V7-3 (Б3): длительность видео; null — у модели нет длительностей
  /// (панель сообщает null, чтобы ChatScreen не держал старое значение
  /// от предыдущей модели) либо значение не выбрано.
  final ValueChanged<int?>? onDurationChanged;

  final ValueChanged<String>? onResolutionChanged;
  final ValueChanged<String>? onQualityChanged;

  /// M1-manual-params-seed: seed из листа «Свои параметры модели»;
  /// null — seed не задан (в запрос ключ 'seed' не идёт).
  final ValueChanged<int?>? onSeedChanged;

  /// V7-3: панель сохранила (или очистила) override параметров модели.
  /// ChatScreen вызывает _syncActiveModel, чтобы
  /// [ActiveModelController.mergedParamsFor] и caps.params обновились
  /// немедленно, без ожидания следующего события каталога/пресета.
  final VoidCallback? onParamsOverrideSaved;

  final VoidCallback? onCycleReasoning;
  final VoidCallback? onToggleSearch;
  final VoidCallback? onToggleMic;
  final VoidCallback? onAttach;
  final VoidCallback? onSend;
  final VoidCallback? onStop;
  final VoidCallback? onStartLive;

  /// G2-media-references: референсные изображения медиа-модели
  /// (image/video) — черновики вложений для полосы миниатюр в
  /// медиа-композере. Пустой список — полоса скрыта.
  /// R-AUDIO-1: в TTS-композере это образец голоса для клонирования,
  /// в STT-композере — аудио для распознавания.
  final List<AttachmentDraft> mediaAttachments;

  /// Удаление референса по индексу; null — удаление недоступно.
  final ValueChanged<int>? onRemoveMediaAttachment;

  const AdaptiveChatInputBar({
    super.key,
    required this.config,
    this.capabilities = ActiveModelCapabilities.empty,
    this.controller,
    this.modelType = '',
    this.streaming = false,
    this.attachmentsBusy = false,
    this.audioCapabilities,
    this.reasoningLevel = 0,
    this.onAspectRatioChanged,
    this.onDurationChanged,
    this.onResolutionChanged,
    this.onQualityChanged,
    this.onSeedChanged,
    this.onParamsOverrideSaved,
    this.onCycleReasoning,
    this.onToggleSearch,
    this.onToggleMic,
    this.onAttach,
    this.onSend,
    this.onStop,
    this.onStartLive,
    this.mediaAttachments = const <AttachmentDraft>[],
    this.onRemoveMediaAttachment,
  });

  @override
  State<AdaptiveChatInputBar> createState() => _AdaptiveChatInputBarState();
}

class _AdaptiveChatInputBarState extends State<AdaptiveChatInputBar> {
  TextEditingController? _internalController;
  final FocusNode _focus = FocusNode();

  /// L10-voice-deadend: ручной ввод ID голоса, когда каталог/документация
  /// не дали перечня голосов для обязательного voice.
  final TextEditingController _voiceIdController = TextEditingController();
  final FocusNode _voiceIdFocus = FocusNode();

  /// L11-voices-from-page: голоса, загруженные со страницы модели RouterAI
  /// (только когда каталог их не дал). Кэш — в
  /// [RouterAiVoicePageService], здесь лишь снимок для UI.
  List<String> _pageVoices = const <String>[];
  bool _pageVoicesLoading = false;
  String? _pageVoicesModelId;
  String? _pageVoicesAttemptedModelId;
  int _pageVoicesToken = 0;

  String _selectedRatio = '1:1';
  int? _selectedDuration;
  String? _selectedResolution;
  String? _selectedQuality;

  /// L15: какой параметр медиа открыт (ratio/duration/resolution/
  /// quality); null — все свёрнуты в компактный ряд чипсов с текущими
  /// значениями. Тап по чипсу открывает варианты только этого
  /// параметра, выбор сворачивает обратно.
  String? _openParam;

  /// L15: какой параметр озвучки открыт (voice/format/language);
  /// null — компактная строка «Озвучка · голос · формат · язык».
  String? _openTtsParam;

  /// Локальная копия сохранённого override параметров: чипсы обновляются
  /// сразу после сохранения, не дожидаясь пересборки контроллера модели.
  ModelParameters? _override;

  /// M3: флаг «override прямо сейчас удаляется» — caps ещё не
  /// пере-резолвлены и несут устаревший merged-params.seed из удалённого
  /// override; в этом окне seed из caps не берётся (иначе только что
  /// сброшенный seed вернулся бы из стэйл-снимка).
  bool _clearingOverride = false;

  TextEditingController get _effectiveController =>
      widget.controller ?? (_internalController ??= TextEditingController());

  /// M3-pure-catalog-reset-and-seed: чистые параметры каталога активной
  /// модели (без слитого пользовательского override). Используются листом
  /// «Свои параметры модели» (чипсы и «Сбросить к значениям каталога») и
  /// панельными чипсами при одиночном override-значении. catalogParams
  /// нет (старые caps/тесты) — фоллбэк на merged params: поведение не
  /// отличается от прежнего.
  /// L49-B8: идентичность модели панели для override параметров.
  /// Снимок caps несёт подключение/провайдер резолва; старые caps
  /// без них (тесты) дополняются активной идентичностью.
  ModelIdentity get _identity {
    final capsIdentity = widget.capabilities.identity;
    if (capsIdentity.isComplete) return capsIdentity;
    return activeModelIdentity()
        .withModel(widget.capabilities.modelId);
  }

  ModelParameters? get _pureCatalogParams =>
      widget.capabilities.catalogParams ?? widget.capabilities.params;

  /// L10-voice-deadend: возможности озвучки, переданные ChatScreen из
  /// каталога. Без снимка — честный unknown-контракт и ручной ввод ID.
  AudioVoiceCapabilities get _audioCaps {
    final provided = widget.audioCapabilities;
    if (provided != null) return provided;
    return AudioVoiceCapabilities.resolve(
      connectionId: '',
      modelId: widget.capabilities.modelId,
    );
  }

  /// L11-voices-from-page: активная модель относится к RouterAI?
  /// Определяем по провайдеру из снимка возможностей (не хардкодим выбор
  /// провайдера в приложении — он приходит из настроек/каталога).
  bool get _isRouterAiVoiceProvider {
    final caps = _audioCaps;
    return caps.providerId == 'routerai' ||
        caps.docsUrl.contains('routerai.ru');
  }

  /// L11-voices-from-page: modelId, для которого грузим страницу модели.
  String get _voicePageModelId {
    final fromCaps = _audioCaps.modelId.trim();
    if (fromCaps.isNotEmpty) return fromCaps;
    return widget.capabilities.modelId.trim();
  }

  bool get _shouldLoadPageVoices =>
      _isTtsMode && _isRouterAiVoiceProvider && _audioCaps.voices.isEmpty;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
    final initialVoice = AudioSelectionStore.voice?.trim() ?? '';
    if (initialVoice.isNotEmpty) {
      _voiceIdController.text = initialVoice;
    }
    // `key` содержит normalizedId + тип, поэтому initState срабатывает
    // при смене модели/типа — форсируем сброс на дефолты новой модели.
    _syncDefaultParams(forceReset: true);
    // V7-3 (Б2/Б5): подгружаем сохранённый override параметров — панель
    // пересоздаётся по key при смене модели, и без этой загрузки
    // [_override] оставался null, а [_syncDefaultParams] стирал
    // выбранную длительность на дефолт каталога.
    _loadOverrideForCurrentModel();
    // L11-voices-from-page: для TTS RouterAI с пустым списком каталога
    // пробуем страницу модели (кэш/сеть). Первый кадр не блокируется.
    _ensureRouterAiVoicesLoaded();
  }

  @override
  void didUpdateWidget(covariant AdaptiveChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // L49-B8: та же строка модели у другого провайдера — смена
    // модели для панели (override, голос, выборы не перетекают).
    final modelChanged = oldWidget.capabilities.normalizedId !=
            widget.capabilities.normalizedId ||
        oldWidget.capabilities.connectionId !=
            widget.capabilities.connectionId ||
        oldWidget.capabilities.providerId !=
            widget.capabilities.providerId;
    final audioCapsChanged = oldWidget.audioCapabilities?.modelId !=
            widget.audioCapabilities?.modelId ||
        oldWidget.audioCapabilities?.providerId !=
            widget.audioCapabilities?.providerId;
    final typeChanged = oldWidget.modelType != widget.modelType;

    if (modelChanged || audioCapsChanged || typeChanged) {
      // L11-voices-from-page: смена модели/провайдера/типа — сбрасываем
      // снимок голосов страницы и инвалидируем текущую загрузку.
      _pageVoices = const <String>[];
      _pageVoicesModelId = null;
      _pageVoicesAttemptedModelId = null;
      _pageVoicesLoading = false;
      _pageVoicesToken++;
    }

    if (modelChanged) {
      _override = null;
      // R-AUDIO-1: выбор голоса/формата не перетекает на другую модель.
      AudioSelectionStore.reset();
      _voiceIdController.clear();
      _loadOverrideForCurrentModel();
    }
    if (modelChanged ||
        oldWidget.capabilities.params != widget.capabilities.params ||
        oldWidget.modelType != widget.modelType ||
        oldWidget.config != widget.config) {
      _syncDefaultParams(forceReset: modelChanged);
    }
    _ensureRouterAiVoicesLoaded();
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  /// L11-voices-from-page: однократная загрузка голосов со страницы
  /// модели RouterAI (кэш памяти/SharedPreferences → сеть). Повторные
  /// пересборки того же экрана не запускают сеть заново; при смене
  /// модели попытка сбрасывается (см. didUpdateWidget).
  void _ensureRouterAiVoicesLoaded() {
    if (!_shouldLoadPageVoices) return;
    final modelId = _voicePageModelId;
    if (modelId.isEmpty) return;
    if (_pageVoicesLoading ||
        (_pageVoicesAttemptedModelId == modelId &&
            _pageVoicesModelId == modelId)) {
      return;
    }
    _pageVoicesModelId = modelId;
    _pageVoicesAttemptedModelId = modelId;
    _pageVoicesLoading = true;
    final token = ++_pageVoicesToken;
    RouterAiVoicePageService.voicesForModel(modelId).then<void>((voices) {
      if (!mounted) return;
      if (token != _pageVoicesToken) return;
      if (_pageVoicesModelId != modelId) return;
      setState(() {
        _pageVoices = voices;
        _pageVoicesLoading = false;
      });
    }).catchError((Object _) {
      if (!mounted) return;
      if (token != _pageVoicesToken) return;
      if (_pageVoicesModelId != modelId) return;
      setState(() {
        _pageVoices = const <String>[];
        _pageVoicesLoading = false;
      });
    });
  }

  /// V7-3: асинхронная загрузка сохранённого override параметров для
  /// текущей модели ([UserParamOverrideStore.loadForModel] — чтение по
  /// кандидатам идентификатора). После загрузки панель перестраивается
  /// и выбранные значения синхронизируются с сохранённым набором
  /// (сохранённая длительность переживает пересоздание панели).
  Future<void> _loadOverrideForCurrentModel() async {
    final normId = widget.capabilities.normalizedId;
    if (normId.isEmpty) return;
    final identityKey = _identity.key;
    ModelParameters? loaded;
    try {
      loaded = await userParamOverrideStore.loadForModel(normId,
          identity: _identity);
    } catch (_) {
      loaded = null;
    }
    if (!mounted) return;
    // Модель/провайдер сменились, пока шла загрузка — устарело.
    if (widget.capabilities.normalizedId != normId ||
        _identity.key != identityKey) {
      return;
    }
    if (loaded == null || !loaded.hasAny) return;
    setState(() {
      _override = loaded;
      // Восстанавливаем сохранённый выбор поверх дефолтов каталога
      // (не forceReset: часть значений уже валидна).
      _syncDefaultParams();
    });
  }

  List<String> _availableAspectRatios() {
    final pure = _pureCatalogParams;
    final ov = _override?.aspectRatios;
    if (ov != null && ov.isNotEmpty) {
      // M3: одиночное значение override, входящее в чистый каталог, не
      // съедает остальные чипсы каталога — показывается полный ряд.
      if (ov.length == 1 &&
          pure != null &&
          pure.aspectRatios.contains(ov.first)) {
        return List<String>.of(pure.aspectRatios);
      }
      return ov;
    }
    final fromCaps =
        widget.capabilities.params?.aspectRatios ?? const <String>[];
    if (fromCaps.isNotEmpty) return fromCaps;
    final cfg = widget.config;
    // Каталог-производные конфиги (ChatScreen кладёт сюда только
    // каталожные списки).
    if (cfg is ImageGenModelConfig && cfg.availableAspectRatios.isNotEmpty) {
      return cfg.availableAspectRatios;
    }
    // L10-chip-summary: захардкоженные запасные наборы пропорций
    // (видео '16:9/9:16/1:1' и ImageGenMode.aspectRatios) удалены —
    // каталог источник правды; пустой список = честное отсутствие
    // данных каталога (сводка без выдуманных пресетов + ручная
    // настройка).
    return const <String>[];
  }

  /// Длительности для чипсов панели (M2-flow; M3): дискретный список
  /// каталога/override как есть; диапазон min..max БЕЗ discrete —
  /// только ЯРЛЫКИ {min, defaultValue, max} по возрастанию без дублей
  /// (значения внутри диапазона не выдумываются — каталог источник
  /// правды). Примеры: Omni 3..15 default 5 -> [3, 5, 15];
  /// Seedance 4..15 default 15 -> [4, 15]. Дискретный override
  /// пользователя (например [8]) даёт ровно чипс 8с.
  ///
  /// M3: одиночное значение override, входящее в чистый каталог
  /// (дискретный список либо диапазон min..max), НЕ съедает остальные
  /// чипсы каталога — показывается полный ряд каталога (для диапазона —
  /// ярлыки каталога + само значение, по возрастанию без дублей).
  List<int> _availableDurations() {
    final pure = _pureCatalogParams;
    final ov = _override?.durations;
    if (ov != null && !ov.isEmpty) {
      final ovList = _durationShortcutList(ov);
      if (ovList.length == 1 && pure != null) {
        final v = ovList.first;
        final cd = pure.durations;
        final inCatalog = cd != null &&
            !cd.isEmpty &&
            ((cd.discrete != null && cd.discrete!.isNotEmpty)
                ? cd.discrete!.contains(v)
                : _withinRange(v, cd.min, cd.max));
        if (inCatalog) {
          final merged = <int>{..._durationShortcutList(cd), v}.toList()
            ..sort();
          return merged;
        }
      }
      return ovList;
    }
    final d = widget.capabilities.params?.durations;
    if (d == null || d.isEmpty) return const <int>[];
    return _durationShortcutList(d);
  }

  /// Чипсы длительности из диапазона/списка: дискретный список как есть,
  /// диапазон без discrete — множество {min, defaultValue, max}
  /// (defaultValue может отсутствовать — не попадает в список),
  /// по возрастанию, без дублей. Разворачивание диапазона с шагом
  /// удалено (M2-flow) — выдуманных значений быть не должно.
  static List<int> _durationShortcutList(DurationRange d) {
    final disc = d.discrete;
    if (disc != null && disc.isNotEmpty) return List<int>.of(disc);
    final seen = <int>{};
    final out = <int>[];
    void add(int? v) {
      if (v != null && v > 0 && seen.add(v)) out.add(v);
    }

    add(d.min);
    add(d.defaultValue);
    add(d.max);
    out.sort();
    return out;
  }

  /// Дефолт длительности из каталога: defaultValue, затем первый
  /// дискретный элемент, затем min/max — как в
  /// [ActiveModelController] (duration_default важнее первого чипса).
  int? _catalogDefaultDuration() {
    final d = _override?.durations ?? widget.capabilities.params?.durations;
    if (d == null || d.isEmpty) return null;
    final dv = d.defaultValue;
    if (dv != null) return dv;
    final disc = d.discrete;
    if (disc != null && disc.isNotEmpty) return disc.first;
    return d.min ?? d.max;
  }

  /// Попадает ли значение в границы min..max (границы необязательны).
  static bool _withinRange(int? value, int? min, int? max) {
    if (value == null) return false;
    if (min != null && value < min) return false;
    if (max != null && value > max) return false;
    return true;
  }

  /// Валидно ли значение для диапазона/списка длительностей.
  static bool _durationValid(int? value, DurationRange? range) {
    if (value == null || range == null || range.isEmpty) return false;
    final disc = range.discrete;
    if (disc != null && disc.isNotEmpty) return disc.contains(value);
    return _withinRange(value, range.min, range.max);
  }

  /// Длительности ДЛЯ ЛИСТА параметров (M2-flow; M3): тот же список
  /// ярлыков, что и на панели, — дискретный список каталога как есть,
  /// для диапазона — ярлыки {min, defaultValue, max}, объединённые с
  /// пользовательскими значениями без дублей. Подсказка «от min до
  /// max с» сохраняется ([_durationRangeForSheet]).
  List<int> _discreteDurationsForSheet() {
    // M3: чипсы листа — ЧИСТЫЙ каталог (не merged, урезанный override).
    final catalogD = _pureCatalogParams?.durations;
    final user = _override?.durations;
    final seen = <int>{};
    final out = <int>[];
    void add(DurationRange? d) {
      if (d == null || d.isEmpty) return;
      for (final v in _durationShortcutList(d)) {
        if (v > 0 && seen.add(v)) out.add(v);
      }
    }

    add(catalogD);
    add(user);
    return out;
  }

  /// Диапазон длительностей для подсказки листа «от min до max с»
  /// (M2-flow; M3: каталог приоритетен — helper всегда описывает каталог,
  /// а не override).
  DurationRange? _durationRangeForSheet() {
    final d = _pureCatalogParams?.durations;
    if (d != null && !d.isEmpty) return d;
    final ov = _override?.durations;
    return (ov != null && !ov.isEmpty) ? ov : null;
  }

  List<String> _availableResolutions() {
    final pure = _pureCatalogParams;
    final ov = _override?.resolutions;
    if (ov != null && ov.isNotEmpty) {
      // M3: одиночное значение override, входящее в чистый каталог, не
      // съедает остальные чипсы каталога — показывается полный ряд.
      if (ov.length == 1 &&
          pure != null &&
          pure.resolutions.contains(ov.first)) {
        return List<String>.of(pure.resolutions);
      }
      return ov;
    }
    return widget.capabilities.params?.resolutions ?? const <String>[];
  }

  /// Качества генерации модели ('standard', 'hd' ...); пустой список —
  /// чипсы качества не показываются. Override пользователя приоритетен.
  /// (M2-heal1: метод восстановлен — он используется чипсами панели в
  /// [_syncDefaultParams] и [_buildMediaComposer]; `_sheetQualities`
  /// отвечает только за списки листа параметров.)
  List<String> _availableQualities() {
    final pure = _pureCatalogParams;
    final ov = _override?.qualities;
    if (ov != null && ov.isNotEmpty) {
      // M3: одиночное значение override, входящее в чистый каталог, не
      // съедает остальные чипсы каталога — показывается полный ряд.
      if (ov.length == 1 &&
          pure != null &&
          pure.qualities.contains(ov.first)) {
        return List<String>.of(pure.qualities);
      }
      return ov;
    }
    return widget.capabilities.params?.qualities ?? const <String>[];
  }

  /// КАТАЛОГОВЫЕ списки для листа «Свои параметры модели» (M2-flow; M3):
  /// не урезаются до сохранённого override — в листе всегда видны все
  /// чипсы каталога; пользовательские значения добавляются в конец
  /// (без дублей), чтобы их можно было выбрать повторно.

  /// Каталог + фоллбэки панели (без override) — база списков листа.
  ///
  /// M2-flow-heal2: когда каталог ДАЛ спецификацию модели
  /// (capabilities.params != null), чипсы листа строятся СТРОГО из
  /// каталога: если пропорций в спецификации нет — чипсов пропорций
  /// нет. Фоллбэки ImageGenMode и видео-набора (видимые на ПАНЕЛИ,
  /// когда каталога нет вовсе) в лист не подмешиваются: иначе
  /// «Сбросить к значениям каталога» + «Сохранить» давали результат
  /// с выдуманными пропорциями ('1:1, 16:9, 9:16'), не совпадающий
  /// с каталогом (у которого список пропорций пуст), — override не
  /// распознавался как «равный каталогу» и НЕ удалялся из хранилища
  /// (M2-T-RESET-CLEARS-STORE).
  ///
  /// M3: база — ЧИСТЫЙ каталог ([_pureCatalogParams]), а не merged,
  /// урезанный/обогащенный сохранённым override.
  ///
  /// L10-chip-summary: захардкоженные фоллбэки (видео '16:9/9:16/1:1',
  /// ImageGenMode.aspectRatios) удалены и из листа: пустой каталог —
  /// честное отсутствие данных («Нет в каталоге модели — свободный
  /// ввод»), а не выдуманный пресет. Каталог-производный конфиг
  /// (ChatScreen кладёт сюда только каталожные списки) сохранён.
  List<String> _catalogAspectRatios() {
    final params = _pureCatalogParams;
    final fromCaps = params?.aspectRatios ?? const <String>[];
    if (fromCaps.isNotEmpty) return fromCaps;
    // Спецификация каталога есть, но пропорций она не сообщает:
    // каталог — источник правды, выдуманные чипсы не подставляются.
    if (params != null) return const <String>[];
    final cfg = widget.config;
    if (cfg is ImageGenModelConfig && cfg.availableAspectRatios.isNotEmpty) {
      return cfg.availableAspectRatios;
    }
    return const <String>[];
  }

  static List<String> _mergeUniqueStr(
    List<String> catalog,
    List<String> user,
  ) {
    final out = <String>[
      for (final v in catalog)
        if (v.trim().isNotEmpty) v.trim(),
    ];
    for (final v in user) {
      final t = v.trim();
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }
    return out;
  }

  List<String> _sheetAspectRatios() => _mergeUniqueStr(
        _catalogAspectRatios(),
        _override?.aspectRatios ?? const <String>[],
      );

  List<String> _sheetResolutions() => _mergeUniqueStr(
        _pureCatalogParams?.resolutions ?? const <String>[],
        _override?.resolutions ?? const <String>[],
      );

  List<String> _sheetSizes() => _mergeUniqueStr(
        _pureCatalogParams?.sizes ?? const <String>[],
        _override?.sizes ?? const <String>[],
      );

  List<String> _sheetQualities() => _mergeUniqueStr(
        _pureCatalogParams?.qualities ?? const <String>[],
        _override?.qualities ?? const <String>[],
      );

  /// [forceReset] — жёсткий сброс на дефолты новой модели (при смене
  /// модели): все выбранные значения (ratio, duration, resolution,
  /// quality) заменяются на первый элемент каталога/дефолт контроллера.
  /// Без флага — только «подтягиваем» невалидные значения.
  ///
  /// M3-pure-catalog-reset-and-seed: seed панели —
  /// [_override?.seed ?? widget.capabilities.params?.seed]; он же
  /// сообщается в ChatScreen через [onSeedChanged] в postFrame-колбэке
  /// (null тоже — при смене модели и при сбросе). Пока [_override] не
  /// загружен (initState) либо caps ещё не пере-резолвлены, seed берётся
  /// из caps.params — merged уже слил туда override-seed контроллера.
  /// Во время удаления override ([_clearingOverride]) caps стэйл — seed
  /// из них не берётся, иначе сброшенный seed вернулся бы из снимка.
  void _syncDefaultParams({bool forceReset = false}) {
    final int? effectiveSeed = _clearingOverride
        ? null
        : (_override?.seed ?? widget.capabilities.params?.seed);

    final ratios = _availableAspectRatios();
    if (forceReset) {
      _selectedRatio = '';
    }
    // M3: одиночное значение override — оно и есть выбранный чипс
    // (значение гарантированно входит в отображаемый список).
    final ovRatios = _override?.aspectRatios ?? const <String>[];
    if (ovRatios.length == 1 && ratios.contains(ovRatios.first)) {
      _selectedRatio = ovRatios.first;
    } else if (ratios.isNotEmpty && !ratios.contains(_selectedRatio)) {
      _selectedRatio = ratios.first;
    }

    final durations = _availableDurations();
    if (forceReset) {
      _selectedDuration = null;
    }
    if (durations.isNotEmpty) {
      final ovD = _override?.durations;
      final ovSingle = (ovD != null && !ovD.isEmpty)
          ? _durationShortcutList(ovD)
          : const <int>[];
      if (ovSingle.length == 1 && durations.contains(ovSingle.first)) {
        // M3: одиночное override-значение — выбранное.
        _selectedDuration = ovSingle.first;
      } else {
        // V7-3: валидность — не только «значение в списке чипсов», но и
        // «значение внутри диапазона min..max каталога/override»: после
        // сохранения override-диапазона выбранная длительность (например
        // 12 внутри 3..15) не должна молча сбрасываться на дефолт.
        final range =
            _override?.durations ?? widget.capabilities.params?.durations;
        final valid = durations.contains(_selectedDuration) ||
            _durationValid(_selectedDuration, range);
        if (!valid) {
          // M2-flow: дефолт — defaultValue каталога (duration_default),
          // а не первый чипс списка (у Omni это 5 при ярлыках 3/5/15).
          _selectedDuration = _catalogDefaultDuration() ?? durations.first;
        }
      }
    } else {
      // Каталог не сообщил длительности вовсе: сохраняем дефолт,
      // разрешённый контроллером активной модели.
      _selectedDuration = ActiveModelController.selectedDuration;
    }

    if (forceReset) {
      _selectedResolution = null;
      _selectedQuality = null;
    }
    final resolutions = _availableResolutions();
    final ovRes = _override?.resolutions ?? const <String>[];
    if (ovRes.length == 1 && resolutions.contains(ovRes.first)) {
      _selectedResolution = ovRes.first;
    } else if (resolutions.isNotEmpty) {
      if (_selectedResolution == null ||
          !resolutions.contains(_selectedResolution)) {
        _selectedResolution = resolutions.first;
      }
    } else {
      _selectedResolution = null;
    }
    final qualities = _availableQualities();
    final ovQ = _override?.qualities ?? const <String>[];
    if (ovQ.length == 1 && qualities.contains(ovQ.first)) {
      _selectedQuality = ovQ.first;
    } else if (qualities.isNotEmpty) {
      if (_selectedQuality == null || !qualities.contains(_selectedQuality)) {
        _selectedQuality = qualities.first;
      }
    } else {
      _selectedQuality = null;
    }

    ActiveModelController.updateSelectedMediaParams(
      aspectRatio: _selectedRatio,
      duration: _selectedDuration,
      resolution: _selectedResolution,
      quality: _selectedQuality,
      // M3: seed — эффективный (override либо merged caps), null тоже
      // легален: clearNulls затирает устаревший seed чужой модели.
      seed: effectiveSeed,
      clearNulls: true,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_selectedRatio.isNotEmpty) {
        widget.onAspectRatioChanged?.call(_selectedRatio);
      }
      // V7-3 (Б3/п.8): null тоже сообщается — у модели нет
      // длительностей, ChatScreen не должен держать старое значение.
      widget.onDurationChanged?.call(_selectedDuration);
      if (_selectedResolution != null) {
        widget.onResolutionChanged?.call(_selectedResolution!);
      }
      if (_selectedQuality != null) {
        widget.onQualityChanged?.call(_selectedQuality!);
      }
      // M3-pure-catalog-reset-and-seed: seed сообщается при каждой
      // синхронизации, null тоже — сохранённый override с seed
      // переживает смену модели (A → B → A) без повторного открытия
      // листа, а сброс/смена модели честно очищает seed в ChatScreen.
      widget.onSeedChanged?.call(effectiveSeed);
    });
  }

  bool get _isLiveMode =>
      widget.config is LiveVoiceModelConfig ||
      widget.capabilities.kind == ActiveModelKind.live;

  bool get _isVideoMode =>
      widget.modelType == ModelTypes.video ||
      widget.capabilities.kind == ActiveModelKind.video;

  bool get _isImageMode =>
      !_isVideoMode &&
      (widget.modelType == ModelTypes.image ||
          widget.capabilities.kind == ActiveModelKind.image ||
          widget.config is ImageGenModelConfig);

  /// R-AUDIO-1: модель озвучки (TTS) — синтез речи по тексту
  /// (POST /audio/speech RouterAI). Отдельный маршрут от локальной
  /// озвучки ответов чата (TtsService).
  bool get _isTtsMode =>
      widget.modelType == ModelTypes.tts ||
      widget.capabilities.kind == ActiveModelKind.tts;

  /// R-AUDIO-1: модель распознавания речи (STT)
  /// (POST /audio/transcriptions RouterAI).
  bool get _isSttMode =>
      widget.modelType == ModelTypes.stt ||
      widget.capabilities.kind == ActiveModelKind.stt;

  /// G2-media-references: поддержка референсов — ТОЛЬКО по каталогу
  /// (maxReferenceImages > 0). Никаких захардкоженных списков моделей:
  /// что дал каталог — то и показываем.
  bool get _supportsReferences =>
      widget.capabilities.supportsReferenceImages;

  /// L10-voice-deadend + L11-voices-from-page: голоса TTS — из
  /// [AudioVoiceCapabilities] (каталог/документация выбранного
  /// провайдера), а для RouterAI с пустым каталогом — со страницы модели.
  /// Захардкоженных наборов нет.
  List<String> _ttsVoices() {
    final catalog = _audioCaps.voices;
    if (catalog.isNotEmpty) return catalog;
    if (!_isTtsMode || !_isRouterAiVoiceProvider) {
      return const <String>[];
    }
    final modelId = _voicePageModelId;
    if (modelId.isEmpty || _pageVoicesModelId != modelId) {
      return const <String>[];
    }
    return _pageVoices;
  }

  /// L10-voice-deadend: форматы выходного аудио — из каталога/
  /// документации модели (Gemini TTS и heygen — только pcm).
  List<String> _ttsFormats() => _audioCaps.formats;

  /// Языки для чипсов: короткий каталожный список — целиком; длинный —
  /// только ru/auto/дефолт каталога (значения всё равно только из
  /// каталога, ничего не добавляем).
  List<String> _ttsLanguages(AudioVoiceCapabilities caps) {
    final all = caps.languages;
    if (all.length <= 8) return all;
    final shown = <String>[];
    for (final lang in <String>['ru', 'auto', caps.languageDefault]) {
      if (lang.isNotEmpty && all.contains(lang) && !shown.contains(lang)) {
        shown.add(lang);
      }
    }
    return shown;
  }

  /// L10-voice-deadend: клонирование по образцу — только по каталогу
  /// или документированной таблице выбранного провайдера.
  bool get _supportsVoiceClone => _audioCaps.supportsVoiceClone;

  /// Приводит выбор голоса/формата к возможностям ТЕКУЩЕЙ модели:
  /// формат, которого у модели нет, сбрасывается на допустимый; голос
  /// вне КАТАЛОГОВОГО списка сбрасывается (чужой голос не отправляется).
  /// Если список голосов пуст — ручной ID голоса СОХРАНЯЕТСЯ (раньше
  /// он здесь сбрасывался в null и получался тупик «выберите голос,
  /// но выбрать негде»).
  void _normalizeAudioSelection() {
    final caps = _audioCaps;
    final formats = caps.formats;
    if (formats.isEmpty) {
      // L12-polza-tts-catalog: каталог формат не дал — выбора формата
      // нет, поле в запрос не уйдёт (формат не изобретаем).
      AudioSelectionStore.responseFormat = null;
    } else if (AudioSelectionStore.responseFormat == null ||
        !formats.contains(AudioSelectionStore.responseFormat)) {
      AudioSelectionStore.responseFormat =
          caps.formatDefault.isNotEmpty ? caps.formatDefault : formats.first;
    }
    // Язык — только из каталога: русский, если каталог его перечислил,
    // иначе дефолт каталога; языков в каталоге нет — выбора нет.
    if (caps.languages.isEmpty) {
      AudioSelectionStore.languageCode = null;
    } else if (AudioSelectionStore.languageCode == null ||
        !caps.languages.contains(AudioSelectionStore.languageCode)) {
      AudioSelectionStore.languageCode = caps.languages.contains('ru')
          ? 'ru'
          : (caps.languageDefault.isNotEmpty
              ? caps.languageDefault
              : caps.languages.first);
    }
    final voices = _ttsVoices();
    final current = AudioSelectionStore.voice?.trim();
    if (voices.isNotEmpty) {
      if (current == null || current.isEmpty || !voices.contains(current)) {
        // L13: каталог назвал дефолтный голос — подставляем его, а не
        // пустой «Выбрать голос» (MiniMax Wise_Woman, Gemini Zephyr).
        AudioSelectionStore.voice =
            caps.voiceDefault.isNotEmpty ? caps.voiceDefault : null;
      }
    } else if (current != null && current.isEmpty) {
      AudioSelectionStore.voice = null;
    }
  }

  String _voiceHelpText(AudioVoiceCapabilities caps) {
    const otherModel =
        'Если у модели нет документированного голоса — выберите другую модель.';
    if (caps.requirement == AudioVoiceRequirement.required) {
      if (caps.supportsVoiceClone) {
        return 'Каталог/документация не перечислили голоса. Введите ID голоса '
            'из документации или прикрепите образец голоса (input_references '
            'вместо voice). $otherModel';
      }
      return 'Каталог/документация не перечислили голоса. Введите ID голоса '
          'из документации модели. $otherModel';
    }
    if (caps.requirement == AudioVoiceRequirement.optional) {
      return 'Голос необязателен: оставьте поле пустым — поле voice не '
          'отправляется, дефолт не выдумывается.';
    }
    return 'Контракт голоса не подтверждён каталогом/документацией выбранного '
        'провайдера. Введите ID голоса из документации или выберите модель '
        'с подтверждённым контрактом.';
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _voiceIdController.dispose();
    _voiceIdFocus.dispose();
    _internalController?.dispose();
    super.dispose();
  }

  /// Совпадают ли строковые списки по элементам.
  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Совпадают ли числовые списки по элементам.
  static bool _sameInts(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// M1: совпадает ли сохранённый пользователем результат с параметрами
  /// каталога (списки и диапазон длительностей; confidence/defaultValue
  /// и тип не сравниваются) — сохранять идентичный override незачем.
  static bool _sameMediaParams(ModelParameters a, ModelParameters b) {
    if (!_sameStrings(a.aspectRatios, b.aspectRatios)) return false;
    if (!_sameStrings(a.resolutions, b.resolutions)) return false;
    if (!_sameStrings(a.sizes, b.sizes)) return false;
    if (!_sameStrings(a.qualities, b.qualities)) return false;
    final ad = a.durations;
    final bd = b.durations;
    if ((ad == null) != (bd == null)) return false;
    if (ad != null && bd != null) {
      if (ad.min != bd.min || ad.max != bd.max) return false;
      if (!_sameInts(ad.discrete ?? const <int>[],
          bd.discrete ?? const <int>[])) {
        return false;
      }
    }
    return a.seed == b.seed;
  }

  /// Ручной ввод параметров: открывает шторку ManualParamsSheet с полями
  /// пропорций/длительностей/разрешений/размеров/качества, чипсами
  /// поддерживаемых значений у каждого поля, секцией «Параметры без
  /// чипсов» (Seed) и предзаполнением из каталога, когда сохранённого
  /// override нет (M1-prefill). Результат сохраняется как override
  /// пользователя (UserParamOverrideStore).
  ///
  /// M2-flow: чипсы листа — КАТАЛОГОВЫЕ списки (не урезанные до
  /// override); в шторку передаётся catalogDefaults (чистый каталог)
  /// для кнопки «Сбросить к значениям каталога». Если результат
  /// совпал с каталогом, а override был сохранён — override удаляется
  /// из хранилища и панель возвращается к каталогу. Выбранные чипсы
  /// панели не сбрасываются молча: значение меняется на .first только
  /// когда его нет в сохранённом списке.
  ///
  /// M3-pure-catalog-reset-and-seed: catalogDefaults — ЧИСТЫЙ каталог
  /// ([_pureCatalogParams]); пустой результат листа (полная очистка —
  /// в том числе у модели без параметров каталога либо с одним seed)
  /// и результат, совпавший с каталогом, УДАЛЯЮТ override из
  /// UserParamOverrideStore и возвращают панель к каталогу: seed
  /// сбрасывается, панель ресинкуются, ChatScreen уведомляется
  /// ([onSeedChanged] null, [onParamsOverrideSaved]).
  ///
  /// V7-3: после сохранения override вызывается
  /// [AdaptiveChatInputBar.onParamsOverrideSaved] — контроллер модели
  /// пере-резолвится и merged-параметры обновляются немедленно. Для
  /// диапазона min..max выбранная длительность не сбрасывается на
  /// min: она остаётся внутри границ, иначе — defaultValue.
  Future<void> _openManualParamsDialog() async {
    final normId = widget.capabilities.normalizedId;
    if (normId.isEmpty) return;
    // M3: чистые параметры каталога (без пользовательского override).
    final catalogParams = _pureCatalogParams;
    final res = await showManualParamsSheet(
      context,
      // M1-prefill: без сохранённого override поля предзаполняются
      // значениями каталога этой модели.
      initial: _override ?? catalogParams,
      // M2-flow/M3: чистые параметры каталога для сброса к каталогу.
      catalogDefaults: catalogParams,
      allowedAspectRatios: _sheetAspectRatios(),
      allowedDurations: _discreteDurationsForSheet(),
      durationRange: _durationRangeForSheet(),
      allowedResolutions: _sheetResolutions(),
      allowedSizes: _sheetSizes(),
      allowedQualities: _sheetQualities(),
    );
    if (res == null) return;
    // M3: пустой результат (hasAny == false — сигнал полной очистки
    // листа) либо результат, совпавший с чистым каталогом, — override
    // не нужен / удаляется из хранилища. Раньше пустой результат
    // блокировался снекбаром «Заполните хотя бы одно поле», и у модели
    // без параметров каталога (или с одним seed) сохранённый override
    // физически нельзя было удалить.
    final matchesCatalog =
        catalogParams != null && _sameMediaParams(res, catalogParams);
    if (!res.hasAny || matchesCatalog) {
      final hadOverride = _override != null;
      await userParamOverrideStore.clear(normId, identity: _identity);
      if (!mounted) return;
      setState(() {
        _override = null;
        // caps ещё не пере-резолвлены и несут устаревший seed
        // удалённого override — seed из них в этом окне не берётся.
        _clearingOverride = true;
        ActiveModelController.updateSelectedMediaParams(
          seed: null,
          clearNulls: true,
        );
        // hadOverride/полная очистка — жёсткий ресинк к каталогу;
        // совпадение с каталогом без сохранённого override — мягкий
        // (панельные выборы пользователя не сбрасываются молча).
        _syncDefaultParams(forceReset: hadOverride || !res.hasAny);
        _clearingOverride = false;
      });
      widget.onSeedChanged?.call(null);
      widget.onParamsOverrideSaved?.call();
      return;
    }
    if (_isVideoMode) {
      res.type = 'video';
    } else if (_isImageMode) {
      res.type = 'image';
    }
    await userParamOverrideStore.save(normId, res, identity: _identity);
    // V7-3: уведомляем контроллер модели — mergedParamsFor/caps.params
    // обновятся немедленно (ChatScreen вызывает _syncActiveModel).
    widget.onParamsOverrideSaved?.call();
    if (!mounted) return;
    setState(() {
      _override = res;
      // M2-flow: выбранное значение не сбрасывается молча — остаётся,
      // пока входит в сохранённый список; на .first (для длительностей —
      // на дефолт каталога) меняем только когда выбора нет либо он
      // исчез из нового списка.
      if (res.aspectRatios.isNotEmpty) {
        if (!res.aspectRatios.contains(_selectedRatio)) {
          _selectedRatio = res.aspectRatios.first;
        }
        widget.onAspectRatioChanged?.call(_selectedRatio);
      }
      // V7-3 (Б1/Б4): длительность после сохранения override не
      // сбрасывается молча на min/первый чипс.
      final rd = res.durations;
      if (rd != null && !rd.isEmpty && (rd.discrete == null ||
          rd.discrete!.isEmpty)) {
        // Диапазон min..max без discrete: сохраняем выбранное значение,
        // пока оно внутри границ; иначе — defaultValue каталога/override.
        final inRange = _withinRange(_selectedDuration, rd.min, rd.max);
        if (!inRange) {
          _selectedDuration = rd.defaultValue ?? rd.min ?? rd.max;
        }
        widget.onDurationChanged?.call(_selectedDuration);
      } else {
        final durs = _availableDurations();
        if (durs.isNotEmpty) {
          // M3-heal1: одиночное override-значение — оно и есть выбранный
          // чипс. После M3-расширения списка чипсов каталогом
          // ([_availableDurations]) прежняя проверка
          // `durs.contains(_selectedDuration)` оставляла дефолт каталога
          // (например 5) выбранным, хотя сохранён override 12 внутри
          // диапазона 3..15 — «выбранная длительность 12» терялась
          // (упавший V7-T-DUR-NORMID). Та же логика, что в
          // [_syncDefaultParams] для одиночного override.
          final ovD = _override?.durations;
          final ovSingle = (ovD != null && !ovD.isEmpty)
              ? _durationShortcutList(ovD)
              : const <int>[];
          if (ovSingle.length == 1 && durs.contains(ovSingle.first)) {
            _selectedDuration = ovSingle.first;
          } else if (_selectedDuration == null ||
              !durs.contains(_selectedDuration)) {
            _selectedDuration = _catalogDefaultDuration() ?? durs.first;
          }
          widget.onDurationChanged?.call(_selectedDuration);
        }
      }
      if (res.resolutions.isNotEmpty) {
        if (_selectedResolution == null ||
            !res.resolutions.contains(_selectedResolution)) {
          _selectedResolution = res.resolutions.first;
        }
        widget.onResolutionChanged?.call(_selectedResolution!);
      }
      if (res.qualities.isNotEmpty) {
        if (_selectedQuality == null ||
            !res.qualities.contains(_selectedQuality)) {
          _selectedQuality = res.qualities.first;
        }
        widget.onQualityChanged?.call(_selectedQuality!);
      }
      ActiveModelController.updateSelectedMediaParams(
        aspectRatio: _selectedRatio,
        duration: _selectedDuration,
        resolution: _selectedResolution,
        quality: _selectedQuality,
        seed: res.seed,
        clearNulls: true,
      );
      // M1: seed уходит в ChatScreen тем же механизмом, что и duration.
      widget.onSeedChanged?.call(res.seed);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLiveMode) {
      return LiveVoiceInput(onStartLive: widget.onStartLive);
    }
    if (_isTtsMode) {
      // R-AUDIO-1: композитор озвучки — модель-как-инструмент,
      // результат (аудиофайл) появляется в чате.
      return _buildTtsComposer(context);
    }
    if (_isSttMode) {
      return _buildSttComposer(context);
    }
    if (_isVideoMode || _isImageMode) {
      return _buildMediaComposer(context, isVideo: _isVideoMode);
    }
    final textConfig = widget.config is TextModelConfig
        ? widget.config as TextModelConfig
        : const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          );
    return TextChatInput(
      config: textConfig,
      capabilities: widget.capabilities,
      controller: _effectiveController,
      streaming: widget.streaming,
      // H3: reasoningLevel (int) — устаревший канал, уровни капсула
      // берет из capabilities.reasoningLevels.
      reasoningLevel: widget.reasoningLevel,
      attachmentsBusy: widget.attachmentsBusy,
      onCycleReasoning: widget.onCycleReasoning,
      onToggleSearch: widget.onToggleSearch,
      onToggleMic: widget.onToggleMic,
      onAttach: widget.onAttach,
      onSend: widget.onSend,
      onStop: widget.onStop,
    );
  }

  /// Общая декорация композитора (медиа/TTS/STT) — как у
  /// [_buildMediaComposer]: «плавающая» карточка с подсветкой фокуса.
  InputDecoration _composerFieldDecoration(String hint, Palette p) {
    return InputDecoration(
      isDense: true,
      filled: false,
      hintText: hint,
      hintStyle: TextStyle(color: p.muted),
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      contentPadding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
    );
  }

  BoxDecoration _composerDecoration(Palette p) {
    return BoxDecoration(
      color: p.surface,
      borderRadius: BorderRadius.circular(24),
      border: Border.all(
        color: _focus.hasFocus
            ? p.accent.withValues(alpha: 0.45)
            : p.border,
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.08),
          blurRadius: 15,
          spreadRadius: 1,
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.10),
          blurRadius: 14,
          offset: const Offset(0, 3),
        ),
      ],
    );
  }

  /// L7-composer-chips-icons: область чипсов, ограниченная капом высоты
  /// и прокручиваемая ВЕРТИКАЛЬНО внутри панели. Прокрутка не снимает
  /// фокус с поля (клавиатура остаётся открытой) — чипсы листаются
  /// свайпом вверх/вниз прямо во время набора текста.
  ///
  /// L7-fix-runtests: скролл построен на shrinkWrap [ListView], а НЕ на
  /// SingleChildScrollView — по инварианту тест-сьюта «модальная
  /// шторка параметров — единственный SingleChildScrollView в дереве»
  /// (test/m2_manual_params_flow_test.dart скоупит чипсы ЛИСТА именно
  /// глобальным byType(SingleChildScrollView)). shrinkWrap сохраняет
  /// прежнее поведение размеров: при нескольких чипсах область
  /// сжимается до контента (нет пустого зазора), при множестве —
  /// упирается в кап и листается. padding нулевой явно: дефолтный
  /// safe-area padding ScrollView внутри панели не нужен.
  Widget _cappedChips(
    Widget chips, {
    String? areaKey,
    String? scrollKey,
    required double cap,
  }) {
    return ConstrainedBox(
      key: areaKey == null ? null : ValueKey<String>(areaKey),
      constraints: BoxConstraints(maxHeight: cap),
      child: ListView(
        key: scrollKey == null ? null : ValueKey<String>(scrollKey),
        scrollDirection: Axis.vertical,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        children: <Widget>[chips],
      ),
    );
  }

  /// L10-voice-deadend + L11-voices-from-page: композитор озвучки (TTS).
  /// Голоса и форматы — из [AudioVoiceCapabilities] (каталог/документация
  /// выбранного провайдера); для RouterAI с пустым каталогом — со
  /// страницы модели (чипы). Список пуст при обязательном voice — ручной
  /// ввод ID голоса с пояснением и ссылкой, а при клонировании —
  /// прикреплённый образец (виден и удаляется). «Голос: авто» не
  /// показывается: необязательный voice можно просто не выбирать,
  /// обязательный — выбрать/ввести. При образце поле voice не
  /// отправляется.

  /// L12-voice-sheet: порог, выше которого голоса не рендерятся
  /// простынёй чипсов на весь экран (Gemini 30, MiniMax English_*,
  /// Deepgram 239), а выбираются из шторки с поиском. Малые списки
  /// остаются чипсами. Голоса — только из каталога, все доступны
  /// через шторку/поиск, ничего не прячется.
  static const int _voiceChipsLimit = 6;

  void _selectVoice(String? v) {
    HapticFeedback.selectionClick();
    _voiceIdController.text = v ?? '';
    setState(() => AudioSelectionStore.voice = v);
  }

  /// L12-voice-sheet: шторка всех голосов модели с поиском по имени.
  /// Выбор закрывает шторку и сохраняется тем же путём, что чипс
  /// (AudioSelectionStore — пер-модельная персистентность не меняется).
  Future<void> _openVoiceSheet(List<String> voices) async {
    final p = settings.palette;
    final selected = (AudioSelectionStore.voice ?? '').trim();
    var query = '';
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      // L13: заголовок шторки уезжал под статус-бар при длинном списке.
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      backgroundColor: p.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final q = query.trim().toLowerCase();
            final filtered = q.isEmpty
                ? voices
                : voices
                    .where((v) => v.toLowerCase().contains(q))
                    .toList();
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 14,
                  bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 14,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Голос озвучки (${voices.length})',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const ValueKey('l12_voice_search'),
                      autofocus: false,
                      style: TextStyle(fontSize: 14, color: p.text),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Поиск голоса…',
                        hintStyle: TextStyle(color: p.muted, fontSize: 13),
                        prefixIcon: Icon(Icons.search_rounded,
                            size: 20, color: p.muted),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.accent),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                      ),
                      onChanged: (value) =>
                          setSheetState(() => query = value),
                    ),
                    const SizedBox(height: 8),
                    Flexible(
                      child: filtered.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 18),
                              child: Text(
                                'Голоса по запросу не найдены.',
                                style: TextStyle(
                                    fontSize: 13, color: p.muted),
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: filtered.length,
                              itemBuilder: (context, i) {
                                final v = filtered[i];
                                final isSelected = v == selected;
                                return ListTile(
                                  key: ValueKey('l12_voice_option_$v'),
                                  dense: true,
                                  leading: Icon(
                                    Icons.record_voice_over_rounded,
                                    size: 20,
                                    color: isSelected ? p.accent : p.muted,
                                  ),
                                  title: Text(
                                    v,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: isSelected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: isSelected ? p.accent : p.text,
                                    ),
                                  ),
                                  trailing: isSelected
                                      ? Icon(Icons.check_rounded,
                                          size: 20, color: p.accent)
                                      : null,
                                  onTap: () =>
                                      Navigator.of(sheetContext).pop(v),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (chosen != null && mounted) _selectVoice(chosen);
  }

  Widget _buildTtsComposer(BuildContext context) {
    _normalizeAudioSelection();
    final caps = _audioCaps;
    final voices = _ttsVoices();
    final formats = _ttsFormats();
    final clone = _supportsVoiceClone;
    final sampleAttached = clone && widget.mediaAttachments.isNotEmpty;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        final selectedVoice = (AudioSelectionStore.voice ?? '').trim();
        // L53: голос обязателен (или контракт не подтверждён) и не
        // выбран — кнопка открывает существующий выбор голоса, а не
        // отправляет платный запрос и не показывает предупреждение.
        final voiceMissing = !sampleAttached &&
            selectedVoice.isEmpty &&
            caps.requirement != AudioVoiceRequirement.optional;
        void openVoiceSelection() {
          if (voices.length > _voiceChipsLimit) {
            _openVoiceSheet(voices);
          } else if (voices.isNotEmpty) {
            setState(() => _openTtsParam = 'voice');
          } else {
            _voiceIdFocus.requestFocus();
          }
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.bottomCenter,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              decoration: _composerDecoration(p),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.graphic_eq_rounded,
                              size: 15,
                              color: p.accent,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Озвучка',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: p.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                      // L15: компактный ряд чипсов текущих значений;
                      // тап по чипсу открывает варианты только этого
                      // параметра (голос/формат/язык), выбор сворачивает.
                      if (!sampleAttached && voices.isNotEmpty)
                        _paramChip(
                          p: p,
                          icon: Icons.record_voice_over_rounded,
                          label: _openTtsParam == 'voice'
                              ? 'Голос'
                              : selectedVoice.isEmpty
                                  ? 'Выбрать голос'
                                  : selectedVoice,
                          selected: _openTtsParam == 'voice',
                          onTap: () => setState(() => _openTtsParam =
                              _openTtsParam == 'voice' ? null : 'voice'),
                        ),
                      if (formats.isNotEmpty)
                        _paramChip(
                          p: p,
                          icon: Icons.music_note_rounded,
                          label: _openTtsParam == 'format' ||
                                  (AudioSelectionStore.responseFormat ?? '')
                                      .isEmpty
                              ? 'Формат'
                              : AudioSelectionStore.responseFormat!
                                  .toUpperCase(),
                          selected: _openTtsParam == 'format',
                          onTap: () => setState(() => _openTtsParam =
                              _openTtsParam == 'format' ? null : 'format'),
                        ),
                      if (_ttsLanguages(caps).isNotEmpty)
                        _paramChip(
                          p: p,
                          icon: Icons.language_rounded,
                          label: _openTtsParam == 'language' ||
                                  (AudioSelectionStore.languageCode ?? '')
                                      .isEmpty
                              ? 'Язык'
                              : 'Язык: ${AudioSelectionStore.languageCode}',
                          selected: _openTtsParam == 'language',
                          onTap: () => setState(() => _openTtsParam =
                              _openTtsParam == 'language'
                                  ? null
                                  : 'language'),
                        ),
                      // Голоса — ТОЛЬКО из каталога/документации либо
                      // со страницы модели RouterAI (L11).
                      if (_openTtsParam == 'voice' &&
                          !sampleAttached &&
                          voices.isNotEmpty) ...[
                        if (caps.requirement ==
                            AudioVoiceRequirement.optional)
                          _paramChip(
                            p: p,
                            icon: Icons.record_voice_over_rounded,
                            label: 'Без голоса',
                            selected: selectedVoice.isEmpty,
                            onTap: widget.streaming
                                ? null
                                : () {
                                    HapticFeedback.selectionClick();
                                    _voiceIdController.clear();
                                    setState(() {
                                      AudioSelectionStore.voice = null;
                                      _openTtsParam = null;
                                    });
                                  },
                          ),
                        // L12-voice-sheet: большой список — выбранный
                        // голос + шторка со всеми голосами и поиском.
                        // Малый список (<=6) остаётся чипсами.
                        if (voices.length > _voiceChipsLimit) ...[
                          _paramChip(
                            p: p,
                            icon: Icons.record_voice_over_rounded,
                            label: selectedVoice.isEmpty
                                ? 'Выбрать голос (${voices.length})'
                                : '$selectedVoice (${voices.length})',
                            selected: selectedVoice.isNotEmpty,
                            onTap: widget.streaming
                                ? null
                                : () => _openVoiceSheet(voices),
                          ),
                        ] else
                          for (final v in voices)
                            _paramChip(
                              p: p,
                              icon: Icons.record_voice_over_rounded,
                              label: v,
                              selected: selectedVoice == v,
                              onTap: widget.streaming
                                  ? null
                                  : () {
                                      _selectVoice(v);
                                      setState(() => _openTtsParam = null);
                                    },
                            ),
                      ],
                      // Форматы — как перечислил каталог (Polza) либо
                      // документированный контракт RouterAI.
                      if (_openTtsParam == 'format')
                        for (final f in formats)
                          _paramChip(
                            p: p,
                            icon: Icons.music_note_rounded,
                            label: f.toUpperCase(),
                            selected:
                                AudioSelectionStore.responseFormat == f,
                            onTap: widget.streaming
                                ? null
                                : () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      AudioSelectionStore.responseFormat = f;
                                      _openTtsParam = null;
                                    });
                                  },
                          ),
                      // Языки — только из каталога (language_code).
                      if (_openTtsParam == 'language')
                        for (final lang in _ttsLanguages(caps))
                          _paramChip(
                            p: p,
                            icon: Icons.language_rounded,
                            label: 'Язык: $lang',
                            selected:
                                AudioSelectionStore.languageCode == lang,
                            onTap: widget.streaming
                                ? null
                                : () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      AudioSelectionStore.languageCode =
                                          lang;
                                      _openTtsParam = null;
                                    });
                                  },
                          ),
                    ],
                  ),
                  // L11: пока страница модели RouterAI грузит голоса,
                  // честно сообщаем об этом; ручной ввод уже доступен.
                  if (!sampleAttached &&
                      voices.isEmpty &&
                      _pageVoicesLoading &&
                      caps.voices.isEmpty &&
                      _isRouterAiVoiceProvider)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 4),
                      child: Text(
                        'Загружаем голоса со страницы модели…',
                        style: TextStyle(fontSize: 11.5, color: p.muted),
                      ),
                    ),
                  // L10-VOICE-T-NOLIST: обязательный voice, список пуст —
                  // никакого ложного «авто»; ручной ввод ID голоса с
                  // пояснением, куда смотреть, и что делать (включая
                  // выбор другой модели). L11: это ЗАПАСНОЙ путь, когда
                  // страница модели недоступна или голосов на ней нет.
                  if (!sampleAttached && voices.isEmpty) ...[
                    const SizedBox(height: 6),
                    TextField(
                      key: const ValueKey('l10_voice_id_input'),
                      controller: _voiceIdController,
                      focusNode: _voiceIdFocus,
                      enabled: !widget.streaming,
                      style: fontStyle(
                        settings.bodyFont,
                        size: 14,
                        color: p.text,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: caps.requiresVoice
                            ? 'ID голоса (обязателен)'
                            : caps.voiceOptional
                                ? 'ID голоса (необязательно)'
                                : 'ID голоса из документации',
                        hintStyle: TextStyle(color: p.muted, fontSize: 13),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.accent),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      onChanged: (value) {
                        final v = value.trim();
                        setState(() =>
                            AudioSelectionStore.voice = v.isEmpty ? null : v);
                      },
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _voiceHelpText(caps),
                      style: TextStyle(fontSize: 11.5, color: p.muted),
                    ),
                    if (caps.docsUrl.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          'Документация: ${caps.docsUrl}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: p.accent,
                          ),
                        ),
                      ),
                  ],
                  if (sampleAttached)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 4),
                      child: Text(
                        'Образец голоса прикреплён: уйдёт в '
                        'input_references вместо voice.',
                        style: TextStyle(
                          fontSize: 12,
                          color: p.muted,
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  if (sampleAttached)
                    _referenceStrip(p),
                  TextField(
                    controller: _effectiveController,
                    focusNode: _focus,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    cursorColor: p.accent,
                    style: fontStyle(
                      settings.bodyFont,
                      size: 16,
                      color: p.text,
                    ),
                    decoration:
                        _composerFieldDecoration('Текст для озвучки…', p),
                    minLines: 1,
                    maxLines: 5,
                  ),
                  Row(
                    children: [
                      const Spacer(),
                      if (clone)
                        IconButton(
                          tooltip: 'Прикрепить образец голоса',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          style: IconButton.styleFrom(
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          visualDensity: VisualDensity.compact,
                          iconSize: 24,
                          icon: Icon(
                            Icons.attach_file,
                            size: 24,
                            color: p.neutralIcon,
                          ),
                          onPressed: widget.streaming
                              ? null
                              : widget.onAttach,
                        ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip:
                            widget.streaming ? 'Остановить' : 'Озвучить',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: widget.streaming
                            ? widget.onStop
                            : widget.attachmentsBusy
                                ? null
                                : voiceMissing
                                    ? openVoiceSelection
                                    : widget.onSend,
                        style: IconButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              p.accent.withValues(alpha: 0.35),
                          shape: const CircleBorder(),
                        ),
                        icon: Icon(
                          widget.streaming
                              ? Icons.stop_rounded
                              : Icons.graphic_eq_rounded,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// R-AUDIO-1: композитор распознавания речи (STT). Прикреплённое
  /// аудио кодируется в input_audio и уходит в
  /// /audio/transcriptions; распознанный текст приходит ответом.
  Widget _buildSttComposer(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        final hasAudio = widget.mediaAttachments.isNotEmpty;
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.bottomCenter,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              decoration: _composerDecoration(p),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.mic_rounded,
                              size: 15,
                              color: p.accent,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Распознавание речи',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: p.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (hasAudio)
                    _referenceStrip(p)
                  else
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Text(
                        'Прикрепите аудиофайл (wav, mp3, m4a, ogg, flac, '
                        'aac, webm) — распознанный текст придёт ответом.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: p.muted,
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      const Spacer(),
                      IconButton(
                        tooltip: 'Прикрепить аудио',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        visualDensity: VisualDensity.compact,
                        iconSize: 24,
                        icon: Icon(
                          Icons.attach_file,
                          size: 24,
                          color: p.neutralIcon,
                        ),
                        onPressed:
                            widget.streaming ? null : widget.onAttach,
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: widget.streaming
                            ? 'Остановить'
                            : 'Распознать речь',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: widget.streaming
                            ? widget.onStop
                            : (!hasAudio || widget.attachmentsBusy
                                ? null
                                : widget.onSend),
                        style: IconButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              p.accent.withValues(alpha: 0.35),
                          shape: const CircleBorder(),
                        ),
                        icon: Icon(
                          widget.streaming
                              ? Icons.stop_rounded
                              : Icons.graphic_eq_rounded,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Композитор медиа-генерации (изображение/видео).
  ///
  /// Композитор медиа-генерации (изображение/видео).
  ///
  /// L10-chip-summary: постоянная строка сводки
  /// «[Видео/Изображение] [выбранные значения] [▲/▼]»
  /// ([_summaryRow]); полный список пресетов — только по стрелочке
  /// ([_expandedChipsWrap] внутри L7-капа высоты). Раскрытие/
  /// сворачивание не меняет выбор, текст и фокус поля.
  ///
  /// L7-composer-chips-icons: область чипсов внутри капа высоты с
  /// вертикальной прокруткой; при наборе текста (фокус поля) область
  /// сворачивается сильнее, прокрутка не снимает фокус.
  ///
  /// A2-12-chips-typing-rows: коллапс при наборе — 76 (2 полных ряда
  /// чипсов + край третьего ряда, подсказка скролла), а не узкая
  /// полоска в один ряд. Панель по-прежнему <= [kPanelMaxHeight].
  Widget _buildMediaComposer(BuildContext context, {required bool isVideo}) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        final ratios = _availableAspectRatios();
        final durations = isVideo ? _availableDurations() : const <int>[];
        final resolutions = _availableResolutions();
        final qualities = _availableQualities();
        final hasSpec =
            _override != null || widget.capabilities.params != null;
        // L10: есть ли вообще какие-то каталожные пресеты для чипсов.
        final hasSelectableChips = ratios.isNotEmpty ||
            (isVideo && durations.isNotEmpty) ||
            resolutions.isNotEmpty ||
            qualities.isNotEmpty;

        // L7: кап области чипсов. При фокусе поля (набор текста,
        // клавиатура открыта) панель сворачивается сильнее — чипсы
        // остаются доступны вертикальной прокруткой, не убирая
        // клавиатуру. При показанной полосе референсов кап уменьшается,
        // чтобы суммарная высота панели не превышала [kPanelMaxHeight]
        // ни в одном состоянии.
        double chipsCap = _focus.hasFocus
            ? AdaptiveChatInputBar.kChipsCollapsedHeight
            : AdaptiveChatInputBar.kChipsMaxHeight;
        if (_supportsReferences && widget.mediaAttachments.isNotEmpty) {
          chipsCap -= 84;
          if (chipsCap < AdaptiveChatInputBar.kChipsCollapsedHeight) {
            chipsCap = AdaptiveChatInputBar.kChipsCollapsedHeight;
          }
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.bottomCenter,
            child: AnimatedContainer(
              key: const ValueKey('l7_composer_panel'),
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              decoration: _composerDecoration(p),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // L10-chip-summary: постоянная строка сводки
                  // «[Видео/Изображение] [выбранные значения] [▲/▼]».
                  // Сворачивает полный список пресетов и освобождает
                  // поле ввода; выбор значений при toggle не меняется.
                  if (hasSelectableChips)
                    _summaryRow(
                      p,
                      isVideo: isVideo,
                      hasSelectableChips: hasSelectableChips,
                    ),
                  // L10: полный список пресетов — только по стрелочке
                  // (L7: внутри капа высоты с вертикальной прокруткой;
                  // при наборе текста область сильнее сворачивается,
                  // прокрутка НЕ снимает фокус).
                  if (hasSelectableChips && _openParam != null)
                    _cappedChips(
                      _expandedChipsWrap(
                        p,
                        isVideo: isVideo,
                        ratios: ratios,
                        durations: durations,
                        resolutions: resolutions,
                        qualities: qualities,
                        hasSpec: hasSpec,
                      ),
                      areaKey: 'l7_chips_area',
                      scrollKey: 'l7_chips_scroll',
                      cap: chipsCap,
                    ),
                  // L10/T-EMPTY: каталожных пресетов нет — никаких
                  // выдуманных пропорций/длительностей; честное
                  // отсутствие данных и доступная ручная настройка.
                  if (!hasSelectableChips)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!hasSpec) _manualParamsChip(p),
                      ],
                    ),
                  const SizedBox(height: 6),
                  // G2-media-references: полоса миниатюр референсов со
                  // счётчиком «N / max» над полем ввода — только когда
                  // каталог модели разрешил референсы и они есть.
                  if (_supportsReferences &&
                      widget.mediaAttachments.isNotEmpty)
                    _referenceStrip(p),
                  TextField(
                    controller: _effectiveController,
                    focusNode: _focus,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    cursorColor: p.accent,
                    style: fontStyle(
                      settings.bodyFont,
                      size: 16,
                      color: p.text,
                    ),
                    decoration: _composerFieldDecoration(
                      isVideo
                          ? 'Опишите видео для генерации…'
                          : 'Опишите изображение для генерации…',
                      p,
                    ),
                    minLines: 1,
                    maxLines: 5,
                  ),
                  Row(
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding:
                              const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        onPressed: widget.streaming
                            ? null
                            : _openManualParamsDialog,
                        icon: Icon(
                          Icons.tune_rounded,
                          size: 16,
                          color: p.muted,
                        ),
                        label: Text(
                          'Параметры',
                          style: TextStyle(fontSize: 12.5, color: p.muted),
                        ),
                      ),
                      const Spacer(),
                      // G2-media-references: скрепка референсов в
                      // медиа-режиме — строго по каталогу модели.
                      if (_supportsReferences) ...[
                        IconButton(
                          key: const ValueKey('g2_media_attach'),
                          tooltip: 'Прикрепить референс',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          style: IconButton.styleFrom(
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          visualDensity: VisualDensity.compact,
                          iconSize: 24,
                          icon: Icon(
                            Icons.attach_file,
                            size: 24,
                            color: p.neutralIcon,
                          ),
                          onPressed: widget.streaming
                              ? null
                              : widget.onAttach,
                        ),
                        const SizedBox(width: 4),
                      ],
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: widget.streaming
                            ? 'Остановить'
                            : (isVideo
                                ? 'Создать видео'
                                : 'Создать изображение'),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: widget.streaming
                            ? widget.onStop
                            : (!widget.attachmentsBusy
                                ? () {
                                    ActiveModelController
                                        .updateSelectedMediaParams(
                                      aspectRatio: _selectedRatio,
                                      duration: _selectedDuration,
                                      resolution: _selectedResolution,
                                      quality: _selectedQuality,
                                      // M3-pure-catalog-reset-and-seed:
                                      // seed уходит в запрос так же, как
                                      // в панели: override, иначе merged
                                      // caps (M3-T-SEED-SURVIVES).
                                      seed: _override?.seed ??
                                          widget.capabilities.params?.seed,
                                    );
                                    widget.onSend?.call();
                                  }
                                : null),
                        style: IconButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              p.accent.withValues(alpha: 0.35),
                          shape: const CircleBorder(),
                        ),
                        icon: Icon(
                          widget.streaming
                              ? Icons.stop_rounded
                              : Icons.auto_awesome_rounded,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// L15: компактный ряд чипсов с текущими значениями. Тап по чипсу
  /// открывает варианты только этого параметра (повторный тап
  /// сворачивает), остальные параметры не вываливаются.
  Widget _summaryRow(
    Palette p, {
    required bool isVideo,
    required bool hasSelectableChips,
  }) {
    final items = <Widget>[
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: p.accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isVideo ? Icons.videocam_rounded : Icons.image_rounded,
              size: 20,
              color: p.accent,
            ),
            const SizedBox(width: 5),
            Text(
              isVideo ? 'Видео' : 'Изображение',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: p.accent,
              ),
            ),
          ],
        ),
      ),
    ];
    if (_selectedRatio.trim().isNotEmpty) {
      items.add(_summaryValueChip(
        p,
        param: 'ratio',
        name: 'Пропорции',
        icon: Icons.aspect_ratio,
        label: _selectedRatio.trim(),
      ));
    }
    if (isVideo && _selectedDuration != null) {
      items.add(_summaryValueChip(
        p,
        param: 'duration',
        name: 'Длительность',
        icon: Icons.timer_outlined,
        label: '${_selectedDuration}с',
      ));
    }
    if (_selectedResolution != null && _selectedResolution!.trim().isNotEmpty) {
      items.add(_summaryValueChip(
        p,
        param: 'resolution',
        name: 'Разрешение',
        icon: Icons.hd,
        label: _selectedResolution!.trim(),
      ));
    }
    if (_selectedQuality != null && _selectedQuality!.trim().isNotEmpty) {
      items.add(_summaryValueChip(
        p,
        param: 'quality',
        name: 'Качество',
        icon: Icons.star_outline,
        label: _selectedQuality!.trim(),
      ));
    }
    return Wrap(
      key: const ValueKey('l10_summary_row'),
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: items,
    );
  }

  /// L15: чипс текущего значения параметра; тап открывает/закрывает
  /// варианты именно этого параметра.
  Widget _summaryValueChip(
    Palette p, {
    required String param,
    required String name,
    required IconData icon,
    required String label,
  }) {
    final open = _openParam == param;
    return Semantics(
      button: true,
      label: open ? 'Свернуть варианты параметра' : 'Показать варианты параметра',
      child: InkWell(
        key: ValueKey('l15_param_$param'),
        borderRadius: BorderRadius.circular(14),
        onTap: () =>
            setState(() => _openParam = open ? null : param),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: p.accent.withValues(alpha: open ? 0.20 : 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: p.accent),
              const SizedBox(width: 4),
              Text(
                open ? name : label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: p.accent,
                ),
              ),
              Icon(
                open
                    ? Icons.keyboard_arrow_up
                    : Icons.keyboard_arrow_down,
                size: 16,
                color: p.accent,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// L15: варианты только открытого параметра. Все значения ТОЛЬКО из
  /// каталога; выбор сворачивает ряд обратно.
  Widget _expandedChipsWrap(
    Palette p, {
    required bool isVideo,
    required List<String> ratios,
    required List<int> durations,
    required List<String> resolutions,
    required List<String> qualities,
    required bool hasSpec,
  }) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_openParam == 'ratio')
          for (final ratio in ratios)
            _paramChip(
              p: p,
              icon: Icons.aspect_ratio,
              label: ratio,
              selected: _selectedRatio == ratio,
              onTap: widget.streaming
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _selectedRatio = ratio;
                        _openParam = null;
                      });
                      ActiveModelController.updateSelectedMediaParams(
                        aspectRatio: ratio,
                      );
                      widget.onAspectRatioChanged?.call(ratio);
                    },
            ),
        if (_openParam == 'duration' && isVideo)
          for (final sec in durations)
            _paramChip(
              p: p,
              icon: Icons.timer_outlined,
              label: '${sec}с',
              selected: _selectedDuration == sec,
              onTap: widget.streaming
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _selectedDuration = sec;
                        _openParam = null;
                      });
                      ActiveModelController.updateSelectedMediaParams(
                        duration: sec,
                      );
                      widget.onDurationChanged?.call(sec);
                    },
            ),
        if (_openParam == 'resolution')
          for (final res in resolutions)
            _paramChip(
              p: p,
              icon: Icons.hd,
              label: res,
              selected: _selectedResolution == res,
              onTap: widget.streaming
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _selectedResolution = res;
                        _openParam = null;
                      });
                      ActiveModelController.updateSelectedMediaParams(
                        resolution: res,
                      );
                      widget.onResolutionChanged?.call(res);
                    },
            ),
        if (_openParam == 'quality')
          for (final q in qualities)
            _paramChip(
              p: p,
              icon: Icons.star_outline,
              label: q,
              selected: _selectedQuality == q,
              onTap: widget.streaming
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _selectedQuality = q;
                        _openParam = null;
                      });
                      ActiveModelController.updateSelectedMediaParams(
                        quality: q,
                      );
                      widget.onQualityChanged?.call(q);
                    },
            ),
        if (!hasSpec) _manualParamsChip(p),
      ],
    );
  }

  /// «Указать параметры вручную» — чип ручной настройки, показывается,
  /// когда у модели нет параметров каталога (честное отсутствие данных
  /// вместо выдуманных пресетов). Кнопка «Параметры» в нижнем ряду
  /// открывает тот же лист всегда.
  Widget _manualParamsChip(Palette p) {
    return ActionChip(
      visualDensity: VisualDensity.compact,
      avatar: Icon(
        Icons.tune_rounded,
        size: 17,
        color: p.accent,
      ),
      label: Text(
        'Указать параметры вручную',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: p.accent,
        ),
      ),
      backgroundColor: p.accent.withValues(alpha: 0.10),
      side: BorderSide(
        color: p.accent.withValues(alpha: 0.35),
      ),
      onPressed: _openManualParamsDialog,
    );
  }

  /// Полоса миниатюр референсов со счётчиком лимита «N / max».
  /// Удаление каждого вложения — кнопкой в углу миниатюры
  /// (делегирует в [AdaptiveChatInputBar.onRemoveMediaAttachment]).
  Widget _referenceStrip(Palette p) {
    final refs = widget.mediaAttachments;
    final max = widget.capabilities.maxReferenceImages ?? 0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: AttachmentStrip(
            attachments: refs,
            onRemove: (i) => widget.onRemoveMediaAttachment?.call(i),
          ),
        ),
        const SizedBox(width: 4),
        if (max > 0)
          Text(
            '${refs.length} / $max',
            key: const ValueKey('g2_ref_counter'),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: p.muted,
            ),
          ),
      ],
    );
  }

  Widget _paramChip({
    required Palette p,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
    final bg = selected
        ? p.accent.withValues(alpha: 0.18)
        : p.bg.withValues(alpha: 0.55);
    final fg = selected ? p.accent : p.text;
    final border = selected ? p.accent : p.border;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // L7: значки параметров в чипсах увеличены 14 -> 17.
            // L10: ещё больше (17 -> 19) и яснее
            // (aspect_ratio / timer_outlined / hd / star).
            Icon(icon, size: 19, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
