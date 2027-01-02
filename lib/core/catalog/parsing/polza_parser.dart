// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import '../catalog_entry.dart';
import 'reasoning_levels.dart';

/// Терпимый парсер каталога моделей Polza (GET {baseUrl}/models).
///
/// Разбирает известные поля формата Polza:
///  - type, context_length, max_completion_tokens;
///  - architecture.input_modalities — входные модальности записи
///    (ModelArchitecturePresenter, api-reference/models/list.md);
///    фоллбэк — корневые `input_modalities` / `modalities`. Значения
///    сохраняются как есть (каталог — источник правды), дубли убираются;
///  - reasoning: supported_efforts / default_effort / mandatory — из
///    записи модели (`reasoning`), из `top_provider.reasoning`, из
///    `parameters.reasoning`, а также из `capabilities.reasoning_effort`
///    (поле `values`) top_provider и каждого провайдера из `providers[]`;
///  - supported_parameters (наличие 'reasoning'/'reasoning_effort');
///  - top_provider.capabilities.tools.status == 'supported' — явное
///    заявление каталога о поддержке вызова инструментов
///    (TopProviderPresenter, api-reference/models/list.md);
///  - top_provider.pricing — цены за миллион токенов (prompt_per_million,
///    completion_per_million ...);
///  - parameters — медиа-поля: aspect_ratio, image_resolution/resolution,
///    duration (строки вида '4' приводятся к int), quality, images.max.
///
/// Куда кладутся данные:
///  - прямые поля CatalogEntry: modalities (architecture.input_modalities),
///    aspectRatios (parameters.aspect_ratio.values),
///    resolutions (parameters.image_resolution.values /
///    parameters.resolution.values), durations (parameters.duration.values),
///    qualities (parameters.quality.values), maxReferenceImages
///    (parameters.images.max);
///  - mediaParams (Stage 2c-1; ТОЛЬКО ненулевые значения — если поле
///    отсутствует либо null, ключ в карту НЕ добавляется):
///    'pricing_tiers' (Map<String, double> из top_provider.pricing.tiers),
///    'images_min' (int из parameters.images.min),
///    'images_max' (int из parameters.images.max),
///    'prompt_max_length' (int из parameters.prompt.max_length),
///    'output_formats' (List<String> из parameters.output_format).
///
/// Уровни размышлений НЕ подставляются «всем моделям одинаково»: если
/// провайдер не перечислил уровни (в том числе reasoning:true без списка
/// либо только default_effort), парсер возвращает unknown=true, чтобы
/// резолвер модели использовал собственные источники, а не выдуманный
/// набор уровней. Список уровней даёт ТОЛЬКО каталог.
///
/// Битые значения приводятся к null/пустым спискам, разбор одной записи
/// никогда не роняет остальные. Запись без идентификатора отбрасывается.
abstract final class PolzaParser {
  /// Типы моделей, известные каталогу.
  static const Set<String> knownTypes = <String>{
    'chat', 'image', 'video', 'tts', 'stt', 'embedding', 'music',
    'classification',
  };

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

    final typeRaw = (asStr(m['type']) ?? '').toLowerCase();
    final type = knownTypes.contains(typeRaw) ? typeRaw : '';

    final contextLength = asInt(pick(m, const <String>[
      'context_length', 'contextLength', 'context_window',
    ])) ?? asInt(pick(topProvider ?? const <String, dynamic>{}, const <String>[
      'context_length', 'contextLength', 'context_window',
    ]));
    final maxOut = asInt(pick(m, const <String>[
      'max_completion_tokens', 'maxCompletionTokens', 'max_output_tokens',
    ])) ?? asInt(pick(topProvider ?? const <String, dynamic>{}, const <String>[
      'max_completion_tokens', 'maxCompletionTokens', 'max_output_tokens',
    ]));
    final supportedParams = asStrList(
      m['supported_parameters'] ?? topProvider?['supported_parameters'],
    );

    // Модальности входа: архитектура записи — основной источник
    // (ModelArchitecturePresenter.input_modalities). Фоллбэки — корневые
    // `input_modalities` и `modalities` (форма других провайдеров).
    //
    // A5-heal1 (CI 46283463812): список обязан быть РАСТУЩИМ — asStrList
    // возвращает const <String>[] для значений не-List (архитектуры у
    // записи может не быть), и addAll на неизменяемом списке бросает
    // «Cannot add to an unmodifiable list». Копируем через spread.
    final arch = asMap(m['architecture']);
    final modalities = <String>[...asStrList(arch?['input_modalities'])];
    if (modalities.isEmpty) modalities.addAll(asStrList(m['input_modalities']));
    if (modalities.isEmpty) modalities.addAll(asStrList(m['modalities']));

    final (reasoning, reasoningUnknown) =
        parseReasoning(m, topProvider, supportedParams);

    final media = parseMediaParams(m, topProvider);

    bool? supportsTools;
    if (supportedParams.isNotEmpty) {
      supportsTools = supportedParams.contains('tools') ||
          supportedParams.contains('function_calling');
    }
    // Каталог заявляет поддержку инструментов ещё и через
    // top_provider.capabilities.tools.status. Явное 'supported' —
    // источник правды каталога: поддержка подтверждена, даже если имя
    // параметра не попало в supported_parameters.
    final toolsStatus = (asStr(
              asMap(asMap(topProvider?['capabilities'])?['tools'])?['status'],
            ) ??
            '')
        .toLowerCase();
    if (toolsStatus == 'supported') {
      supportsTools = true;
    }

    final (priceIn, priceOut, currency) = parsePrice(m, topProvider);

    // Цены по разрешению (top_provider.pricing.tiers) — опциональное поле
    // mediaParams: если tiers нет, карта пуста и поле не добавляется.
    final pricingTiers = parsePricingTiers(topProvider);
    // Stage 2c-1: images.min/max и prompt.max_length из
    // top_provider.parameters (фоллбэк — parameters самой записи, как
    // читает parseMediaParams). Значение null — ключ не добавляется.
    // L13: parameters могут лежать в корне и в top_provider по-разному
    // (voice только в одном из них) — сливаем, top_provider приоритетнее,
    // а не берём первый не-null блок целиком.
    final rootParams = asMap(m['parameters']);
    final topParams = asMap(topProvider?['parameters']);
    final paramsMap = (rootParams == null && topParams == null)
        ? null
        : <String, dynamic>{...?rootParams, ...?topParams};
    final imagesMap = paramsMap == null ? null : asMap(paramsMap['images']);
    final promptMap = paramsMap == null ? null : asMap(paramsMap['prompt']);
    final imagesMin = imagesMap == null ? null : asInt(imagesMap['min']);
    final imagesMax = imagesMap == null ? null : asInt(imagesMap['max']);
    final promptMaxLength =
        promptMap == null ? null : asInt(promptMap['max_length']);
    final outputFormats = paramsMap == null
        ? const <String>[]
        : constraintValues(paramsMap['output_format']);
    // L12-polza-tts-catalog: TTS-параметры каталога как есть. Язык,
    // формат и цена за символы существуют ТОЛЬКО там, где их дал
    // каталог (Eleven/MiniMax — language_code + response_format;
    // Gemini/MAI/Deepgram — ни того, ни другого). Отсутствующий
    // параметр ключ НЕ создаёт: приложение не изобретает MP3/WAV и
    // не приписывает модели языки.
    final isTts = type == 'tts';
    final ttsVoices = isTts && paramsMap != null
        ? constraintValues(paramsMap['voice'])
        : const <String>[];
    final ttsVoiceDefault = isTts && paramsMap != null
        ? asStr(asMap(paramsMap['voice'])?['default'])
        : null;
    final languageCodes = isTts && paramsMap != null
        ? constraintValues(paramsMap['language_code'])
        : const <String>[];
    final languageCodeDefault = isTts && paramsMap != null
        ? asStr(asMap(paramsMap['language_code'])?['default'])
        : null;
    final responseFormats = isTts && paramsMap != null
        ? constraintValues(paramsMap['response_format'])
        : const <String>[];
    final responseFormatDefault = isTts && paramsMap != null
        ? asStr(asMap(paramsMap['response_format'])?['default'])
        : null;
    // Цена озвучки за миллион символов (top_provider.pricing, как в
    // живом каталоге; фоллбэк — pricing самой записи). Токенная цена
    // Gemini сюда не попадает: tts-оценку для неё не выдумываем.
    double? ttsPerMillionChars;
    String? ttsCurrency;
    if (isTts) {
      for (final spot in <Map<String, dynamic>?>[topProvider, m]) {
        final pricing = asMap(spot?['pricing']);
        if (pricing == null) continue;
        ttsPerMillionChars =
            asDouble(pricing['tts_per_million_characters']);
        if (ttsPerMillionChars != null) {
          ttsCurrency = asStr(pricing['currency']);
          break;
        }
      }
    }
    final mediaParams = <String, dynamic>{
      if (pricingTiers.isNotEmpty) 'pricing_tiers': pricingTiers,
      if (imagesMin != null) 'images_min': imagesMin,
      if (imagesMax != null) 'images_max': imagesMax,
      if (promptMaxLength != null) 'prompt_max_length': promptMaxLength,
      if (outputFormats.isNotEmpty) 'output_formats': outputFormats,
      if (ttsVoices.isNotEmpty) 'voices': ttsVoices,
      if (ttsVoiceDefault != null && ttsVoiceDefault.isNotEmpty)
        'voice_default': ttsVoiceDefault,
      if (languageCodes.isNotEmpty) 'language_codes': languageCodes,
      if (languageCodeDefault != null && languageCodeDefault.isNotEmpty)
        'language_code_default': languageCodeDefault,
      if (responseFormats.isNotEmpty) 'response_formats': responseFormats,
      if (responseFormatDefault != null &&
          responseFormatDefault.isNotEmpty)
        'response_format_default': responseFormatDefault,
      if (ttsPerMillionChars != null)
        'tts_per_million_characters': ttsPerMillionChars,
      if (ttsPerMillionChars != null && ttsCurrency != null)
        'tts_currency': ttsCurrency,
    };

    return CatalogEntry(
      connectionId: connectionId,
      id: id,
      name: name,
      type: type,
      modalities: modalities,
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
      maxReferenceImages: media.maxImages,
      mediaParams: mediaParams,
      priceIn: priceIn,
      priceOut: priceOut,
      currency: currency,
      capabilitiesSource: CatalogSources.connection,
      priceSource: (priceIn != null || priceOut != null)
          ? CatalogSources.connection
          : null,
    );
  }

  /// Reasoning: m['reasoning'], m['top_provider']['reasoning'],
  /// m['parameters']['reasoning'], а также уровни из
  /// `capabilities.reasoning_effort.values` (top_provider и providers[]).
  ///
  /// Возвращает (reasoning, unknown):
  ///  - reasoning != null — каталог перечислил уровни (supported_efforts /
  ///    capabilities); уровни сохраняются в исходном порядке каталога;
  ///  - unknown = true — уровни у провайдера неизвестны либо не перечислены
  ///    (в том числе reasoning:true без списка, только default_effort без
  ///    перечня, только имя параметра в supported_parameters): подставлять
  ///    одинаковый набор всем моделям нельзя, резолвер разберётся сам;
  ///  - unknown = false, reasoning = null — провайдер явно заявил, что
  ///    reasoning не поддерживается.
  static (CatalogReasoning?, bool) parseReasoning(
    Map<String, dynamic> m,
    Map<String, dynamic>? topProvider,
    List<String> supportedParams,
  ) {
    final tpRaw = topProvider?['reasoning'];
    final modelRaw = m['reasoning'];
    final paramsMap =
        asMap(topProvider?['parameters']) ?? asMap(m['parameters']);
    final paramReasoning =
        paramsMap == null ? null : asMap(paramsMap['reasoning']);

    final tpReasoning = asMap(tpRaw);
    final modelReasoning = asMap(modelRaw);
    final marker = tpRaw == true || modelRaw == true;

    // Уровни собираем из ВСЕХ источников сразу: модель, top_provider,
    // parameters, capabilities провайдера и плоские списки записи.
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

    // H3-reasoning-catalog: уровней нет — уровней НЕ создаём, даже если
    // провайдер назвал только default_effort. Один уровень «из воздуха» —
    // это не перечень каталога: капсула «Мышление» останется неактивной.
    final declared = modelReasoning != null ||
        tpReasoning != null ||
        paramReasoning != null ||
        marker;
    if (declared) {
      // Провайдер заявил reasoning, но уровни не перечислил: данные
      // неизвестны — одинаковый набор уровней всем моделям не подставляем.
      return (null, true);
    }
    if (supportedParams.contains('reasoning') ||
        supportedParams.contains('reasoning_effort')) {
      // Reasoning в supported_parameters есть, конкретных уровней нет.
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

  /// Цены ТОЛЬКО в известных формах. Возвращает (in, out, currency).
  static (double?, double?, String?) parsePrice(
    Map<String, dynamic> m,
    Map<String, dynamic>? topProvider,
  ) {
    final spots = <Map<String, dynamic>>[
      m,
      if (topProvider != null) topProvider,
    ];
    // Стороны собираются независимо из всех мест записи (корень и
    // top_provider, явные цены за миллион и цены за токен): раньше
    // ранний return терял выход, если вход нашёлся в другом месте
    // (вечер 2026-12-31: «цена за выход не везде»).
    double? priceIn;
    double? priceOut;
    String? currency;
    for (final spot in spots) {
      final pricing = asMap(spot['pricing']);
      priceIn ??= asDouble(pick(spot, const <String>[
            'prompt_per_million', 'input_per_million',
            'prompt_per_1m', 'input_per_1m',
          ])) ??
          (pricing == null
              ? null
              : asDouble(pick(pricing, const <String>[
                  'prompt_per_million', 'input_per_million',
                  'prompt_per_1m', 'input_per_1m',
                ])));
      priceOut ??= asDouble(pick(spot, const <String>[
            'completion_per_million', 'output_per_million',
            'completion_per_1m', 'output_per_1m',
          ])) ??
          (pricing == null
              ? null
              : asDouble(pick(pricing, const <String>[
                  'completion_per_million', 'output_per_million',
                  'completion_per_1m', 'output_per_1m',
                ])));
      currency ??= asStr(pick(spot, const <String>['currency'])) ??
          (pricing == null ? null : asStr(pricing['currency']));
    }
    if (priceIn == null || priceOut == null) {
      // Цены за один токен — переводятся в цену за миллион.
      for (final spot in spots) {
        final pricing = asMap(spot['pricing']);
        if (pricing == null) continue;
        double? scale(double? v) =>
            v == null ? null : (v < 0.01 ? v * 1000000 : v);
        priceIn ??=
            scale(asDouble(pricing['prompt'] ?? pricing['input']));
        priceOut ??= scale(
            asDouble(pricing['completion'] ?? pricing['output']));
        currency ??= asStr(pricing['currency']);
      }
    }
    if (priceIn != null || priceOut != null) {
      return (priceIn, priceOut, currency ?? 'USD');
    }
    return (null, null, null);
  }

  /// Цены по разрешению из top_provider.pricing.tiers:
  /// [{"conditions": ["image_resolution=1K"], "cost_rub": "0.05"}]
  /// -> {'1K': 0.05}. Пустая карта — tiers нет либо не разобрались.
  static Map<String, double> parsePricingTiers(
    Map<String, dynamic>? topProvider,
  ) {
    final out = <String, double>{};
    final pricing = asMap(topProvider?['pricing']);
    final tiers = pricing?['tiers'];
    if (tiers is! List) return out;
    for (final t in tiers) {
      if (t is! Map) continue;
      final cost = asDouble(t['cost_rub']);
      if (cost == null) continue;
      final conditions = t['conditions'];
      if (conditions is! List) continue;
      for (final c in conditions) {
        if (c == null) continue;
        final s = c.toString().trim();
        if (s.isEmpty) continue;
        final eq = s.indexOf('=');
        final key = eq >= 0 ? s.substring(eq + 1).trim() : s;
        if (key.isNotEmpty && !out.containsKey(key)) out[key] = cost;
      }
    }
    return out;
  }

  /// Медиа-параметры записи: пропорции, разрешения, длительности
  /// (строки Polza вида '4' приводятся к int), качества и лимит
  /// референсных изображений. Ищет как в top_provider.parameters,
  /// так и в m.parameters.
  static ({
    List<String> aspectRatios,
    List<String> resolutions,
    List<int> durations,
    List<String> qualities,
    int? maxImages,
  }) parseMediaParams(
    Map<String, dynamic> m, [
    Map<String, dynamic>? topProvider,
  ]) {
    var aspectRatios = const <String>[];
    var imageResolutions = const <String>[];
    var videoResolutions = const <String>[];
    var durations = const <int>[];
    var qualities = const <String>[];
    int? maxImages;
    try {
      final tpParams = asMap(topProvider?['parameters']);
      final mParams = asMap(m['parameters']);
      final paramsList = <Map<String, dynamic>>[
        if (tpParams != null) tpParams,
        if (mParams != null) mParams,
      ];
      for (final params in paramsList) {
        if (aspectRatios.isEmpty) {
          aspectRatios = constraintValues(params['aspect_ratio']);
        }
        if (imageResolutions.isEmpty) {
          imageResolutions = constraintValues(params['image_resolution']);
        }
        if (videoResolutions.isEmpty) {
          videoResolutions = constraintValues(params['resolution']);
        }
        if (durations.isEmpty) {
          durations = durationValues(params['duration']);
        }
        if (qualities.isEmpty) {
          qualities = constraintValues(params['quality']);
        }
        maxImages ??= asInt(asMap(params['images'])?['max']);
      }
      // Формат RouterAI: плоские списки на верхнем уровне записи,
      // если блок parameters не дал данных.
      if (aspectRatios.isEmpty) {
        aspectRatios = asStrList(
          m['supported_aspect_ratios'] ??
              topProvider?['supported_aspect_ratios'],
        );
      }
      if (imageResolutions.isEmpty && videoResolutions.isEmpty) {
        final flat = asStrList(
          m['supported_resolutions'] ??
              topProvider?['supported_resolutions'] ??
              m['supported_image_sizes'],
        );
        imageResolutions = flat;
        videoResolutions = flat;
      }
      if (durations.isEmpty) {
        durations = asIntList(
          m['supported_durations'] ?? topProvider?['supported_durations'],
        );
      }
      if (qualities.isEmpty) {
        qualities = asStrList(
          m['supported_qualities'] ?? topProvider?['supported_qualities'],
        );
      }
    } catch (_) {
      // Битые медиа-поля не роняют разбор записи.
    }

    // Разрешения: для видео приоритет у `resolution` (720p/1080p),
    // для картинок — у `image_resolution` (0.5K/1K/2K/4K).
    final type = (asStr(m['type']) ?? '').toLowerCase();
    final resolutions = <String>[];
    void addRes(String v) {
      final t = v.trim();
      if (t.isEmpty) return;
      if (!resolutions.contains(t)) resolutions.add(t);
    }
    if (type == 'video') {
      for (final v in videoResolutions) {
        addRes(v);
      }
      for (final v in imageResolutions) {
        addRes(v);
      }
    } else {
      for (final v in imageResolutions) {
        addRes(v);
      }
      for (final v in videoResolutions) {
        addRes(v);
      }
    }

    return (
      aspectRatios: aspectRatios,
      resolutions: resolutions,
      durations: durations,
      qualities: qualities,
      maxImages: maxImages,
    );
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
