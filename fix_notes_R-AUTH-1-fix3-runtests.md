НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (строго из лога run 47553875816, шаг 10 Run tests)

Падает РОВНО ОДИН тест: `R-AUTH-1-T-ROTATE: HTTP 401 от RouterAI -> logout, ключ очищен, ошибка 401 доходит до чата` — expect на строке 511 теста:
`expect(routerAiAuth.isAuthenticated, isFalse, reason: 'протухший токен не остаётся в состоянии authenticated')` — **Expected: false / Actual: <true>**. T-SWITCH ЗЕЛЁНЫЙ (финал: «Some tests failed», счётчик +174 −1 — единственный сбой). При этом ПРЕДЫДУЩИЕ expects T-ROTATE прошли (`isA<ChatServiceException>` и `statusCode == 401`) — исключение 401 дошло до теста, но сессия RouterAI не закрыта.

## Причина (root cause — не та, что в heal1)

`ChatService._round` оборачивал раунд так: `try { yield* _roundOnce(...) } on ChatServiceException catch (e) { ...401 -> routerAiAuth.logout()... rethrow; }`.

В Dart `yield*` для async*-генератора компилируется в `await controller.addStream(источник, cancelOnError: false)` (VM: `_AsyncStarStreamController.addStream`, runtime/lib/async_patch.dart; см. также dart-lang/sdk #52464 «yield* desugaring doesn't handle errors correctly»). При `cancelOnError: false` ошибка внутреннего потока **доставляется слушателю как событие, минуя тело генератора**, а future завершается нормально — исключение в точке `yield*` НЕ возникает. Следствие: `on ChatServiceException` в `_round` не исполнялся НИКОГДА, обработчик 401 (закрытие OAuth-сессии) был мёртвым кодом, `routerAiAuth.logout()` не вызывался вовсе, и протухший токен оставался authenticated в момент, когда ошибка 401 доходила до чата.

Это же объясняет, почему heal1 (правильная, но перестановка веток ВНУТРИ никогда не исполнявшегося catch + уточнение `_isPolza`) не изменил результат ни на бит: два подряд CI-рана (47553047195 → 47553875816) упали с байт-в-байт одинаковым expect'ом.

## Что изменено (только lib/services/chat_service.dart, метод `_round`)

- `yield* _roundOnce(...)` заменён на эквивалентный по данным поток:
  `await for (final chunk in _roundOnce(...)) { yield chunk; }`.
  Семантика await-for — **ошибка потока БРОСАЕТСЯ в тело генератора** (документированное поведение: «the error is thrown by the loop»), поэтому catch теперь гарантированно исполняется, `await routerAiAuth.logout()` / `polzaAuth.logout()` завершается ДО `rethrow`, и ошибка 401 доставляется потребителю только после закрытия сессии. Порядок чанков, lazy-подписка, отмена и rethrow для прочих ошибок — без изменений; изменение наблюдаемо только в том, что сессия гарантированно закрыта к моменту доставки ошибки 401.
- Классификация heal1 сохранена дословно: `_isRouterAi` — источник правды по адресу, `_isPolza` явно исключает routerai.ru, в 401-обработчике ветка RouterAI первой.
- Тесты НЕ тронуты: R-AUTH-1-T-SWITCH, T-ROTATE и приёмка сохранены дословно. TEMP-DIAG-UNMODIFIABLE не затронут. Новых импортов нет; все существующие импорты остаются используемыми.

## Как проверить живым тестом

CI-цепочка (flutter analyze + flutter test --reporter expanded + build apk):
- `R-AUTH-1-T-ROTATE`: sendMessage через routerai.ru получает 401 от фейка -> `ChatServiceException.statusCode == 401` -> `routerAiAuth.isAuthenticated == false` (:511), `status == unauthenticated`, `accessToken` пуст, `routerai_secure_access_token_v1` удалён из хранилища, `settings.apiKey` пуст, карточка RouterAI — «Войти через RouterAI», в чате — карточка AuthError (401). В логе теста теперь виден `debugPrint('[auth] routerai 401: logout...')` ДО доставки ошибки.
- `R-AUTH-1-T-SWITCH`: без изменений — обе сессии активны, RouterAI активируется через `applyToSettings()`, `effectiveConfig()` и каталог 'routerai' согласованы (тест был и остаётся зелёным).
- `R-AUTH-1-T-GREEN`: весь набор Run tests зелёный — правка затрагивает только порядок «logout → доставка ошибки 401», у остальных тестов нет 401-маршрута через ChatService (402/429/400-ошибки проходят тот же catch без побочных эффектов и rethrow'ятся как раньше).
