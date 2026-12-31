// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// L25-research-sources: открытые научные и медицинские базы для
/// инструмента «Глубокое исследование» (решение Tedd 2026-12-24).
/// L69: рядом с базами — Википедия (ru/en), Wikidata, погода
/// Open-Meteo по названному месту, статистика World Bank цифрами
/// с годом и книги Open Library (решение Tedd 2026-12-31).
/// КиберЛенинка честно не подключена: см.
/// cyberleninkaUnavailableReason.
///
/// Приложение само запрашивает бесплатные API без ключей и отдаёт
/// модели первоисточники с аннотациями и ссылками; веб-поиск и
/// чтение страниц провайдера при этом не отключаются. Сбой любой
/// базы не ломает отправку: остальные источники идут дальше, а если
/// записей нет совсем, модель честно предупреждается об этом.

enum ResearchSourceGroup {
  science,
  medicine,
  trials,
  drugs,
  // L69: общие открытые источники наряду с научными базами.
  wikipedia,
  wikidata,
  weather,
  statistics,
  books,
}

/// L69-КиберЛенинка: НЕ подключена честно, а не скрейпингом.
/// Проверка 2026-12-31: публичного поискового API у КиберЛенинки
/// нет; robots.txt (https://cyberleninka.ru/robots.txt) запрещает
/// роботам /search/*, /search? и /api/. Единственный открытый
/// машинный доступ — OAI-PMH (https://cyberleninka.ru/oai,
/// Identify отвечает), но это протокол сбора метаданных списками
/// по дате/разделу, в нём нет поиска по теме: чтобы найти статьи
/// по запросу, пришлось бы выкачивать миллионы записей. Поэтому
/// роутер КиберЛенинку не выбирает, а её поиск в обход robots.txt
/// приложение не дёргает. Подключить можно будет, если появится
/// официальный поисковый API или письменное разрешение.
const String cyberleninkaUnavailableReason =
    'КиберЛенинка не подключена: нет публичного поискового API, '
    'robots.txt запрещает /search и /api/, а OAI-PMH отдаёт только '
    'списки метаданных без поиска по теме.';

/// Человеческие названия групп источников — только для показа
/// пользователю, какие базы выбрала модель (L26: переключателей
/// нет, выбор на усмотрение модели, вызовы к базам бесплатны).
String researchSourceGroupLabel(ResearchSourceGroup group) =>
    switch (group) {
      ResearchSourceGroup.science => 'научные статьи',
      ResearchSourceGroup.medicine => 'медицина',
      ResearchSourceGroup.trials => 'испытания',
      ResearchSourceGroup.drugs => 'лекарства',
      ResearchSourceGroup.wikipedia => 'Википедия',
      ResearchSourceGroup.wikidata => 'Wikidata',
      ResearchSourceGroup.weather => 'погода Open-Meteo',
      ResearchSourceGroup.statistics => 'статистика World Bank',
      ResearchSourceGroup.books => 'книги Open Library',
    };

class ResearchHttpResponse {
  final int statusCode;
  final String body;

  const ResearchHttpResponse(this.statusCode, this.body);
}

typedef ResearchTransport = Future<ResearchHttpResponse> Function(
  Uri url,
  Map<String, String> headers,
  Duration timeout,
);

/// Одна научная работа из любой базы.
class SourcePaper {
  final String title;
  final String authors;
  final int? year;

  /// База-источник: arXiv, OpenAlex, Semantic Scholar, Europe PMC.
  final String source;
  final String url;
  final String doi;
  final String arxivId;
  final String abstractText;

  /// Препринт не прошёл рецензирование (arXiv, Europe PMC PPR).
  final bool preprint;

  /// У Europe PMC есть открытый полный текст.
  final bool fullTextAvailable;
  final int? citationCount;

  const SourcePaper({
    required this.title,
    this.authors = '',
    this.year,
    required this.source,
    this.url = '',
    this.doi = '',
    this.arxivId = '',
    this.abstractText = '',
    this.preprint = false,
    this.fullTextAvailable = false,
    this.citationCount,
  });
}

class SourceTrial {
  final String nctId;
  final String title;
  final String status;
  final String phases;
  final String conditions;
  final String interventions;
  final String summary;

  const SourceTrial({
    required this.nctId,
    required this.title,
    this.status = '',
    this.phases = '',
    this.conditions = '',
    this.interventions = '',
    this.summary = '',
  });

  String get url => 'https://clinicaltrials.gov/study/$nctId';
}

class SourceDrugLabel {
  final String title;
  final String manufacturer;
  final String effectiveDate;
  final String text;

  const SourceDrugLabel({
    required this.title,
    this.manufacturer = '',
    this.effectiveDate = '',
    this.text = '',
  });
}

class SourceAdverseSignal {
  final String term;
  final int count;

  const SourceAdverseSignal(this.term, this.count);
}

/// L69: запись общего источника (Википедия, Wikidata, книга).
class SourceReference {
  final String title;

  /// Википедия (ru), Википедия (en), Wikidata, Open Library.
  final String source;
  final String url;

  /// Авторы/год/описание одной строкой, как отдал источник.
  final String meta;
  final String text;

  const SourceReference({
    required this.title,
    required this.source,
    this.url = '',
    this.meta = '',
    this.text = '',
  });
}

/// L69: одна точка статистики World Bank — цифра с годом.
class SourceStatistic {
  final String indicatorName;
  final String indicatorCode;
  final String country;
  final String countryCode;
  final String year;
  final double value;
  final String unit;

  const SourceStatistic({
    required this.indicatorName,
    required this.indicatorCode,
    required this.country,
    required this.countryCode,
    required this.year,
    required this.value,
    required this.unit,
  });
}

/// L69: погода Open-Meteo по названному месту.
class SourceWeather {
  final String placeLabel;
  final String timezone;
  final String currentTime;
  final double? temperature;
  final double? apparentTemperature;
  final int? humidity;
  final double? precipitation;
  final double? windSpeed;
  final int? weatherCode;

  /// Прогноз по дням готовыми строками (дата, код, мин/макс,
  /// осадки и их вероятность) — как отдал Open-Meteo.
  final List<String> dailyLines;

  const SourceWeather({
    required this.placeLabel,
    this.timezone = '',
    this.currentTime = '',
    this.temperature,
    this.apparentTemperature,
    this.humidity,
    this.precipitation,
    this.windSpeed,
    this.weatherCode,
    this.dailyLines = const <String>[],
  });
}

/// Русское название WMO-кода погоды Open-Meteo.
String weatherCodeLabel(int? code) => switch (code) {
      0 => 'ясно',
      1 => 'преимущественно ясно',
      2 => 'переменная облачность',
      3 => 'пасмурно',
      45 || 48 => 'туман',
      51 || 53 || 55 => 'морось',
      56 || 57 => 'ледяная морось',
      61 || 63 || 65 => 'дождь',
      66 || 67 => 'ледяной дождь',
      71 || 73 || 75 => 'снег',
      77 => 'снежные зёрна',
      80 || 81 || 82 => 'ливень',
      85 || 86 => 'снежные ливни',
      95 => 'гроза',
      96 || 99 => 'гроза с градом',
      _ => 'код погоды $code',
    };

/// Цифра статистики с разделителями тысяч и запятой, без
/// лишних нулей: 143513328 → «143 513 328», 8.7198… → «8,72».
String formatStatisticValue(double value) {
  final rounded = value.abs() >= 1000
      ? value.roundToDouble()
      : (value * 100).roundToDouble() / 100;
  final fixed = rounded.toStringAsFixed(2);
  final parts = fixed.split('.');
  final digits = parts[0].replaceAll('-', '');
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(' ');
    grouped.write(digits[i]);
  }
  final sign = parts[0].startsWith('-') ? '-' : '';
  final fraction = parts[1].replaceAll(RegExp(r'0+$'), '');
  return fraction.isEmpty
      ? '$sign$grouped'
      : '$sign$grouped,$fraction';
}

/// Сырой ответ роутер-вызова модели: текст (ожидается JSON
/// {query_en, sources}) и usage для стоимости сообщения.
class ResearchRouterReply {
  final String raw;
  final Map<String, dynamic>? usage;

  const ResearchRouterReply(this.raw, {this.usage});
}

/// Роутер-вызов выбранной модели: по теме решает английский
/// поисковый запрос и какие открытые базы реально нужны
/// (L26, решение Tedd 2026-12-24: выбор источников — на
/// усмотрение модели, а не чипами пользователя).
typedef ResearchRouter = Future<ResearchRouterReply?> Function(
  String topic,
);

/// Разобранное решение роутера.
class ResearchRoute {
  final String query;
  final Set<ResearchSourceGroup> sources;

  /// Русский поисковый запрос для Википедии/Wikidata (L69).
  final String queryRu;

  /// Место для погоды, как названо пользователем; пусто — место
  /// не названо, погоду не выдумываем (L69).
  final String place;

  /// ISO-код страны для статистики World Bank (RU, US, WLD…).
  final String countryCode;

  /// Ключ показателя из закрытого списка [worldBankIndicators]:
  /// код показателя придумывает не модель, а приложение (L69).
  final String indicator;

  const ResearchRoute(
    this.query,
    this.sources, {
    this.queryRu = '',
    this.place = '',
    this.countryCode = '',
    this.indicator = '',
  });
}

/// Закрытый список показателей World Bank: ключ роутера →
/// (код показателя, человеческая единица). Коды и формы ответов
/// проверены живыми запросами 2026-12-31 (api.worldbank.org/v2,
/// без ключа): SP.POP.TOTL, NY.GDP.MKTP.CD, NY.GDP.PCAP.CD,
/// SP.DYN.LE00.IN, FP.CPI.TOTL.ZG, SL.UEM.TOTL.ZS.
const Map<String, ({String code, String unit})> worldBankIndicators =
    <String, ({String code, String unit})>{
  'population': (code: 'SP.POP.TOTL', unit: 'человек'),
  'gdp': (code: 'NY.GDP.MKTP.CD', unit: 'долл. США, текущие цены'),
  'gdp_per_capita':
      (code: 'NY.GDP.PCAP.CD', unit: 'долл. США на человека, текущие цены'),
  'life_expectancy': (code: 'SP.DYN.LE00.IN', unit: 'лет'),
  'inflation': (code: 'FP.CPI.TOTL.ZG', unit: '% в год'),
  'unemployment':
      (code: 'SL.UEM.TOTL.ZS', unit: '% рабочей силы, оценка МОТ'),
};

/// Парсит JSON роутера. Допускает обёртку из текста/```json.
/// Возвращает null при невалидном JSON или отсутствии списка
/// sources — вызывающий уйдёт в fallback наука+медицина.
/// Пустой sources валиден: базы не нужны, обычный веб-поиск.
/// Непригодный query_en заменяется исходной темой.
ResearchRoute? parseResearchRoute(String? raw, {required String topic}) {
  if (raw == null) return null;
  final start = raw.indexOf('{');
  final end = raw.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(raw.substring(start, end + 1));
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final rawSources = decoded['sources'];
  if (rawSources is! List) return null;
  const byName = <String, ResearchSourceGroup>{
    'science': ResearchSourceGroup.science,
    'medicine': ResearchSourceGroup.medicine,
    'trials': ResearchSourceGroup.trials,
    'drugs': ResearchSourceGroup.drugs,
    'wikipedia': ResearchSourceGroup.wikipedia,
    'wikidata': ResearchSourceGroup.wikidata,
    'weather': ResearchSourceGroup.weather,
    'statistics': ResearchSourceGroup.statistics,
    'books': ResearchSourceGroup.books,
    // 'cyberleninka' намеренно отсутствует: см.
    // cyberleninkaUnavailableReason — честно выключена.
  };
  final sources = <ResearchSourceGroup>{
    for (final item in rawSources)
      if (byName[item.toString().trim().toLowerCase()] != null)
        byName[item.toString().trim().toLowerCase()]!,
  };
  final queryEn = decoded['query_en']?.toString();
  final cleaned = cleanTranslatedQuery(queryEn);
  var queryRu = decoded['query_ru']?.toString().trim() ?? '';
  if (queryRu.length > 200 || !containsCyrillic(queryRu)) {
    queryRu = containsCyrillic(topic) ? topic.trim() : '';
  }
  var place = decoded['place']?.toString().trim() ?? '';
  if (place.length < 2 || place.length > 80) place = '';
  var country = decoded['country']?.toString().trim().toUpperCase() ?? '';
  if (!RegExp(r'^[A-Z]{2,3}$').hasMatch(country)) country = '';
  var indicator =
      decoded['indicator']?.toString().trim().toLowerCase() ?? '';
  if (!worldBankIndicators.containsKey(indicator)) indicator = '';
  return ResearchRoute(
    cleaned ?? topic.trim(),
    sources,
    queryRu: queryRu,
    place: place,
    countryCode: country,
    indicator: indicator,
  );
}

/// Итог сбора источников: блок для задания модели и счётчики.
class ResearchSourcesResult {
  final String promptSuffix;
  final String queryUsed;
  final bool translated;
  final Map<String, dynamic>? translationUsage;
  final int paperCount;
  final int trialCount;
  final int drugCount;

  /// L69: счётчики общих источников.
  final int wikiCount;
  final int wikidataCount;
  final int bookCount;
  final int statisticCount;
  final bool weatherIncluded;

  /// Базы, которые выбрала модель-роутер (или fallback).
  final Set<ResearchSourceGroup> selectedSources;

  const ResearchSourcesResult({
    required this.promptSuffix,
    required this.queryUsed,
    this.translated = false,
    this.translationUsage,
    this.paperCount = 0,
    this.trialCount = 0,
    this.drugCount = 0,
    this.wikiCount = 0,
    this.wikidataCount = 0,
    this.bookCount = 0,
    this.statisticCount = 0,
    this.weatherIncluded = false,
    this.selectedSources = const <ResearchSourceGroup>{},
  });
}

bool containsCyrillic(String text) =>
    RegExp(r'[Ѐ-ӿ]').hasMatch(text);

/// Чистит ответ переводчика: первая строка, без кавычек и разметки.
/// Возвращает null, если запрос непригоден (пустой, всё ещё
/// кириллический или без латинских букв) — тогда ищем по исходному.
String? cleanTranslatedQuery(String? raw) {
  if (raw == null) return null;
  var q = raw.trim().split('\n').first.trim();
  q = q.replaceAll(RegExp(r'^[`"\x27«»\s]+|[`"\x27«»\s.]+$'), '').trim();
  if (q.isEmpty || q.length > 200) return null;
  if (containsCyrillic(q)) return null;
  if (!RegExp(r'[A-Za-z]').hasMatch(q)) return null;
  return q;
}

String _cleanText(String raw, {int maxChars = 1200}) {
  var text = raw
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'");
  text = text.replaceAllMapped(
    RegExp(r'&#(\d+);'),
    (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code == null ? ' ' : String.fromCharCode(code);
    },
  );
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length > maxChars) {
    text = '${text.substring(0, maxChars).trim()}…';
  }
  return text;
}

String _normalizeDoi(String raw) {
  var doi = raw.trim().toLowerCase();
  doi = doi
      .replaceFirst(RegExp(r'^https?://(dx\.)?doi\.org/'), '')
      .replaceFirst(RegExp(r'^doi:\s*'), '');
  return doi;
}

String _normalizeTitle(String raw) => raw
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9а-яё]+'), ' ')
    .trim();

/// Дедуп работ по DOI, arXiv ID и нормализованному названию;
/// порядок входа сохраняется (вызывающий чередует базы, чтобы
/// лимит не съела одна).
List<SourcePaper> dedupePapers(List<SourcePaper> papers, {int max = 8}) {
  final seen = <String>{};
  final out = <SourcePaper>[];
  for (final p in papers) {
    final keys = <String>[
      if (_normalizeDoi(p.doi).isNotEmpty) 'doi:${_normalizeDoi(p.doi)}',
      if (p.arxivId.trim().isNotEmpty)
        'arxiv:${p.arxivId.trim().toLowerCase().replaceAll(RegExp(r'v\d+$'), '')}',
      if (_normalizeTitle(p.title).isNotEmpty)
        'title:${_normalizeTitle(p.title)}',
    ];
    if (keys.any(seen.contains)) continue;
    seen.addAll(keys);
    out.add(p);
    if (out.length >= max) break;
  }
  return out;
}

/// Чередует списки разных баз по кругу: первая работа каждой базы,
/// затем вторая и так далее.
List<SourcePaper> _interleave(List<List<SourcePaper>> lists) {
  final out = <SourcePaper>[];
  var i = 0;
  var added = true;
  while (added) {
    added = false;
    for (final list in lists) {
      if (i < list.length) {
        out.add(list[i]);
        added = true;
      }
    }
    i++;
  }
  return out;
}

String? _tag(String xml, String name) {
  final m = RegExp(
    '<$name(?:\\s[^>]*)?>([\\s\\S]*?)</$name>',
  ).firstMatch(xml);
  return m?.group(1);
}

List<SourcePaper> parseArxivAtom(String body) {
  final papers = <SourcePaper>[];
  for (final entry in RegExp(r'<entry>([\s\S]*?)</entry>')
      .allMatches(body)
      .map((m) => m.group(1) ?? '')) {
    final title = _cleanText(_tag(entry, 'title') ?? '', maxChars: 400);
    if (title.isEmpty) continue;
    final idUrl = (_tag(entry, 'id') ?? '').trim();
    final arxivId = idUrl.split('/abs/').last.trim();
    final published = (_tag(entry, 'published') ?? '').trim();
    final authors = RegExp(r'<author>[\s\S]*?<name>([\s\S]*?)</name>')
        .allMatches(entry)
        .map((m) => _cleanText(m.group(1) ?? '', maxChars: 120))
        .where((a) => a.isNotEmpty)
        .toList();
    papers.add(SourcePaper(
      title: title,
      authors: authors.length > 6
          ? '${authors.take(6).join(', ')} и др.'
          : authors.join(', '),
      year: int.tryParse(published.length >= 4
          ? published.substring(0, 4)
          : ''),
      source: 'arXiv',
      url: idUrl.isEmpty ? 'https://arxiv.org/abs/$arxivId' : idUrl,
      doi: _cleanText(_tag(entry, 'arxiv:doi') ?? '', maxChars: 200),
      arxivId: arxivId,
      abstractText: _cleanText(_tag(entry, 'summary') ?? ''),
      preprint: true,
    ));
  }
  return papers;
}

/// Аннотация OpenAlex хранится инвертированным индексом
/// {слово: [позиции]} — восстанавливаем порядок слов.
String openAlexAbstract(Map<String, dynamic>? inverted) {
  if (inverted == null || inverted.isEmpty) return '';
  final placed = <int, String>{};
  inverted.forEach((word, positions) {
    if (positions is List) {
      for (final pos in positions) {
        if (pos is num) placed[pos.toInt()] = word;
      }
    }
  });
  if (placed.isEmpty) return '';
  final keys = placed.keys.toList()..sort();
  return _cleanText(<String>[for (final k in keys) placed[k]!].join(' '));
}

Map<String, dynamic>? _asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : null;

List<dynamic> _asList(dynamic v) => v is List ? v : const <dynamic>[];

String _asString(dynamic v) => v?.toString().trim() ?? '';

List<SourcePaper> parseOpenAlex(String body) {
  final decoded = jsonDecode(body);
  final root = _asMap(decoded);
  if (root == null) return const <SourcePaper>[];
  final papers = <SourcePaper>[];
  for (final raw in _asList(root['results'])) {
    final work = _asMap(raw);
    if (work == null) continue;
    final title =
        _cleanText(_asString(work['display_name']), maxChars: 400);
    if (title.isEmpty) continue;
    final doi = _normalizeDoi(_asString(work['doi']));
    final location = _asMap(work['primary_location']);
    final authors = <String>[];
    for (final rawAuthor in _asList(work['authorships'])) {
      final author = _asMap(_asMap(rawAuthor)?['author']);
      final name = _asString(author?['display_name']);
      if (name.isNotEmpty) authors.add(name);
    }
    papers.add(SourcePaper(
      title: title,
      authors: authors.length > 6
          ? '${authors.take(6).join(', ')} и др.'
          : authors.join(', '),
      year: (work['publication_year'] as num?)?.toInt(),
      source: 'OpenAlex',
      url: doi.isNotEmpty
          ? 'https://doi.org/$doi'
          : _asString(location?['landing_page_url']),
      doi: doi,
      abstractText:
          openAlexAbstract(_asMap(work['abstract_inverted_index'])),
      citationCount: (work['cited_by_count'] as num?)?.toInt(),
    ));
  }
  return papers;
}

List<SourcePaper> parseSemanticScholar(String body) {
  final root = _asMap(jsonDecode(body));
  if (root == null) return const <SourcePaper>[];
  final papers = <SourcePaper>[];
  for (final raw in _asList(root['data'])) {
    final paper = _asMap(raw);
    if (paper == null) continue;
    final title = _cleanText(_asString(paper['title']), maxChars: 400);
    if (title.isEmpty) continue;
    final external = _asMap(paper['externalIds']);
    final doi = _normalizeDoi(_asString(external?['DOI']));
    final authors = <String>[
      for (final rawAuthor in _asList(paper['authors']))
        if (_asString(_asMap(rawAuthor)?['name']).isNotEmpty)
          _asString(_asMap(rawAuthor)?['name']),
    ];
    papers.add(SourcePaper(
      title: title,
      authors: authors.length > 6
          ? '${authors.take(6).join(', ')} и др.'
          : authors.join(', '),
      year: (paper['year'] as num?)?.toInt(),
      source: 'Semantic Scholar',
      url: _asString(paper['url']).isNotEmpty
          ? _asString(paper['url'])
          : (doi.isNotEmpty ? 'https://doi.org/$doi' : ''),
      doi: doi,
      arxivId: _asString(external?['ArXiv']),
      abstractText: _cleanText(_asString(paper['abstract'])),
      citationCount: (paper['citationCount'] as num?)?.toInt(),
    ));
  }
  return papers;
}

List<SourcePaper> parseEuropePmc(String body) {
  final root = _asMap(jsonDecode(body));
  final results = _asList(_asMap(root?['resultList'])?['result']);
  final papers = <SourcePaper>[];
  for (final raw in results) {
    final item = _asMap(raw);
    if (item == null) continue;
    final title = _cleanText(_asString(item['title']), maxChars: 400);
    if (title.isEmpty) continue;
    final doi = _normalizeDoi(_asString(item['doi']));
    final source = _asString(item['source']);
    final id = _asString(item['id']);
    final openAccess = _asString(item['isOpenAccess']) == 'Y' ||
        _asString(item['inPMC']) == 'Y' ||
        _asString(item['inEPMC']) == 'Y';
    papers.add(SourcePaper(
      title: title,
      authors: _cleanText(_asString(item['authorString']), maxChars: 300),
      year: int.tryParse(_asString(item['pubYear'])),
      source: 'Europe PMC',
      url: doi.isNotEmpty
          ? 'https://doi.org/$doi'
          : (source.isNotEmpty && id.isNotEmpty
              ? 'https://europepmc.org/article/$source/$id'
              : ''),
      doi: doi,
      abstractText: _cleanText(_asString(item['abstractText'])),
      // PPR — препринты bioRxiv/medRxiv и подобных в Europe PMC.
      preprint: source == 'PPR',
      fullTextAvailable: openAccess,
      citationCount: (item['citedByCount'] as num?)?.toInt(),
    ));
  }
  return papers;
}

List<SourceTrial> parseClinicalTrials(String body) {
  final root = _asMap(jsonDecode(body));
  final trials = <SourceTrial>[];
  for (final raw in _asList(root?['studies'])) {
    final protocol = _asMap(_asMap(raw)?['protocolSection']);
    if (protocol == null) continue;
    final identification = _asMap(protocol['identificationModule']);
    final nctId = _asString(identification?['nctId']);
    final title = _cleanText(
      _asString(identification?['briefTitle']).isNotEmpty
          ? _asString(identification?['briefTitle'])
          : _asString(identification?['officialTitle']),
      maxChars: 400,
    );
    if (nctId.isEmpty || title.isEmpty) continue;
    final interventions = <String>[
      for (final rawIntervention
          in _asList(_asMap(protocol['armsInterventionsModule'])
              ?['interventions']))
        if (_asString(_asMap(rawIntervention)?['name']).isNotEmpty)
          _asString(_asMap(rawIntervention)?['name']),
    ];
    trials.add(SourceTrial(
      nctId: nctId,
      title: title,
      status: _asString(_asMap(protocol['statusModule'])?['overallStatus']),
      phases: _asList(_asMap(protocol['designModule'])?['phases'])
          .map(_asString)
          .where((p) => p.isNotEmpty)
          .join(', '),
      conditions: _asList(_asMap(protocol['conditionsModule'])?['conditions'])
          .map(_asString)
          .where((c) => c.isNotEmpty)
          .join(', '),
      interventions: interventions.join(', '),
      summary: _cleanText(
        _asString(_asMap(protocol['descriptionModule'])?['briefSummary']),
      ),
    ));
  }
  return trials;
}

String _firstText(dynamic value, {int maxChars = 500}) {
  final parts = <String>[
    for (final item in _asList(value))
      if (_asString(item).isNotEmpty) _asString(item),
  ];
  if (parts.isEmpty && value is String && value.trim().isNotEmpty) {
    parts.add(value.trim());
  }
  return _cleanText(parts.join(' '), maxChars: maxChars);
}

List<SourceDrugLabel> parseOpenFdaLabels(String body) {
  final root = _asMap(jsonDecode(body));
  final labels = <SourceDrugLabel>[];
  final seen = <String>{};
  for (final raw in _asList(root?['results'])) {
    final item = _asMap(raw);
    if (item == null) continue;
    final openFda = _asMap(item['openfda']);
    final brand = _firstText(openFda?['brand_name'], maxChars: 200);
    final generic = _firstText(openFda?['generic_name'], maxChars: 200);
    final substance = _firstText(openFda?['substance_name'], maxChars: 200);
    final title = <String>[
      if (brand.isNotEmpty) brand,
      if (generic.isNotEmpty &&
          generic.toLowerCase() != brand.toLowerCase())
        generic,
      if (brand.isEmpty && generic.isEmpty && substance.isNotEmpty)
        substance,
    ].join(' / ');
    if (title.isEmpty) continue;
    if (!seen.add(title.toLowerCase())) continue;
    final sections = <String>[
      if (_firstText(item['indications_and_usage']).isNotEmpty)
        'Показания: ${_firstText(item['indications_and_usage'])}',
      if (_firstText(item['dosage_and_administration']).isNotEmpty)
        'Дозировка: ${_firstText(item['dosage_and_administration'])}',
      if (_firstText(item['contraindications']).isNotEmpty)
        'Противопоказания: ${_firstText(item['contraindications'])}',
      if (_firstText(item['boxed_warning']).isNotEmpty)
        'Особое предупреждение: ${_firstText(item['boxed_warning'])}',
      if (_firstText(item['warnings']).isNotEmpty)
        'Предупреждения: ${_firstText(item['warnings'])}',
      if (_firstText(item['adverse_reactions']).isNotEmpty)
        'Побочные реакции из инструкции: '
            '${_firstText(item['adverse_reactions'])}',
    ];
    var effective = _asString(item['effective_time']);
    if (RegExp(r'^\d{8}$').hasMatch(effective)) {
      effective =
          '${effective.substring(0, 4)}-${effective.substring(4, 6)}-'
          '${effective.substring(6, 8)}';
    }
    labels.add(SourceDrugLabel(
      title: title,
      manufacturer:
          _firstText(openFda?['manufacturer_name'], maxChars: 200),
      effectiveDate: effective,
      text: _cleanText(sections.join(' '), maxChars: 1200),
    ));
    if (labels.length >= 3) break;
  }
  return labels;
}

List<SourceAdverseSignal> parseOpenFdaAdverseCounts(String body) {
  final root = _asMap(jsonDecode(body));
  final signals = <SourceAdverseSignal>[];
  for (final raw in _asList(root?['results'])) {
    final item = _asMap(raw);
    final term = _asString(item?['term']);
    final count = (item?['count'] as num?)?.toInt() ?? 0;
    if (term.isEmpty || count <= 0) continue;
    signals.add(SourceAdverseSignal(term, count));
    if (signals.length >= 8) break;
  }
  return signals;
}


/// L69: Википедия Action API, generator=search + extracts.
/// Форма проверена живым запросом 2026-12-31 (ru и en):
/// query.pages[] с title, extract, fullurl, index (порядок
/// выдачи поиска). Адрес берём из fullurl ответа, не собираем.
List<SourceReference> parseWikipediaSearch(String body, String lang) {
  final root = _asMap(jsonDecode(body));
  final pages = _asList(_asMap(root?['query'])?['pages']).toList()
    ..sort((a, b) {
      final ai = (_asMap(a)?['index'] as num?)?.toInt() ?? 999;
      final bi = (_asMap(b)?['index'] as num?)?.toInt() ?? 999;
      return ai.compareTo(bi);
    });
  final out = <SourceReference>[];
  for (final raw in pages) {
    final page = _asMap(raw);
    if (page == null) continue;
    final title = _cleanText(_asString(page['title']), maxChars: 300);
    final extract = _cleanText(_asString(page['extract']), maxChars: 900);
    if (title.isEmpty || extract.isEmpty) continue;
    out.add(SourceReference(
      title: title,
      source: 'Википедия ($lang)',
      url: _asString(page['fullurl']),
      text: extract,
    ));
    if (out.length >= 2) break;
  }
  return out;
}

/// L69: Wikidata wbsearchentities. Форма проверена живым
/// запросом 2026-12-31: search[] с id (Q…), label, description,
/// concepturi. Только идентификация сущности и её описание —
/// claims с P-кодами без подписей модели не отдаём, чтобы не
/// плодить неверные «факты».
List<SourceReference> parseWikidataSearch(String body) {
  final root = _asMap(jsonDecode(body));
  final out = <SourceReference>[];
  for (final raw in _asList(root?['search'])) {
    final item = _asMap(raw);
    if (item == null) continue;
    final label = _cleanText(_asString(item['label']), maxChars: 300);
    if (label.isEmpty) continue;
    final id = _asString(item['id']);
    out.add(SourceReference(
      title: label,
      source: 'Wikidata',
      url: id.isEmpty ? '' : 'https://www.wikidata.org/wiki/$id',
      meta: id,
      text: _cleanText(_asString(item['description']), maxChars: 300),
    ));
    if (out.length >= 3) break;
  }
  return out;
}

/// L69: Open Library search.json. Форма проверена живым
/// запросом 2026-12-31: docs[] с key (/works/OL…W), title,
/// author_name[], first_publish_year, edition_count,
/// has_fulltext. Это метаданные книг, не полные тексты.
List<SourceReference> parseOpenLibrarySearch(String body) {
  final root = _asMap(jsonDecode(body));
  final out = <SourceReference>[];
  for (final raw in _asList(root?['docs'])) {
    final doc = _asMap(raw);
    if (doc == null) continue;
    final title = _cleanText(_asString(doc['title']), maxChars: 300);
    if (title.isEmpty) continue;
    final authors = _asList(doc['author_name'])
        .map(_asString)
        .where((a) => a.isNotEmpty)
        .take(4)
        .join(', ');
    final year = (doc['first_publish_year'] as num?)?.toInt();
    final editions = (doc['edition_count'] as num?)?.toInt();
    final key = _asString(doc['key']);
    out.add(SourceReference(
      title: title,
      source: 'Open Library',
      url: key.startsWith('/works/')
          ? 'https://openlibrary.org$key'
          : '',
      meta: <String>[
        if (authors.isNotEmpty) authors,
        if (year != null) 'первое издание: $year',
        if (editions != null) 'изданий в каталоге: $editions',
        if (doc['has_fulltext'] == true) 'есть полный текст в Internet Archive',
      ].join(', '),
    ));
    if (out.length >= 5) break;
  }
  return out;
}

/// L69: World Bank API v2. Форма проверена живым запросом
/// 2026-12-31: ответ — массив [метаданные, строки], строка:
/// indicator{id,value}, country{id,value}, date (год), value
/// (число или null), unit (обычно пустой — единицу даёт наш
/// закрытый список показателей). Null-годы пропускаем честно.
List<SourceStatistic> parseWorldBankStatistics(
  String body, {
  required String unit,
}) {
  final decoded = jsonDecode(body);
  if (decoded is! List || decoded.length < 2) {
    return const <SourceStatistic>[];
  }
  final out = <SourceStatistic>[];
  for (final raw in _asList(decoded[1])) {
    final row = _asMap(raw);
    if (row == null) continue;
    final value = (row['value'] as num?)?.toDouble();
    final year = _asString(row['date']);
    if (value == null || year.isEmpty) continue;
    final indicator = _asMap(row['indicator']);
    final country = _asMap(row['country']);
    out.add(SourceStatistic(
      indicatorName: _asString(indicator?['value']),
      indicatorCode: _asString(indicator?['id']),
      country: _asString(country?['value']),
      countryCode: _asString(row['countryiso3code']).isNotEmpty
          ? _asString(row['countryiso3code'])
          : _asString(country?['id']),
      year: year,
      value: value,
      unit: _asString(row['unit']).isNotEmpty
          ? _asString(row['unit'])
          : unit,
    ));
    if (out.length >= 5) break;
  }
  return out;
}

/// L69: геокодинг Open-Meteo. Форма проверена живым запросом
/// 2026-12-31: results[] с name, latitude, longitude, country,
/// admin1, timezone. Берём первое совпадение выдачи API.
({String label, double latitude, double longitude})?
    parseOpenMeteoGeocoding(String body) {
  final root = _asMap(jsonDecode(body));
  for (final raw in _asList(root?['results'])) {
    final place = _asMap(raw);
    if (place == null) continue;
    final lat = (place['latitude'] as num?)?.toDouble();
    final lon = (place['longitude'] as num?)?.toDouble();
    final name = _asString(place['name']);
    if (lat == null || lon == null || name.isEmpty) continue;
    final label = <String>[
      name,
      if (_asString(place['admin1']).isNotEmpty &&
          _asString(place['admin1']) != name)
        _asString(place['admin1']),
      if (_asString(place['country']).isNotEmpty)
        _asString(place['country']),
    ].join(', ');
    return (label: label, latitude: lat, longitude: lon);
  }
  return null;
}

/// L69: прогноз Open-Meteo. Форма проверена живым запросом
/// 2026-12-31: current{time,temperature_2m,…}, daily —
/// параллельные массивы time[]/weather_code[]/temperature_2m_max[]…
SourceWeather? parseOpenMeteoForecast(
  String body, {
  required String placeLabel,
}) {
  final root = _asMap(jsonDecode(body));
  final current = _asMap(root?['current']);
  if (root == null || current == null) return null;
  final daily = _asMap(root?['daily']);
  final times = _asList(daily?['time']);
  final codes = _asList(daily?['weather_code']);
  final maxs = _asList(daily?['temperature_2m_max']);
  final mins = _asList(daily?['temperature_2m_min']);
  final precip = _asList(daily?['precipitation_sum']);
  final prob = _asList(daily?['precipitation_probability_max']);
  String numAt(List<dynamic> list, int i) =>
      i < list.length && list[i] is num ? '${list[i]}' : '—';
  final dailyLines = <String>[
    for (var i = 0; i < times.length && i < 3; i++)
      '${_asString(times[i])}: '
          '${weatherCodeLabel(i < codes.length && codes[i] is num ? (codes[i] as num).toInt() : null)}, '
          'от ${numAt(mins, i)} до ${numAt(maxs, i)} °C, '
          'осадки ${numAt(precip, i)} мм, '
          'вероятность осадков до ${numAt(prob, i)}%',
  ];
  return SourceWeather(
    placeLabel: placeLabel,
    timezone: _asString(root['timezone']),
    currentTime: _asString(current['time']),
    temperature: (current['temperature_2m'] as num?)?.toDouble(),
    apparentTemperature:
        (current['apparent_temperature'] as num?)?.toDouble(),
    humidity: (current['relative_humidity_2m'] as num?)?.toInt(),
    precipitation: (current['precipitation'] as num?)?.toDouble(),
    windSpeed: (current['wind_speed_10m'] as num?)?.toDouble(),
    weatherCode: (current['weather_code'] as num?)?.toInt(),
    dailyLines: dailyLines,
  );
}

class _DrugBundle {
  final List<SourceDrugLabel> labels;
  final List<SourceAdverseSignal> signals;
  final String signalDrug;

  const _DrugBundle(this.labels, this.signals, this.signalDrug);
}

class ResearchSourcesFetcher {
  final ResearchTransport _transport;
  final Duration sourceTimeout;

  ResearchSourcesFetcher({
    ResearchTransport? transport,
    this.sourceTimeout = const Duration(seconds: 10),
  }) : _transport = transport ?? _defaultTransport;

  static const Map<String, String> _headers = <String, String>{
    'User-Agent': 'GenTechChat/1.0 (research sources)',
    'Accept': 'application/json, application/atom+xml;q=0.9, */*;q=0.5',
  };

  static Future<ResearchHttpResponse> _defaultTransport(
    Uri url,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final response = await http.get(url, headers: headers).timeout(timeout);
    return ResearchHttpResponse(
      response.statusCode,
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
  }

  Future<String?> _get(Uri url) async {
    try {
      final response =
          await _transport(url, _headers, sourceTimeout)
              .timeout(sourceTimeout);
      if (response.statusCode != 200) return null;
      return response.body;
    } catch (_) {
      return null;
    }
  }

  Future<List<SourcePaper>> _arxiv(String query) async {
    final terms = query
        .split(RegExp(r'[^A-Za-z0-9\-]+'))
        .where((t) => t.length > 1)
        .take(8)
        .map((t) => 'all:$t')
        .join(' AND ');
    if (terms.isEmpty) return const <SourcePaper>[];
    final body = await _get(Uri.https('export.arxiv.org', '/api/query', {
      'search_query': terms,
      'start': '0',
      'max_results': '5',
      'sortBy': 'relevance',
    }));
    return body == null ? const <SourcePaper>[] : parseArxivAtom(body);
  }

  Future<List<SourcePaper>> _openAlex(String query) async {
    final body = await _get(Uri.https('api.openalex.org', '/works', {
      'search': query,
      'per-page': '5',
      'select': 'id,display_name,publication_year,doi,primary_location,'
          'abstract_inverted_index,authorships,cited_by_count',
    }));
    if (body == null) return const <SourcePaper>[];
    try {
      return parseOpenAlex(body);
    } catch (_) {
      return const <SourcePaper>[];
    }
  }

  Future<List<SourcePaper>> _semanticScholar(String query) async {
    // Один запрос без ключа: при 429 _get вернёт null и источник
    // молча пропускается, остальные базы продолжают работу.
    final body = await _get(Uri.https(
      'api.semanticscholar.org',
      '/graph/v1/paper/search',
      {
        'query': query,
        'limit': '5',
        'fields':
            'title,abstract,year,externalIds,url,citationCount,authors',
      },
    ));
    if (body == null) return const <SourcePaper>[];
    try {
      return parseSemanticScholar(body);
    } catch (_) {
      return const <SourcePaper>[];
    }
  }

  Future<List<SourcePaper>> _europePmc(String query) async {
    final body = await _get(Uri.https(
      'www.ebi.ac.uk',
      '/europepmc/webservices/rest/search',
      {
        'query': query,
        'format': 'json',
        'pageSize': '5',
        'resultType': 'core',
      },
    ));
    if (body == null) return const <SourcePaper>[];
    try {
      return parseEuropePmc(body);
    } catch (_) {
      return const <SourcePaper>[];
    }
  }

  Future<List<SourceTrial>> _trials(String query) async {
    final body = await _get(Uri.https(
      'clinicaltrials.gov',
      '/api/v2/studies',
      {
        'query.term': query,
        'pageSize': '5',
        'format': 'json',
        'fields': 'NCTId,BriefTitle,OfficialTitle,OverallStatus,Phase,'
            'Condition,InterventionName,BriefSummary',
      },
    ));
    if (body == null) return const <SourceTrial>[];
    try {
      return parseClinicalTrials(body).take(5).toList();
    } catch (_) {
      return const <SourceTrial>[];
    }
  }

  String _fdaPhrase(String value) =>
      '"${value.replaceAll('\\', ' ').replaceAll('"', ' ').trim()}"';

  Future<_DrugBundle> _drugs(String query) async {
    // Тема исследования может быть длинной («metformin side effects
    // in elderly»): пробуем фразу целиком, затем первые два слова и
    // первое слово как название препарата. Пустой результат не
    // выдумываем — просто нет записей.
    final words = query
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    final candidates = <String>[
      query.trim(),
      if (words.length > 2) words.take(2).join(' '),
      if (words.length > 1) words.first,
    ];
    final seenCandidates = <String>{};
    List<SourceDrugLabel> labels = const <SourceDrugLabel>[];
    var matched = '';
    for (final candidate in candidates) {
      if (candidate.isEmpty || !seenCandidates.add(candidate.toLowerCase())) {
        continue;
      }
      final phrase = _fdaPhrase(candidate);
      final body = await _get(Uri.https('api.fda.gov', '/drug/label.json', {
        'search': 'openfda.generic_name:$phrase OR '
            'openfda.brand_name:$phrase OR '
            'openfda.substance_name:$phrase',
        'limit': '10',
      }));
      if (body == null) continue;
      try {
        labels = parseOpenFdaLabels(body);
      } catch (_) {
        labels = const <SourceDrugLabel>[];
      }
      if (labels.isNotEmpty) {
        matched = candidate;
        break;
      }
    }
    if (labels.isEmpty) {
      return const _DrugBundle(
        <SourceDrugLabel>[],
        <SourceAdverseSignal>[],
        '',
      );
    }
    final signalDrug = labels.first.title.split(' / ').last.trim().isEmpty
        ? matched
        : labels.first.title.split(' / ').last.trim();
    final eventBody =
        await _get(Uri.https('api.fda.gov', '/drug/event.json', {
      'search':
          'patient.drug.medicinalproduct:${_fdaPhrase(signalDrug)}',
      'count': 'patient.reaction.reactionmeddrapt.exact',
      'limit': '8',
    }));
    var signals = const <SourceAdverseSignal>[];
    if (eventBody != null) {
      try {
        signals = parseOpenFdaAdverseCounts(eventBody);
      } catch (_) {
        signals = const <SourceAdverseSignal>[];
      }
    }
    return _DrugBundle(labels, signals, signalDrug);
  }

  // L69: общие источники. Все запросы — без ключей провайдеров:
  // заголовки только User-Agent/Accept из _headers, ключ модели
  // сюда никогда не попадает (безопасность #1059).

  Future<List<SourceReference>> _wikipediaOne(
    String lang,
    String query,
  ) async {
    if (query.trim().isEmpty) return const <SourceReference>[];
    final body = await _get(Uri.https('$lang.wikipedia.org', '/w/api.php', {
      'action': 'query',
      'generator': 'search',
      'gsrsearch': query.trim(),
      'gsrlimit': '2',
      'prop': 'extracts|info',
      'exintro': '1',
      'explaintext': '1',
      'exsentences': '3',
      'inprop': 'url',
      'format': 'json',
      'formatversion': '2',
    }));
    if (body == null) return const <SourceReference>[];
    try {
      return parseWikipediaSearch(body, lang);
    } catch (_) {
      return const <SourceReference>[];
    }
  }

  /// Русская и английская Википедия параллельно, если есть оба
  /// запроса; один язык не дублируем вторым запросом.
  Future<List<SourceReference>> _wikipedia(
    String queryRu,
    String queryEn,
  ) async {
    final lists = await Future.wait(<Future<List<SourceReference>>>[
      if (queryRu.trim().isNotEmpty) _wikipediaOne('ru', queryRu),
      if (queryEn.trim().isNotEmpty &&
          queryEn.trim().toLowerCase() != queryRu.trim().toLowerCase())
        _wikipediaOne('en', queryEn),
    ]);
    return <SourceReference>[for (final list in lists) ...list];
  }

  Future<List<SourceReference>> _wikidata(String query) async {
    if (query.trim().isEmpty) return const <SourceReference>[];
    final lang = containsCyrillic(query) ? 'ru' : 'en';
    final body = await _get(Uri.https('www.wikidata.org', '/w/api.php', {
      'action': 'wbsearchentities',
      'search': query.trim(),
      'language': lang,
      'uselang': lang,
      'type': 'item',
      'limit': '3',
      'format': 'json',
    }));
    if (body == null) return const <SourceReference>[];
    try {
      return parseWikidataSearch(body);
    } catch (_) {
      return const <SourceReference>[];
    }
  }

  Future<List<SourceReference>> _books(String query) async {
    if (query.trim().isEmpty) return const <SourceReference>[];
    final body = await _get(Uri.https('openlibrary.org', '/search.json', {
      'q': query.trim(),
      'limit': '5',
      'fields': 'key,title,author_name,first_publish_year,'
          'edition_count,has_fulltext',
    }));
    if (body == null) return const <SourceReference>[];
    try {
      return parseOpenLibrarySearch(body);
    } catch (_) {
      return const <SourceReference>[];
    }
  }

  Future<List<SourceStatistic>> _statistics(
    String countryCode,
    String indicatorKey,
  ) async {
    final indicator = worldBankIndicators[indicatorKey];
    if (indicator == null || countryCode.isEmpty) {
      return const <SourceStatistic>[];
    }
    final body = await _get(Uri.https(
      'api.worldbank.org',
      '/v2/country/$countryCode/indicator/${indicator.code}',
      {'format': 'json', 'mrv': '8', 'per_page': '10'},
    ));
    if (body == null) return const <SourceStatistic>[];
    try {
      return parseWorldBankStatistics(body, unit: indicator.unit);
    } catch (_) {
      return const <SourceStatistic>[];
    }
  }

  /// Погода только по названному месту: пустое место — null без
  /// единого запроса, город не выдумываем.
  Future<SourceWeather?> _weather(String place) async {
    if (place.trim().length < 2) return null;
    final lang = containsCyrillic(place) ? 'ru' : 'en';
    final geoBody = await _get(Uri.https(
      'geocoding-api.open-meteo.com',
      '/v1/search',
      {
        'name': place.trim(),
        'count': '3',
        'language': lang,
        'format': 'json',
      },
    ));
    if (geoBody == null) return null;
    ({String label, double latitude, double longitude})? found;
    try {
      found = parseOpenMeteoGeocoding(geoBody);
    } catch (_) {
      found = null;
    }
    if (found == null) return null;
    final body = await _get(Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': '${found.latitude}',
      'longitude': '${found.longitude}',
      'current': 'temperature_2m,relative_humidity_2m,'
          'apparent_temperature,precipitation,weather_code,'
          'wind_speed_10m',
      'daily': 'weather_code,temperature_2m_max,temperature_2m_min,'
          'precipitation_sum,precipitation_probability_max',
      'forecast_days': '3',
      'timezone': 'auto',
    }));
    if (body == null) return null;
    try {
      return parseOpenMeteoForecast(body, placeLabel: found.label);
    } catch (_) {
      return null;
    }
  }

  Future<T> _safe<T>(Future<T> future, T fallback) async {
    try {
      return await future.timeout(sourceTimeout);
    } catch (_) {
      return fallback;
    }
  }

  /// Собирает источники по теме. Какие базы нужны и английский
  /// запрос решает роутер-вызов модели [router] (L26); сбой или
  /// невалидный ответ — fallback наука+медицина по исходной теме,
  /// отправку не роняем. Пустой список баз от роутера — базы не
  /// дёргаем, исследование идёт обычным веб-поиском провайдера.
  /// [onSourcesChosen] — показ пользователю выбранных баз.
  Future<ResearchSourcesResult> fetchForTopic({
    required String topic,
    ResearchRouter? router,
    void Function(Set<ResearchSourceGroup> sources)? onSourcesChosen,
    // L62: создание документа любого типа — те же базы и роутер,
    // что в глубоком исследовании, в том числе при выключенном
    // поиске (Tedd, живой тест #1082). Меняется только wording
    // суффикса: документ, а не отчёт исследования.
    bool documentMode = false,
  }) async {
    var query = topic.trim();
    var queryRu = containsCyrillic(topic) ? topic.trim() : '';
    var place = '';
    var countryCode = '';
    var indicator = '';
    var sources = <ResearchSourceGroup>{
      ResearchSourceGroup.science,
      ResearchSourceGroup.medicine,
    };
    Map<String, dynamic>? routerUsage;
    if (query.isNotEmpty && router != null) {
      try {
        final reply =
            await router(query).timeout(const Duration(seconds: 30));
        // Usage учитываем, даже если JSON невалиден: вызов был.
        routerUsage = reply?.usage;
        final route = parseResearchRoute(reply?.raw, topic: query);
        if (route != null) {
          query = route.query;
          sources = route.sources;
          queryRu = route.queryRu;
          place = route.place;
          countryCode = route.countryCode;
          indicator = route.indicator;
        }
      } catch (_) {
        // Роутер не должен ломать исследование: fallback выше.
      }
    }
    final translated =
        containsCyrillic(topic) && !containsCyrillic(query);
    onSourcesChosen?.call(sources);
    if (sources.isEmpty || query.isEmpty) {
      return ResearchSourcesResult(
        promptSuffix: '',
        queryUsed: query,
        translated: translated,
        translationUsage: routerUsage,
        selectedSources: sources,
      );
    }

    final paperListsFuture = Future.wait(<Future<List<SourcePaper>>>[
      if (sources.contains(ResearchSourceGroup.science))
        _safe(_arxiv(query), const <SourcePaper>[]),
      if (sources.contains(ResearchSourceGroup.science))
        _safe(_openAlex(query), const <SourcePaper>[]),
      if (sources.contains(ResearchSourceGroup.science))
        _safe(_semanticScholar(query), const <SourcePaper>[]),
      if (sources.contains(ResearchSourceGroup.medicine))
        _safe(_europePmc(query), const <SourcePaper>[]),
    ]);
    final trialsFuture = sources.contains(ResearchSourceGroup.trials)
        ? _safe(_trials(query), const <SourceTrial>[])
        : Future<List<SourceTrial>>.value(const <SourceTrial>[]);
    final drugsFuture = sources.contains(ResearchSourceGroup.drugs)
        ? _safe(
            _drugs(query),
            const _DrugBundle(
              <SourceDrugLabel>[],
              <SourceAdverseSignal>[],
              '',
            ),
          )
        : Future<_DrugBundle>.value(const _DrugBundle(
            <SourceDrugLabel>[],
            <SourceAdverseSignal>[],
            '',
          ));

    // L69: общие источники параллельно с научными базами;
    // отказ любого не ломает остальные и отправку.
    final wikiFuture = sources.contains(ResearchSourceGroup.wikipedia)
        ? _safe(_wikipedia(queryRu, query), const <SourceReference>[])
        : Future<List<SourceReference>>.value(
            const <SourceReference>[]);
    final wikidataFuture = sources.contains(ResearchSourceGroup.wikidata)
        ? _safe(
            _wikidata(queryRu.isNotEmpty ? queryRu : query),
            const <SourceReference>[],
          )
        : Future<List<SourceReference>>.value(
            const <SourceReference>[]);
    final booksFuture = sources.contains(ResearchSourceGroup.books)
        ? _safe(_books(query), const <SourceReference>[])
        : Future<List<SourceReference>>.value(
            const <SourceReference>[]);
    final statisticsFuture =
        sources.contains(ResearchSourceGroup.statistics)
            ? _safe(
                _statistics(countryCode, indicator),
                const <SourceStatistic>[],
              )
            : Future<List<SourceStatistic>>.value(
                const <SourceStatistic>[]);
    final weatherFuture = sources.contains(ResearchSourceGroup.weather)
        ? _safe<SourceWeather?>(_weather(place), null)
        : Future<SourceWeather?>.value(null);

    final paperLists = await paperListsFuture;
    final trials = await trialsFuture;
    final drugs = await drugsFuture;
    final wiki = await wikiFuture;
    final wikidata = await wikidataFuture;
    final books = await booksFuture;
    final statistics = await statisticsFuture;
    final weather = await weatherFuture;
    final papers = dedupePapers(_interleave(paperLists), max: 8);

    return ResearchSourcesResult(
      promptSuffix: _buildPromptSuffix(
        query: query,
        translated: translated,
        papers: papers,
        trials: trials,
        drugs: drugs,
        wiki: wiki,
        wikidata: wikidata,
        books: books,
        statistics: statistics,
        weather: weather,
        // Честные пометки о выбранных, но не сработавших общих
        // источниках: место не названо / показатель не выбран.
        weatherNoPlace: sources.contains(ResearchSourceGroup.weather) &&
            place.trim().length < 2,
        statisticsUnresolved:
            sources.contains(ResearchSourceGroup.statistics) &&
                (countryCode.isEmpty || indicator.isEmpty),
        documentMode: documentMode,
      ),
      queryUsed: query,
      translated: translated,
      translationUsage: routerUsage,
      paperCount: papers.length,
      trialCount: trials.length,
      drugCount: drugs.labels.length,
      wikiCount: wiki.length,
      wikidataCount: wikidata.length,
      bookCount: books.length,
      statisticCount: statistics.length,
      weatherIncluded: weather != null,
      selectedSources: sources,
    );
  }

  String _buildPromptSuffix({
    required String query,
    required bool translated,
    required List<SourcePaper> papers,
    required List<SourceTrial> trials,
    required _DrugBundle drugs,
    List<SourceReference> wiki = const <SourceReference>[],
    List<SourceReference> wikidata = const <SourceReference>[],
    List<SourceReference> books = const <SourceReference>[],
    List<SourceStatistic> statistics = const <SourceStatistic>[],
    SourceWeather? weather,
    bool weatherNoPlace = false,
    bool statisticsUnresolved = false,
    bool documentMode = false,
  }) {
    final b = StringBuffer()
      ..writeln()
      ..writeln()
      ..writeln('--- Материалы открытых источников, полученные '
          'приложением (научные базы и общие источники) ---')
      ..writeln('Запрос к источникам: $query'
          '${translated ? ' (переведён приложением с русского)' : ''}')
      ..writeln(documentMode
          ? 'Материалы ниже на русском и английском; документ пиши на языке '
              'задания. Используй только реальные источники из баз '
              'ниже и поиска, если он включён: адреса и DOI не '
              'выдумывай, случайный источник утверждению не '
              'присваивай. Препринты помечай как не прошедшие '
              'рецензирование. По лекарствам и испытаниям давай '
              'информацию, не назначение; при личном применении '
              'советуй врача.'
          : 'Материалы ниже на русском и английском; отчёт пиши по-русски. '
              'Цитируй ссылки рядом с утверждениями, препринты помечай как '
              'не прошедшие рецензирование. По лекарствам и испытаниям '
              'давай информацию, не назначение; при личном применении '
              'советуй врача. Веб-поиск при этом не отменён: используй его '
              'для пробелов и свежих данных.');

    final hasAny = papers.isNotEmpty ||
        trials.isNotEmpty ||
        drugs.labels.isNotEmpty ||
        wiki.isNotEmpty ||
        wikidata.isNotEmpty ||
        books.isNotEmpty ||
        statistics.isNotEmpty ||
        weather != null;
    if (!hasAny) {
      b.writeln(documentMode
          ? 'Источники не вернули записей по этому запросу (или были '
              'недоступны). Не выдумывай статьи, испытания, '
              'инструкции, цифры и адреса источников: опирайся на '
              'поиск, если он включён, и честно отметь отсутствие '
              'записей, если это важно.'
          : 'Источники не вернули записей по этому запросу (или были '
              'недоступны). Не выдумывай статьи, испытания, '
              'инструкции и цифры: опирайся на веб-поиск и честно '
              'отметь отсутствие записей, если это важно для вывода.');
    }
    if (weatherNoPlace) {
      b.writeln('Погода не получена: место в задании не названо. '
          'Не выдумывай город и не давай погоду «вообще»: честно '
          'скажи, что нужно место.');
    }
    if (statisticsUnresolved) {
      b.writeln('Статистика World Bank не получена: страна или '
          'показатель из поддерживаемого списка не определены. '
          'Цифры не выдумывай.');
    }
    if (!hasAny) return b.toString();

    void references(String heading, List<SourceReference> items) {
      if (items.isEmpty) return;
      b
        ..writeln()
        ..writeln(heading);
      for (var i = 0; i < items.length; i++) {
        final r = items[i];
        b.writeln('${i + 1}. ${r.title} (${r.source}'
            '${r.meta.isEmpty ? '' : ', ${r.meta}'})');
        if (r.url.isNotEmpty) b.writeln('   Ссылка: ${r.url}');
        if (r.text.isNotEmpty) b.writeln('   ${r.text}');
      }
    }

    references('## Википедия (справочные факты и определения)', wiki);
    references('## Wikidata (сущности и описания)', wikidata);

    if (weather != null) {
      b
        ..writeln()
        ..writeln('## Погода Open-Meteo: ${weather.placeLabel}')
        ..writeln('Время данных: ${weather.currentTime}'
            '${weather.timezone.isEmpty ? '' : ' (${weather.timezone})'}; '
            'сейчас ${weatherCodeLabel(weather.weatherCode)}'
            '${weather.temperature == null ? '' : ', ${weather.temperature} °C'}'
            '${weather.apparentTemperature == null ? '' : ', ощущается как ${weather.apparentTemperature} °C'}'
            '${weather.humidity == null ? '' : ', влажность ${weather.humidity}%'}'
            '${weather.windSpeed == null ? '' : ', ветер ${weather.windSpeed} км/ч'}'
            '${weather.precipitation == null ? '' : ', осадки за час ${weather.precipitation} мм'}.');
      for (final line in weather.dailyLines) {
        b.writeln('- $line');
      }
      b.writeln('Источник: Open-Meteo (https://open-meteo.com). '
          'Это прогноз модели погоды, а не измерение: подавай с '
          'местом и датами, как выше.');
    }

    if (statistics.isNotEmpty) {
      final first = statistics.first;
      b
        ..writeln()
        ..writeln('## Статистика World Bank: ${first.indicatorName} '
            '(${first.indicatorCode}), ${first.country} '
            '(${first.countryCode})');
      for (final point in statistics) {
        b.writeln('- ${point.year}: '
            '${formatStatisticValue(point.value)} ${point.unit}');
      }
      b.writeln('Источник: World Bank, показатель '
          '${first.indicatorCode} '
          '(https://data.worldbank.org/indicator/'
          '${first.indicatorCode}?locations=${first.countryCode}). '
          'Цифры приводи с годом и единицей, как выше; более '
          'свежие годы не додумывай.');
    }

    references('## Книги Open Library (каталог, не полные тексты)',
        books);

    if (papers.isNotEmpty) {
      b
        ..writeln()
        ..writeln('## Научные статьи и медицина (первоисточники)');
      for (var i = 0; i < papers.length; i++) {
        final p = papers[i];
        final meta = <String>[
          p.source,
          if (p.year != null) '${p.year}',
          if (p.preprint) 'препринт, не рецензирован',
          if (p.fullTextAvailable) 'открытый полный текст доступен',
          if (p.citationCount != null) 'цитирований: ${p.citationCount}',
        ].join(', ');
        b.writeln('${i + 1}. ${p.title} ($meta)');
        if (p.authors.isNotEmpty) b.writeln('   Авторы: ${p.authors}');
        if (p.url.isNotEmpty) b.writeln('   Ссылка: ${p.url}');
        if (p.doi.isNotEmpty && !p.url.contains(p.doi)) {
          b.writeln('   DOI: https://doi.org/${p.doi}');
        }
        if (p.abstractText.isNotEmpty) {
          b.writeln('   Аннотация: ${p.abstractText}');
        }
      }
    }

    if (trials.isNotEmpty) {
      b
        ..writeln()
        ..writeln('## Клинические испытания (ClinicalTrials.gov)');
      for (var i = 0; i < trials.length; i++) {
        final t = trials[i];
        final meta = <String>[
          t.nctId,
          if (t.status.isNotEmpty) 'статус: ${t.status}',
          if (t.phases.isNotEmpty) 'фаза: ${t.phases}',
        ].join(', ');
        b.writeln('${i + 1}. ${t.title} ($meta)');
        if (t.conditions.isNotEmpty) {
          b.writeln('   Состояния: ${t.conditions}');
        }
        if (t.interventions.isNotEmpty) {
          b.writeln('   Вмешательства/препараты: ${t.interventions}');
        }
        b.writeln('   Ссылка: ${t.url}');
        if (t.summary.isNotEmpty) b.writeln('   Описание: ${t.summary}');
      }
    }

    if (drugs.labels.isNotEmpty) {
      b
        ..writeln()
        ..writeln('## Лекарства: инструкции openFDA (США)');
      for (var i = 0; i < drugs.labels.length; i++) {
        final d = drugs.labels[i];
        final meta = <String>[
          if (d.manufacturer.isNotEmpty) d.manufacturer,
          if (d.effectiveDate.isNotEmpty)
            'редакция инструкции: ${d.effectiveDate}',
        ].join(', ');
        b.writeln('${i + 1}. ${d.title}${meta.isEmpty ? '' : ' ($meta)'}');
        if (d.text.isNotEmpty) b.writeln('   ${d.text}');
      }
      if (drugs.signals.isNotEmpty) {
        b
          ..writeln()
          ..writeln('### Сигналы побочных эффектов openFDA '
              '(${drugs.signalDrug})')
          ..writeln('Это подсчёт спонтанных сообщений в FDA, а не '
              'доказательство причинности и не частота побочного '
              'эффекта: сообщения могут дублироваться и не имеют '
              'знаменателя. Подавай только как сигналы сообщений.');
        for (final s in drugs.signals) {
          b.writeln('- ${s.term}: ${s.count} сообщений');
        }
      }
    }
    return b.toString();
  }
}
