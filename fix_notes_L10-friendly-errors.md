НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L10-friendly-errors-heal2 (CI run 49355148855, шаг 10 Run tests).

Падение:
- `test/l10_friendly_errors_test.dart`: `L10-ERR-T-DNS` — TimeoutException
  «Test timed out after 10 minutes». Тест был переведён на `testWidgets`
  в коммите 797b528; до этого выполнялся как обычный `test`.

Причина:
- Сетевая часть PKCE (`routerAiAuth.handleCallbackUri` → Dio/HttpClient)
  и чтение SharedPreferences в теле `testWidgets` до `pumpWidget`
  выполняются в fake-async зоне. Ожидание этой асинхронной цепочки
  не продвигается без `tester.runAsync`/pump, поэтому тест зависал
  до 10-минутного тайм-аута (в обычном `test` тот же путь проходил —
  см. L10-ERR-T-RETRY).

Фикс:
- В `L10-ERR-T-DNS` вынесена сетевая/хранилищная часть PKCE-flow
  в `await tester.runAsync(...)`, как в i1/g1/r_media-тестах.
- Проверки сообщения/диагностики/отладочных ключей сохранены без
  ослабления; виджет-проверка `RouterAiAuthSection` осталась после
  `runAsync` с обычными `pumpWidget`/`pump`.
- Продакшен-код не менялся. Остальные тесты набора (`T-402`, `T-RETRY`,
  `T-SECRET`, `T-GREEN`) в этом запуске прошли и не тронуты.
