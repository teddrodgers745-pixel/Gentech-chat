НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Падающий тест из лога (сборка 47574712749, шаг 10 Run tests)

В присланном логе середина вырезана (38 472 символа), но падение детерминировано тремя фактами:

1. Финал лога: `00:48 +208 -1: Some tests failed.` — падает РОВНО ОДИН тест.
2. Это первый запуск `Run tests` после R-COST-1: предыдущие сборки (47574245570, 47574518509) падали ещё на Analyze Code. Коммит R-COST-1 (5b580d7) кроме теста менял `_formatMoney` в `lib/core/models/cost_estimate.dart` — для оценок ≥ 0,01 отображение теперь с точностью до копеек (`toStringAsFixed(2)`), что ДОСЛОВНО требует приёмка R-COST-1-T-TIERS («≈ 14,09 ₽» из живых 14.0909158).
3. Единственный тест, чьё строковое ожидание расходится с новым контрактом отображения (проверено построчно против @1d80625-продакшена; сравнены версии тестов @8848 — последний зелёный Run tests — и @1d80625, файл идентичен):

**`test/r4_honest_cost_estimator_test.dart` → `T2-UNIT-COST-FLUX-2K: выбранный тир сохраняет точность 1,875 ₽`**
- `expect(estimate.formatted, contains('1,875'))`
- Expected: строка оценки содержит `1,875`
- Actual: `≈ 1,88 ₽ за изображение` (R-COST-1 округляет отображение оценки ≥ 0,01 до копеек)

Все остальные тесты R4 того же файла (UNKNOWN-DURATION, TOTAL-DURATION, UNKNOWN-HAS-VIDEO, UNKNOWN-CONDITION, AMBIGUOUS-TIER, UNKNOWN-CURRENCY, TOKENS-ONLY, UNSCOPED-ALIAS, PRECISION) и все тесты R-COST-1 (T-TIERS ×5, T-TOKEN-UNIT ×5, T-VIDEO ×2, T-HINT ×3 виджет-теста) проходят с текущим продакшеном — проверено построчно.

## Что изменено

- `test/r4_honest_cost_estimator_test.dart`: ТОЛЬКО строковое ожидание T2-UNIT-COST-FLUX-2K — `contains('1,875')` → `contains('1,88')` с комментарием-обоснованием. Проверки НЕ ослаблены: `estimatedUsd closeTo(1.875, 1e-7)` (суть теста — точность выбранного тира в самой оценке) сохранён дословно, `isKnown`/`currency` не тронуты; устарел именно формат отображения (контракт R-COST-1 — копейки для оценок, полная точность — только для фактической стоимости в `MessageCost.formatted`, что проверяет соседний T2-UNIT-COST-PRECISION — он проходит).
- Продакшен НЕ изменён: обратная правка `_formatMoney` нарушила бы словесную приёмку R-COST-1-T-TIERS. Прецедент — обновление теста при эволюции контракта каталога (упомянуто в шапке f3_cost_line_widget_test.dart).
- Файлы `cost_estimate.dart`, `message_part.dart`, `error_bubble.dart`, `gen_error.dart`, `gen_error_mapper.dart`, `routerai_parser.dart`, `r_cost_1_routerai_pricing_test.dart` — без изменений (проверены построчно: все их ожидания выполняются).

## Как проверить живым тестом

- `flutter test test/r4_honest_cost_estimator_test.dart test/r_cost_1_routerai_pricing_test.dart --reporter expanded` — все 11 тестов R4 и 15 R-COST-1 зелёные;
- затем полный `flutter test` (CI) — шаг Run tests зелёный, приёмка T-TIERS / T-TOKEN-UNIT / T-GREEN соблюдена.
