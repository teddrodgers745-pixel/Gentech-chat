НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

Медиа-ответы RouterAI (POST /videos, GET /videos/{id}, синхронный POST /images) сообщают `usage.cost` БЕЗ поля `currency`, а `cost_rub` у RouterAI нет. `MessageCost.fromUsage` вызывался без `providerCurrency`, поэтому `MessageCost.currency` оставался пустым для медиа RouterAI. Следствия:
- строка стоимости под медиа показывалась без символа «₽»;
- `_addKnownRub` (принимает только `currency == 'RUB'`, честно — R4) не включал медиа-суммы RouterAI в `Chat.totalCost` — итог чата их терял;
- `Artifact.cost` был документирован «в USD», хотя значение — рубли каталога.

Форматтеры факта (`MessageCost.formatted`: 8 знаков без хвостовых нулей) и оценки (`CostEstimator._formatMoney`: 2 знака + «≈») уже приведены к единому виду на предыдущих этапах — A2-10-T-FMT подтверждён живым тестом без правок кода форматтеров.

## Что изменено по слоям

**State/Service (эксecuторы):**
- `async_job_executor.dart`: `_createRouterAiJob` — `MessageCost.fromUsage(..., providerCurrency: 'RUB')`; `_parsePollBody` получил параметр `providerCurrency`, `_pollOnce` передаёт `isRouterAi ? 'RUB' : ''` (и путь `resume()` после перезапуска покрывается, т.к. `_pollOnce` читает base записи). Подстановка применяется ТОЛЬКО когда usage сам не сообщил `cost_rub`/`currency` — Polza (cost_rub) и прочие провайдеры не затронуты. Провайдер не захардкожен: валюта — атрибут подключения, выводится по base URL (routerai.ru), как и весь R-MEDIA-1-роутинг.
- `images_api_executor.dart`: `_usageFromBody` получил `providerCurrency` и вызывается в `run()` с `'RUB'` для routerai.ru (синхронный /images); `_pollAttempt` (опрос media-задач) — то же по своему `base`.

**Storage:** нет (стоимость уже сериализуется в медиа-части вместе с валютой).

**UI:** под медиа строка рендерится из `part.cost.formatted` (`MessageView._costWidgets`, J1-media-cost) — со штампом RUB показывает «1,875 ₽» (факт — без «≈»); итог чата включает медиа-суммы, т.к. `_generateImage`/`_generateVideo`/аудио-пути уже вызывают `_addKnownRub` с RUB-стоимостью. `Artifact.cost` задокументирован как рубли (переименование сломало бы round-trip сохранённых артефактов).

**Chat-путь (`chat_screen.dart:3390`) не менялся сознательно:** чат-путь штампует `currency: 'RUB'` в usage ещё на слое ChatService (R-COST-1, «как чат-путь» из условия задачи), а `providerCurrency` в `fromUsage` применяется только при отсутствии валюты в usage — вызов там был бы no-op.

**Тест:** в `test/r_media_1_routerai_media_test.dart` добавлен именованный живой тест `A2-10-T-RUB` (перехват HTTP через HttpOverrides, полный путь UI-сервис→исполнитель→API→событие): картинка RouterAI (usage {cost: 1.875}) и видео RouterAI (usage в completed-ответе опроса) — `GenCompleted.cost.currency == 'RUB'`, `formatted == '1,875 ₽'`; плюс `CostEstimator` на той же сумме даёт `≈ 1,88 ₽` (A2-10-T-FMT, оба места в одном тесте).

## Как проверить живым тестом

```
flutter test test/r_media_1_routerai_media_test.dart
```
A2-10-T-RUB зелёный → под медиа появляется «₽»-сумма с валютой RUB, `_addKnownRub` включает её в `Chat.totalCost` (итог чата растёт ровно на сумму медиа — контракт `_addKnownRub` не менялся, менялся штамп валюты). Полный набор CI (`flutter test`) — зелёный: существующие проверки R-MEDIA-1/L3/A2-4 не ослаблены.
