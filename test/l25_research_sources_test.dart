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

void main() {
  tearDown(() {
    selectedChatTool.value = null;
    researchSourcesSelection.value = const ResearchSourcesSelection();
  });

  test('L25-DEFAULTS: наука и медицина вкл, испытания и лекарства выкл',
      () {
    const selection = ResearchSourcesSelection();
    expect(selection.science, isTrue);
    expect(selection.medicine, isTrue);
    expect(selection.trials, isFalse);
    expect(selection.drugs, isFalse);
    final toggled = selection.toggled(ResearchSourceGroup.drugs);
    expect(toggled.drugs, isTrue);
    expect(toggled.science, isTrue);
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
      selection: const ResearchSourcesSelection(),
    );
    // arXiv, OpenAlex, Semantic Scholar, Europe PMC; испытания и
    // лекарства выключены — их хостов в вызовах нет.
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
      selection: const ResearchSourcesSelection(
        science: false,
        medicine: false,
        trials: true,
        drugs: true,
      ),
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
      selection: const ResearchSourcesSelection(),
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
      selection: const ResearchSourcesSelection(),
    );
    expect(empty.paperCount, 0);
    expect(empty.promptSuffix, contains('Не выдумывай статьи'));
  });

  test('L25-TRANSLATE: кириллица уходит в базы английским запросом',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'бактериофаги против антибиотикорезистентных бактерий',
      selection: const ResearchSourcesSelection(),
      translator: (topic) async => const TranslatedResearchQuery(
        'bacteriophage therapy antibiotic resistant bacteria',
        usage: {'prompt_tokens': 40, 'completion_tokens': 8, 'cost': 0.01},
      ),
    );
    expect(result.translated, isTrue);
    expect(result.queryUsed, contains('bacteriophage'));
    expect(result.translationUsage?['cost'], 0.01);
    for (final url in calls) {
      expect(url.toString(), isNot(contains('бактериофаги')));
    }
    expect(
      calls.any((u) => u.toString().contains('bacteriophage')),
      isTrue,
    );
  });

  test('L25-TRANSLATE-FALLBACK: сбой перевода — исходный текст',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'бактериофаги',
      selection: const ResearchSourcesSelection(
        medicine: false,
      ),
      translator: (topic) async => throw StateError('provider down'),
    );
    expect(result.translated, isFalse);
    expect(result.queryUsed, 'бактериофаги');
    expect(calls, isNotEmpty);
  });

  testWidgets('L25-CHIPS: чипы источников под исследованием',
      (tester) async {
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
    expect(
      find.byKey(const ValueKey('research_source_science')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('chat_tool_deep_research')),
    );
    await tester.pumpAndSettle();

    FilterChip chip(String key) =>
        tester.widget<FilterChip>(find.byKey(ValueKey(key)));
    expect(chip('research_source_science').selected, isTrue);
    expect(chip('research_source_medicine').selected, isTrue);
    expect(chip('research_source_trials').selected, isFalse);
    expect(chip('research_source_drugs').selected, isFalse);

    await tester.tap(find.byKey(const ValueKey('research_source_drugs')));
    await tester.pumpAndSettle();
    expect(researchSourcesSelection.value.drugs, isTrue);
    expect(chip('research_source_drugs').selected, isTrue);
  });
}
