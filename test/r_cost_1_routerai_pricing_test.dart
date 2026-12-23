// Тест задачи R-COST-1-pricing: оценка стоимости по image_pricing /
// video_pricing с учётом pricing_units и чтение фактической цены
// в рублях (usage.cost + /api/v1/generation).
//
// Фикстуры цен — из живого каталога RouterAI (GET /api/v1/models,
// сверено 2026-12): sourceful/riverflow-v2.5-pro image_pricing —
// variant null -> 14.0909158, "2k" -> 16.258749, "4k" -> 18.4265822
// (рубли, поля currency нет); recraft/recraft-v4-vector —
// pricing.image_output 8.6713328 с pricing_units.image_output == "image";
// kwaivgi/kling-v4.0 — «Секунда видео: от 17 ₽» (сайт каталога).
//
// R-COST-1-pricing-heal1 (лог CI run 47574245570, шаг Analyze Code):
//  1) missing_identifier 134:68 — символ `$` в описании теста
//     «(рендер без символа $)» внутри одинарной строки запускал
//     строковую интерполяцию (`$)` — парсер ждал идентификатор).
//     Экранировано: `\$`.
//  2) Пока файл не парсился, семантические ошибки в нём не показывались.
//     `c` имеет тип MessageCost? (fromUsage возвращает nullable), а
//     обращения c.currency / c.symbol / c.formatted шли без `!` —
//     обращения по nullable-приёмнику были бы ошибкой. К каждому
//     обращению добавлен `!`; проверки не изменены.
//
// R-COST-1-pricing-heal2 (лог CI run 47574518509, шаг Analyze Code,
// 5 фатальных warning'а unnecessary_non_null_assertion на 142:15,
// 143:15, 151:15, 152:15, 153:15): вывод heal1 «оператор `!` НЕ
// продвигает переменную» оказался неверен — flow analysis Dart
// моделирует `c!` как проверку null с throw и ПОСЛЕ первого `c!`
// продвигает локальную переменную c к не-nullable. Повторные `!`
// на уже продвинутом `c` дают warning «'!' will have no effect»,
// фатальный в analyze --no-fatal-infos. Лишние `!` сняты: оставлены
// только ПЕРВЫЕ `c!` в каждом тесте (`c!.cost` и `c!.currency`),
// которые и продвигают переменную; проверки не изменены.
//
// L2-routerai-cost-reasoning (2026-12-06): группа L2-T-NO-COST-HONEST —
// документированное поведение RouterAI (usage ответа чата содержит
// только токены; сумма приходит через GET /api/v1/generation?id= ->
// total_cost, рубли). Когда суммой usage не прислал (или запрос
// стоимости не удался), MessageCost.fromUsage обязан вернуть
// cost == null и отформатировать честное «Стоимость неизвестна» —
// ноль и пересчёт по курсу недопустимы. Поле total_cost читается
// из usage как документированная сумма RouterAI.
//
// L10-money-format-fix-tests (лог CI run 49053967541, шаг 10 Run tests):
// три ожидания старого формата денег (написаны ДО L10-money-format)
// обновлены под единую политику CurrencyFormat.amountText: суммы от
// 0,01 — ровно два знака, поэтому 3.4 -> «3,40 ₽» (и голое «3,40»
// без валюты), 85 -> «85,00 ₽» в оценке «от ≈ 85,00 ₽ за запрос».
// Продакшен не менялся; смысл проверок (сумма, валюта, отсутствие
// выдуманного курса) сохранён.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/core/models/cost_estimate.dart';
import '../lib/core/models/gen_error.dart';
import '../lib/core/models/message_part.dart';
import '../lib/features/chat/widgets/error_bubble.dart';

void main() {
  group('R-COST-1-T-TIERS: тиры image_pricing RouterAI', () {
    const media = <String, dynamic>{
      'image_pricing_raw': <Object?>[
        <String, dynamic>{'unit': 'image', 'variant': null, 'price': 14.0909158},
        <String, dynamic>{'unit': 'image', 'variant': '2k', 'price': 16.258749},
        <String, dynamic>{'unit': 'image', 'variant': '4k', 'price': 18.4265822},
      ],
    };

    test('1K (базовый вариант) — «≈ 14,09 ₽ за изображение»', () {
      final e = CostEstimator.estimate(
        modelId: 'sourceful/riverflow-v2.5-pro',
        mediaParams: media,
        resolution: '1K',
      );
      expect(e.isKnown, isTrue, reason: e.formatted);
      expect(e.currency, 'RUB');
      expect(e.formatted, '≈ 14,09 ₽ за изображение');
    });

    test('2K — «≈ 16,26 ₽ за изображение»', () {
      final e = CostEstimator.estimate(
        modelId: 'sourceful/riverflow-v2.5-pro',
        mediaParams: media,
        resolution: '2K',
      );
      expect(e.isKnown, isTrue, reason: e.formatted);
      expect(e.currency, 'RUB');
      expect(e.formatted, '≈ 16,26 ₽ за изображение');
    });

    test('4K — «≈ 18,43 ₽ за изображение»', () {
      final e = CostEstimator.estimate(
        modelId: 'sourceful/riverflow-v2.5-pro',
        mediaParams: media,
        resolution: '4K',
      );
      expect(e.isKnown, isTrue, reason: e.formatted);
      expect(e.currency, 'RUB');
      expect(e.formatted, '≈ 18,43 ₽ за изображение');
    });

    test('без выбранного разрешения — базовый тариф каталога', () {
      final e = CostEstimator.estimate(
        modelId: 'sourceful/riverflow-v2.5-pro',
        mediaParams: media,
      );
      expect(e.isKnown, isTrue, reason: e.formatted);
      expect(e.formatted, '≈ 14,09 ₽ за изображение');
    });

    test('неподдерживаемое разрешение — оценка честно неизвестна', () {
      final e = CostEstimator.estimate(
        modelId: 'sourceful/riverflow-v2.5-pro',
        mediaParams: media,
        resolution: '8K',
      );
      expect(e.isKnown, isFalse);
    });
  });

  group('R-COST-1-T-TOKEN-UNIT: pricing_units = image_output: token', () {
    // Живой каталог: цена за ВЫХОДНОЙ ТОКЕН (не за картинку) —
    // 0.0032517498 ₽/токен при pricing_units.image_output == "token"
    // (то же значение у google/gemini-2.5-flash-image, подтверждено).
    const tokenMedia = <String, dynamic>{
      'pricing_raw': <String, dynamic>{'image_output': 0.0032517498},
      'pricing_units': <String, dynamic>{'image_output': 'token'},
    };

    test('до запроса НЕ показывается ложная оценка «за изображение»', () {
      final e = CostEstimator.estimate(
        modelId: 'openai/gpt-image-2',
        mediaParams: tokenMedia,
      );
      expect(e.isKnown, isFalse);
    });

    test('google/gemini-2.5-flash-image (token) — тоже без ложной оценки',
        () {
      final e = CostEstimator.estimate(
        modelId: 'google/gemini-2.5-flash-image',
        mediaParams: tokenMedia,
      );
      expect(e.isKnown, isFalse);
    });

    test('pricing_units image_output == "image" — фиксированная цена '
        'картинки допустима (recraft/recraft-v4-vector, живой каталог)',
        () {
      final e = CostEstimator.estimate(
        modelId: 'recraft/recraft-v4-vector',
        mediaParams: const <String, dynamic>{
          'pricing_raw': <String, dynamic>{'image_output': 8.6713328},
          'pricing_units': <String, dynamic>{'image_output': 'image'},
        },
      );
      expect(e.isKnown, isTrue, reason: e.formatted);
      expect(e.currency, 'RUB');
      expect(e.formatted, '≈ 8,67 ₽ за изображение');
    });

    // L10-money-format-fix-tests: 3.4 — сумма от 0,01, ровно два знака:
    // «3,40 ₽» (было «3,4 ₽» до L10).
    test('фактическая стоимость из usage — «3,40 ₽» (RUB, без курса)',
        () {
      final c = MessageCost.fromUsage(
        const {'cost': 3.4},
        providerCurrency: 'RUB',
      );
      expect(c, isNotNull);
      // Первое `c!` продвигает c к не-nullable (см. шапку, heal2) —
      // дальнейшие обращения идут без `!`.
      expect(c!.cost, 3.4);
      expect(c.currency, 'RUB');
      expect(c.formatted, '3,40 ₽');
    });

    // L10-money-format-fix-tests: голая сумма без валюты — тоже два
    // знака: «3,40» (было «3,4» до L10).
    test('пустая валюта НЕ считается долларом (рендер без символа \$)',
        () {
      final c = MessageCost.fromUsage(const {'cost': 3.4});
      expect(c, isNotNull);
      // Первое `c!` продвигает c к не-nullable (см. шапку, heal2) —
      // дальнейшие обращения идут без `!`.
      expect(c!.currency, '');
      expect(c.symbol, '');
      expect(c.formatted, '3,40');
      expect(c.formatted.contains(r'$'), isFalse);
    });
  });

  group('R-COST-1-T-VIDEO: pricing.seconds × durationSeconds', () {
    // Живой каталог: kwaivgi/kling-v4.0 — «Секунда видео: от 17 ₽»
    // (минимальная цена секунды => пометка «от»).
    const videoMedia = <String, dynamic>{
      'pricing_raw': <String, dynamic>{'seconds': 17.0},
      'pricing_units': <String, dynamic>{'seconds': 'second'},
    };

    // L10-money-format-fix-tests: 85.0 — сумма от 0,01, ровно два знака:
    // «от ≈ 85,00 ₽ за запрос» (было «от ≈ 85 ₽» до L10).
    test('5 секунд — «от ≈ 85,00 ₽ за запрос»', () {
      final e = CostEstimator.estimate(
        modelId: 'kwaivgi/kling-v4.0',
        mediaParams: videoMedia,
        durationSeconds: 5,
        hasVideo: true,
      );
      expect(e.isKnown, isTrue, reason: e.formatted);
      expect(e.currency, 'RUB');
      expect(e.formatted, 'от ≈ 85,00 ₽ за запрос');
    });

    test('без длительности оценка неизвестна (не выдаётся цена секунды)',
        () {
      final e = CostEstimator.estimate(
        modelId: 'kwaivgi/kling-v4.0',
        mediaParams: videoMedia,
        hasVideo: true,
      );
      expect(e.isKnown, isFalse);
    });
  });

  group('L2-T-NO-COST-HONEST: usage RouterAI-чата без суммы', () {
    test('total_cost из GET /generation (рубли) читается из usage', () {
      // L2: ChatService дооборудует usage значением total_cost
      // (документированное поле ответа GET /api/v1/generation?id=)
      // и currency 'RUB' (документированная валюта RouterAI),
      // когда провайдер сам валюту не прислал.
      final c = MessageCost.fromUsage(const {
        'total_cost': 2.52,
        'currency': 'RUB',
        'prompt_tokens': 12,
        'completion_tokens': 34,
      });
      expect(c, isNotNull);
      expect(c!.cost, 2.52);
      expect(c.currency, 'RUB');
      expect(c.formatted, '2,52 ₽');
      expect(c.totalTokens, 46);
    });

    test('токены без суммы — cost null и «Стоимость неизвестна»', () {
      // Usage RouterAI-чата без стоимости (запрос /generation не удался,
      // либо X-Generation-Id отсутствовал): сумма не выдумывается,
      // ноль не подставляется, валюта не считается долларом.
      final c = MessageCost.fromUsage(
        const {'prompt_tokens': 10, 'completion_tokens': 5},
        providerCurrency: 'RUB',
      );
      expect(c, isNotNull);
      expect(c!.cost, isNull);
      expect(c.promptTokens, 10);
      expect(c.completionTokens, 5);
      expect(c.currency, 'RUB');
      expect(c.formatted, 'Стоимость неизвестна');
      expect(c.formatted.contains('₽'), isFalse);
      expect(c.formatted.contains(r'$'), isFalse);
    });

    test('usage без токенов и без суммы — стоимость не изобретается', () {
      final c = MessageCost.fromUsage(const {'total_tokens': 46});
      expect(c, isNull, reason: 'ни суммы, ни счётчиков — стоимости нет');
    });
  });

  group('R-COST-1-T-HINT: подсказки ErrorBubble (детализированная причина)',
      () {
    testWidgets('402 — причина провайдера, чужой провайдер в '
        'подсказке не упоминается', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ErrorBubble(
            error: InsufficientFunds(details: 'Лимит запросов ключа исчерпан'),
          ),
        ),
      ));
      // Причина провайдера — как есть.
      expect(
        find.textContaining('Лимит запросов ключа исчерпан'),
        findsOneWidget,
      );
      // L14: RouterAI в причине не назван — подсказка нейтральная,
      // без OAuth-ключа RouterAI.
      expect(find.textContaining('OAuth'), findsNothing);
      expect(
        find.textContaining('кабинете провайдера'),
        findsOneWidget,
      );
    });

    testWidgets('402 RouterAI — подсказка про лимит OAuth-ключа',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ErrorBubble(
            error: InsufficientFunds(
              details: 'RouterAI: лимит OAuth-ключа исчерпан',
            ),
          ),
        ),
      ));
      expect(find.textContaining('OAuth-ключа RouterAI'), findsWidgets);
    });

    testWidgets('404 — подсказка про фильтры only/ignore', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ErrorBubble(
            error: ModelNotFoundError(
              modelId: 'sourceful/riverflow-v2.5-pro',
              details: 'Нет доступных провайдеров',
            ),
          ),
        ),
      ));
      expect(find.textContaining('Нет доступных провайдеров'),
          findsOneWidget);
      expect(find.textContaining('only/ignore'), findsOneWidget);
    });

    testWidgets('403 — подсказка про запрет веб-поиска политиками команды',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ErrorBubble(
            error:
                AuthError(details: 'web search is disabled by team policy'),
          ),
        ),
      ));
      expect(find.textContaining('web search is disabled'), findsOneWidget);
      expect(find.textContaining('Веб-поиск'), findsOneWidget);
    });
  });
}
