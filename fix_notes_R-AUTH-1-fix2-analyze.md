НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (строго из логов)

**а) Analyze (run 47549462925, шаг 9 «Analyze Code», HEAD f4f1ef3)** — единственная error-пара на одной строке:
- `test/r_auth_1_connection_switch_test.dart:222:33 • invalid_override`: «'_FakeHttpClientRequest.done' ('Future<HttpClientRequest> Function()') isn't a valid override of 'HttpClientRequest.done' ('Future<HttpClientResponse> Function()')»
- `test/r_auth_1_connection_switch_test.dart:222:41 • return_of_invalid_type`: «A value of type 'Future<HttpClientResponse>' can't be returned from the function 'done' because it has a return type of 'Future<HttpClientRequest>'»

Причина: в dart:io `HttpClientRequest.done` объявлен как `Future<HttpClientResponse> get done`, а фейк запроса после правки resume63 (+13 строк) объявил геттер `Future<HttpClientRequest> get done => close();`. Остальные 13 позиций лога — info (prefer_const_constructors в i2/v8-тестах), шаг выполняется с `--no-fatal-infos` и на них не падает — не тронуты.

**б) Исходный сбой Run tests (run 47547435485, HEAD 7b82117)**: оба новых теста падали на ПЕРВОМ expect сразу после восстановления сессий:
- R-AUTH-1-T-SWITCH (:391 @ 7b82117): `expect(polzaAuth.isAuthenticated, isTrue)` — «Expected: true / Actual: <false>»;
- R-AUTH-1-T-ROTATE (:451 @ 7b82117): `expect(routerAiAuth.isAuthenticated, isTrue)` — «Expected: true / Actual: <false>».

Причины (проверены по фактическому коду lib/core/storage.dart и lib/core/auth/polza_auth_service.dart @ 7b82117): harness не вызывал `storage.init()` (`Storage._prefs` присваивается ТОЛЬКО в init(); без него `setString` молча возвращает false и ничего не пишет, `getString` всегда null — токены не попадают в хранилище, сессии не восстанавливаются) и Polza-токен записывался в форме `pza-...` вместо канонической `pza_...` (SecureTokenStore.readAccessToken стирает токены без префикса `pza_`; RouterAI-канон `sk-...` был верен).

## Что изменено
- `test/r_auth_1_connection_switch_test.dart` — ТОЛЬКО строка геттера `done` фейка `HttpClientRequest`: тип возврата `Future<HttpClientRequest>` -> `Future<HttpClientResponse>` (точный тип интерфейса dart:io; `close()` фейка уже возвращает `Future<HttpClientResponse>`). Ни одной проверки, ни одного expect, ни продакшен-файла не тронуто.
- Фикс исходного сбоя Run tests (`await storage.init()` в `_resetState` + канонические формы токенов `pza_`/`sk-`) уже присутствует в текущем файле @ f4f1ef3 — сохранён дословно, приёмка T-SWITCH / T-ROTATE / T-GREEN не менялась.

## Как проверить живым тестом
CI-цепочка: шаг 9 Analyze Code — 0 error; шаг 10 Run tests:
- `R-AUTH-1-T-SWITCH`: две восстановленные сессии (pza_/sk-) -> `routerAiAuth.applyToSettings()` -> `effectiveConfig().baseUrl == https://routerai.ru/api/v1`, `apiKey == routerAiAuth.accessToken`, модель `deepseek/deepseek-chat` сохранена в пресет, `ActiveModelController.catalogConnectionIdForTest() == 'routerai'` до и после `syncModel`.
- `R-AUTH-1-T-ROTATE`: `sendMessage` через routerai.ru получает HTTP 401 от фейка -> `ChatServiceException.statusCode == 401`, `routerAiAuth.isAuthenticated == false`, `accessToken` пуст, `routerai_secure_access_token_v1` удалён из хранилища, `settings.apiKey` пуст.
- `R-AUTH-1-T-GREEN`: остальные тесты набора зелёные (правка касается только тестового фейка, продакшен не задет).
