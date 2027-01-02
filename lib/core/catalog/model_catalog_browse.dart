// Copyright (c) 2026 Minkail. All rights reserved.

// Каталог моделей (срез «каталог»): чистая логика поверх записей
// провайдерского каталога — человеческие имена, подтверждённые факты,
// поиск, фильтры, рекомендации с причинами и секции списка.
//
// Честность данных (направление Tedd + каталог как источник правды):
//  - возможности берутся ТОЛЬКО из записи каталога подключения;
//    неизвестное — null («нет данных»), а не выдуманное «нет»;
//  - вход картинок (modalities) не доказывает генерацию картинок —
//    тип модели и вход картинок разные факты;
//  - рейтингов нет: рекомендации объясняются причинами из фактов
//    каталога и курированием русскоязычных семей, а не оценками;
//  - точный id модели никогда не меняется: человеческое имя — только
//    отображение, в запрос уходит исходный id.

import '../models/model_identity.dart';
import '../utils/currency_format.dart';
import 'catalog_entry.dart';

/// Одна модель каталога в конкретном подключении: запись каталога плюс
/// идентичность (connectionId+providerId+modelId, #1059), подписи
/// провайдера/подключения и дата синхронизации кэша этого подключения.
class CatalogBrowseItem {
  final CatalogEntry entry;
  final ModelIdentity identity;

  /// Человеческая подпись провайдера маршрута ('Polza AI', 'RouterAI',
  /// хост стороннего API).
  final String providerLabel;

  /// Подпись подключения, когда она отличается от провайдера
  /// (имя пресета, «подключение из настроек»); '' — не показывать.
  final String connectionLabel;

  /// Адрес и ключ подключения для выбора модели; пустые у записи
  /// только из дискового кэша (подключение сейчас не настроено) —
  /// такую модель видно, но выбрать нельзя, о чём экран говорит честно.
  final String baseUrl;
  final String apiKey;

  /// Дата последнего успешного обновления каталога подключения;
  /// null — дата неизвестна.
  final DateTime? syncedAt;

  const CatalogBrowseItem({
    required this.entry,
    required this.identity,
    required this.providerLabel,
    this.connectionLabel = '',
    this.baseUrl = '',
    this.apiKey = '',
    this.syncedAt,
  });

  String get modelId => identity.modelId;
  String get providerId => identity.providerId;
  String get key => identity.key;
  String get humanName => humanModelName(entry);
  ModelFacts get facts => modelFacts(entry);
  bool get selectable => baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;
}

/// Подтверждённые факты о модели из записи каталога. null — каталог
/// молчит («нет данных»); false — каталог заявил список/значение, и
/// возможности в нём нет. Фильтр «только с X» оставляет лишь true.
class ModelFacts {
  /// Категория типа: 'text' | 'image' | 'video' | 'audio' | 'service';
  /// null — тип каталогом не заявлен/неизвестен.
  final String? category;

  /// Вход картинок по modalities каталога (не генерация!).
  final bool? imageInput;
  final bool? tools;
  final bool? search;
  final bool? reasoning;

  const ModelFacts({
    required this.category,
    required this.imageInput,
    required this.tools,
    required this.search,
    required this.reasoning,
  });
}

/// Факты записи каталога — только то, что заявил сам каталог.
ModelFacts modelFacts(CatalogEntry entry) {
  final type = entry.type.trim().toLowerCase();
  final String? category = switch (type) {
    'chat' => 'text',
    'image' => 'image',
    'video' => 'video',
    'tts' || 'stt' || 'music' => 'audio',
    'embedding' || 'classification' => 'service',
    _ => null,
  };

  final modalities = <String>{
    for (final m in entry.modalities) m.trim().toLowerCase(),
  }..remove('');
  final bool? imageInput = modalities.isEmpty
      ? null
      : modalities.contains('image');

  final params = <String>{
    for (final p in entry.supportedParams) p.trim().toLowerCase(),
  }..remove('');

  final bool? search = params.isEmpty
      ? null
      : params.contains('web_search') ||
          params.contains('web_search_options');

  final bool? reasoning;
  if ((entry.reasoning?.levels.isNotEmpty ?? false) ||
      entry.reasoningCapabilityKnown == true ||
      params.contains('reasoning') ||
      params.contains('reasoning_effort')) {
    reasoning = true;
  } else if (entry.reasoningCapabilityKnown == false ||
      (!entry.reasoningUnknown && params.isNotEmpty)) {
    // Каталог заявил supported_parameters и reasoning среди них нет,
    // либо явно сказал «нет» — это заявленное отсутствие, не молчание.
    reasoning = false;
  } else {
    reasoning = null;
  }

  return ModelFacts(
    category: category,
    imageInput: imageInput,
    tools: entry.supportsTools,
    search: search,
    reasoning: reasoning,
  );
}

/// Подпись категории типа для интерфейса.
String categoryLabel(String? category) => switch (category) {
      'text' => 'Текст',
      'image' => 'Картинки',
      'video' => 'Видео',
      'audio' => 'Аудио',
      'service' => 'Служебная',
      _ => 'Тип: нет данных',
    };

/// Служебная модель (embeddings, классификация, rerank): не в основном
/// списке, доступна поиском и в разделе «Остальные модели». Признак —
/// заявленный тип каталога либо само имя/id модели.
bool isServiceModel(CatalogEntry entry) {
  if (modelFacts(entry).category == 'service') return true;
  final hay = '${entry.id} ${entry.name}'.toLowerCase();
  return RegExp(r'(^|[-_/ ])(embeddings?|rerank(er)?|classification)($|[-_/ ])')
      .hasMatch(hay);
}

/// Модель уходит в «Остальные»: служебная, без заявленного типа либо
/// вообще без фактов каталога (ни модальностей, ни параметров, ни цены,
/// ни контекста) — слабые/пустые записи не засоряют основной список,
/// но не прячутся: поиск и сворачиваемый раздел их показывают.
bool isOtherModel(CatalogEntry entry) {
  if (isServiceModel(entry)) return true;
  final facts = modelFacts(entry);
  if (facts.category == null) return true;
  final noFacts = entry.modalities.isEmpty &&
      entry.supportedParams.isEmpty &&
      entry.supportsTools == null &&
      entry.contextLength == null &&
      priceLabel(entry) == null;
  return noFacts;
}

// ---------- человеческое имя ----------

const Map<String, String> _brandNames = <String, String>{
  'minimax': 'MiniMax',
  'gigachat': 'GigaChat',
  'deepseek': 'DeepSeek',
  'openai': 'OpenAI',
  'gpt': 'GPT',
  'glm': 'GLM',
  'qwen': 'Qwen',
  'kimi': 'Kimi',
  'moonshot': 'Moonshot',
  'claude': 'Claude',
  'gemini': 'Gemini',
  'llama': 'Llama',
  'mistral': 'Mistral',
  'yandex': 'Yandex',
  'yagpt': 'YaGPT',
  'flux': 'FLUX',
  'sdxl': 'SDXL',
  'tts': 'TTS',
  'stt': 'STT',
  'embedding': 'Embedding',
  'embeddings': 'Embeddings',
  'ergo': 'Ergo',
  'grok': 'Grok',
  'perplexity': 'Perplexity',
  'sonar': 'Sonar',
  'seedance': 'Seedance',
  'veo': 'Veo',
  'sora': 'Sora',
  'midjourney': 'Midjourney',
  'anthropic': 'Anthropic',
  'google': 'Google',
  'meta': 'Meta',
  'xai': 'xAI',
  'zhipu': 'Zhipu',
  'alibaba': 'Alibaba',
  'sber': 'Sber',
  'salutespeech': 'SaluteSpeech',
  'elevenlabs': 'ElevenLabs',
  'whisper': 'Whisper',
};

/// Человеческое имя модели: значимое имя из каталога, иначе аккуратное
/// форматирование id. Точный id при этом не меняется нигде.
String humanModelName(CatalogEntry entry) {
  var name = entry.name.trim().replaceAll(RegExp(r'\s+'), ' ');
  // Каталоги пишут «MiniMax: MiniMax M2.5» — вендор дублируется и
  // в шапке обрезается именно сама модель. Префикс «Вендор: » убираем,
  // остаток — настоящее имя модели целиком.
  final colon = name.indexOf(': ');
  if (colon > 0 && colon <= 24) {
    final rest = name.substring(colon + 2).trim();
    if (rest.isNotEmpty) name = rest;
  }
  if (name.isNotEmpty && name != entry.id.trim()) {
    if (_isMeaningfulName(name)) return name;
    // Имя каталога само похоже на slug/id — форматируем его же.
    final formatted = formatModelId(name);
    if (formatted != name) return formatted;
  }
  return formatModelId(entry.id);
}

/// Значимое имя каталога: есть пробелы/кириллица/осмысленный регистр и
/// оно не выглядит техническим id (vendor/model, snake_case, slug).
bool _isMeaningfulName(String name) {
  if (name.contains(' ')) return true;
  if (RegExp(r'[А-Яа-яЁё]').hasMatch(name)) return true;
  if (name.contains('/') || name.contains('_')) return false;
  // Одно слово с дефисами — slug, а не имя; одно слово без дефисов и
  // с заглавной — имя (например 'Sonar').
  if (name.contains('-')) return false;
  return RegExp(r'^[A-ZА-Я]').hasMatch(name);
}

/// Форматирование технического id в человеческое имя:
/// 'minimax/minimax-m4' -> 'MiniMax M4', 'GigaChat-3-Pro' ->
/// 'GigaChat 3 Pro'. Если форматирование небезопасно (странные символы,
/// хэш-подобный id) — возвращается исходный id как есть.
String formatModelId(String rawId) {
  final id = rawId.trim();
  if (id.isEmpty) return id;
  // Небезопасные символы: не гадаем, показываем id как есть.
  if (!RegExp(r'^[A-Za-z0-9._\-/]+$').hasMatch(id)) return id;
  var tail = id.replaceFirst(RegExp(r'^models/', caseSensitive: false), '');
  if (tail.contains('/')) tail = tail.split('/').last;
  if (tail.isEmpty) return id;
  // Хэш-подобный хвост (длинный hex) — не имя.
  if (RegExp(r'^[0-9a-fA-F]{16,}$').hasMatch(tail)) return id;
  if (tail == 'dall-e' || tail == 'dall_e') return 'DALL·E';

  // Дата в конце id сохраняется как дата, а не «2025 01 01».
  String? dateSuffix;
  final dateMatch = RegExp(r'[-_](\d{4}-\d{2}-\d{2})$').firstMatch(tail);
  if (dateMatch != null) {
    dateSuffix = dateMatch.group(1);
    tail = tail.substring(0, dateMatch.start);
  }

  final tokens = tail
      .split(RegExp(r'[-_]+'))
      .where((t) => t.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return id;
  if (tokens.any((t) => t.length > 24)) return id;

  final words = <String>[for (final t in tokens) _formatToken(t)];
  if (dateSuffix != null) words.add(dateSuffix);
  final result = words.join(' ').trim();
  return result.isEmpty ? id : result;
}

String _formatToken(String token) {
  final lower = token.toLowerCase();
  final brand = _brandNames[lower];
  if (brand != null) return brand;
  // Бренд + версия одним токеном: qwen3 -> Qwen3, gigachat3 -> GigaChat3.
  final brandVersion = RegExp(r'^([a-z]+)(\d.*)$').firstMatch(lower);
  if (brandVersion != null && _brandNames.containsKey(brandVersion.group(1))) {
    return '${_brandNames[brandVersion.group(1)]}${brandVersion.group(2)}';
  }
  // Версия вида 3.2 / 4.5 — как есть.
  if (RegExp(r'^\d+(\.\d+)+$').hasMatch(token)) return token;
  // Буква+цифры: m4 -> M4, k2 -> K2, v3 -> V3, o3 -> O3.
  if (RegExp(r'^[a-z]\d').hasMatch(lower) && lower.length <= 5) {
    return lower.toUpperCase();
  }
  // Цифры+буквы размера: 70b -> 70B, 32k -> 32K; но 4o остаётся 4o.
  final size = RegExp(r'^(\d+(?:\.\d+)?)([a-z]+)$').firstMatch(lower);
  if (size != null) {
    final suffix = size.group(2)!;
    if (suffix == 'o') return '${size.group(1)}o';
    if (suffix.length <= 2) {
      return '${size.group(1)}${suffix.toUpperCase()}';
    }
  }
  // CamelCase/акроним из каталога сохраняем (GigaChat, MiniMax, FLUX).
  if (RegExp(r'[A-Z]').hasMatch(token) &&
      RegExp(r'[a-z]').hasMatch(token)) {
    return token;
  }
  if (token == token.toUpperCase() && token.length <= 5) return token;
  // Обычное слово: Sonnet, Pro, Flash, Instruct.
  return '${lower[0].toUpperCase()}${lower.substring(1)}';
}

// ---------- цены ----------

String _money(double value, String currency) {
  final amount = CurrencyFormat.amountText(value);
  final cur = currency.trim();
  if (cur.isEmpty) return amount;
  return '$amount ${CurrencyFormat.symbolFor(cur)}';
}

/// Подпись тарифа из каталога; null — цены каталог не дал («нет
/// данных», а не ноль). Валюта показывается только когда каталог её
/// заявил.
String? priceLabel(CatalogEntry entry) {
  final currency = entry.currency;
  // Медиа-модели каталог часто отдаёт с нулевыми токенными ценами и
  // настоящей ценой за секунду/картинку: «0,00 ₽ / 1M токенов» врёт.
  // Нулевые токенные цены при медиа-цене или медиа-типе — не цена.
  final category = modelFacts(entry).category;
  final isMedia = category == 'image' || category == 'video' ||
      category == 'audio';
  final tokenPrices = <double>[
    if (entry.priceIn != null) entry.priceIn!,
    if (entry.priceOut != null) entry.priceOut!,
  ];
  final zeroTokens =
      tokenPrices.isNotEmpty && tokenPrices.every((v) => v == 0);
  if (tokenPrices.isNotEmpty && !(zeroTokens && (isMedia || entry.mediaPrice != null))) {
    // Одна сторона без другой не молчит: где каталог цену не дал —
    // честное «нет данных», а не пропавший выход (вечер 2026-12-31).
    final parts = <String>[
      entry.priceIn != null
          ? 'вход ${_money(entry.priceIn!, currency)}'
          : 'вход: нет данных',
      entry.priceOut != null
          ? 'выход ${_money(entry.priceOut!, currency)}'
          : 'выход: нет данных',
    ];
    return '${parts.join(' · ')} / 1M токенов';
  }
  if (entry.mediaPrice != null) {
    final unitRaw = (entry.pricingUnit ?? '').trim().toLowerCase();
    final unit = switch (unitRaw) {
      'image' => 'картинку',
      'second' => 'секунду',
      'minute' => 'минуту',
      'char' || 'character' => 'символ',
      'request' => 'запрос',
      'video' => 'видео',
      'audio' => 'аудио',
      '' => 'единицу',
      _ => unitRaw,
    };
    return '${_money(entry.mediaPrice!, currency)} / $unit';
  }
  final tts = entry.mediaParams['tts_per_million_characters'];
  if (tts is num) {
    final cur = entry.mediaParams['tts_currency'];
    return '${_money(tts.toDouble(), cur is String ? cur : currency)}'
        ' / 1M символов';
  }
  final tiers = entry.mediaParams['pricing_tiers'];
  if (tiers is Map && tiers.isNotEmpty) {
    final values = <double>[
      for (final v in tiers.values)
        if (v is num) v.toDouble(),
    ];
    if (values.isNotEmpty) {
      values.sort();
      return 'от ${_money(values.first, currency)}';
    }
  }
  return null;
}

// ---------- поиск и фильтры ----------

String _normalizeForSearch(String raw) => raw
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(RegExp(r'[-_/.:]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Поиск по человеческому имени и техническому id (и провайдеру):
/// каждый токен запроса должен встретиться. 'minimax m4', 'minimax-m4'
/// и 'MiniMax M4' находят одну модель.
bool matchesCatalogQuery(CatalogBrowseItem item, String query) {
  final q = _normalizeForSearch(query);
  if (q.isEmpty) return true;
  final hay = _normalizeForSearch(
    '${item.humanName} ${item.modelId} ${item.entry.name} '
    '${item.providerLabel}',
  );
  return q.split(' ').every((token) => hay.contains(token));
}

/// Фильтры каталога. Категория/провайдер — точное совпадение
/// подтверждённого факта; флаги «только с X» оставляют лишь модели,
/// где каталог X подтвердил (unknown и false отсекаются одинаково,
/// но в деталях различаются: «нет данных» против «не заявлено»).
class CatalogBrowseFilter {
  final String query;
  final String? category;
  final String? providerId;
  final bool imageInputOnly;
  final bool toolsOnly;
  final bool searchOnly;
  final bool reasoningOnly;

  const CatalogBrowseFilter({
    this.query = '',
    this.category,
    this.providerId,
    this.imageInputOnly = false,
    this.toolsOnly = false,
    this.searchOnly = false,
    this.reasoningOnly = false,
  });

  bool get isActive =>
      query.trim().isNotEmpty ||
      category != null ||
      providerId != null ||
      imageInputOnly ||
      toolsOnly ||
      searchOnly ||
      reasoningOnly;

  bool accepts(CatalogBrowseItem item) {
    if (!matchesCatalogQuery(item, query)) return false;
    final facts = item.facts;
    if (category != null && facts.category != category) return false;
    if (providerId != null && item.providerId != providerId) return false;
    if (imageInputOnly && facts.imageInput != true) return false;
    if (toolsOnly && facts.tools != true) return false;
    if (searchOnly && facts.search != true) return false;
    if (reasoningOnly && facts.reasoning != true) return false;
    return true;
  }
}

// ---------- рекомендации ----------

/// Ключевые русскоязычные семьи (курирование GenTech по направлению
/// Tedd). Это не рейтинг: причина показывается пользователю как есть.
const List<String> _russianFamilyMarkers = <String>[
  'gigachat',
  'yandex',
  'yagpt',
  'deepseek',
  'qwen',
  'kimi',
  'moonshot',
  'minimax',
  'glm',
  'zhipu',
];

bool _isRussianFamily(CatalogEntry entry) {
  final hay = '${entry.id} ${entry.name}'.toLowerCase();
  return _russianFamilyMarkers.any(hay.contains);
}

String _contextLabel(int tokens) {
  if (tokens >= 1000000) {
    final m = tokens / 1000000;
    return '${m == m.roundToDouble() ? m.toInt() : m.toStringAsFixed(1)}M';
  }
  if (tokens >= 1000) return '${(tokens / 1000).round()}K';
  return '$tokens';
}

/// Причины рекомендации и её вес. Причины — только факты каталога и
/// курирование семей; оценок качества не выдумываем.
({int score, List<String> reasons}) recommendationOf(CatalogBrowseItem item) {
  final entry = item.entry;
  final facts = item.facts;
  var score = 0;
  final reasons = <String>[];
  if (_isRussianFamily(entry)) {
    score += 3;
    reasons.add('хорошо работает с русским');
  }
  if (facts.imageInput == true) {
    score += 1;
    reasons.add('понимает картинки');
  }
  if (facts.tools == true) {
    score += 1;
    reasons.add('умеет пользоваться инструментами');
  }
  if (facts.search == true) {
    score += 1;
    reasons.add('умеет искать в интернете');
  }
  if (facts.reasoning == true) {
    score += 1;
    reasons.add('умеет рассуждать');
  }
  final context = entry.contextLength;
  if (context != null && context >= 128000) {
    score += 1;
    reasons.add('помнит большой разговор (${_contextLabel(context)})');
  }
  return (score: score, reasons: reasons);
}

// ---------- секции ----------

/// Секции экрана каталога после поиска/фильтров.
class CatalogSections {
  final List<CatalogBrowseItem> favorites;
  final List<CatalogBrowseItem> recent;
  final List<CatalogBrowseItem> recommended;

  /// Основной список без мусора (служебные/без данных — в [other]).
  final List<CatalogBrowseItem> main;

  /// Остальные модели: служебные, embeddings, без типа/фактов.
  final List<CatalogBrowseItem> other;

  /// Избранные/недавние, которых нет в текущем каталоге: они не
  /// заменяются другой моделью молча, экран честно говорит о них.
  final int missingFavorites;
  final int missingRecent;

  const CatalogSections({
    required this.favorites,
    required this.recent,
    required this.recommended,
    required this.main,
    required this.other,
    required this.missingFavorites,
    required this.missingRecent,
  });

  bool get isEmpty =>
      favorites.isEmpty &&
      recent.isEmpty &&
      recommended.isEmpty &&
      main.isEmpty &&
      other.isEmpty;
}

int _byRecommendationThenName(CatalogBrowseItem a, CatalogBrowseItem b) {
  final byScore =
      recommendationOf(b).score.compareTo(recommendationOf(a).score);
  if (byScore != 0) return byScore;
  final priceA = a.entry.priceIn;
  final priceB = b.entry.priceIn;
  if (priceA != null && priceB != null && priceA != priceB) {
    return priceA.compareTo(priceB);
  }
  if (priceA == null && priceB != null) return 1;
  if (priceA != null && priceB == null) return -1;
  final byName = a.humanName.toLowerCase().compareTo(b.humanName.toLowerCase());
  if (byName != 0) return byName;
  return a.key.compareTo(b.key);
}

/// Собирает секции: избранное и недавние сверху (в порядке пользователя),
/// затем рекомендуемые с причинами, основной список без мусора и
/// остальные. Одна модель у Polza и RouterAI — две записи, не смешиваются.
CatalogSections buildCatalogSections(
  List<CatalogBrowseItem> items, {
  required CatalogBrowseFilter filter,
  required Set<String> favoriteKeys,
  required List<String> recentKeys,
  int recommendedLimit = 12,
}) {
  final byKey = <String, CatalogBrowseItem>{
    for (final item in items) item.key: item,
  };
  final accepted = items.where(filter.accepts).toList();

  List<CatalogBrowseItem> pickInOrder(Iterable<String> keys) {
    final out = <CatalogBrowseItem>[];
    final seen = <String>{};
    for (final key in keys) {
      final item = byKey[key];
      if (item == null || !seen.add(key)) continue;
      if (filter.accepts(item)) out.add(item);
    }
    return out;
  }

  final favorites = pickInOrder(favoriteKeys);
  final recent = pickInOrder(recentKeys);

  final main = <CatalogBrowseItem>[];
  final other = <CatalogBrowseItem>[];
  for (final item in accepted) {
    (isOtherModel(item.entry) ? other : main).add(item);
  }
  main.sort(_byRecommendationThenName);
  other.sort(
    (a, b) => a.humanName.toLowerCase().compareTo(b.humanName.toLowerCase()),
  );

  final recommended = main
      .where((item) => recommendationOf(item).score >= 2)
      .take(recommendedLimit)
      .toList();

  return CatalogSections(
    favorites: favorites,
    recent: recent,
    recommended: recommended,
    main: main,
    other: other,
    missingFavorites:
        favoriteKeys.where((key) => !byKey.containsKey(key)).length,
    missingRecent: recentKeys.where((key) => !byKey.containsKey(key)).length,
  );
}

/// Кэш каталога устарел (офлайн-подпись): нет даты либо старше суток —
/// того же TTL, что у ProviderCatalogService.
bool isStaleCatalog(DateTime? syncedAt, {DateTime? now}) {
  if (syncedAt == null) return true;
  return (now ?? DateTime.now()).difference(syncedAt) >
      const Duration(hours: 24);
}

/// Человеческая дата синхронизации кэша: '30.12.2026 19:05'.
String catalogSyncDateLabel(DateTime at) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(at.day)}.${two(at.month)}.${at.year} '
      '${two(at.hour)}:${two(at.minute)}';
}

/// Источник фактов записи человеческими словами (детали модели).
String catalogSourceLabel(String source) => switch (source) {
      CatalogSources.connection => 'каталог подключения',
      CatalogSources.openrouter => 'справочник OpenRouter',
      CatalogSources.curated => 'курированный каталог GenTech',
      _ => 'нет данных',
    };
