// Copyright (c) 2026 Minkail. All rights reserved.

// A2-9: параметры доводятся до тела запроса ЧЕСТНО:
//  - output_format/background создаются в теле, когда модель их
//    объявляет (синхронизация выбора — из mediaParams каталога в
//    ActiveModelController; ключи больше не «мёртвые»);
//  - значение вне списка модели НЕ подменяется первым значением
//    каталога — ключ не отправляется (модель использует собственный
//    дефолт, A2-9-T-SWITCH);
//  - фоллбэк без каталога не отправляет устаревшие значения другой
//    модели (statics контроллера применяются только к той модели,
//    которая последней разрешалась контроллером);
//  - пиксельные размеры ('1024x1024') идут в 'size', а не в
//    'resolution' (A2-9-T-SIZE); тир image_size — только 1K/2K/4K/512.

import '../models/generation_schema.dart';
import '../models/model_id_normalizer.dart';
import '../models/model_identity.dart';
import '../models/model_info.dart';
import '../models/param_spec.dart';
import 'active_model_controller.dart';
import 'curated_parameter_catalog.dart';
import 'parameter_validation_exception.dart';
import 'user_param_override_store.dart';

/// Универсальные параметры генерации, собранные интерфейсом нейтрально:
/// пропорция (`aspect_ratio` формата "16:9"), длительность (`duration` — int),
/// разрешение (`resolution` — строка-тир: '720p'/'1K'/'2K'...), размер холста
/// (`size` — пиксели '1024x1024'), качество, seed (целое неотрицательное
/// число; null — не задан), формат выходного файла (`output_format`) и фон
/// (`background` — A2-9: создаются только когда модель их объявила).
class UniversalParams {
  final String? aspectRatio;
  final int? duration;
  final String? resolution;
  final String? size;
  final String? quality;

  /// M1-manual-params-seed: seed генерации; null — не задан (ключ
  /// 'seed' в payload не создаётся, дефолт не выдумывается).
  final int? seed;

  /// A2-9-T-GIF: формат выходного файла (RouterAI `output_format`,
  /// каталог: mediaParams['output_formats']); null — не задан (ключ в
  /// тело не создаётся).
  final String? outputFormat;

  /// A2-9: фон (RouterAI `background`, каталог: mediaParams['backgrounds']);
  /// null — не задан (ключ в тело не создаётся).
  final String? background;

  const UniversalParams({
    this.aspectRatio,
    this.duration,
    this.resolution,
    this.size,
    this.quality,
    this.seed,
    this.outputFormat,
    this.background,
  });

  /// Читает нейтральные параметры из сырой карты запроса (ключи
  /// [ParamKeys] и альтернативные имена ключей), подставляя выбранные в UI
  /// значения из [ActiveModelController] как фоллбэк, если поле не было
  /// передано в [raw].
  ///
  /// A2-9: фоллбэк контроллера безопасен только для той модели, которая
  /// последней разрешалась контроллером — иначе статические выборы
  /// принадлежат другой модели и в запрос не подставляются.
  factory UniversalParams.fromRaw(
    Map<String, dynamic> raw, {
    bool useControllerFallback = true,
  }) {
    final rawRatio = _aspectRatio(
      raw[ParamKeys.aspectRatio] ?? raw['aspectRatio'] ?? raw['ratio'],
    );
    final rawDuration = _int(
      raw[ParamKeys.duration] ?? raw['seconds'] ?? raw['duration_seconds'],
    );
    // A2-9-T-SIZE: пиксельный размер ('1024x1024'), пришедший под ключом
    // resolution/image_resolution, — это size, а не resolution.
    var rawResolution = _string(
      raw[ParamKeys.resolution] ?? raw['image_resolution'],
    );
    var rawSize = _string(raw[ParamKeys.size]);
    if (rawResolution != null && _isPixelSize(rawResolution)) {
      rawSize ??= rawResolution;
      rawResolution = null;
    }
    final rawQuality = _string(raw[ParamKeys.quality]);
    final rawSeed = _int(raw[ParamKeys.seed] ?? raw['seed']);

    return UniversalParams(
      aspectRatio: rawRatio ??
          (useControllerFallback
              ? _aspectRatio(ActiveModelController.selectedAspectRatio)
              : null),
      duration: rawDuration ??
          (useControllerFallback
              ? ActiveModelController.selectedDuration
              : null),
      resolution: rawResolution ??
          (useControllerFallback
              ? _string(ActiveModelController.selectedResolution)
              : null),
      size: rawSize ??
          (useControllerFallback
              ? _string(ActiveModelController.selectedSize)
              : null),
      quality: rawQuality ??
          (useControllerFallback
              ? _string(ActiveModelController.selectedQuality)
              : null),
      seed: rawSeed ??
          (useControllerFallback
              ? ActiveModelController.selectedSeed
              : null),
      outputFormat: _string(raw['output_format']) ??
          (useControllerFallback
              ? _string(ActiveModelController.selectedOutputFormat)
              : null),
      background: _string(raw['background']) ??
          (useControllerFallback
              ? _string(ActiveModelController.selectedBackground)
              : null),
    );
  }

  static String? _string(Object? v) {
    if (v == null) return null;
    final t = v.toString().trim();
    return t.isEmpty ? null : t;
  }

  static String? _aspectRatio(Object? v) {
    final s = _string(v);
    if (s == null) return null;
    // Формат "16:9", "9:16", "1:1" и т.п.
    final m = RegExp(r'^(\d+)\s*[:/]\s*(\d+)$').firstMatch(s);
    if (m != null) return '${m.group(1)}:${m.group(2)}';
    return s;
  }

  static int? _int(Object? v) {
    if (v is int) return v;
    if (v is num) return v.round();
    if (v is String) {
      final clean = v.trim();
      final direct = int.tryParse(clean);
      if (direct != null) return direct;
      final match = RegExp(r'(\d+)').firstMatch(clean);
      if (match != null) return int.tryParse(match.group(1)!);
    }
    return null;
  }

  /// A2-9-T-SIZE: пиксельный размер холста вида '1024x1024' / '768x1344'
  /// (НЕ тир разрешения '720p'/'1K').
  static bool _isPixelSize(String value) =>
      RegExp(r'^\d+\s*[x×]\s*\d+$', caseSensitive: false)
          .hasMatch(value.trim());
}

/// Нормализация параметров генерации под конкретную модель.
abstract final class ParameterTranslator {
  static bool _isVideoGenerator(ModelInfo model) =>
      model.outputModalities.contains(Modality.video) ||
      model.route == GenerationRoute.asyncJob;

  /// Приводит [rawParams] к формату payload модели [model].
  /// Возвращает новую карту; исходная не меняется.
  static Map<String, dynamic> translate(
    Map<String, dynamic> rawParams,
    ModelInfo model,
  ) {
    final isVideo = _isVideoGenerator(model);
    // A2-9: статические выборы контроллера (selected*) применяются как
    // фоллбэк только к той модели, которая последней разрешалась
    // контроллером: устаревшие значения другой модели не подставляются.
    final enriched = _enrichRawWithSelected(
      rawParams,
      isVideo: isVideo,
      useControllerFallback:
          ActiveModelController.fallbackSelectionsBelongTo(model.id),
    );
    final schema = model.generationSchema;
    if (schema == null) {
      return _normalizeRawTypes(enriched, isImage: model.isImageGenerator);
    }
    final clean = schema.sanitize(enriched);
    final result = switch (schema.payloadStyle) {
      PayloadStyle.sizeOnly => _sizeOnly(clean, schema),
      PayloadStyle.openAiSora => _sora(clean, schema),
      PayloadStyle.openRouterChatConfig => _openRouterConfig(clean),
      PayloadStyle.standardFlat => _standardFlat(clean, model),
    };
    // Если схема отфильтровала явно выбранные пользователем параметры
    // (aspect_ratio, duration, resolution, seed, output_format,
    // background), сохраняем их в корректных типах.
    if (schema.payloadStyle == PayloadStyle.standardFlat) {
      final p = UniversalParams.fromRaw(enriched);
      if (p.aspectRatio != null && !result.containsKey(ParamKeys.aspectRatio)) {
        result[ParamKeys.aspectRatio] = p.aspectRatio!;
      }
      if (p.duration != null &&
          isVideo &&
          !result.containsKey(ParamKeys.duration)) {
        result[ParamKeys.duration] = p.duration!;
      }
      if (p.resolution != null &&
          !result.containsKey(ParamKeys.resolution) &&
          !result.containsKey('image_resolution')) {
        result[ParamKeys.resolution] = p.resolution!;
      }
      if (p.seed != null && !result.containsKey(ParamKeys.seed)) {
        result[ParamKeys.seed] = p.seed!;
      }
      if (p.outputFormat != null && !result.containsKey('output_format')) {
        result['output_format'] = p.outputFormat!;
      }
      if (p.background != null && !result.containsKey('background')) {
        result['background'] = p.background!;
      }
    }
    return result;
  }

  static Map<String, dynamic> _enrichRawWithSelected(
    Map<String, dynamic> rawParams, {
    required bool isVideo,
    bool useControllerFallback = true,
  }) {
    final out = Map<String, dynamic>.of(rawParams);
    final ratio = UniversalParams._aspectRatio(
      out[ParamKeys.aspectRatio] ??
          (useControllerFallback
              ? ActiveModelController.selectedAspectRatio
              : null),
    );
    if (ratio != null) out[ParamKeys.aspectRatio] = ratio;

    final dur = UniversalParams._int(
      out[ParamKeys.duration] ??
          (isVideo && useControllerFallback
              ? ActiveModelController.selectedDuration
              : null),
    );
    if (dur != null) out[ParamKeys.duration] = dur;

    // A2-9-T-SIZE: пиксельный размер под ключом resolution — это size.
    var res = UniversalParams._string(
      out[ParamKeys.resolution] ??
          out['image_resolution'] ??
          (useControllerFallback
              ? ActiveModelController.selectedResolution
              : null),
    );
    if (res != null && UniversalParams._isPixelSize(res)) {
      out
        ..remove(ParamKeys.resolution)
        ..remove('image_resolution');
      if (!out.containsKey(ParamKeys.size)) {
        out[ParamKeys.size] = res;
      }
      res = null;
    }
    if (res != null) out[ParamKeys.resolution] = res;

    final qual = UniversalParams._string(
      out[ParamKeys.quality] ??
          (useControllerFallback
              ? ActiveModelController.selectedQuality
              : null),
    );
    if (qual != null) out[ParamKeys.quality] = qual;

    // A2-9-T-GIF: output_format/background доходят до тела, когда заданы
    // (выбор синхронизирован контроллером из каталога модели).
    final of = UniversalParams._string(
      out['output_format'] ??
          (useControllerFallback
              ? ActiveModelController.selectedOutputFormat
              : null),
    );
    if (of != null) out['output_format'] = of;

    final bg = UniversalParams._string(
      out['background'] ??
          (useControllerFallback
              ? ActiveModelController.selectedBackground
              : null),
    );
    if (bg != null) out['background'] = bg;

    // M1: seed — только явный выбор пользователя (лист параметров);
    // контроллер служит резервным источником того же выбора.
    final seed = UniversalParams._int(
      out[ParamKeys.seed] ??
          (useControllerFallback
              ? ActiveModelController.selectedSeed
              : null),
    );
    if (seed != null) out[ParamKeys.seed] = seed;
    return out;
  }

  static Map<String, dynamic> _normalizeRawTypes(
    Map<String, dynamic> params, {
    bool isImage = false,
  }) {
    final out = <String, dynamic>{};
    final p = UniversalParams.fromRaw(params);
    if (p.aspectRatio != null) out[ParamKeys.aspectRatio] = p.aspectRatio!;
    if (!isImage && p.duration != null) out[ParamKeys.duration] = p.duration!;
    if (p.resolution != null) out[ParamKeys.resolution] = p.resolution!;
    if (p.size != null) out[ParamKeys.size] = p.size!;
    if (p.quality != null) out[ParamKeys.quality] = p.quality!;
    if (p.seed != null) out[ParamKeys.seed] = p.seed!;
    if (p.outputFormat != null) out['output_format'] = p.outputFormat!;
    if (p.background != null) out['background'] = p.background!;
    return out;
  }

  // ---------- каталог параметров (приоритет user > curated) ----------

  /// V7-3 (Б2): единый поиск пользовательского override по кандидатам
  /// идентификатора модели — В ТОМ ЖЕ порядке, что и
  /// [ActiveModelController._loadUserOverride]:
  ///   1) нормализованный [ModelIdNormalizer.normalize];
  ///   2) сырой id без лишних пробелов;
  ///   3) короткий id без префикса провайдера
  ///      [ModelIdNormalizer.withoutProviderPrefix].
  static Future<ModelParameters?> _loadUserOverrideFor(
    String modelId,
    UserParamOverrideStore ov, {
    ModelIdentity? identity,
  }) async {
    final raw = modelId.trim();
    final norm = ModelIdNormalizer.normalize(raw);
    final short = ModelIdNormalizer.withoutProviderPrefix(
      norm.isNotEmpty ? norm : raw,
    );
    final candidates = <String>[
      if (norm.isNotEmpty) norm,
      if (raw.isNotEmpty) raw,
      if (short.isNotEmpty) short,
    ];
    for (final c in candidates) {
      try {
        final loaded = await ov.load(c, identity: identity);
        if (loaded != null && loaded.hasAny) return loaded;
      } catch (_) {}
    }
    return null;
  }

  static Future<ModelParameters?> resolveParams(
    String modelId,
    UserParamOverrideStore ov, {
    ModelIdentity? identity,
  }) async {
    final user = await _loadUserOverrideFor(modelId, ov, identity: identity);
    if (user != null) return user;
    return CuratedParameterCatalog.byId(modelId);
  }

  /// Тело параметров REST-запроса генерации изображения.
  ///
  /// Поля, которых нет в схеме модели ([spec]), не отправляются.
  ///
  /// A2-9-T-SWITCH: явно выбранное значение, НЕ входящее в список
  /// допустимых модели, больше не подменяется первым значением каталога —
  /// ключ не отправляется вовсе, модель использует собственный дефолт.
  /// Когда выбор не сделан (null) — отправляется первое значение каталога
  /// (это дефолт каталога, а не подмена чужого значения).
  ///
  /// A2-9-T-GIF: `output_format`/`background` создаются, когда заданы
  /// (выбор синхронизируется контроллером ТОЛЬКО из mediaParams каталога).
  ///
  /// Seed: приоритет — пользователь ([UniversalParams.seed]), фоллбэк —
  /// [ModelParameters.seed] из merged-спецификации (M2-flow); null —
  /// ключ 'seed' не создаётся, дефолт не выдумывается.
  static Map<String, dynamic> toImageBody(
    UniversalParams p,
    ModelParameters spec,
  ) {
    _validateCombination(p, spec);
    final out = <String, dynamic>{};

    final acceptsAspectRatio = !_hasConstraint(spec, 'no aspect_ratio');
    final acceptsSize = !_hasConstraint(spec, 'width/height rejected');

    if (acceptsAspectRatio && spec.aspectRatios.isNotEmpty) {
      final raw = p.aspectRatio;
      if (raw == null || spec.aspectRatios.contains(raw)) {
        out[ParamKeys.aspectRatio] = raw ?? spec.aspectRatios.first;
      }
    }

    if (acceptsSize && spec.sizes.isNotEmpty) {
      final raw = p.size;
      if (raw == null || spec.sizes.contains(raw)) {
        out[ParamKeys.size] = raw ?? spec.sizes.first;
      }
    }

    if (spec.resolutions.isNotEmpty) {
      final raw = p.resolution;
      if (raw == null || spec.resolutions.contains(raw)) {
        out[ParamKeys.resolution] = raw ?? spec.resolutions.first;
      }
    }

    _addQuality(out, p, spec);

    // A2-9-T-GIF: мёртвые ключи оживают — создаются ровно тогда, когда
    // значение задано (панелью из каталога либо явным запросом).
    if (p.outputFormat != null) out['output_format'] = p.outputFormat;
    if (p.background != null) out['background'] = p.background;

    // M2-flow-catalog-chips-and-seed-restore: seed пользователя имеет
    // приоритет; если пользователь не задал — берём seed из
    // merged-спецификации (spec.seed, слитый _mergeFieldLevel из
    // UserParamOverrideStore). Оба null — ключ не создаётся.
    final seedChoice = p.seed ?? spec.seed;
    if (seedChoice != null) {
      out[ParamKeys.seed] = seedChoice;
    }
    return out;
  }

  /// Тело параметров запроса генерации видео:
  /// `aspect_ratio` — String ("16:9"), `duration` — int, `resolution` — String.
  ///
  /// Поля, которых нет в схеме модели, не отправляются; duration берётся
  /// из `defaultValue` каталога (у Seedance это 15), а не из первого
  /// элемента списка. A2-9-T-SWITCH: явно выбранное значение вне списка
  /// модели не подменяется первым значением — ключ не отправляется.
  /// Seed: приоритет — пользователь ([UniversalParams.seed]),
  /// фоллбэк — [ModelParameters.seed] из merged-спецификации (M2-flow).
  static Map<String, dynamic> toVideoBody(
    UniversalParams p,
    ModelParameters spec,
  ) {
    _validateCombination(p, spec);
    final out = <String, dynamic>{};

    final acceptsAspectRatio = !_hasConstraint(spec, 'no aspect_ratio');
    final acceptsSize = !_hasConstraint(spec, 'width/height rejected');

    if (acceptsAspectRatio && spec.aspectRatios.isNotEmpty) {
      final raw = p.aspectRatio;
      // A2-9-T-SWITCH: чужое значение не подменяется первым значением.
      if (raw == null || spec.aspectRatios.contains(raw)) {
        out[ParamKeys.aspectRatio] = raw ?? spec.aspectRatios.first;
      }
    }

    if (acceptsSize && spec.sizes.isNotEmpty) {
      final raw = p.size;
      if (raw == null || spec.sizes.contains(raw)) {
        out[ParamKeys.size] = raw ?? spec.sizes.first;
      }
    }

    final durationRange = spec.durations;
    final defaultDuration = _defaultDuration(durationRange);
    final current = p.duration;
    final durationChoice =
        (current != null && _isDurationValid(current, durationRange))
            ? current
            : defaultDuration;
    if (durationChoice != null) {
      out[ParamKeys.duration] = durationChoice;
    }

    if (spec.resolutions.isNotEmpty) {
      final raw = p.resolution;
      if (raw == null || spec.resolutions.contains(raw)) {
        out[ParamKeys.resolution] = raw ?? spec.resolutions.first;
      }
    }

    _addQuality(out, p, spec);

    // A2-9-T-GIF: создаются только когда заданы.
    if (p.outputFormat != null) out['output_format'] = p.outputFormat;
    if (p.background != null) out['background'] = p.background;

    final seedChoice = p.seed ?? spec.seed;
    if (seedChoice != null) {
      out[ParamKeys.seed] = seedChoice;
    }
    return out;
  }

  /// Дефолт длительности из каталога: `defaultValue` (Seedance = 15),
  /// иначе первый дискретный элемент, иначе min/max.
  static int? _defaultDuration(DurationRange? range) {
    if (range == null) return null;
    final dv = range.defaultValue;
    if (dv != null) return dv;
    final disc = range.discrete;
    if (disc != null && disc.isNotEmpty) return disc.first;
    return range.min ?? range.max;
  }

  /// Допустима ли длительность [value] в диапазоне [range].
  /// `range == null` — ограничения нет, значение допустимо.
  static bool _isDurationValid(int value, DurationRange? range) {
    if (range == null) return true;
    final disc = range.discrete;
    if (disc != null && disc.isNotEmpty) return disc.contains(value);
    final min = range.min;
    final max = range.max;
    if (min != null && value < min) return false;
    if (max != null && value > max) return false;
    return true;
  }

  /// Точка входа для исполнителей: собирает и приводит параметры
  /// `aspect_ratio` (String), `duration` (int), `resolution` (String),
  /// `size` (пиксели), `seed` (int — M1), `output_format`/`background`
  /// (A2-9).
  static Future<Map<String, dynamic>> translateWithCatalog({
    required String modelId,
    required Map<String, dynamic> rawParams,
    required Map<String, dynamic> Function() fallback,
    ModelIdentity? identity,
  }) async {
    var spec = ActiveModelController.mergedParamsFor(modelId);
    if (spec != null && spec.hasAny) {
      // V7-3 (Б2): override ищется по кандидатам идентификатора
      // ([_loadUserOverrideFor]), а не только по сырому modelId.
      final user = await _loadUserOverrideFor(
        modelId,
        userParamOverrideStore,
        identity: identity,
      );
      if (user != null && user.hasAny) {
        spec = _userOverBase(user, spec);
      }
    } else {
      if (!CuratedParameterCatalog.isLoaded) {
        await CuratedParameterCatalog.load();
      }
      spec = await resolveParams(modelId, userParamOverrideStore,
          identity: identity);
    }

    final isHeuristicVid = ActiveModelController.isHeuristicVideo(modelId);
    // A2-9-heal2: фоллбэк статических выборов контроллера:
    //  - модель С каталогом-спецификацией (hasSpec == true) — прежний
    //    контракт A2-9-T-SWITCH: фоллбэк применяется только к той
    //    модели, которая последней разрешалась контроллером
    //    ([fallbackSelectionsBelongTo]);
    //  - модель БЕЗ каталога-спецификации (hasSpec == false) — фоллбэк
    //    применяется ТОЛЬКО когда контроллер ещё не разрешал НИ ОДНОЙ
    //    модели ([hasNotResolvedAnyModel]): «чужих» устаревших значений
    //    существовать не может (значения установлены панелью для
    //    текущей модели — V7-T-DUR-CHIP), а при активном резолве
    //    другой модели значения могли устареть (A2-9-T-SWITCH).
    // heal1 возвращал true безусловно (убрал spec-guard), что
    // ломало контракт A2-9-T-SWITCH для модели С каталогом
    // (CI run 48927726403: 2 упавших теста).
    final hasSpec = spec != null && spec.hasAny;
    final allowControllerFallback = hasSpec
        ? ActiveModelController.fallbackSelectionsBelongTo(modelId,
              identity: identity)
        : ActiveModelController.hasNotResolvedAnyModel;
    final p = UniversalParams.fromRaw(
      rawParams,
      useControllerFallback: allowControllerFallback,
    );

    // G2/K1-media-references: референсные изображения — ДАННЫЕ запроса,
    // а не параметр генерации: они проходят через трансляцию как есть
    // (в промежуточном формате — список URL/base64 строк; в объекты
    // MediaFileDto {type, data} их приводит [toPolzaMediaInput] при
    // сборке тела POST /v1/media). Лимит каталога контролирует слой,
    // собравший запрос (ChatScreen), поэтому здесь не обрезается.
    final refs = _referenceImagesFrom(rawParams['images']);

    if (spec == null || !spec.hasAny) {
      final fb = Map<String, dynamic>.of(fallback());
      if (p.aspectRatio != null &&
          !fb.containsKey(ParamKeys.aspectRatio) &&
          !fb.containsKey(ParamKeys.size)) {
        fb[ParamKeys.aspectRatio] = p.aspectRatio!;
      }
      // Длительность: выбранное пользователем значение ВСЕГДА доходит
      // до тела запроса и приходит int (строки '5'/'10' приводим к int).
      if (p.duration != null) {
        fb[ParamKeys.duration] = p.duration!;
      } else if (fb[ParamKeys.duration] != null) {
        final dInt = UniversalParams._int(fb[ParamKeys.duration]);
        if (dInt != null) fb[ParamKeys.duration] = dInt;
      }
      if (p.resolution != null &&
          !fb.containsKey(ParamKeys.resolution) &&
          !fb.containsKey('image_resolution')) {
        fb[ParamKeys.resolution] = p.resolution!;
      }
      if (p.size != null && !fb.containsKey(ParamKeys.size)) {
        fb[ParamKeys.size] = p.size!;
      }
      if (p.quality != null && !fb.containsKey(ParamKeys.quality)) {
        fb[ParamKeys.quality] = p.quality!;
      }
      // M1-manual-params-seed: seed задан пользователем — доходит до
      // тела запроса как int.
      if (p.seed != null && !fb.containsKey(ParamKeys.seed)) {
        fb[ParamKeys.seed] = p.seed!;
      }
      // A2-9-T-GIF: output_format/background — только когда заданы.
      if (p.outputFormat != null && !fb.containsKey('output_format')) {
        fb['output_format'] = p.outputFormat!;
      }
      if (p.background != null && !fb.containsKey('background')) {
        fb['background'] = p.background!;
      }
      if (refs != null) fb['images'] = refs;
      return fb;
    }

    final durations = spec.durations;
    final isVideo = spec.type == 'video' ||
        (durations != null && !durations.isEmpty) ||
        p.duration != null ||
        isHeuristicVid;
    final body = isVideo ? toVideoBody(p, spec) : toImageBody(p, spec);
    if (body.isEmpty) {
      final fb = Map<String, dynamic>.of(fallback());
      if (refs != null) fb['images'] = refs;
      return fb;
    }
    if (refs != null) body['images'] = refs;
    return body;
  }

  /// Тело `input` для Polza Media API (POST /v1/media).
  ///
  /// Параметры генерации лежат внутри объекта `input`. Этот метод
  /// нормализует имена и типы, но не фильтрует поля по схеме модели —
  /// фильтрация выполняется в [toImageBody]/[toVideoBody] до вызова.
  ///
  /// K1-media-references: референсные изображения передаются во входе
  /// `input.images` как список ОБЪЕКТОВ MediaFileDto вида
  /// `{"type": "url"|"base64", "data": "<URL либо base64-строка>"}` —
  /// api-reference/media/create.md (оба поля обязательны; простая строка
  /// не является валидным MediaFileDto). Тип определяется по самой строке:
  /// `http(s)://` — "url"; `data:`-URI или «голый» base64 — "base64"
  /// (дока допускает base64 как с data URI, так и без; если провайдер
  /// не поддерживает base64 напрямую, Polza сам загрузит файл в
  /// хранилище и передаст как URL). Список берётся из `translated['images']`
  /// (туда его сохраняет [translateWithCatalog]); если задан
  /// [maxReferenceImages] — список обрезается до лимита каталога.
  /// Референсов нет — ключ `images` не создаётся.
  ///
  /// A5-3-T-NO-SIZE: поле `size` в Polza Media API НЕ передаётся — в
  /// OpenAPI-схемах `ImageInputDto`/`VideoInputDto`
  /// (api-reference/media/create.md) поля `size` нет (у картинок
  /// `aspect_ratio` + `image_resolution`, у видео `resolution`), и в
  /// каталоге Polza параметра `size` нет. Просочившийся `size`
  /// (например '1024x1024') провайдер получил бы как неизвестное поле
  /// `input.size` (warning либо 400). Значение `size` остаётся только
  /// в [toImageBody]/[toVideoBody] для не-Polza REST провайдеров.
  ///
  /// M1-manual-params-seed: `seed` — легальное поле входа и
  /// ImageInputDto, и VideoInputDto (api-reference/media/create.md,
  /// тип number, «зерно генерации для воспроизводимости»). Задан
  /// пользователем — передаётся как int в `input.seed` для обоих типов;
  /// не задан — ключ `seed` не создаётся (дефолт не выдумывается).
  static Map<String, dynamic> toPolzaMediaInput(
    String prompt,
    Map<String, dynamic> translated, {
    bool isVideo = false,
    int? maxReferenceImages,
  }) {
    final out = <String, dynamic>{'prompt': prompt};
    final ratio = UniversalParams._aspectRatio(
      translated[ParamKeys.aspectRatio] ?? translated['aspect_ratio'],
    );
    if (ratio != null) out['aspect_ratio'] = ratio;

    final images = _mediaFileReferencesFrom(
      translated['images'],
      maxReferenceImages,
    );
    if (images != null) out['images'] = images;

    if (isVideo) {
      final duration = UniversalParams._int(
        translated[ParamKeys.duration] ??
            translated['seconds'] ??
            translated['duration_seconds'],
      );
      if (duration != null) out['duration'] = duration.toString();

      final resolution = UniversalParams._string(
        translated[ParamKeys.resolution],
      );
      if (resolution != null) out['resolution'] = resolution;
    } else {
      final resolution = UniversalParams._string(
        translated['image_resolution'] ?? translated[ParamKeys.resolution],
      );
      if (resolution != null && _isImageResolutionTier(resolution)) {
        out['image_resolution'] = resolution;
      }
    }

    final quality = UniversalParams._string(translated[ParamKeys.quality]);
    if (quality != null) out['quality'] = quality;

    // M1-manual-params-seed: seed легален для обоих input DTO.
    final seed = UniversalParams._int(
      translated[ParamKeys.seed] ?? translated['seed'],
    );
    if (seed != null) out['seed'] = seed;

    // A5-3-T-NO-SIZE: ключ 'size' в `input` для Polza не добавляется
    // (см. doc-комментарий выше); логика `images` не трогается — её
    // меняет K1 (resume40).

    return out;
  }

  // ---------- RouterAI (R-MEDIA-1-three-routes) ----------

  /// Плоское тело синхронной генерации изображения RouterAI
  /// (POST {base}/images; ответ синхронный: data[0].b64_json + usage.cost,
  /// задач и поллинга нет).
  ///
  /// R-MEDIA-1: у RouterAI параметры ПЛОСКИЕ в корне тела — обёртки
  /// `input` (как у Polza) нет. Референсы — `input_references` в корне
  /// тела: [{"type": "image_url", "image_url": {"url": ...}}]
  /// (у Polza — `input.images` в виде MediaFileDto; формат сверён с
  /// живым каталогом RouterAI: supported_parameters включает
  /// `input_references`). seed передаётся строго int; строки '4'
  /// нормализуются. `output_format`/`background` добавляются только
  /// если модель их объявила в translated (A2-9-T-GIF).
  static Map<String, dynamic> toRouterAiImageBody(
    String model,
    String prompt,
    Map<String, dynamic> translated, {
    int? maxReferenceImages,
  }) {
    final out = <String, dynamic>{
      'model': model,
      'prompt': prompt,
      'n': 1,
    };
    final ratio = UniversalParams._aspectRatio(
      translated[ParamKeys.aspectRatio] ?? translated['aspect_ratio'],
    );
    if (ratio != null) out['aspect_ratio'] = ratio;

    final resolution = UniversalParams._string(
      translated['image_resolution'] ?? translated[ParamKeys.resolution],
    );
    if (resolution != null) out['resolution'] = resolution;

    final size = UniversalParams._string(translated[ParamKeys.size]);
    if (size != null) out['size'] = size;

    final quality = UniversalParams._string(translated[ParamKeys.quality]);
    if (quality != null) out['quality'] = quality;

    final seed = UniversalParams._int(
      translated[ParamKeys.seed] ?? translated['seed'],
    );
    if (seed != null) out['seed'] = seed;

    final outputFormat = UniversalParams._string(translated['output_format']);
    if (outputFormat != null) out['output_format'] = outputFormat;

    final background = UniversalParams._string(translated['background']);
    if (background != null) out['background'] = background;

    final refs =
        _referenceImagesFrom(translated['images'], maxReferenceImages);
    if (refs != null) {
      out['input_references'] = <Map<String, dynamic>>[
        for (final s in refs)
          <String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{'url': s},
          },
      ];
    }
    return out;
  }

  /// Плоское тело асинхронной видео-задачи RouterAI (POST {base}/videos).
  ///
  /// Отличия от Polza (R-MEDIA-1, сверено с
  /// routerai.ru/docs/guides/overview/multimodal/video-generation):
  ///  * параметры ПЛОСКИЕ в корне тела — обёртки `input` нет;
  ///  * `duration` — СТРОГО int (Polza передаёт строкой);
  ///  * `async: true` НЕ добавляется: ответ создания — 202 Accepted
  ///    с id/status/polling_url;
  ///  * референсы — `input_references` либо `frame_images` (с
  ///    `frame_type`), НИКОГДА оба одновременно: у Seedance 2.x
  ///    смешивание даёт HTTP 400. `frame_images` используется только
  ///    когда translated содержит явный 'frame_type' (image-to-video),
  ///    иначе — reference-to-video через `input_references`.
  static Map<String, dynamic> toRouterAiVideoBody(
    String model,
    String prompt,
    Map<String, dynamic> translated, {
    int? maxReferenceImages,
  }) {
    final out = <String, dynamic>{'model': model, 'prompt': prompt};

    final duration = UniversalParams._int(
      translated[ParamKeys.duration] ??
          translated['seconds'] ??
          translated['duration_seconds'],
    );
    if (duration != null) out['duration'] = duration;

    final resolution = UniversalParams._string(
      translated[ParamKeys.resolution],
    );
    if (resolution != null) out['resolution'] = resolution;

    final ratio = UniversalParams._aspectRatio(
      translated[ParamKeys.aspectRatio] ?? translated['aspect_ratio'],
    );
    if (ratio != null) out['aspect_ratio'] = ratio;

    final size = UniversalParams._string(translated[ParamKeys.size]);
    if (size != null) out['size'] = size;

    final seed = UniversalParams._int(
      translated[ParamKeys.seed] ?? translated['seed'],
    );
    if (seed != null) out['seed'] = seed;

    final generateAudio = translated['generate_audio'];
    if (generateAudio is bool) out['generate_audio'] = generateAudio;

    final negativePrompt = UniversalParams._string(
      translated['negative_prompt'],
    );
    if (negativePrompt != null) out['negative_prompt'] = negativePrompt;

    final refs =
        _referenceImagesFrom(translated['images'], maxReferenceImages);
    if (refs != null) {
      final frameType = UniversalParams._string(translated['frame_type']);
      if (frameType != null) {
        out['frame_images'] = <Map<String, dynamic>>[
          for (final s in refs)
            <String, dynamic>{
              'type': 'image_url',
              'image_url': <String, dynamic>{'url': s},
              'frame_type': frameType,
            },
        ];
      } else {
        out['input_references'] = <Map<String, dynamic>>[
          for (final s in refs)
            <String, dynamic>{
              'type': 'image_url',
              'image_url': <String, dynamic>{'url': s},
            },
        ];
      }
    }
    return out;
  }

  /// Список референсных изображений из параметров запроса в промежуточном
  /// (строковом) формате: непустые URL либо base64/data-URI строки, не
  /// более [max] элементов при заданном лимите. null — референсов нет.
  ///
  /// Элементы-объекты MediaFileDto (`{type, data}`) тоже принимаются —
  /// из них берётся поле `data`; тип всё равно восстанавливается по
  /// самой строке в [_mediaFileReferencesFrom], потерь нет.
  static List<String>? _referenceImagesFrom(Object? raw, [int? max]) {
    if (raw is! List) return null;
    final out = <String>[];
    for (final e in raw) {
      String? s;
      if (e is Map) {
        final data = e['data'];
        if (data is String && data.trim().isNotEmpty) {
          s = data.trim();
        }
      } else if (e != null) {
        final t = e.toString().trim();
        if (t.isNotEmpty) s = t;
      }
      if (s == null) continue;
      out.add(s);
      if (max != null && max > 0 && out.length >= max) break;
    }
    return out.isEmpty ? null : out;
  }

  /// Референсы как объекты MediaFileDto для `input.images`
  /// (POST /v1/media): `{"type": "url"|"base64", "data": ...}`.
  /// null — референсов нет (тогда ключ `images` не создаётся).
  static List<Map<String, String>>? _mediaFileReferencesFrom(
    Object? raw, [
    int? max,
  ]) {
    final strings = _referenceImagesFrom(raw, max);
    if (strings == null) return null;
    return <Map<String, String>>[
      for (final s in strings) _mediaFileDto(s),
    ];
  }

  /// Один MediaFileDto: тип определяется по строке `data` —
  /// `http(s)://` → "url"; `data:`-URI или «голый» base64 → "base64"
  /// (api-reference/media/create.md: base64 допустим как с data URI,
  /// так и без; строки без префиксов считаются «голым» base64).
  static Map<String, String> _mediaFileDto(String value) {
    final t = value.trim();
    final type = (t.startsWith('http://') || t.startsWith('https://'))
        ? 'url'
        : 'base64';
    return <String, String>{'type': type, 'data': t};
  }

  /// Разрешение вида «1K»/«2K»/«4K» — это image_resolution, а не
  /// video-разрешение вида «720p»/«1080p».
  static bool _isImageResolutionTier(String value) =>
      RegExp(r'^\d+(\.\d+)?K$', caseSensitive: false)
          .hasMatch(value.trim());

  static ModelParameters _userOverBase(
    ModelParameters user,
    ModelParameters base,
  ) {
    final ud = user.durations;
    final bd = base.durations;
    final constraints = <String>[...base.constraints];
    for (final c in user.constraints) {
      if (!constraints.contains(c)) constraints.add(c);
    }
    return ModelParameters(
      aspectRatios: user.aspectRatios.isNotEmpty
          ? List<String>.of(user.aspectRatios)
          : List<String>.of(base.aspectRatios),
      durations: (ud != null && !ud.isEmpty) ? ud : bd,
      resolutions: user.resolutions.isNotEmpty
          ? List<String>.of(user.resolutions)
          : List<String>.of(base.resolutions),
      sizes: user.sizes.isNotEmpty
          ? List<String>.of(user.sizes)
          : List<String>.of(base.sizes),
      qualities: user.qualities.isNotEmpty
          ? List<String>.of(user.qualities)
          : List<String>.of(base.qualities),
      constraints: constraints,
      // M1: seed задаётся только пользователем — переживает слияние.
      seed: user.seed ?? base.seed,
      type: (user.type?.trim().isNotEmpty ?? false) ? user.type : base.type,
      confidence: 'user',
      isUserDefined: true,
    );
  }

  // ---------- правила ограничений ----------

  static bool _hasConstraint(ModelParameters spec, String needle) {
    final n = needle.toLowerCase();
    for (final c in spec.constraints) {
      if (c.toLowerCase().contains(n)) return true;
    }
    return false;
  }

  static void _validateCombination(UniversalParams p, ModelParameters spec) {
    if (!_hasConstraint(spec, '1080p only with 6s')) return;
    final res = (p.resolution ?? '').trim().toLowerCase();
    if (res != '1080p') return;
    final d = p.duration;
    if (d != null && d != 6) {
      throw const ParameterValidationException(
        'Для этой модели 1080p доступен только при длительности 6 секунд. '
        'Выберите другое разрешение либо длительность 6 с.',
      );
    }
  }

  /// Качество: только если модель его перечисляет.
  ///
  /// A2-9-T-SWITCH: явно выбранное значение вне списка модели НЕ
  /// подменяется первым значением каталога — ключ не отправляется
  /// (модель использует собственный дефолт). Когда выбор не сделан —
  /// отправляется первое значение каталога (дефолт каталога).
  static void _addQuality(
    Map<String, dynamic> out,
    UniversalParams p,
    ModelParameters spec,
  ) {
    if (spec.qualities.isEmpty) return;
    final raw = p.quality;
    if (raw == null || spec.qualities.contains(raw)) {
      out[ParamKeys.quality] = raw ?? spec.qualities.first;
    }
  }

  // ---------- стили payload (прежний путь по GenerationSchema) ----------

  static Map<String, dynamic> _sizeOnly(
    Map<String, dynamic> params,
    GenerationSchema schema,
  ) {
    final size = _resolveSize(params, schema);
    return <String, dynamic>{
      if (size.isNotEmpty) ParamKeys.size: size,
    };
  }

  static Map<String, dynamic> _sora(
    Map<String, dynamic> params,
    GenerationSchema schema,
  ) {
    final out = <String, dynamic>{};
    final size = _resolveSize(params, schema);
    if (size.isNotEmpty) out[ParamKeys.size] = size;
    final seconds = _asInt(params[ParamKeys.duration]);
    if (seconds != null) out['seconds'] = seconds;
    return out;
  }

  static Map<String, dynamic> _openRouterConfig(Map<String, dynamic> params) {
    final cfg = <String, dynamic>{};
    void take(String key) {
      final v = params[key];
      if (v is String && v.trim().isNotEmpty) {
        cfg[key] = v.trim();
      } else if (v is int) {
        cfg[key] = v;
      }
    }

    take(ParamKeys.aspectRatio);
    take(ParamKeys.quality);
    take(ParamKeys.size);
    return <String, dynamic>{'image_config': cfg};
  }

  static Map<String, dynamic> _standardFlat(
    Map<String, dynamic> params,
    ModelInfo model,
  ) {
    final out = <String, dynamic>{};
    final ratio = UniversalParams._aspectRatio(params[ParamKeys.aspectRatio]);
    if (ratio != null && ratio.isNotEmpty) {
      out[ParamKeys.aspectRatio] = ratio;
    }
    final duration = _asInt(params[ParamKeys.duration]);
    if (duration != null) out[ParamKeys.duration] = duration;
    final resolution = params[ParamKeys.resolution];
    if (resolution is String && resolution.trim().isNotEmpty) {
      final key =
          model.isImageGenerator ? 'image_resolution' : ParamKeys.resolution;
      out[key] = resolution.trim();
    }
    // M1: seed проходит как есть (int) в плоском стиле payload.
    final seed = _asInt(params[ParamKeys.seed]);
    if (seed != null) out[ParamKeys.seed] = seed;
    return out;
  }

  // ---------- помощники ----------

  static String _resolveSize(
    Map<String, dynamic> params,
    GenerationSchema schema,
  ) {
    final ratio = params[ParamKeys.aspectRatio];
    if (ratio is String && ratio.trim().isNotEmpty) {
      final spec = _specFor(schema, ParamKeys.aspectRatio);
      final opt = _optionOf(spec, ratio.trim());
      if (opt != null) {
        final mapped = opt.mappedSize?.trim();
        if (mapped != null && mapped.isNotEmpty) return mapped;
        return opt.value;
      }
    }
    final size = params[ParamKeys.size];
    if (size is String && size.trim().isNotEmpty) return size.trim();
    return '';
  }

  static ParamSpec? _specFor(GenerationSchema schema, String key) {
    for (final s in schema.specs) {
      if (s.key == key) return s;
    }
    return null;
  }

  static ParamOption? _optionOf(ParamSpec? spec, String value) {
    if (spec == null) return null;
    for (final o in spec.options) {
      if (o.value == value) return o;
    }
    return null;
  }

  static int? _asInt(Object? value) => UniversalParams._int(value);
}
