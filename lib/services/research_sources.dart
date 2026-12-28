// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// L25-research-sources: открытые научные и медицинские базы для
/// инструмента «Глубокое исследование» (решение Tedd 2026-12-24).
///
/// Приложение само запрашивает бесплатные API без ключей и отдаёт
/// модели первоисточники с аннотациями и ссылками; веб-поиск и
/// чтение страниц провайдера при этом не отключаются. Сбой любой
/// базы не ломает отправку: остальные источники идут дальше, а если
/// записей нет совсем, модель честно предупреждается об этом.

enum ResearchSourceGroup { science, medicine, trials, drugs }

/// Человеческие названия групп источников — только для показа
/// пользователю, какие базы выбрала модель (L26: переключателей
/// нет, выбор на усмотрение модели, вызовы к базам бесплатны).
String researchSourceGroupLabel(ResearchSourceGroup group) =>
    switch (group) {
      ResearchSourceGroup.science => 'научные статьи',
      ResearchSourceGroup.medicine => 'медицина',
      ResearchSourceGroup.trials => 'испытания',
      ResearchSourceGroup.drugs => 'лекарства',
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

  const ResearchRoute(this.query, this.sources);
}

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
  };
  final sources = <ResearchSourceGroup>{
    for (final item in rawSources)
      if (byName[item.toString().trim().toLowerCase()] != null)
        byName[item.toString().trim().toLowerCase()]!,
  };
  final queryEn = decoded['query_en']?.toString();
  final cleaned = cleanTranslatedQuery(queryEn);
  return ResearchRoute(cleaned ?? topic.trim(), sources);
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

    final paperLists = await paperListsFuture;
    final trials = await trialsFuture;
    final drugs = await drugsFuture;
    final papers = dedupePapers(_interleave(paperLists), max: 8);

    return ResearchSourcesResult(
      promptSuffix: _buildPromptSuffix(
        query: query,
        translated: translated,
        papers: papers,
        trials: trials,
        drugs: drugs,
        documentMode: documentMode,
      ),
      queryUsed: query,
      translated: translated,
      translationUsage: routerUsage,
      paperCount: papers.length,
      trialCount: trials.length,
      drugCount: drugs.labels.length,
      selectedSources: sources,
    );
  }

  String _buildPromptSuffix({
    required String query,
    required bool translated,
    required List<SourcePaper> papers,
    required List<SourceTrial> trials,
    required _DrugBundle drugs,
    bool documentMode = false,
  }) {
    final b = StringBuffer()
      ..writeln()
      ..writeln()
      ..writeln('--- Материалы открытых научных и медицинских баз, '
          'полученные приложением ---')
      ..writeln('Запрос к базам: $query'
          '${translated ? ' (переведён приложением с русского)' : ''}')
      ..writeln(documentMode
          ? 'Источники ниже на английском; документ пиши на языке '
              'задания. Используй только реальные источники из баз '
              'ниже и поиска, если он включён: адреса и DOI не '
              'выдумывай, случайный источник утверждению не '
              'присваивай. Препринты помечай как не прошедшие '
              'рецензирование. По лекарствам и испытаниям давай '
              'информацию, не назначение; при личном применении '
              'советуй врача.'
          : 'Источники ниже на английском; отчёт пиши по-русски. '
              'Цитируй ссылки рядом с утверждениями, препринты помечай как '
              'не прошедшие рецензирование. По лекарствам и испытаниям '
              'давай информацию, не назначение; при личном применении '
              'советуй врача. Веб-поиск при этом не отменён: используй его '
              'для пробелов и свежих данных.');

    if (papers.isEmpty && trials.isEmpty && drugs.labels.isEmpty) {
      b.writeln(documentMode
          ? 'Базы не вернули записей по этому запросу (или были '
              'недоступны). Не выдумывай статьи, испытания и '
              'инструкции и не придумывай адреса источников: '
              'опирайся на поиск, если он включён, и честно отметь '
              'отсутствие записей в базах, если это важно.'
          : 'Базы не вернули записей по этому запросу (или были '
              'недоступны). Не выдумывай статьи, испытания и инструкции: '
              'опирайся на веб-поиск и честно отметь отсутствие записей '
              'в базах, если это важно для вывода.');
      return b.toString();
    }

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
