// L69-general-sources: Википедия ru/en, Wikidata, погода
// Open-Meteo по названному месту, статистика World Bank цифрами
// с годом, книги Open Library — в роутере исследования и
// документов наряду с научными базами (Tedd 2026-12-31:
// «Давай и киберленинку тоже»).
// КиберЛенинка честно выключена: публичного поискового API нет,
// robots.txt запрещает /search и /api/, OAI-PMH — только списки
// метаданных без поиска по теме (проверено живыми запросами
// 2026-12-31). Фикстуры ниже — реальные формы ответов API из
// той же проверки, у каждого источника своя.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/services/research_sources.dart';

// ru.wikipedia.org/w/api.php generator=search+extracts.
String _wikiRuJson() => jsonEncode({
      'batchcomplete': true,
      'query': {
        'pages': [
          {
            'pageid': 164924,
            'ns': 0,
            'title': 'Фотосинтез',
            'index': 1,
            'extract': 'Фотосинтез — сложный химический процесс '
                'преобразования энергии видимого света в энергию '
                'химических связей органических веществ.',
            'fullurl': 'https://ru.wikipedia.org/wiki/Фотосинтез',
          },
        ],
      },
    });

// en.wikipedia.org/w/api.php, та же форма, другой язык/запрос.
String _wikiEnJson() => jsonEncode({
      'batchcomplete': true,
      'query': {
        'pages': [
          {
            'pageid': 24544,
            'ns': 0,
            'title': 'Photosynthesis',
            'index': 1,
            'extract': 'Photosynthesis is a system of biological '
                'processes by which autotrophic organisms convert '
                'light energy into chemical energy.',
            'fullurl': 'https://en.wikipedia.org/wiki/Photosynthesis',
          },
        ],
      },
    });

// www.wikidata.org/w/api.php action=wbsearchentities.
String _wikidataJson() => jsonEncode({
      'searchinfo': {'search': 'Москва'},
      'search': [
        {
          'id': 'Q649',
          'title': 'Q649',
          'concepturi': 'http://www.wikidata.org/entity/Q649',
          'url': '//www.wikidata.org/wiki/Q649',
          'label': 'Москва',
          'description': 'столица и крупнейший город России',
        },
      ],
    });

// geocoding-api.open-meteo.com/v1/search.
String _geocodingJson() => jsonEncode({
      'results': [
        {
          'id': 524901,
          'name': 'Москва',
          'latitude': 55.75204,
          'longitude': 37.61781,
          'country_code': 'RU',
          'timezone': 'Europe/Moscow',
          'population': 10381222,
          'country': 'Россия',
          'admin1': 'Москва',
        },
      ],
    });

// api.open-meteo.com/v1/forecast: current + параллельные daily.
String _forecastJson() => jsonEncode({
      'latitude': 55.7817,
      'longitude': 37.570797,
      'timezone': 'Europe/Moscow',
      'current_units': {'temperature_2m': '°C'},
      'current': {
        'time': '2026-12-31T11:00',
        'temperature_2m': 0.8,
        'relative_humidity_2m': 94,
        'apparent_temperature': -2.7,
        'precipitation': 0.0,
        'weather_code': 3,
        'wind_speed_10m': 9.7,
      },
      'daily': {
        'time': ['2026-12-31', '2027-01-01', '2027-01-02'],
        'weather_code': [51, 71, 71],
        'temperature_2m_max': [1.1, 1.0, -0.3],
        'temperature_2m_min': [0.2, -0.3, -2.0],
        'precipitation_sum': [0.0, 0.3, 3.6],
        'precipitation_probability_max': [5, 38, 82],
      },
    });

// api.worldbank.org/v2: массив [мета, строки], value может
// быть null у свежих лет.
String _worldBankJson() => jsonEncode([
      {
        'page': 1,
        'pages': 1,
        'per_page': 10,
        'total': 3,
        'sourceid': '2',
        'lastupdated': '2026-12-16',
      },
      [
        {
          'indicator': {'id': 'SP.POP.TOTL', 'value': 'Population, total'},
          'country': {'id': 'RU', 'value': 'Russian Federation'},
          'countryiso3code': 'RUS',
          'date': '2026',
          'value': null,
          'unit': '',
          'decimal': 0,
        },
        {
          'indicator': {'id': 'SP.POP.TOTL', 'value': 'Population, total'},
          'country': {'id': 'RU', 'value': 'Russian Federation'},
          'countryiso3code': 'RUS',
          'date': '2025',
          'value': 143513328,
          'unit': '',
          'decimal': 0,
        },
        {
          'indicator': {'id': 'SP.POP.TOTL', 'value': 'Population, total'},
          'country': {'id': 'RU', 'value': 'Russian Federation'},
          'countryiso3code': 'RUS',
          'date': '2024',
          'value': 143669648,
          'unit': '',
          'decimal': 0,
        },
      ],
    ]);

// openlibrary.org/search.json.
String _openLibraryJson() => jsonEncode({
      'numFound': 3782,
      'docs': [
        {
          'key': '/works/OL166894W',
          'title': 'Преступление и наказание',
          'author_name': ['Фёдор Достоевский'],
          'first_publish_year': 1866,
          'edition_count': 1181,
          'has_fulltext': true,
        },
      ],
    });

ResearchTransport _transport(
  List<Uri> calls, {
  List<Map<String, String>>? seenHeaders,
  Set<String> failHosts = const <String>{},
}) {
  return (url, headers, timeout) async {
    calls.add(url);
    seenHeaders?.add(headers);
    if (failHosts.contains(url.host)) {
      return const ResearchHttpResponse(500, 'boom');
    }
    return switch (url.host) {
      'ru.wikipedia.org' => ResearchHttpResponse(200, _wikiRuJson()),
      'en.wikipedia.org' => ResearchHttpResponse(200, _wikiEnJson()),
      'www.wikidata.org' => ResearchHttpResponse(200, _wikidataJson()),
      'geocoding-api.open-meteo.com' =>
        ResearchHttpResponse(200, _geocodingJson()),
      'api.open-meteo.com' => ResearchHttpResponse(200, _forecastJson()),
      'api.worldbank.org' => ResearchHttpResponse(200, _worldBankJson()),
      'openlibrary.org' => ResearchHttpResponse(200, _openLibraryJson()),
      _ => const ResearchHttpResponse(404, ''),
    };
  };
}

ResearchRouter _routerJson(Map<String, dynamic> json,
    {Map<String, dynamic>? usage}) {
  return (topic) async =>
      ResearchRouterReply(jsonEncode(json), usage: usage);
}

void main() {
  test('L69-ROUTER-PARSE: новые источники, место, страна, показатель; '
      'КиберЛенинка и выдуманный показатель отброшены', () {
    final route = parseResearchRoute(
      jsonEncode({
        'query_en': 'weather in Moscow population of Russia',
        'query_ru': 'погода в Москве население России',
        'sources': [
          'wikipedia',
          'weather',
          'statistics',
          'cyberleninka',
        ],
        'place': 'Москва',
        'country': 'ru',
        'indicator': 'population',
      }),
      topic: 'погода в Москве и население России',
    );
    expect(route, isNotNull);
    expect(route!.sources, {
      ResearchSourceGroup.wikipedia,
      ResearchSourceGroup.weather,
      ResearchSourceGroup.statistics,
    });
    expect(route.place, 'Москва');
    expect(route.countryCode, 'RU');
    expect(route.indicator, 'population');
    expect(route.queryRu, contains('население'));

    // Модель не может выдумать код показателя или страну:
    // вне закрытого списка — честно пусто, запроса не будет.
    final invented = parseResearchRoute(
      jsonEncode({
        'query_en': 'x',
        'sources': ['statistics'],
        'country': 'Россия',
        'indicator': 'XX.FAKE.CODE',
      }),
      topic: 'статистика',
    );
    expect(invented!.countryCode, isEmpty);
    expect(invented.indicator, isEmpty);
    expect(cyberleninkaUnavailableReason, contains('robots.txt'));
  });

  test('L69-PARSERS: формы ответов каждого источника', () {
    final wikiRu = parseWikipediaSearch(_wikiRuJson(), 'ru').single;
    expect(wikiRu.title, 'Фотосинтез');
    expect(wikiRu.source, 'Википедия (ru)');
    expect(wikiRu.url, contains('ru.wikipedia.org'));

    final wikiEn = parseWikipediaSearch(_wikiEnJson(), 'en').single;
    expect(wikiEn.title, 'Photosynthesis');
    expect(wikiEn.source, 'Википедия (en)');

    final wikidata = parseWikidataSearch(_wikidataJson()).single;
    expect(wikidata.title, 'Москва');
    expect(wikidata.meta, 'Q649');
    expect(wikidata.url, 'https://www.wikidata.org/wiki/Q649');
    expect(wikidata.text, contains('столица'));

    final place = parseOpenMeteoGeocoding(_geocodingJson());
    expect(place!.label, 'Москва, Россия');
    expect(place.latitude, closeTo(55.75204, 0.0001));

    final weather =
        parseOpenMeteoForecast(_forecastJson(), placeLabel: place.label)!;
    expect(weather.temperature, 0.8);
    expect(weatherCodeLabel(weather.weatherCode), 'пасмурно');
    expect(weather.dailyLines.length, 3);
    expect(weather.dailyLines.first, contains('2026-12-31'));
    expect(weather.dailyLines.first, contains('морось'));

    final stats =
        parseWorldBankStatistics(_worldBankJson(), unit: 'человек');
    // Null-год пропущен, цифры с годами остались.
    expect(stats.length, 2);
    expect(stats.first.year, '2025');
    expect(stats.first.value, 143513328);
    expect(formatStatisticValue(stats.first.value), '143 513 328');
    expect(formatStatisticValue(8.71986939402666), '8,72');

    final book = parseOpenLibrarySearch(_openLibraryJson()).single;
    expect(book.title, 'Преступление и наказание');
    expect(book.meta, contains('Достоевский'));
    expect(book.meta, contains('1866'));
    expect(book.url, 'https://openlibrary.org/works/OL166894W');
  });

  test('L69-WIKIPEDIA: ru и en параллельно, адреса настоящие',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'что такое фотосинтез',
      router: _routerJson({
        'query_en': 'photosynthesis',
        'query_ru': 'фотосинтез',
        'sources': ['wikipedia', 'wikidata'],
      }),
    );
    expect(
      calls.map((u) => u.host).toSet(),
      {'ru.wikipedia.org', 'en.wikipedia.org', 'www.wikidata.org'},
    );
    expect(result.wikiCount, 2);
    expect(result.wikidataCount, 1);
    expect(result.promptSuffix, contains('## Википедия'));
    expect(result.promptSuffix, contains('ru.wikipedia.org'));
    expect(result.promptSuffix, contains('en.wikipedia.org'));
    expect(result.promptSuffix, contains('## Wikidata'));
  });

  test('L69-WEATHER: названное место — геокодинг и прогноз; '
      'без места — ни запроса, ни выдуманного города', () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'какая погода в Москве завтра',
      router: _routerJson({
        'query_en': 'weather in Moscow',
        'query_ru': 'погода в Москве',
        'sources': ['weather'],
        'place': 'Москва',
      }),
    );
    expect(result.weatherIncluded, isTrue);
    expect(
      calls.map((u) => u.host).toList(),
      ['geocoding-api.open-meteo.com', 'api.open-meteo.com'],
    );
    expect(calls.first.queryParameters['name'], 'Москва');
    expect(result.promptSuffix, contains('## Погода Open-Meteo: Москва'));
    expect(result.promptSuffix, contains('пасмурно'));
    expect(result.promptSuffix, contains('2027-01-01'));

    final noPlaceCalls = <Uri>[];
    final noPlace = await ResearchSourcesFetcher(
      transport: _transport(noPlaceCalls),
    ).fetchForTopic(
      topic: 'какая завтра погода',
      router: _routerJson({
        'query_en': 'weather tomorrow',
        'query_ru': 'погода завтра',
        'sources': ['weather'],
        'place': null,
      }),
    );
    expect(noPlaceCalls, isEmpty);
    expect(noPlace.weatherIncluded, isFalse);
    expect(noPlace.promptSuffix, contains('место в задании не названо'));
    expect(noPlace.promptSuffix, contains('Не выдумывай город'));
  });

  test('L69-STATISTICS-BOOKS: цифры с годом и единицей, книги каталога',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'население России и книги Достоевского',
      documentMode: true,
      router: _routerJson({
        'query_en': 'population of Russia Dostoevsky books',
        'query_ru': 'население России книги Достоевского',
        'sources': ['statistics', 'books'],
        'country': 'RU',
        'indicator': 'population',
      }),
    );
    final wb = calls.singleWhere((u) => u.host == 'api.worldbank.org');
    expect(wb.path, '/v2/country/RU/indicator/SP.POP.TOTL');
    expect(result.statisticCount, 2);
    expect(result.promptSuffix, contains('## Статистика World Bank'));
    expect(result.promptSuffix, contains('2025: 143 513 328 человек'));
    expect(result.promptSuffix, contains('data.worldbank.org'));
    expect(result.bookCount, 1);
    expect(result.promptSuffix, contains('## Книги Open Library'));
    expect(result.promptSuffix, contains('Преступление и наказание'));
    // Документ: wording документа сохранён.
    expect(result.promptSuffix, contains('документ пиши на языке задания'));
  });

  test('L69-FAILURE: отказ источника не ломает остальные и ответ',
      () async {
    final calls = <Uri>[];
    final result = await ResearchSourcesFetcher(
      transport: _transport(
        calls,
        failHosts: {'ru.wikipedia.org', 'api.worldbank.org'},
      ),
    ).fetchForTopic(
      topic: 'фотосинтез и население России',
      router: _routerJson({
        'query_en': 'photosynthesis',
        'query_ru': 'фотосинтез',
        'sources': ['wikipedia', 'statistics', 'books'],
        'country': 'RU',
        'indicator': 'population',
      }),
    );
    // Английская Википедия и книги дошли, упавшие — честно без
    // подмены данных.
    expect(result.wikiCount, 1);
    expect(result.statisticCount, 0);
    expect(result.bookCount, 1);
    expect(result.promptSuffix, contains('Photosynthesis'));
    expect(result.promptSuffix, isNot(contains('143 513 328')));
  });

  test('L69-NO-KEYS: ключи провайдеров внешним источникам не уходят',
      () async {
    final calls = <Uri>[];
    final headers = <Map<String, String>>[];
    await ResearchSourcesFetcher(
      transport: _transport(calls, seenHeaders: headers),
    ).fetchForTopic(
      topic: 'погода в Москве, население России, фотосинтез',
      router: _routerJson({
        'query_en': 'photosynthesis',
        'query_ru': 'фотосинтез',
        'sources': [
          'wikipedia',
          'wikidata',
          'weather',
          'statistics',
          'books',
        ],
        'place': 'Москва',
        'country': 'RU',
        'indicator': 'population',
      }),
    );
    expect(calls, isNotEmpty);
    for (final h in headers) {
      expect(h.keys.toSet(), {'User-Agent', 'Accept'});
    }
    for (final url in calls) {
      final text = url.toString().toLowerCase();
      expect(text, isNot(contains('api_key')));
      expect(text, isNot(contains('apikey')));
      expect(text, isNot(contains('authorization')));
      expect(text, isNot(contains('bearer')));
      // КиберЛенинку не дёргаем вообще.
      expect(url.host, isNot(contains('cyberleninka')));
    }
    // В самом сервисе источников ключа провайдера нет как понятия.
    final src =
        File('lib/services/research_sources.dart').readAsStringSync();
    expect(src, isNot(contains('apiKey')));
    expect(src, isNot(contains('Authorization')));
  });

  test('L69-DOCUMENT-EMPTY: пустой выбор для документа — без '
      'источников, цена роутера учтена, источники показаны', () async {
    final calls = <Uri>[];
    Set<ResearchSourceGroup>? shown;
    final result = await ResearchSourcesFetcher(
      transport: _transport(calls),
    ).fetchForTopic(
      topic: 'рецепт борща',
      documentMode: true,
      onSourcesChosen: (sources) => shown = sources,
      router: _routerJson(
        {
          'query_en': 'borscht recipe',
          'query_ru': 'рецепт борща',
          'sources': <String>[],
        },
        usage: {'cost': 0.12, 'prompt_tokens': 90},
      ),
    );
    expect(calls, isEmpty);
    expect(result.promptSuffix, isEmpty);
    expect(result.selectedSources, isEmpty);
    expect(shown, isEmpty);
    expect(result.translationUsage?['cost'], 0.12);
  });

  test('L69-WIRING: роутер в чате знает новые источники, показ до '
      'основного запроса, цена роутера в журнале', () {
    final src = File('lib/screens/chat_screen.dart').readAsStringSync();
    for (final name in [
      '"wikipedia"',
      '"wikidata"',
      '"weather"',
      '"statistics"',
      '"books"',
      'КиберЛенинка ',
      'недоступна, её не выбирай',
      'place null и weather',
      'life_expectancy',
    ]) {
      expect(src, contains(name), reason: name);
    }
    // Показ выбранных источников snack-ом сразу после роутера и
    // цена роутера отдельной записью журнала FinanceKind.router
    // + preliminaryUsage в стоимость сообщения (как раньше).
    expect(src, contains("onSourcesChosen: (sources)"));
    expect(src, contains("_snack('Источники: \$labels')"));
    expect(src, contains('kind: FinanceKind.router'));
    expect(src, contains('preliminaryUsage = result.translationUsage'));
    expect(src, contains("note: 'выбор источников'"));
    // Подписи новых источников для snack.
    expect(researchSourceGroupLabel(ResearchSourceGroup.weather),
        'погода Open-Meteo');
    expect(researchSourceGroupLabel(ResearchSourceGroup.statistics),
        'статистика World Bank');
  });
}
