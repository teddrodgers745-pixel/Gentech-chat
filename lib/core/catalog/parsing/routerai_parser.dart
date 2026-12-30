// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import '../catalog_entry.dart';
import 'reasoning_levels.dart';

/// Терпимый парсер каталога моделей RouterAI (GET {baseUrl}/models).
///
/// Разбирает известные поля формата RouterAI:
///  - type (если есть), architecture.input_modalities /
///    architecture.output_modalities (основной источник типа и
///    модальностей — в живом каталоге RouterAI поля 'type' нет),
///    context_length, max_completion_tokens;
///  - reasoning (словарь supported_efforts/default_effort/mandatory
///    либо флаг true), плоские списки уровней (supported_efforts,
///    supported_reasoning_efforts, reasoning_efforts) и
///    capabilities.reasoning_effort.values провайдеров;
///  - supported_parameters (в том числе 'reasoning');
///  - плоские списки на верхнем уровне записи:
///    supported_aspect_ratios, supported_resolutions,
///    supported_durations (строки вида '4' приводятся к int),
///    supported_qualities;
///    A2-9-T-SIZE (IM1-7): supported_image_sizes — ПИКСЕЛЬНЫЕ размеры
///    холста ('1024x1024'), сохраняются в mediaParams['sizes']
///    (ModelParameters.sizes -> тело как 'size'), а НЕ в resolutions
///    (тиры '720p'/'1080p'/'1K');
///  - max_image_references;
///  - L10-voice-deadend + L12-routerai-voices-catalog: возможности TTS —
///    голоса и контракт voice (supported_tts_voices — основной список
///    голосов TTS, массив строк либо null; supported_voices/voices/
///    parameters.voice.values и
///    voice_required/required), клонирование по образцу
///    (supports_voice_cloning/input_references). Пишутся в mediaParams:
///    'voices', 'voice_required', 'supports_voice_cloning' — их читает
///    AudioVoiceCapabilities через каталог → модель → композер →
///    GenerationRequest → исполнитель. Значения голосов не выдумываются:
///    только то, что сообщил каталог;
///  - цены по контракту RouterAI (docs llms-full.txt): pricing[key] —
///    рубли за единицу из pricing_units[key] ('token' — за токен,
///    'image' — за изображение, 'megapixel' — за мегапиксель,
///    'second' — за секунду, 'request' — за запрос). Каждый ключ
///    разбирается по СВОЕЙ единице, масштаб по величине НЕ угадывается:
///    'token' всегда x1 000 000 в цену за миллион (даже 0,01 и выше),
///    не-токенная единица в priceIn/priceOut не попадает, отсутствующая
///    единица — цена неизвестна. Явные *_per_million — как есть;
///  - image_pricing / video_pricing / pricing_units — сырые блоки
///    сохраняются в mediaParams, чтобы условия тиров и единицы не терялись.
///
/// Куда кладутся данные:
///  - прямые поля CatalogEntry: type и typeSource=catalog (из поля type
///    либо выведенный из architecture.output_modalities: video -> image ->
///    image+text -> speech -> transcription -> embeddings -> text),
///    modalities (architecture.input_modalities — работает Vision),
///    maxReferenceImages (max_image_references), aspectRatios
///    (supported_aspect_ratios / parameters.aspect_ratio.values),
///    resolutions (supported_resolutions / parameters.resolution.values),
///    durations (supported_durations / parameters.duration.values),
///    qualities (supported_qualities / parameters.quality.values);
///  - mediaParams (Stage 2c-1; ТОЛЬКО ненулевые значения — если поле
///    отсутствует либо null, ключ в карту НЕ добавляется):
///    'sizes' (List<String> из supported_image_sizes — ПИКСЕЛЬНЫЕ
///    размеры холста, A2-9-T-SIZE),
///    'pricing_variants' (Map<String, double> из image_pricing; базовый
///    вариант variant==null хранится под ключом 'default'),
///    'output_formats' (List<String> из supported_output_formats),
///    'backgrounds' (List<String> из supported_backgrounds),
///    'max_image_count' (int из max_image_count),
///    'max_image_references' (int из max_image_references),
///    'supports_image_references' (bool из supported_image_references),
///    'image_seed' (bool из image_seed),
///    'supports_negative_prompt' (bool из supports_negative_prompt),
///    'voices' (List<String>), 'voice_required' (bool),
///    'supports_voice_cloning' (bool) — L10-voice-deadend,
///    'input_modalities' / 'output_modalities' (сырые списки architecture),
///    'chat_image_output' (bool: тип 'chat' выведен из выходных
///    модальностей ['image','text'] — диалоговая модель с выходом
///    изображений),
///    'pricing_raw' / 'pricing_units' / 'image_pricing_raw' /
///    'video_pricing_raw' (сырые блоки цен — источник правды для
///    оценщика стоимости).
///
/// Уровни размышлений извлекаются из всех доступных источников; если
/// провайдер их не перечислил, парсер возвращает unknown=true, чтобы не
/// подставлять всем моделям одинаковый набор ['off', 'high'].
///
/// Битые значения приводятся к null/пустым спискам, разбор одной записи
/// никогда не роняет остальные. Запись без идентификатора отбрасывается.
abstract final class RouterAiParser {
  /// Типы моделей, известные каталогу.
  static const Set<String> knownTypes = <String>{
    'chat', 'image', 'video', 'tts', 'stt', 'embedding', 'music',
    'classification',
  };

  /// Уровни размышлений по умолчанию — применяются ТОЛЬКО когда провайдер
  /// явно заявил поддержку reasoning, но не перечислил уровни.
  static const List<String> defaultReasoningLevels = <String>[
    'off', 'low', 'medium', 'high',
  ];

  /// Базовые уровни, когда reasoning заявлен только в supported_parameters.
  static const List<String> supportedParamsReasoningLevels = <String>[
    'off', 'low', 'medium', 'high',
  ];

  /// Разбирает полный ответ каталога. Записи без идентификатора
  /// и битые записи пропускаются.
  static List<CatalogEntry> parseCatalogResponse(
    String body,
    String connectionId,
  ) {
    final out = <CatalogEntry>[];
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return out;
    }
    if (decoded is! Map) return out;
    final data = decoded['data'] ?? decoded['models'];
    if (data is! List) return out;
    for (final e in data) {
      if (e is! Map) continue;
      try {
        final entry = parseEntry(
          Map<String, dynamic>.from(e),
          connectionId,
        );
        if (entry != null) out.add(entry);
      } catch (_) {
        // Одна битая запись не роняет разбор остальных.
      }
    }
    return out;
  }

  /// Разбор одной записи /models; null — запись без идентификатора.
  static CatalogEntry? parseEntry(
    Map<String, dynamic> m,
    String connectionId,
  ) {
    final id = (asStr(m['id']) ?? asStr(m['name']) ?? asStr(m['model']) ?? '')
        .trim();
    if (id.isEmpty) return null;
    final name = (asStr(m['name']) ?? '').trim();
    final topProvider = asMap(m['top_provider']);

    // R-CAT-1-catalog: модальности и тип — из architecture. В живом
    // каталоге RouterAI поля 'type' НЕТ ни у одной модели; источник
    // правды — architecture.input_modalities / output_modalities.
    final arch = asMap(m['architecture']);
    final inputModalities =
        arch == null ? const <String>[] : asStrList(arch['input_modalities']);
    final outputModalities =
        arch == null ? const <String>[] : asStrList(arch['output_modalities']);

    final typeRaw = (asStr(m['type']) ?? '').toLowerCase().trim();
    var type = knownTypes.contains(typeRaw) ? typeRaw : '';
    var typeFromArchitecture = false;
    if (type.isEmpty && outputModalities.isNotEmpty) {
      final derived = typeFromOutputModalities(outputModalities);
      if (knownTypes.contains(derived)) {
        type = derived;
        typeFromArchitecture = true;
      }
    }

    final contextLength = asInt(pick(m, const <String>[
      'context_length', 'contextLength', 'context_window',
    ]));
    final maxOut = asInt(pick(m, const <String>[
      'max_completion_tokens', 'maxCompletionTokens', 'max_output_tokens',
    ]));
    final supportedParams = asStrList(
      m['supported_parameters'] ?? topProvider?['supported_parameters'],
    );

    final (reasoning, reasoningUnknown) =
        parseReasoning(m, supportedParams);

    final media = parseMediaParams(m);

    // L10-voice-deadend: голоса/контракт voice/клонирование — только из
    // данных каталога модели (никаких захардкоженных шаблонов).
    final voices = parseVoices(m);
    final voiceRequired = parseVoiceRequired(m);
    final supportsVoiceClone = parseVoiceCloning(m);

    bool? supportsTools;
    if (supportedParams.isNotEmpty) {
      supportsTools = supportedParams.contains('tools') ||
          supportedParams.contains('function_calling');
    }

    final price = parsePrice(m);

    // Цены по вариантам изображения (image_pricing) — опциональное поле
    // mediaParams: если поля нет, карта пуста и поле не добавляется.
    final pricingVariants = parseImagePricing(m);
    // Stage 2c-1: дополнительные медиа-поля API. Значение null (или
    // отсутствующее поле) — ключ в mediaParams не добавляется.
    final outputFormats = asStrList(m['supported_output_formats']);
    final backgrounds = asStrList(m['supported_backgrounds']);
    final maxImageCount = asInt(m['max_image_count']);
    final maxImageRefs = asInt(m['max_image_references']);
    final imageRefs = m['supported_image_references'];
    final imageSeed = m['image_seed'];
    final negativePrompt = m['supports_negative_prompt'];
    // A2-9-T-SIZE (IM1-7): supported_image_sizes — ПИКСЕЛЬНЫЕ размеры
    // холста ('1024x1024'). Уходят в mediaParams['sizes']
    // (ModelParameters.sizes -> тело как 'size'), а НЕ в resolutions.
    final imageSizes = asStrList(m['supported_image_sizes']);
    final mediaParams = <String, dynamic>{
      if (pricingVariants.isNotEmpty) 'pricing_variants': pricingVariants,
      if (outputFormats.isNotEmpty) 'output_formats': outputFormats,
      if (backgrounds.isNotEmpty) 'backgrounds': backgrounds,
      if (imageSizes.isNotEmpty) 'sizes': imageSizes,
      if (maxImageCount != null) 'max_image_count': maxImageCount,
      if (maxImageRefs != null) 'max_image_references': maxImageRefs,
      if (imageRefs is bool) 'supports_image_references': imageRefs,
      if (imageSeed is bool) 'image_seed': imageSeed,
      if (negativePrompt is bool) 'supports_negative_prompt': negativePrompt,
      if (voices.isNotEmpty) 'voices': voices,
      if (voiceRequired != null) 'voice_required': voiceRequired,
      if (supportsVoiceClone != null)
        'supports_voice_cloning': supportsVoiceClone,
    };

    // R-CAT-1-catalog: сырые данные architecture и цен сохраняются в
    // mediaParams, чтобы переживать дисковый кэш и быть доступными
    // потребителям (Vision, оценщик стоимости, панель).
    if (inputModalities.isNotEmpty) {
      mediaParams['input_modalities'] = inputModalities;
    }
    if (outputModalities.isNotEmpty) {
      mediaParams['output_modalities'] = outputModalities;
    }
    if (typeFromArchitecture && type == 'chat') {
      // Диалоговая модель с выходом-изображением: output_modalities
      // содержит и 'image', и 'text' (например gemini-2.5-flash-image).
      if (outputModalities.any((e) => e.toLowerCase() == 'image')) {
        mediaParams['chat_image_output'] = true;
      }
    }
    if (price.pricingByUnit.isNotEmpty) {
      mediaParams['pricing_by_unit'] = price.pricingByUnit;
    }
    final pricingVariantUnits = parseImagePricingUnits(m);
    if (pricingVariantUnits.isNotEmpty) {
      mediaParams['pricing_variant_units'] = pricingVariantUnits;
    }
    final pricingRaw = m['pricing'];
    if (pricingRaw != null) mediaParams['pricing_raw'] = pricingRaw;
    final pricingUnitsRaw = m['pricing_units'];
    if (pricingUnitsRaw != null) mediaParams['pricing_units'] = pricingUnitsRaw;
    final imagePricingRaw = m['image_pricing'];
    if (imagePricingRaw != null) mediaParams['image_pricing_raw'] = imagePricingRaw;
    final videoPricingRaw = m['video_pricing'];
    if (videoPricingRaw != null) mediaParams['video_pricing_raw'] = videoPricingRaw;

    return CatalogEntry(
      connectionId: connectionId,
      id: id,
      name: name,
      type: type,
      // Тип, выведенный из architecture, — тоже каталожный факт; rawType
      // совпадает с type, чтобы сериализация дискового кэша (fromJson)
      // не сбрасывала typeSource=catalog из-за пустой исходной строки.
      rawType: typeFromArchitecture ? type : typeRaw,
      typeSource: type.isNotEmpty
          ? CatalogTypeSources.catalog
          : CatalogTypeSources.unknown,
      modalities: inputModalities,
      contextLength: contextLength,
      maxCompletionTokens: maxOut,
      reasoning: reasoning,
      reasoningUnknown: reasoningUnknown,
      supportedParams: supportedParams,
      supportsTools: supportsTools,
      aspectRatios: media.aspectRatios,
      resolutions: media.resolutions,
      durations: media.durations,
      qualities: media.qualities,
      maxReferenceImages: maxImageRefs,
      mediaParams: mediaParams,
      priceIn: price.priceIn,
      priceOut: price.priceOut,
      currency: price.currency,
      pricingUnit: price.pricingUnit,
      mediaPrice: price.mediaPrice,
      capabilitiesSource: CatalogSources.connection,
      priceSource: (price.priceIn != null ||
              price.priceOut != null ||
              price.mediaPrice != null)
          ? CatalogSources.connection
          : null,
    );
  }

  /// Тип модели по списку architecture.output_modalities (RouterAI).
  /// Приоритет правил: video -> image (без text) -> image+text (chat) ->
  /// speech (tts) -> transcription (stt) -> embeddings -> text (chat).
  /// Неизвестная комбинация (например 'decisions') даёт '' — тип не
  /// выдумывается.
  static String typeFromOutputModalities(List<String> outputModalities) {
    final lower = outputModalities
        .map((e) => e.toLowerCase().trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    if (lower.contains('video')) return 'video';
    if (lower.contains('image') && !lower.contains('text')) return 'image';
    if (lower.contains('image') && lower.contains('text')) return 'chat';
    if (lower.contains('speech')) return 'tts';
    if (lower.contains('transcription')) return 'stt';
    if (lower.contains('embeddings') || lower.contains('embedding')) {
      return 'embedding';
    }
    if (lower.contains('text')) return 'chat';
    return '';
  }

  /// Reasoning: m['reasoning'] / top_provider['reasoning'] (словарь либо
  /// true), плоские списки уровней и capabilities провайдеров.
  /// Возвращает (reasoning, unknown); unknown=true — уровни у провайдера
  /// неизвестны (одинаковый набор всем моделям не подставляем).
  static (CatalogReasoning?, bool) parseReasoning(
    Map<String, dynamic> m,
    List<String> supportedParams,
  ) {
    final topProvider = asMap(m['top_provider']);
    final tpRaw = topProvider?['reasoning'];
    final modelRaw = m['reasoning'];
    final paramsMap =
        asMap(m['parameters']) ?? asMap(topProvider?['parameters']);
    final paramReasoning =
        paramsMap == null ? null : asMap(paramsMap['reasoning']);

    final tpReasoning = asMap(tpRaw);
    final modelReasoning = asMap(modelRaw);
    final marker = modelRaw == true || tpRaw == true;

    final efforts = <String>[];
    void addAll(List<String> values) {
      for (final v in values) {
        final t = v.trim();
        if (t.isEmpty) continue;
        if (!efforts.contains(t)) efforts.add(t);
      }
    }

    for (final c in <Map<String, dynamic>?>[
      modelReasoning,
      tpReasoning,
      paramReasoning,
    ]) {
      if (c == null) continue;
      addAll(effortValues(c));
    }
    addAll(capabilityEfforts(topProvider));
    addAll(providerEfforts(m));
    addAll(asStrList(
      m['supported_reasoning_efforts'] ??
          m['supported_efforts'] ??
          m['reasoning_efforts'],
    ));

    final def = asStr(
          modelReasoning?['default_effort'] ??
              modelReasoning?['defaultEffort'] ??
              tpReasoning?['default_effort'] ??
              tpReasoning?['defaultEffort'] ??
              paramReasoning?['default_effort'] ??
              paramReasoning?['defaultEffort'] ??
              m['default_reasoning_effort'],
        ) ??
        '';
    final mandatory = modelReasoning?['mandatory'] == true ||
        modelReasoning?['required'] == true ||
        tpReasoning?['mandatory'] == true ||
        tpReasoning?['required'] == true ||
        paramReasoning?['mandatory'] == true ||
        paramReasoning?['required'] == true;

    if (efforts.isNotEmpty) {
      return (
        CatalogReasoning(
          levels: normalizeReasoningLevels(efforts, mandatory: mandatory),
          defaultEffort: normalizeReasoningEffort(def),
          mandatory: mandatory,
        ),
        false,
      );
    }

    if (def.isNotEmpty) {
      return (
        CatalogReasoning(
          levels: normalizeReasoningLevels(
            <String>[def],
            mandatory: mandatory,
          ),
          defaultEffort: normalizeReasoningEffort(def),
          mandatory: mandatory,
        ),
        false,
      );
    }

    final declared = modelReasoning != null ||
        tpReasoning != null ||
        paramReasoning != null ||
        marker;
    if (declared) {
      // Reasoning заявлен, но уровни не перечислены: данные неизвестны.
      return (null, true);
    }
    if (supportedParams.contains('reasoning') ||
        supportedParams.contains('reasoning_effort')) {
      return (null, true);
    }
    if (supportedParams.isNotEmpty) {
      // supported_parameters есть, reasoning не заявлен: провайдер явно
      // не заявил (не неизвестно).
      return (null, false);
    }
    // Ни reasoning, ни supported_parameters — неизвестно.
    return (null, true);
  }

  /// Уровни из объекта reasoning (supported_efforts / values / levels).
  static List<String> effortValues(Map<String, dynamic> c) => asStrList(
        c['supported_efforts'] ??
            c['supportedEfforts'] ??
            c['values'] ??
            c['efforts'] ??
            c['levels'],
      );

  /// Уровни из capabilities.reasoning_effort.values провайдера.
  static List<String> capabilityEfforts(Map<String, dynamic>? provider) {
    final caps = asMap(provider?['capabilities']);
    if (caps == null) return const <String>[];
    final re = asMap(caps['reasoning_effort']);
    if (re == null) return const <String>[];
    return asStrList(re['values']);
  }

  /// Уровни из всех провайдеров записи (providers[]).
  static List<String> providerEfforts(Map<String, dynamic> m) {
    final out = <String>[];
    final providers = m['providers'];
    if (providers is! List) return out;
    for (final p in providers) {
      if (p is! Map) continue;
      final pm = Map<String, dynamic>.from(p);
      final r = asMap(pm['reasoning']);
      if (r != null) out.addAll(effortValues(r));
      out.addAll(capabilityEfforts(pm));
    }
    return out;
  }

  /// Цены по контракту источника, каждая единица независимо.
  ///
  /// Контракт RouterAI (docs https://routerai.ru/llms-full.txt,
  /// «Единицы цен»): `pricing[key]` — цена в рублях за единицу из
  /// `pricing_units[key]`; один и тот же ключ у разных моделей может
  /// означать разные единицы, сверяться надо с pricing_units, а не с
  /// названием ключа и не с величиной числа. Живой каталог
  /// 2026-12-30 (651 модель): pricing_units есть у всех записей,
  /// prompt/completion — всегда 'token', image_output — 'image' либо
  /// 'token', seconds — 'second', request — 'request', мегапиксель —
  /// единица image_pricing у flux.2-*.
  ///
  /// Правила:
  ///  - вход (prompt/input) и выход (completion/output) — каждый по
  ///    своей единице: 'token' => x1 000 000 в цену за миллион при
  ///    ЛЮБОЙ величине (0,01067053 у whisper-1 и 0,0230483448 у
  ///    gpt-5.5-pro — тоже за токен; старая эвристика v < 0,01 их
  ///    не масштабировала и занижала цену в миллион раз);
  ///  - не-токенная единица входа/выхода в priceIn/priceOut (цена за
  ///    миллион токенов) не кладётся — значение с единицей уходит в
  ///    pricingByUnit как есть;
  ///  - единицы нет — масштаб неизвестен, цена не угадывается (null);
  ///  - явные *_per_million — уже за миллион, берутся как есть и
  ///    дополняют недостающую сторону из pricing;
  ///  - pricingByUnit: каждый ключ pricing с числом и единицей —
  ///    {ключ: {'price': как в каталоге, 'unit': единица}}, без
  ///    масштабирования: картинка/секунда/мегапиксель/запрос не
  ///    теряются и не смешиваются;
  ///  - mediaPrice/pricingUnit — только когда медиа-тариф однозначен:
  ///    ровно один кандидат среди плоских ключей image_output /
  ///    seconds / request / model_3d с единицей image/second/
  ///    megapixel/request/megapixel_second/model_3d, либо базовый
  ///    вариант image_pricing (variant == null) с такой единицей,
  ///    если плоского кандидата нет. Несколько кандидатов — null,
  ///    все они видны в pricingByUnit. Для seconds это по докам
  ///    минимальная цена секунды.
  static ({
    double? priceIn,
    double? priceOut,
    String? currency,
    double? mediaPrice,
    String? pricingUnit,
    Map<String, Map<String, dynamic>> pricingByUnit,
  }) parsePrice(Map<String, dynamic> m) {
    final pricing = asMap(m['pricing']);
    final units = asMap(m['pricing_units']) ??
        (pricing == null ? null : asMap(pricing['units']));

    String? unitOf(String key) =>
        units == null ? null : asStr(units[key])?.toLowerCase();

    // Все ключи с известной единицей — как в каталоге, без масштаба.
    final pricingByUnit = <String, Map<String, dynamic>>{};
    if (pricing != null) {
      for (final e in pricing.entries) {
        final v = asDouble(e.value);
        final unit = unitOf(e.key);
        if (v == null || unit == null || unit.isEmpty) continue;
        pricingByUnit[e.key] = <String, dynamic>{
          'price': v,
          'unit': unit,
        };
      }
    }

    // Одна сторона (вход/выход) по своей единице.
    double? tokenSide(List<String> keys) {
      if (pricing == null) return null;
      for (final key in keys) {
        final v = asDouble(pricing[key]);
        if (v == null) continue;
        // Единица именно этого ключа: prompt и completion независимы.
        if (unitOf(key) != 'token') return null;
        return v * 1000000;
      }
      return null;
    }

    double? perMillion(List<String> keys) =>
        asDouble(pick(m, keys)) ??
        (pricing == null ? null : asDouble(pick(pricing, keys)));

    final priceIn = perMillion(const <String>[
          'prompt_per_million', 'input_per_million',
          'prompt_per_1m', 'input_per_1m',
        ]) ??
        tokenSide(const <String>['prompt', 'input']);
    final priceOut = perMillion(const <String>[
          'completion_per_million', 'output_per_million',
          'completion_per_1m', 'output_per_1m',
        ]) ??
        tokenSide(const <String>['completion', 'output']);

    // Однозначный медиа-тариф.
    const mediaKeys = <String>[
      'image_output', 'seconds', 'request', 'model_3d',
    ];
    const mediaUnits = <String>{
      'image', 'second', 'megapixel', 'request', 'megapixel_second',
      'model_3d',
    };
    final candidates = <(double, String)>[
      for (final key in mediaKeys)
        if (pricingByUnit[key] != null &&
            mediaUnits.contains(pricingByUnit[key]!['unit']))
          (
            pricingByUnit[key]!['price'] as double,
            pricingByUnit[key]!['unit'] as String,
          ),
    ];
    double? mediaPrice;
    String? pricingUnit;
    if (candidates.length == 1) {
      mediaPrice = candidates.single.$1;
      pricingUnit = candidates.single.$2;
    } else if (candidates.isEmpty) {
      // Базовый вариант image_pricing: у flux.2-* единица мегапиксель,
      // плоский image_output при этом за токен — медиа-цена именно тут.
      final raw = m['image_pricing'];
      if (raw is List) {
        final base = <(double, String)>[
          for (final e in raw)
            if (e is Map &&
                (asStr(e['variant']) ?? '').isEmpty &&
                asDouble(e['price']) != null &&
                mediaUnits.contains(
                    (asStr(e['unit']) ?? '').toLowerCase()))
              (
                asDouble(e['price'])!,
                (asStr(e['unit']) ?? '').toLowerCase(),
              ),
        ];
        if (base.length == 1) {
          mediaPrice = base.single.$1;
          pricingUnit = base.single.$2;
        }
      }
    }

    final hasPrice =
        priceIn != null || priceOut != null || mediaPrice != null;
    return (
      priceIn: priceIn,
      priceOut: priceOut,
      currency: hasPrice
          ? (asStr(pick(m, const <String>['currency'])) ??
              (pricing == null ? null : asStr(pricing['currency'])) ??
              // Каталог RouterAI не сообщает валюту: все цены в рублях.
              'RUB')
          : null,
      mediaPrice: mediaPrice,
      pricingUnit: pricingUnit,
      pricingByUnit: pricingByUnit,
    );
  }

  /// Цены по вариантам изображения из m['image_pricing']:
  /// [{"unit": "image", "variant": "1k", "price": 0.02}] -> {'1k': 0.02}.
  /// R-CAT-1-catalog: базовый вариант с variant == null (например
  /// recraft-v4-pro) сохраняется под ключом 'default', а не отбрасывается.
  /// Пустая карта — поля нет либо не разобрались.
  static Map<String, double> parseImagePricing(Map<String, dynamic> m) {
    final out = <String, double>{};
    final raw = m['image_pricing'];
    if (raw is! List) return out;
    for (final e in raw) {
      if (e is! Map) continue;
      final price = asDouble(e['price']);
      if (price == null) continue;
      final variant = (asStr(e['variant']) ?? '').trim();
      final key = variant.isEmpty ? 'default' : variant;
      if (!out.containsKey(key)) out[key] = price;
    }
    return out;
  }

  /// Единицы цен по вариантам изображения из m['image_pricing']:
  /// {'default': 'megapixel'} у flux.2-*, {'default': 'image'} у
  /// recraft. Без этого pricing_variants терял единицу и цена за
  /// мегапиксель выглядела как цена за картинку. Вариант без единицы
  /// в карту не попадает — единица не выдумывается.
  static Map<String, String> parseImagePricingUnits(
    Map<String, dynamic> m,
  ) {
    final out = <String, String>{};
    final raw = m['image_pricing'];
    if (raw is! List) return out;
    for (final e in raw) {
      if (e is! Map) continue;
      if (asDouble(e['price']) == null) continue;
      final unit = (asStr(e['unit']) ?? '').trim().toLowerCase();
      if (unit.isEmpty) continue;
      final variant = (asStr(e['variant']) ?? '').trim();
      final key = variant.isEmpty ? 'default' : variant;
      out.putIfAbsent(key, () => unit);
    }
    return out;
  }

  /// Медиа-параметры записи формата RouterAI: плоские списки
  /// на верхнем уровне (пропорции, разрешения, длительности, качества).
  ///
  /// A2-9-T-SIZE (IM1-7): supported_image_sizes — ПИКСЕЛЬНЫЕ размеры
  /// холста ('1024x1024'), в resolutions НЕ попадают (читаются отдельно
  /// в parseEntry как mediaParams['sizes'] -> ModelParameters.sizes ->
  /// тело как 'size'). Тиры разрешения — supported_resolutions и
  /// parameters.resolution.values.
  static ({
    List<String> aspectRatios,
    List<String> resolutions,
    List<int> durations,
    List<String> qualities,
  }) parseMediaParams(Map<String, dynamic> m) {
    var aspectRatios = const <String>[];
    var resolutions = const <String>[];
    var durations = const <int>[];
    var qualities = const <String>[];
    try {
      // Основной формат RouterAI: плоские списки на верхнем уровне.
      aspectRatios = asStrList(m['supported_aspect_ratios']);
      resolutions = asStrList(m['supported_resolutions']);
      durations = asIntList(m['supported_durations']);
      qualities = asStrList(m['supported_qualities']);
      // Дополнительно принимаем блок parameters (как у Polza), если
      // плоские списки не дали данных.
      if (aspectRatios.isEmpty ||
          resolutions.isEmpty ||
          durations.isEmpty ||
          qualities.isEmpty) {
        final topProvider = asMap(m['top_provider']);
        final params =
            asMap(m['parameters']) ?? asMap(topProvider?['parameters']);
        if (params != null) {
          if (aspectRatios.isEmpty) {
            aspectRatios = constraintValues(params['aspect_ratio']);
          }
          if (resolutions.isEmpty) {
            final imageRes = constraintValues(params['image_resolution']);
            final videoRes = constraintValues(params['resolution']);
            resolutions = imageRes.isNotEmpty ? imageRes : videoRes;
          }
          if (durations.isEmpty) {
            durations = durationValues(params['duration']);
          }
          if (qualities.isEmpty) {
            qualities = constraintValues(params['quality']);
          }
        }
      }
    } catch (_) {
      // Битые медиа-поля не роняют разбор записи.
    }
    return (
      aspectRatios: aspectRatios,
      resolutions: resolutions,
      durations: durations,
      qualities: qualities,
    );
  }

  // ---------- L10-voice-deadend: голоса и контракт voice ----------

  /// Голоса TTS из каталога: supported_tts_voices (основной источник,
  /// L12-routerai-voices-catalog), supported_voices/voices/voice_ids и
  /// parameters.voice.values / voice.values. supported_tts_voices: null
  /// означает, что фиксированного списка у модели нет, — тогда голоса
  /// не выдумываются, UI уходит в запасной путь (страница модели /
  /// ручной ввод). Значения только из ответа каталога — никаких
  /// шаблонов по имени модели, порядок каталога сохраняется.
  static List<String> parseVoices(Map<String, dynamic> m) {
    final out = <String>[];
    void add(Object? raw) {
      for (final s in asStrList(raw)) {
        if (s.isNotEmpty && !out.contains(s)) out.add(s);
      }
    }

    // L12-routerai-voices-catalog: supported_tts_voices — официальный
    // список голосов TTS из каталога RouterAI (добавлен провайдером
    // 2026-12-18; массив строк либо null, если фиксированного списка
    // нет). Это основной источник; остальные поля — запасные.
    add(m['supported_tts_voices']);
    add(m['supported_voices']);
    add(m['voices']);
    add(m['voice_ids']);
    add(m['supported_voice_ids']);
    final topProvider = asMap(m['top_provider']);
    final params =
        asMap(m['parameters']) ?? asMap(topProvider?['parameters']);
    if (params != null) {
      add(constraintValues(params['voice']));
    }
    final topVoice = asMap(m['voice']);
    if (topVoice != null) add(constraintValues(topVoice));
    return out;
  }

  /// Контракт voice: true — обязателен, false — необязателен, null —
  /// каталог не сообщил (не выдумываем). Читает voice_required /
  /// requires_voice / voice_optional и required/optional внутри
  /// parameters.voice.
  static bool? parseVoiceRequired(Map<String, dynamic> m) {
    for (final k in const <String>[
      'voice_required',
      'requires_voice',
      'require_voice',
      'tts_voice_required',
    ]) {
      final b = _boolOrNull(m[k]);
      if (b != null) return b;
    }
    for (final k in const <String>['voice_optional', 'optional_voice']) {
      final b = _boolOrNull(m[k]);
      if (b != null) return !b;
    }
    final topProvider = asMap(m['top_provider']);
    final params =
        asMap(m['parameters']) ?? asMap(topProvider?['parameters']);
    final voice = asMap(params?['voice']) ??
        asMap(m['voice']) ??
        asMap(topProvider?['voice']);
    if (voice != null) {
      final r = _boolOrNull(voice['required'] ?? voice['is_required']);
      if (r != null) return r;
      final o = _boolOrNull(voice['optional'] ?? voice['is_optional']);
      if (o != null) return !o;
    }
    return null;
  }

  /// Клонирование по образцу: true/false из явных полей каталога или
  /// supported_parameters ('input_references'/'voice_cloning'); null —
  /// каталог не сообщил.
  static bool? parseVoiceCloning(Map<String, dynamic> m) {
    for (final k in const <String>[
      'supports_voice_cloning',
      'voice_cloning',
      'supported_voice_cloning',
      'supports_input_references',
      'input_references_enabled',
    ]) {
      final raw = m[k];
      final b = _boolOrNull(raw);
      if (b != null) return b;
      if (raw is Map) {
        final inner = _boolOrNull(
          raw['enabled'] ?? raw['supported'] ?? raw['available'],
        );
        if (inner != null) return inner;
      }
    }
    final topProvider = asMap(m['top_provider']);
    final params =
        asMap(m['parameters']) ?? asMap(topProvider?['parameters']);
    final refs = _boolOrNull(params?['input_references']);
    if (refs != null) return refs;
    final supported = asStrList(
      m['supported_parameters'] ?? topProvider?['supported_parameters'],
    ).map((e) => e.trim().toLowerCase()).toSet();
    if (supported.contains('input_references') ||
        supported.contains('voice_cloning')) {
      return true;
    }
    return null;
  }

  static bool? _boolOrNull(Object? v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.trim().toLowerCase();
      if (s == 'true' || s == '1' || s == 'yes') return true;
      if (s == 'false' || s == '0' || s == 'no') return false;
    }
    return null;
  }

  // ---------- терпимые помощники приведения типов ----------

  static Map<String, dynamic>? asMap(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : null;

  static String? asStr(Object? v) => v is String ? v.trim() : null;

  static double? asDouble(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
    return null;
  }

  static int? asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.round();
    if (v is String) {
      final clean = v.trim();
      final direct = int.tryParse(clean);
      if (direct != null) return direct;
      final m = RegExp(r'(\d+)').firstMatch(clean);
      if (m != null) return int.tryParse(m.group(1)!);
    }
    return null;
  }

  static List<String> asStrList(Object? v) {
    if (v is! List) return const <String>[];
    return <String>[
      for (final e in v)
        if (e != null) e.toString().trim(),
    ]..removeWhere((s) => s.isEmpty);
  }

  static List<int> asIntList(Object? v) {
    if (v is! List) return const <int>[];
    final out = <int>[];
    for (final e in v) {
      final i = asInt(e);
      if (i != null) out.add(i);
    }
    return out;
  }

  /// Значения ограничения параметра: values / enum / value_labels /
  /// плоский список. Пустой список — данных нет.
  static List<String> constraintValues(Object? raw) {
    final map = asMap(raw);
    if (map != null) {
      final values = asStrList(map['values'] ?? map['enum']);
      if (values.isNotEmpty) return values;
      final labels = asMap(map['value_labels']);
      if (labels != null) {
        final out = <String>[];
        labels.forEach((k, v) {
          final s = (v ?? k).toString().trim();
          if (s.isNotEmpty) out.add(s);
        });
        if (out.isNotEmpty) return out;
      }
      return const <String>[];
    }
    return asStrList(raw);
  }

  /// Длительности: список значений (строки '4' -> int) либо диапазон
  /// min..max с шагом step, если значения не перечислены.
  static List<int> durationValues(Object? raw) {
    final map = asMap(raw);
    if (map == null) return asIntList(raw);
    final values = asIntList(map['values'] ?? map['enum']);
    if (values.isNotEmpty) return values;
    final min = asInt(map['min']);
    final max = asInt(map['max']);
    if (min == null || max == null || max < min) return const <int>[];
    final stepRaw = asInt(map['step']);
    final step = (stepRaw == null || stepRaw <= 0) ? 1 : stepRaw;
    final out = <int>[];
    for (int v = min; v <= max && out.length < 20; v += step) {
      out.add(v);
    }
    return out;
  }

  /// Первое ненулевое значение по списку ключей.
  static Object? pick(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v != null) return v;
    }
    return null;
  }
}
