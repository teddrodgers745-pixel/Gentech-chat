// L25-research-sources: открытые научные/медицинские базы в
// исследовании (решение Tedd 2026-12-24).
// - arXiv/OpenAlex/Semantic Scholar + Europe PMC, ClinicalTrials.gov,
//   openFDA инструкции и сигналы побочных эффектов.
// - Наука+медицина по умолчанию, испытания+лекарства — тапом.
// - Кириллическая тема переводится в английский запрос, сбой
//   перевода и сбой базы отправку не ломают.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/services/research_sources.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

const _arxivXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom"
      xmlns:arxiv="http://arxiv.org/schemas/atom">
  <entry>
    <id>http://arxiv.org/abs/2402.10245v1</id>
    <title>Brief overview on Bacteriophage therapy</title>
    <published>2024-02-15T07:05:33Z</published>
    <summary>Phages &amp; antibiotics compared.</summary>
    <author><name>Ann Author</name></author>
    <author><name>Bob Writer</name></author>
    <arxiv:doi>10.1000/phage.1</arxiv:doi>
  </entry>
</feed>
''';

String _openAlexJson() => jsonEncode({
      'results': [
        {
          'display_name': 'Phage therapy review',
          'publication_year': 2023,
          'doi': 'https://doi.org/10.1000/review.2',
          'cited_by_count': 42,
          'primary_location': {
            'landing_page_url': 'https://example.org/review',
          },
          'authorships': [
            {
              'author': {'display_name': 'Cara Scientist'},
            },
          ],
          'abstract_inverted_index': {
            'Phages': [0],
            'kill': [1],
            'bacteria': [2],
          },
        },
      ],
    });

String _semanticJson() => jsonEncode({
      'data': [
        {
          'title': 'Phage therapy review',
          'abstract': 'Duplicate of the OpenAlex work.',
          'year': 2023,
          'url': 'https://semanticscholar.org/paper/x',
          'citationCount': 40,
          'externalIds': {'DOI': '10.1000/review.2', 'ArXiv': null},
          'authors': [
            {'name': 'Cara Scientist'},
          ],
        },
        {
          'title': 'Resistance evolution under phage pressure',
          'abstract': 'Bacteria evolve resistance.',
          'year': 2022,
          'url': 'https://semanticscholar.org/paper/y',
          'citationCount': 7,
          'externalIds': {'DOI': '10.1000/resistance.3'},
          'authors': [
            {'name': 'Dan Researcher'},
          ],
        },
      ],
    });

String _europeJson() => jsonEncode({
      'resultList': {
        'result': [
          {
            'id': '35304254',
            'source': 'MED',
            'doi': '10.1000/phage.1',
            'title': 'Brief overview on Bacteriophage therapy',
            'authorString': 'Author A, Writer B.',
            'pubYear': '2024',
            'abstractText': '<h4>Background</h4> Duplicate by DOI.',
            'isOpenAccess': 'Y',
            'inPMC': 'Y',
            'citedByCount': 3,
          },
          {
            'id': '999',
            'source': 'PPR',
            'doi': '10.1101/2026.01.01.1',
            'title': 'Phage cocktails preprint',
            'authorString': 'Eve Medic.',
            'pubYear': '2026',
            'abstractText': 'Cocktails &amp; outcomes.',
            'isOpenAccess': 'N',
            'inPMC': 'N',
          },
        ],
      },
    });

String _trialsJson() => jsonEncode({
      'studies': [
        {
          'protocolSection': {
            'identificationModule': {
              'nctId': 'NCT02664740',
              'briefTitle': 'Phage Therapy Versus Placebo',
            },
            'statusModule': {'overallStatus': 'RECRUITING'},
            'designModule': {
              'phases': ['PHASE1', 'PHASE2'],
            },
            'conditionsModule': {
              'conditions': ['Diabetic Foot Ulcer'],
            },
            'armsInterventionsModule': {
              'interventions': [
                {'name': 'Phage cocktail'},
                {'name': 'Placebo'},
              ],
            },
            'descriptionModule': {
              'briefSummary': 'Randomized phage trial.',
            },
          },
        },
      ],
    });

String _fdaLabelJson() => jsonEncode({
      'results': [
        {
          'openfda': {
            'brand_name': ['GLUCOPHAGE'],
            'generic_name': ['METFORMIN HYDROCHLORIDE'],
            'substance_name': ['METFORMIN HYDROCHLORIDE'],
            'manufacturer_name': ['Example Labs'],
          },
          'effective_time': '20240115',
          'indications_and_usage': ['For type 2 diabetes.'],
          'dosage_and_administration': ['Take with meals.'],
          'contraindications': ['Severe renal impairment.'],
          'warnings': ['Lactic acidosis risk.'],
          'adverse_reactions': ['Nausea and diarrhea.'],
        },
      ],
    });

String _fdaEventJson() => jsonEncode({
      'results': [
        {'term': 'NAUSEA', 'count': 30624},
        {'term': 'DIARRHOEA', 'count': 28489},
      ],
    });

ResearchTransport _transport(
  List<Uri> calls, {
  Set<String> failHosts = const <String>{},
}) {
  return (url, headers, timeout) async {
    calls.add(url);
    if (failHosts.contains(url.host)) {
      return const ResearchHttpResponse(500, 'boom');
    }
    return switch (url.host) {
      'export.arxiv.org' => const ResearchHttpResponse(200, _arxivXml),
      'api.openalex.org' => ResearchHttpResponse(200, _openAlexJson()),
      'api.semanticscholar.org' =>
        ResearchHttpResponse(200, _semanticJson()),
      'www.ebi.ac.uk' => ResearchHttpResponse(200, _europeJson()),
      'clinicaltrials.gov' => ResearchHttpResponse(200, _trialsJson()),
      'api.fda.gov' => ResearchHttpResponse(
          200,
          url.path.contains('event') ? _fdaEventJson() : _fdaLabelJson(),
        ),
      _ => const ResearchHttpResponse(404, ''),
    };
  };
}

ResearchRouter _router(
  List<String> sources, {
  String? queryEn,
  Map<String, dynamic>? usage,
  List<String>? seenTopics,
}) {
  return (topic) async {
    seenTopics?.add(topic);
    final q = queryEn ?? topic;
    final list = sources.map((e) => '"$e"').join(', ');
    return ResearchRouterReply(
      '{"query_en": "$q", "sources": [$list]}',
      usage: usage,
    );
  };
}

void main() {
  tearDown(() {
    selectedChatTool.value = null;
  });

  test('L26-ROUTER-PARSE: JSON роутера, пустой список, мусор', () {
    final route = parseResearchRoute(
      '```json\n{"query_en": "metformin side effects", '
      '"sources": ["medicine", "trials", "drugs", "unknown"]}\n```',
      topic: 'метформин побочные эффекты',
    );
    expect(route, isNotNull);
    expect(route!.query, 'metformin side effects');
    expect(route.sources, {
      ResearchSourceGroup.medicine,
      ResearchSourceGroup.trials,
      ResearchSourceGroup.drugs,
    });

    final empty = parseResearchRoute(
      '{"query_en": "best pizza in Rome", "sources": []}',
      topic: 'лучшая пицца в Риме',
    );
    expect(empty!.sources, isEmpty);

    expect(parseResearchRoute('не json', topic: 'тема'), isNull);
    expect(
      parseResearchRoute('{"query_en": "x"}', topic: 'тема'),
      isNull,
    );
    // Непригодный query_en — исходная тема, источники сохраняются.
    final badQuery = parseResearchRoute(
      '{"query_en": "метформин", "sources": ["drugs"]}',
      topic: 'метформин',
    );
    expect(badQuery!.query, 'метформин');
    expect(badQuery.sources, {ResearchSourceGroup.drugs});
  });

  test('L25-PARSERS: все базы разбираются из фикстур', () {
    final arxiv = parseArxivAtom(_arxivXml).single;
    expect(arxiv.title, contains('Bacteriophage'));
    expect(arxiv.preprint, isTrue);
    expect(arxiv.doi, '10.1000/phage.1');
    expect(arxiv.abstractText, contains('Phages & antibiotics'));

    final openAlex = parseOpenAlex(_openAlexJson()).single;
    expect(openAlex.abstractText, 'Phages kill bacteria');
    expect(openAlex.url, 'https://doi.org/10.1000/review.2');

    final semantic = parseSemanticScholar(_semanticJson());
    expect(semantic.length, 2);
    expect(semantic.first.citationCount, 40);

    final europe = parseEuropePmc(_europeJson());
    expect(europe.first.fullTextAvailable, isTrue);
    expect(europe.first.abstractText, contains('Background Duplicate'));
    expect(europe.last.preprint, isTrue);

    final trial = parseClinicalTrials(_trialsJson()).single;
    expect(trial.nctId, 'NCT02664740');
    expect(trial.phases, 'PHASE1, PHASE2');
    expect(trial.url, 'https://clinicaltrials.gov/study/NCT02664740');

    final label = parseOpenFdaLabels(_fdaLabelJson()).single;
    expect(label.title, contains('METFORMIN'));
    expect(label.effectiveDate, '2024-01-15');
    expect(label.text, contains('Противопоказания'));

    final signals = parseOpenFdaAdverseCounts(_fdaEventJson());
    expect(signals.first.term, 'NAUSEA');
    expect(signals.first.count, 30624);
  });

  test('L25-DEDUPE-LIMIT: дубли по DOI убраны, лимит 8', () {
    final papers = dedupePapers([
      for (var i = 0; i < 12; i++)
        SourcePaper(
          title: 'Paper $i',
          source: 'test',
          doi: '10.1000/${i == 11 ? 0 : i}',
        ),
    ]);
    expect(papers.length, 8);
    expect(papers.map((p) => p.doi).toSet().length, 8);
  });

  test('L25-FETCH: базы параллельно, дедуп между наукой и медициной',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'bacteriophage therapy',
      router: _router(['science', 'medicine']),
    );
    // Модель выбрала науку и медицину: arXiv, OpenAlex, Semantic
    // Scholar, Europe PMC; испытаний и лекарств в вызовах нет.
    expect(result.selectedSources, {
      ResearchSourceGroup.science,
      ResearchSourceGroup.medicine,
    });
    expect(calls.length, 4);
    expect(
      calls.map((u) => u.host),
      isNot(contains('clinicaltrials.gov')),
    );
    expect(calls.map((u) => u.host), isNot(contains('api.fda.gov')));
    // 1 arXiv + 1 OpenAlex + 2 Semantic + 2 Europe = 6, дубли по DOI
    // (arXiv=Europe, OpenAlex=Semantic) убраны.
    expect(result.paperCount, 4);
    expect(result.promptSuffix, contains('отчёт пиши по-русски'));
    expect(result.promptSuffix, contains('препринт, не рецензирован'));
    expect(result.promptSuffix, contains('https://doi.org/10.1000/phage.1'));
  });

  test('L25-TRIALS-DRUGS: испытания и лекарства с честными пометками',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'metformin',
      router: _router(['trials', 'drugs']),
    );
    expect(
      calls.map((u) => u.host).toSet(),
      {'clinicaltrials.gov', 'api.fda.gov'},
    );
    expect(result.trialCount, 1);
    expect(result.drugCount, 1);
    expect(result.promptSuffix, contains('NCT02664740'));
    expect(result.promptSuffix, contains('инструкции openFDA'));
    expect(
      result.promptSuffix,
      contains('не доказательство причинности'),
    );
    expect(result.promptSuffix, contains('NAUSEA: 30624 сообщений'));
    expect(
      result.promptSuffix,
      contains('давай информацию, не назначение'),
    );
  });

  test('L25-FAILURE: сбой базы не роняет остальные и отправку', () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(
        calls,
        failHosts: {'export.arxiv.org', 'api.semanticscholar.org'},
      ),
    ).fetchForTopic(
      topic: 'bacteriophage therapy',
      router: _router(['science', 'medicine']),
    );
    expect(result.paperCount, greaterThan(0));
    expect(result.promptSuffix, contains('OpenAlex'));

    final empty = await ResearchSourcesFetcher(
      transport: _transport(
        <Uri>[],
        failHosts: {
          'export.arxiv.org',
          'api.openalex.org',
          'api.semanticscholar.org',
          'www.ebi.ac.uk',
        },
      ),
    ).fetchForTopic(
      topic: 'bacteriophage therapy',
      router: _router(['science', 'medicine']),
    );
    expect(empty.paperCount, 0);
    expect(empty.promptSuffix, contains('Не выдумывай статьи'));
  });

  test('L26-ROUTER-TRANSLATE: кириллица уходит английским запросом, '
      'английская тема тоже проходит роутер', () async {
    final calls = <Uri>[];
    final seen = <String>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'бактериофаги против антибиотикорезистентных бактерий',
      router: _router(
        ['science', 'medicine'],
        queryEn: 'bacteriophage therapy antibiotic resistant bacteria',
        usage: {'prompt_tokens': 40, 'completion_tokens': 8, 'cost': 0.01},
        seenTopics: seen,
      ),
    );
    expect(seen.single, contains('бактериофаги'));
    expect(result.translated, isTrue);
    expect(result.queryUsed, contains('bacteriophage'));
    expect(result.translationUsage?['cost'], 0.01);
    for (final url in calls) {
      expect(url.toString(), isNot(contains('бактериофаги')));
    }

    final englishSeen = <String>[];
    final englishCalls = <Uri>[];
    await ResearchSourcesFetcher(
      transport: _transport(englishCalls),
    ).fetchForTopic(
      topic: 'metformin longevity',
      router: _router(
        ['medicine', 'trials', 'drugs'],
        seenTopics: englishSeen,
      ),
    );
    expect(englishSeen.single, 'metformin longevity');
    expect(
      englishCalls.map((u) => u.host),
      containsAll(['www.ebi.ac.uk', 'clinicaltrials.gov', 'api.fda.gov']),
    );
    expect(
      englishCalls.map((u) => u.host),
      isNot(contains('export.arxiv.org')),
    );
  });

  test('L26-ROUTER-EMPTY: пустой список — базы не дёргаются', () async {
    final calls = <Uri>[];
    Set<ResearchSourceGroup>? shown;
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'лучшая пицца в Риме',
      router: _router([], queryEn: 'best pizza in Rome'),
      onSourcesChosen: (sources) => shown = sources,
    );
    expect(calls, isEmpty);
    expect(result.promptSuffix, isEmpty);
    expect(result.selectedSources, isEmpty);
    expect(shown, isEmpty);
    // Usage роутера всё равно учитывается в стоимости.
    expect(result.queryUsed, 'best pizza in Rome');
  });

  test('L26-ROUTER-FALLBACK: сбой роутера — наука и медицина', () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'бактериофаги',
      router: (topic) async => throw StateError('provider down'),
    );
    expect(result.selectedSources, {
      ResearchSourceGroup.science,
      ResearchSourceGroup.medicine,
    });
    expect(result.translated, isFalse);
    expect(result.queryUsed, 'бактериофаги');
    expect(calls.map((u) => u.host), contains('www.ebi.ac.uk'));
    expect(
      calls.map((u) => u.host),
      isNot(contains('clinicaltrials.gov')),
    );

    final invalidCalls = <Uri>[];
    final invalid = await ResearchSourcesFetcher(
      transport: _transport(invalidCalls),
    ).fetchForTopic(
      topic: 'aging biology',
      router: (topic) async =>
          const ResearchRouterReply('извините, не могу'),
    );
    expect(invalid.selectedSources, {
      ResearchSourceGroup.science,
      ResearchSourceGroup.medicine,
    });
    expect(invalidCalls, isNotEmpty);
  });

  testWidgets('L26-NO-CHIPS: чипов источников нет, только чип '
      'инструмента', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: TextChatInput(
              capabilities: const ActiveModelCapabilities(
                kind: ActiveModelKind.text,
                modelId: 'test/model',
                normalizedId: 'test/model',
              ),
              controller: controller,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
    await tester.pumpAndSettle();
    // L26: в шторке нет заголовка «Инструменты» и описания под ним,
    // сразу список; описание каждого инструмента остаётся.
    expect(find.text('Инструменты'), findsNothing);
    expect(
      find.textContaining('Готовые скрипты'),
      findsNothing,
    );
    expect(find.text('Глубокое исследование'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('chat_tool_deep_research')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat_tool_chip')), findsOneWidget);
    for (final key in [
      'research_source_science',
      'research_source_medicine',
      'research_source_trials',
      'research_source_drugs',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing);
    }
    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('Научные статьи'), findsNothing);
    expect(find.text('Испытания'), findsNothing);
  });
}
