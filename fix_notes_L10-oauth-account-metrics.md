НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# L10-oauth-account-metrics — heal2

Упал шаг 10 Run tests (CI run 49362521543): единственный FAILED —
`test/l10_oauth_metrics_test.dart` → `L10-OAUTH-T-UNKNOWN` (строка 513):
`Expected: null / Actual: <75.5>` (баланс Polza, которого не должно быть
при HTTP 403 на `/api/v2/balance`). Остальные тесты зелёные, шаг 9
Analyze Code — success.

Причина: межтестовая утечка фейкового HTTP. Dio (`PolzaAuthService._dio`)
и package:http кэшируют созданный `HttpClient` во внутреннем адаптере.
Первый тест `L10-OAUTH-T-METRICS` создаёт Dio с `_FakeHttpClient`, чья
лямбда-ответчик отдаёт 200 и `available: 75.50000000`. В следующем тесте
`HttpOverrides.global` заменён на новый фейк, но закэшированный в Dio
клиент продолжает отвечать старой лямбдой METRICS — UNKNOWN получает 75.5
вместо 403.

Фикс (минимальный, только тестовый файл): `_FakeHttpClient` использует
общие `_activeResponder` и `_activeRequests`. Конструктор каждого
тестового фейка переключает активный responder и очищает журнал запросов;
любой закэшированный (Dio/package:http) экземпляр `HttpClient` при
запросе читает текущий responder. Продакшен не менялся, утверждения
тестов не ослаблены.
