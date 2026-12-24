// L24-link-local-fetch: выжимка по ссылке читает страницу локально
// с телефона (живой тест #954: провайдерский fetch на share.google
// вернул только редирект). Успех — текст в задание без провайдерских
// инструментов, неудача — прежний provider fallback, приватные
// адреса блокируются.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/search/search_strategy.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/services/local_page_fetcher.dart';

const _article = 'Фермент юности и искусственная клетка стали главными '
    'темами обзора научных прорывов года. Исследователи показали, что '
    'новая терапия замедляет старение тканей у лабораторных животных, '
    'а искусственная клетка впервые синтезировала белки вне живого '
    'организма. Отдельный раздел посвящён чипу для зрения: устройство '
    'передаёт сигналы напрямую в зрительный нерв и уже прошло первые '
    'испытания на добровольцах с тяжёлой потерей зрения. Авторы '
    'подчёркивают, что до клинического применения ещё далеко, но '
    'результаты 2026 года заметно приблизили эти технологии к '
    'практике и вызвали интерес инвесторов и регуляторов.';

String _html(String body) =>
    '<html><head><title>Фермент юности — Forbes Life</title>'
    '<style>.x{color:red}</style><script>var secret=1;</script></head>'
    '<body><nav>Меню Главная Рубрики</nav><article><h1>Заголовок</h1>'
    '<p>$body</p><p>Цифры &amp; факты: рост на 25&nbsp;% за год, '
    '&#171;прорыв&#187; по оценке редакции.</p></article>'
    '<footer>Подвал сайта, контакты, реклама</footer></body></html>';

LocalPageFetcher _fetcher(
  Future<LocalPageResponse> Function(Uri, Map<String, String>) handler,
) {
  return LocalPageFetcher(
    transport: (url, headers, timeout) => handler(url, headers),
    // Тестовый резолвер: публичный адрес, в сеть не ходим.
    resolver: (host) async => [InternetAddress('93.184.216.34')],
  );
}

void main() {
  test('L24-EXTRACT: скрипты/стили/навигация вырезаны, сущности '
      'декодированы', () {
    final extracted = extractReadableText(_html(_article));
    expect(extracted.title, 'Фермент юности — Forbes Life');
    expect(extracted.text, contains('Фермент юности'));
    expect(extracted.text, contains('Цифры & факты'));
    expect(extracted.text, contains('25 %'));
    expect(extracted.text, contains('«прорыв»'));
    expect(extracted.text, isNot(contains('secret')));
    expect(extracted.text, isNot(contains('color:red')));
    expect(extracted.text, isNot(contains('Меню Главная')));
    expect(extracted.text, isNot(contains('Подвал сайта')));
  });

  test('L24-REDIRECT: цепочка share.google → статья читается локально',
      () async {
    final seen = <String>[];
    final fetcher = _fetcher((url, headers) async {
      seen.add(url.toString());
      expect(headers['User-Agent'], contains('Mozilla/5.0'));
      if (url.host == 'share.google') {
        return const LocalPageResponse(
          statusCode: 302,
          headers: {
            'location': [
              'https://www.forbes.ru/forbeslife/574370-ferment',
            ],
            'set-cookie': ['session=abc; Path=/'],
          },
        );
      }
      expect(headers['Cookie'], 'session=abc');
      return LocalPageResponse(
        statusCode: 200,
        headers: const {
          'content-type': ['text/html; charset=utf-8'],
        },
        bodyBytes: utf8.encode(_html(_article)),
      );
    });
    final result =
        await fetcher.fetch('https://share.google/TwjBaoZ9OJncYGhjl');
    expect(result.ok, isTrue, reason: result.failure ?? '');
    expect(result.finalUrl, contains('forbes.ru/forbeslife/574370'));
    expect(result.text, contains('искусственная клетка'));
    expect(seen.length, 2);

    // Успешное локальное чтение: провайдерский fetch не нужен,
    // текст и итоговый URL уходят в задание.
    final plan = planLinkSummaryLocalFetch([result]);
    expect(plan.needsProviderFetch, isFalse);
    expect(plan.promptSuffix, contains('прочитанный приложением локально'));
    expect(plan.promptSuffix, contains('forbes.ru/forbeslife/574370'));
    expect(plan.promptSuffix, contains('Фермент юности'));
    final tools = ChatService.builtinSearchTools(
      baseUrl: 'https://polza.ai/api/v1',
      model: 'test/model',
      searchEnabled: true,
      mode: SearchMode.provider,
      webSearchSupported: true,
      needsFetch: plan.needsProviderFetch,
      suppressSearch: true,
      fetchUrls: plan.providerFetchUrls,
    );
    expect(tools, isEmpty);
  });

  test('L24-FALLBACK: 403 локально — ссылка остаётся провайдеру',
      () async {
    final fetcher = _fetcher((url, headers) async {
      return const LocalPageResponse(statusCode: 403);
    });
    final result = await fetcher.fetch('https://example.com/article');
    expect(result.ok, isFalse);
    expect(result.failure, contains('403'));
    final plan = planLinkSummaryLocalFetch([result]);
    expect(plan.needsProviderFetch, isTrue);
    expect(plan.providerFetchUrls, ['https://example.com/article']);
    expect(plan.promptSuffix, isEmpty);
    // Fallback — прежнее поведение на обоих провайдерах.
    for (final base in ['https://polza.ai/api/v1', 'https://routerai.ru/api/v1']) {
      final tools = ChatService.builtinSearchTools(
        baseUrl: base,
        model: 'test/model',
        searchEnabled: false,
        mode: SearchMode.provider,
        webSearchSupported: true,
        needsFetch: plan.needsProviderFetch,
        suppressSearch: true,
        fetchUrls: plan.providerFetchUrls,
      );
      expect(tools.single['type'], endsWith('web_fetch'));
    }
  });

  test('L24-FALLBACK: JS-стена с малым текстом не считается успехом',
      () async {
    final fetcher = _fetcher((url, headers) async {
      return LocalPageResponse(
        statusCode: 200,
        headers: const {
          'content-type': ['text/html; charset=utf-8'],
        },
        bodyBytes: utf8.encode(
          '<html><body><p>Please enable JavaScript to continue.</p>'
          '</body></html>',
        ),
      );
    });
    final result = await fetcher.fetch('https://example.com/app');
    expect(result.ok, isFalse);
  });

  test('L24-SSRF: приватные адреса и редирект во внутреннюю сеть '
      'блокируются', () async {
    var calls = 0;
    final fetcher = _fetcher((url, headers) async {
      calls++;
      return const LocalPageResponse(
        statusCode: 302,
        headers: {
          'location': ['http://192.168.1.1/admin'],
        },
      );
    });
    for (final bad in [
      'http://127.0.0.1:8080/',
      'http://localhost/admin',
      'http://10.0.0.5/',
      'http://172.16.0.1/',
      'http://[::1]/',
      'http://2130706433/',
      'file:///etc/passwd',
    ]) {
      final r = await fetcher.fetch(bad);
      expect(r.ok, isFalse, reason: bad);
    }
    expect(calls, 0, reason: 'заблокированные адреса не запрашиваются');

    final redirected = await fetcher.fetch('https://example.com/go');
    expect(redirected.ok, isFalse);
    expect(redirected.failure, contains('приватный'));
    expect(calls, 1, reason: 'второй хоп во внутреннюю сеть не уходит');
  });

  test('L24-SSRF: хост, резолвящийся в приватный адрес, блокируется',
      () async {
    final fetcher = LocalPageFetcher(
      transport: (url, headers, timeout) async =>
          const LocalPageResponse(statusCode: 200),
      resolver: (host) async => [InternetAddress('192.168.0.10')],
    );
    final r = await fetcher.fetch('https://sneaky.example.com/');
    expect(r.ok, isFalse);
    expect(r.failure, contains('внутреннюю сеть'));
  });

  test('L24-PLACEHOLDERS: многоходовые подсказки не врут после '
      'первого хода', () {
    final exam = kChatTools.firstWhere((t) => t.id == 'exam_prep');
    final plan = kChatTools.firstWhere((t) => t.id == 'plan_estimate');
    expect(exam.placeholder, 'Тема или ваш ответ…');
    expect(plan.placeholder, 'Задача или уточнение…');
  });
}
