НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# A6-fix2-runtests — чиним красный Run tests на ef47772

## Упавший тест (из лога run 46867954690, шаг 10)
- `test/a6_oauth_live_refresh_test.dart:298:5` — `A6-T-FORCE-REFETCH`:
  `Expected: null / Actual: 'Не удалось загрузить модели: проверьте сеть.'` (строка 298).
- `test/a6_oauth_live_refresh_test.dart:342:5` — `A6-T-FORCE-TTL`:
  `Expected: null / Actual: 'Сервер не ответил за 30 секунд.'` + TimeoutException.
- `A6-T-REFRESH-UI` — `pumpAndSettle timed out` (строка 383).
Анализ (step 9) зелёный → ошибка жила только в новом тестовом файле из ef47772; lib-логика A6 не менялась.

## Причина
Все три падения — дефекты тестового HTTP-фейка, а не сервиса:
1. `_FakeResponse` не реализовывал `redirects` (и `cookies`): обращения шли через `noSuchMethod` → `null`, но `package:http` (`IOClient.send`) безусловно читает `response.redirects` для пересчёта URL по редиректам. TypeError `type 'Null' is not a subtype of type 'List<RedirectInfo>'` ловился в `ProviderCatalogService._download` как «сетевая ошибка» → FORCE-REFETCH упал на `expect(r1.error, isNull)`.
2. TTL-тест вообще не клал ответ в фейк: запрос зависал в `_closedWaiting` до 30-секундного сервис-таймаута.
3. UI-тест: `pumpAndSettle` на живом `CircularProgressIndicator` не завершается в принципе (спиннер бесконечно планирует кадры), плюс в виджет-тестах цепочка «кэш каталога → path_provider → сетевой запрос» может подвисать в FakeAsync без прокачки реального event loop.

## Что изменено (только test/a6_oauth_live_refresh_test.dart)
- `_FakeResponse`: явно добавлены `redirects => const <RedirectInfo>[]` и `cookies => const <Cookie>[]` — источник TypeError устранён, ответы фейка теперь парсятся как успех.
- A6-T-FORCE-TTL: `enqueueResponse` кладётся ДО первого `sync` — тест больше не ждёт 30 секунд.
- A6-T-REFRESH-UI: вместо `pumpAndSettle` — ограниченный цикл (60×(runAsync 10мс + pump 100мс)), который чередует реальный event loop и FakeAsync и ждёт появления статуса «Моделей: 2 · обновлено …»; финальный кадр — обычный pump, таймер автобновления отменяется в dispose.

## Чего НЕ менялось
`provider_catalog_service.dart` (дедупликация force, lastSyncedAt, TTL), `connection_models_panel.dart` (спиннер, строка статуса), `polza_auth_service.dart`, `routerai_auth_service.dart`, `polza_auth_section.dart`, `routerai_auth_section.dart`, `settings_screen.dart` — не тронуты. Поведение из ef47772 сохранено: спиннер, метка «обновлено ЧЧ:ММ:СС», force-обновление баланса/ключа, фикс дедупликации sync.

## Как проверить живым тестом
`flutter test test/a6_oauth_live_refresh_test.dart` — все три A6-T-* зелёные; полный CI-набор (flutter analyze + flutter test) — зелёный.
