// Copyright (c) 2026 Minkail. All rights reserved.

// ignore: unused_import
import '../providers/heuristic_rules.dart';
import '../utils/currency_format.dart';
import 'model_info.dart';

/// Предварительная оценка стоимости одного запроса.
///
/// [estimatedUsd] сохраняет прежнее имя для совместимости. Сумма выражена
/// в [currency], а не обязательно в долларах.
class CostEstimate {
  final double? estimatedUsd;
  final String unitLabel;
  final bool isKnown;
  final String formatted;
  final String currency;

  const CostEstimate({
    required this.estimatedUsd,
    required this.unitLabel,
    required this.isKnown,
    required this.formatted,
    this.currency = 'USD',
  });

  static const CostEstimate unknown = CostEstimate(
    estimatedUsd: null,
    unitLabel: '',
    isKnown: false,
    formatted: '',
    currency: '',
  );
}

class _PriceTier {
  final double? amount;
  final String? currency;
  final String? unit;
  final String? resolution;
  final bool? hasVideo;
  final bool valid;

  const _PriceTier({
    required this.amount,
    required this.currency,
    required this.unit,
    required this.resolution,
    required this.hasVideo,
    required this.valid,
  });
}

/// Консервативный оценщик по сырым ценам каталога.
///
/// Условия, которых этот контракт не умеет проверить, делают оценку
/// недоступной.
///
/// Понимает схему ModelPricingPresenter каталога Polza:
/// - вложенный список `tiers` (наследуя `unit`/`unitParam`/`currency`
///   с верхнего уровня `pricing`);
/// - цену тира под ключом `cost_rub` (валюта RUB по умолчанию, даже если
///   поле `currency` не передано — все цены Polza в рублях);
/// - условия `conditions` в виде списка строк `key=value`
///   (например `["image_resolution=1K"]`, `["resolution=720p"]`,
///   `["has_video=true"]`).
///
/// Понимает схему каталога RouterAI (R-COST-1):
/// - массивы `image_pricing_raw` / `video_pricing_raw` из mediaParams:
///   записи вида `{"unit": "image", "variant": null|"<вариант>", "price": N}`
///   без поля `currency` — валюта по умолчанию 'RUB' (все цены RouterAI
///   в рублях). `variant: null` — базовый тариф (дефолтное разрешение 1K),
///   строковый вариант ("2k", "4k", "720p", "1080p") сопоставляется
///   с выбранным разрешением регистронезависимо;
/// - плоские медиа-ключи `pricing.image_output` / `pricing.seconds`
///   используются ТОЛЬКО при подтверждённой единице из `pricing_units`:
///   `image_output == "image"` — фиксированная цена картинки;
///   `"token"` / `"megapixel"` — заранее вычислимой суммы нет, оценка
///   честно неизвестна; `seconds == "second"` — минимальная цена секунды,
///   умножается на длительность («от ≈ X ₽ за запрос»).
///
/// При наличии одновременно model- и top-provider цен приоритет у
/// top_provider: в каталоге Polza `top_provider.pricing` — основной
/// источник цены `PublicModelPresenter`, поэтому используется
/// `providerPrices ?? modelPrices`, а не отказ от оценки.
///
/// Сырые цены передаются ЯВНО ([modelPricingRaw]/[providerPricingRaw]);
/// поиск тех же ключей внутри mediaParams остаётся запасным каналом,
/// пока не проверены все остальные потребители (R6, п.8).
abstract final class CostEstimator {
  static CostEstimate estimate({
    required String modelId,
    String prompt = '',
    Pricing? pricing,
    Map<String, dynamic>? mediaParams,
    Object? modelPricingRaw,
    Object? providerPricingRaw,
    String? resolution,
    int? durationSeconds,
    bool? hasVideo,
  }) {
    final media = mediaParams;
    if (media == null &&
        modelPricingRaw == null &&
        providerPricingRaw == null) {
      return CostEstimate.unknown;
    }

    // L12-polza-tts-catalog: цена озвучки за миллион символов
    // (Polza Eleven/MiniMax/MAI/Deepgram) × символы текста. Токенная
    // цена (Gemini) такой оценки не даёт — честно unknown дальше.
    final ttsEstimate = _estimateTtsCharacters(media, prompt);
    if (ttsEstimate != null) return ttsEstimate;

    // R-COST-1: медиа-цены RouterAI (image_pricing_raw / video_pricing_raw
    // из mediaParams) — приоритетный источник для медиа-моделей.
    final mediaEstimate = _estimateRouterAiMedia(
      media,
      resolution: resolution,
      durationSeconds: durationSeconds,
      hasVideo: hasVideo,
    );
    if (mediaEstimate != null) return mediaEstimate;

    final modelPrices = modelPricingRaw ?? media?['model_pricing_raw'];
    final providerPrices =
        providerPricingRaw ?? media?['top_provider_pricing_raw'];
    // top_provider — приоритетный источник цены каталога. Раньше при
    // наличии обоих блоков (catalog_parsing сохраняет и model_pricing_raw,
    // и top_provider_pricing_raw) оценка всегда падала в unknown.
    final raw = providerPrices ?? modelPrices;
    if (raw == null) {
      // R-COST-1(в): RouterAI хранит плоские медиа-ключи
      // (image_output, seconds) в mediaParams['pricing_raw'] —
      // используются только при подтверждённой единице pricing_units.
      final flatFromMedia = _estimateFlatMediaPrice(
        media?['pricing_raw'],
        media?['pricing_units'],
        durationSeconds: durationSeconds,
      );
      return flatFromMedia ?? CostEstimate.unknown;
    }

    // R-COST-1(в): плоские медиа-ключи pricing используются только
    // при подтверждённой единице из pricing_units.
    final flat = _estimateFlatMediaPrice(
      raw,
      media?['pricing_units'],
      durationSeconds: durationSeconds,
    );
    if (flat != null) return flat;

    final tiers = <_PriceTier>[];
    if (!_collectTiers(raw, tiers) || tiers.isEmpty) {
      return CostEstimate.unknown;
    }

    // Каталог-дефолт разрешения: когда пользователь не задал явное
    // значение, фактический тариф определяется дефолтом каталога
    // (catalog_parsing сохраняет его как `resolution_default`).
    final selectedResolution = _nonEmptyString(resolution) ??
        _nonEmptyString(media?['resolution_default']);
    final applicable = <_PriceTier>[];

    for (final tier in tiers) {
      final tierResolution = tier.resolution;
      if (tierResolution != null && selectedResolution != null) {
        if (tierResolution.toLowerCase() !=
            selectedResolution.toLowerCase()) {
          continue;
        }
      }
      if (tier.hasVideo != null && hasVideo != null) {
        if (tier.hasVideo != hasVideo) continue;
      }

      // Неизвестное условие может менять выбранный тариф.
      if (!tier.valid ||
          (tierResolution != null && selectedResolution == null) ||
          (tier.hasVideo != null && hasVideo == null)) {
        return CostEstimate.unknown;
      }
      applicable.add(tier);
    }

    // Даже одинаковые значения не доказывают, что это один тариф.
    if (applicable.length != 1) return CostEstimate.unknown;

    final tier = applicable.single;
    final amount = tier.amount;
    final currency = tier.currency;
    final unit = tier.unit;
    if (amount == null ||
        !amount.isFinite ||
        amount < 0 ||
        currency == null ||
        unit == null) {
      return CostEstimate.unknown;
    }

    final double total;
    final String label;
    switch (unit) {
      case 'second':
        if (durationSeconds == null || durationSeconds <= 0) {
          return CostEstimate.unknown;
        }
        total = amount * durationSeconds;
        label = 'за запрос';
      case 'image':
        total = amount;
        label = 'за изображение';
      case 'request':
        total = amount;
        label = 'за запрос';
      default:
        return CostEstimate.unknown;
    }

    if (!total.isFinite) return CostEstimate.unknown;
    return CostEstimate(
      estimatedUsd: total,
      unitLabel: label,
      isKnown: true,
      formatted: '≈ ${_formatMoney(total, currency)} $label',
      currency: currency,
    );
  }

  /// Оценка озвучки по `tts_per_million_characters`: плоский ключ
  /// mediaParams (парсер Polza) либо сырые блоки цен каталога.
  /// null — такой цены нет либо текст пуст.
  static CostEstimate? _estimateTtsCharacters(
    Map<String, dynamic>? media,
    String prompt,
  ) {
    if (media == null) return null;
    final chars = prompt.runes.length;
    if (chars <= 0) return null;
    double? price;
    var currency = '';
    final flat = media['tts_per_million_characters'];
    if (flat is num) price = flat.toDouble();
    if (flat is String) price = double.tryParse(flat.trim());
    if (price != null) {
      currency = (media['tts_currency'] ?? '').toString().trim();
    } else {
      for (final key in const <String>[
        'top_provider_pricing_raw',
        'model_pricing_raw',
        'pricing_raw',
      ]) {
        final pricing = media[key];
        if (pricing is! Map) continue;
        final raw = pricing['tts_per_million_characters'];
        price = raw is num
            ? raw.toDouble()
            : (raw is String ? double.tryParse(raw.trim()) : null);
        if (price != null) {
          currency = (pricing['currency'] ?? '').toString().trim();
          break;
        }
      }
    }
    if (price == null || !price.isFinite || price < 0) return null;
    final total = price * chars / 1000000;
    if (!total.isFinite) return null;
    final cur = currency.isEmpty ? 'RUB' : currency.toUpperCase();
    return CostEstimate(
      estimatedUsd: total,
      unitLabel: 'за запрос',
      isKnown: true,
      formatted: '≈ ${_formatMoney(total, cur)} за запрос',
      currency: cur,
    );
  }

  /// R-COST-1: оценка по медиа-ценам RouterAI из mediaParams
  /// (`image_pricing_raw` / `video_pricing_raw`). Возвращает null, если
  /// этих источников в mediaParams нет либо все их тиры непонятны
  /// (например, цена за токен без количества токенов) — тогда путь
  /// переходит к остальным источникам цен.
  static CostEstimate? _estimateRouterAiMedia(
    Map<String, dynamic>? media, {
    required String? resolution,
    required int? durationSeconds,
    required bool? hasVideo,
  }) {
    if (media == null) return null;
    final imageRaw = media['image_pricing_raw'];
    final videoRaw = media['video_pricing_raw'];
    if (imageRaw is! List && videoRaw is! List) return null;

    final imageTiers = <_PriceTier>[];
    if (imageRaw is List) {
      for (final item in imageRaw) {
        final tier = _parseMediaPriceTier(item, defaultUnit: 'image');
        if (tier != null) imageTiers.add(tier);
      }
    }
    final videoTiers = <_PriceTier>[];
    if (videoRaw is List) {
      // Массив video_pricing без явной единицы НЕ трактуется как цена
      // за секунду: у части видеомоделей цена за токен — ложная
      // оценка «за секунду» недопустима.
      for (final item in videoRaw) {
        final tier = _parseMediaPriceTier(item, defaultUnit: null);
        if (tier != null) videoTiers.add(tier);
      }
    }

    var tiers = <_PriceTier>[...imageTiers, ...videoTiers];
    if (tiers.isEmpty) return null;

    // Тип генерации известен — не смешиваем тарифы image/second.
    if (hasVideo == true && videoTiers.isNotEmpty) {
      tiers = videoTiers;
    } else if (hasVideo == false && imageTiers.isNotEmpty) {
      tiers = imageTiers;
    }

    final selected = _nonEmptyString(resolution) ??
        _nonEmptyString(media['resolution_default']);
    final tier = _selectVariantTier(tiers, selected);
    if (tier == null) return CostEstimate.unknown;

    final amount = tier.amount;
    final unit = tier.unit;
    final currency = tier.currency ?? 'RUB';
    if (amount == null || !amount.isFinite || amount < 0) {
      return CostEstimate.unknown;
    }

    switch (unit) {
      case 'image':
        return CostEstimate(
          estimatedUsd: amount,
          unitLabel: 'за изображение',
          isKnown: true,
          formatted: '≈ ${_formatMoney(amount, currency)} за изображение',
          currency: currency,
        );
      case 'second':
        if (durationSeconds == null || durationSeconds <= 0) {
          return CostEstimate.unknown;
        }
        final total = amount * durationSeconds;
        if (!total.isFinite) return CostEstimate.unknown;
        return CostEstimate(
          estimatedUsd: total,
          unitLabel: 'за запрос',
          isKnown: true,
          formatted: '≈ ${_formatMoney(total, currency)} за запрос',
          currency: currency,
        );
      default:
        return CostEstimate.unknown;
    }
  }

  /// Разбор одной записи массива image_pricing/video_pricing RouterAI:
  /// `{"unit": "image"|"second", "variant": null|"2k"|..., "price": N}`.
  ///
  /// Незнакомая единица ('token', 'megapixel' и прочее) — тир
  /// не используется: цена за такую единицу заранее не вычислима.
  /// [defaultUnit] применяется только когда поле `unit` отсутствует;
  /// null — отсутствие единицы делает тир непригодным.
  static _PriceTier? _parseMediaPriceTier(
    Object? item, {
    required String? defaultUnit,
  }) {
    final map = _asMap(item);
    if (map == null) return null;
    final price = _number(map['price']);
    if (price == null) return null;

    final unitRaw = map['unit'];
    final String unit;
    if (unitRaw == null) {
      if (defaultUnit == null) return null;
      unit = defaultUnit;
    } else {
      final parsedUnit = _unit(unitRaw);
      if (parsedUnit == null) return null;
      unit = parsedUnit;
    }

    final rawVariant = map['variant'];
    String? variant;
    if (rawVariant is String) {
      final v = rawVariant.trim();
      variant = v.isEmpty ? null : v;
    } else if (rawVariant != null) {
      return null;
    }

    return _PriceTier(
      amount: price,
      currency: _currency(map['currency']),
      unit: unit,
      resolution: variant,
      hasVideo: null,
      valid: true,
    );
  }

  /// Выбор тира по варианту ([selected] — выбранное разрешение):
  /// - точное совпадение строкового варианта (регистронезависимо);
  /// - `variant: null` — базовый тариф: совпадает при отсутствии выбора
  ///   и при дефолтном разрешении 1K;
  /// - иначе (несколько кандидатов / ни одного) — null: оценка честно
  ///   неизвестна.
  static _PriceTier? _selectVariantTier(
    List<_PriceTier> tiers,
    String? selected,
  ) {
    final selectedLower = selected?.toLowerCase();
    if (selectedLower == null) {
      final base =
          tiers.where((t) => t.resolution == null).toList(growable: false);
      return base.length == 1 ? base.single : null;
    }
    final exact = tiers
        .where((t) =>
            t.resolution != null &&
            t.resolution!.toLowerCase() == selectedLower)
        .toList(growable: false);
    if (exact.length == 1) return exact.single;
    if (exact.isEmpty && selectedLower == '1k') {
      final base =
          tiers.where((t) => t.resolution == null).toList(growable: false);
      if (base.length == 1) return base.single;
    }
    return null;
  }

  /// R-COST-1(в): плоские медиа-ключи pricing с проверкой pricing_units.
  ///
  /// `pricing.image_output` — фиксированная цена картинки ТОЛЬКО при
  /// `pricing_units['image_output'] == 'image'`; единицы 'token'
  /// и 'megapixel' (как у google/gemini-2.5-flash-image и
  /// openai/gpt-image-2) не дают заранее вычислимой суммы — оценка
  /// честно неизвестна. `pricing.seconds` при
  /// `pricing_units['seconds'] == 'second'` — минимальная цена секунды,
  /// умножается на длительность: «от ≈ X ₽ за запрос».
  ///
  /// Возвращает null, если медиа-ключей в карте нет либо pricing_units
  /// не передан вовсе — тогда работают прежние тиры (поведение
  /// до R-COST-1 сохранено).
  static CostEstimate? _estimateFlatMediaPrice(
    Object? raw,
    Object? unitsRaw, {
    required int? durationSeconds,
  }) {
    final map = _asMap(raw);
    if (map == null) return null;
    final hasImageOutput = map.containsKey('image_output');
    final hasSeconds = map.containsKey('seconds');
    if (!hasImageOutput && !hasSeconds) return null;

    final units = _asMap(unitsRaw);
    if (units == null) {
      // Единицы не сообщены — прежний путь (тиры), чтобы не менять
      // поведение источников без pricing_units.
      return null;
    }

    // Текстовые и медиа-цены в одном объекте: сумма разных единиц
    // не складывается — честно неизвестно.
    const textKeys = <String>{
      'prompt', 'completion', 'input', 'output', 'text',
    };
    if (map.keys.any(textKeys.contains)) return CostEstimate.unknown;
    if (hasImageOutput && hasSeconds) return CostEstimate.unknown;

    final currency = _currency(map['currency']) ?? 'RUB';

    if (hasImageOutput) {
      final unit = _nonEmptyString(units['image_output'])?.toLowerCase();
      if (unit != 'image') return CostEstimate.unknown;
      final amount = _number(map['image_output']);
      if (amount == null || !amount.isFinite || amount < 0) {
        return CostEstimate.unknown;
      }
      return CostEstimate(
        estimatedUsd: amount,
        unitLabel: 'за изображение',
        isKnown: true,
        formatted: '≈ ${_formatMoney(amount, currency)} за изображение',
        currency: currency,
      );
    }

    final unit = _nonEmptyString(units['seconds'])?.toLowerCase();
    if (unit != 'second') return CostEstimate.unknown;
    final perSecond = _number(map['seconds']);
    if (perSecond == null || !perSecond.isFinite || perSecond < 0) {
      return CostEstimate.unknown;
    }
    if (durationSeconds == null || durationSeconds <= 0) {
      return CostEstimate.unknown;
    }
    final total = perSecond * durationSeconds;
    if (!total.isFinite) return CostEstimate.unknown;
    return CostEstimate(
      estimatedUsd: total,
      unitLabel: 'за запрос',
      isKnown: true,
      formatted: 'от ≈ ${_formatMoney(total, currency)} за запрос',
      currency: currency,
    );
  }

  /// Возвращает false, если структура цен не распознана полностью.
  ///
  /// [inheritedUnit]/[inheritedCurrency] — значения, унаследованные с
  /// верхнего уровня `pricing` (для вложенного списка `tiers` Polza).
  static bool _collectTiers(
    Object? node,
    List<_PriceTier> out, {
    String? inheritedUnit,
    String? inheritedCurrency,
  }) {
    if (node is List) {
      if (node.isEmpty) return false;
      for (final item in node) {
        if (!_collectTiers(
          item,
          out,
          inheritedUnit: inheritedUnit,
          inheritedCurrency: inheritedCurrency,
        )) {
          return false;
        }
      }
      return true;
    }

    final map = _asMap(node);
    if (map == null || map.isEmpty) return false;

    // Вложенные тиры Polza: цена живёт в списке `tiers`, а
    // `unit`/`unitParam`/`currency` заданы на верхнем уровне `pricing`.
    // Наследуем их в каждый тир.
    final nested = map['tiers'];
    if (nested is List && nested.isNotEmpty) {
      final unit = inheritedUnit ??
          _unit(map['unit']) ??
          _unitParamUnit(map['unitParam'] ?? map['unit_param']);
      final currency = inheritedCurrency ?? _currency(map['currency']);
      for (final item in nested) {
        if (!_collectTiers(
          item,
          out,
          inheritedUnit: unit,
          inheritedCurrency: currency,
        )) {
          return false;
        }
      }
      return true;
    }

    final priceKeys = <String>[
      for (final key in const <String>['price', 'amount', 'cost', 'cost_rub'])
        if (map.containsKey(key)) key,
    ];
    if (priceKeys.isNotEmpty) {
      if (priceKeys.length != 1) return false;
      out.add(_parseTier(
        map,
        priceKeys.single,
        inheritedUnit: inheritedUnit,
        inheritedCurrency: inheritedCurrency,
      ));
      return true;
    }

    // Поддерживаем только однозначные плоские карты unit -> price.
    const allowed = <String>{
      'currency',
      'image',
      'images',
      'per_image',
      'second',
      'seconds',
      'per_second',
      'request',
      'per_request',
    };
    if (map.keys.any((key) => !allowed.contains(key))) return false;

    final currency = _currency(map['currency']);
    var found = false;
    for (final entry in map.entries) {
      if (entry.key == 'currency') continue;
      found = true;
      out.add(_PriceTier(
        amount: _number(entry.value),
        currency: currency,
        unit: _unit(entry.key),
        resolution: null,
        hasVideo: null,
        valid: currency != null,
      ));
    }
    return found;
  }

  static _PriceTier _parseTier(
    Map<String, dynamic> map,
    String priceKey, {
    String? inheritedUnit,
    String? inheritedCurrency,
  }) {
    const allowed = <String>{
      'price',
      'amount',
      'cost',
      'cost_rub',
      'currency',
      'unit',
      'unit_type',
      'unitParam',
      'unit_param',
      'conditions',
      'when',
      'resolution',
      'image_resolution',
      'has_video',
      // R-COST-1(б): RouterAI помечает тариф вариантами ('2k', '4k',
      // '720p', '1080p'); variant == null — базовый тариф.
      'variant',
    };
    var valid = map.keys.every(allowed.contains);
    if (map.containsKey('conditions') && map.containsKey('when')) {
      valid = false;
    }

    final rawConditions = map['conditions'] ?? map['when'];
    Map<String, dynamic>? conditions;
    if (rawConditions == null) {
      conditions = <String, dynamic>{};
    } else if (rawConditions is List) {
      // Polza: conditions — список строк `key=value`
      // (например ["image_resolution=1K"]).
      conditions = <String, dynamic>{};
      for (final item in rawConditions) {
        final text = item is String ? item.trim() : '';
        final eq = text.indexOf('=');
        if (eq <= 0 || eq == text.length - 1) {
          valid = false;
          continue;
        }
        conditions[text.substring(0, eq).trim()] =
            text.substring(eq + 1).trim();
      }
    } else {
      conditions = _asMap(rawConditions);
      if (conditions == null) valid = false;
    }

    const conditionKeys = <String>{
      'resolution',
      'image_resolution',
      'has_video',
    };
    if (conditions != null &&
        conditions.keys.any((key) => !conditionKeys.contains(key))) {
      valid = false;
    }

    final nested = conditions ?? <String, dynamic>{};
    final resolutionValues = <String>[];
    for (final value in <Object?>[
      map['resolution'],
      map['image_resolution'],
      nested['resolution'],
      nested['image_resolution'],
    ]) {
      if (value == null) continue;
      final parsed = _nonEmptyString(value);
      if (parsed == null) {
        valid = false;
      } else {
        resolutionValues.add(parsed);
      }
    }
    // R-COST-1(б): вариант тарифа RouterAI трактуется как разрешение:
    // строка ('2k', '4k', '720p', '1080p') сопоставляется с выбранным
    // разрешением регистронезависимо, null — базовый тариф без условия.
    final rawVariant = map['variant'];
    if (rawVariant is String) {
      final v = rawVariant.trim();
      if (v.isNotEmpty) resolutionValues.add(v);
    } else if (rawVariant != null) {
      valid = false;
    }
    if (resolutionValues.isNotEmpty &&
        resolutionValues.any(
          (value) =>
              value.toLowerCase() != resolutionValues.first.toLowerCase(),
        )) {
      valid = false;
    }

    final videoValues = <bool>[];
    for (final value in <Object?>[map['has_video'], nested['has_video']]) {
      if (value == null) continue;
      final parsed = _boolean(value);
      if (parsed == null) {
        valid = false;
      } else {
        videoValues.add(parsed);
      }
    }
    if (videoValues.isNotEmpty &&
        videoValues.any((value) => value != videoValues.first)) {
      valid = false;
    }

    final price = map[priceKey];
    final priceMap = price is Map ? _asMap(price) : null;
    if (price is Map && priceMap == null) valid = false;
    if (priceMap != null) {
      const allowedPriceKeys = <String>{'amount', 'value', 'currency', 'unit'};
      if (priceMap.keys.any((key) => !allowedPriceKeys.contains(key)) ||
          (priceMap.containsKey('amount') && priceMap.containsKey('value'))) {
        valid = false;
      }
    }

    final amount = priceMap == null
        ? _number(price)
        : _number(priceMap['amount'] ?? priceMap['value']);

    final currencies = <String>[];
    for (final value in <Object?>[map['currency'], priceMap?['currency']]) {
      if (value == null) continue;
      final parsed = _currency(value);
      if (parsed == null) {
        valid = false;
      } else {
        currencies.add(parsed);
      }
    }
    if (currencies.isEmpty && inheritedCurrency != null) {
      currencies.add(inheritedCurrency);
    }
    // Polza: цена в `cost_rub` — рубли даже без поля `currency`.
    if (currencies.isEmpty && priceKey == 'cost_rub') {
      currencies.add('RUB');
    }
    if (currencies.isEmpty ||
        currencies.any((value) => value != currencies.first)) {
      valid = false;
    }

    final units = <String>[];
    for (final value in <Object?>[
      map['unit'],
      map['unit_type'],
      priceMap?['unit'],
    ]) {
      if (value == null) continue;
      final parsed = _unit(value);
      if (parsed == null) {
        valid = false;
      } else {
        units.add(parsed);
      }
    }

    final unitParams = <String>[];
    for (final value in <Object?>[map['unitParam'], map['unit_param']]) {
      if (value == null) continue;
      final parsed = _unitParamUnit(value);
      if (parsed == null) {
        valid = false;
      } else {
        unitParams.add(parsed);
      }
    }
    units.addAll(unitParams);
    if (units.isEmpty && inheritedUnit != null) {
      units.add(inheritedUnit);
    }
    if (units.isEmpty || units.any((value) => value != units.first)) {
      valid = false;
    }

    return _PriceTier(
      amount: amount,
      currency: currencies.isEmpty ? null : currencies.first,
      unit: units.isEmpty ? null : units.first,
      resolution: resolutionValues.isEmpty ? null : resolutionValues.first,
      hasVideo: videoValues.isEmpty ? null : videoValues.first,
      valid: valid,
    );
  }

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is! Map) return null;
    final result = <String, dynamic>{};
    for (final entry in value.entries) {
      if (entry.key is! String) return null;
      result[entry.key as String] = entry.value;
    }
    return result;
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final result = value.trim();
    return result.isEmpty ? null : result;
  }

  static String? _currency(Object? value) {
    final result = _nonEmptyString(value)?.toUpperCase();
    if (result == null || !RegExp(r'^[A-Z]{3}$').hasMatch(result)) {
      return null;
    }
    return result;
  }

  static String? _unit(Object? value) {
    final raw = _nonEmptyString(value)?.toLowerCase();
    switch (raw) {
      case 'image':
      case 'images':
      case 'per_image':
        return 'image';
      case 'second':
      case 'seconds':
      case 'per_second':
        return 'second';
      case 'request':
      case 'per_request':
        return 'request';
      default:
        return null;
    }
  }

  /// Единица измерения из `unitParam`/`unit_param` (`duration` -> `second`).
  static String? _unitParamUnit(Object? value) {
    final raw = _nonEmptyString(value)?.toLowerCase();
    if (raw == 'duration' || raw == 'duration_seconds') {
      return 'second';
    }
    return null;
  }

  static double? _number(Object? value) {
    final double? number;
    if (value is num) {
      number = value.toDouble();
    } else if (value is String) {
      number = double.tryParse(value.trim().replaceAll(',', '.'));
    } else {
      number = null;
    }
    if (number == null || !number.isFinite || number < 0) return null;
    return number;
  }

  static bool? _boolean(Object? value) {
    if (value is bool) return value;
    if (value is num) {
      if (value == 0) return false;
      if (value == 1) return true;
      return null;
    }
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'true':
        case '1':
          return true;
        case 'false':
        case '0':
          return false;
      }
    }
    return null;
  }

  /// Форматирование суммы оценки — ЕДИНАЯ политика L10-money-format
  /// ([CurrencyFormat.amountText]): суммы от 0,01 — ровно два знака
  /// ('14,09 ₽'), положительные суммы меньше 0,01 — до четырёх знаков
  /// ('0,0012'), сумма, округляющаяся в ноль, — '< 0,0001'. Валюта
  /// отображается как раньше (RUB — ₽, USD — префикс $, иное — код).
  ///
  /// Исходная сумма ([CostEstimate.estimatedUsd]) сохраняется без
  /// округления — округляется только отображение.
  static String _formatMoney(double value, String currency) {
    final text = CurrencyFormat.amountText(value);
    switch (currency) {
      case 'RUB':
        return '$text ₽';
      case 'USD':
        return '\$$text';
      default:
        return '$text $currency';
    }
  }
}
