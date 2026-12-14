НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина

Диагностика reason (run 49183391181) показала: в обоих падениях fakeHttp requestCount=1 по файлу, queuedAnswers=60, waitingRequests=0 — запрос панели во 2-м/3-м тестах вообще не доходил до HTTP. По коду на пути «панель → `ProviderCatalogService.sync()` → `_download`» ровно два ожидания: `await loadCache()` и дедупликация `_syncingById`. Дедупликация исключена уникальными cid (b9464ac). Оставалась `loadCache()`: `_loadFuture ??= _readCache()` — future создаётся один раз на процесс, в FakeAsync-зоне первого `testWidgets` (реальный IO через path_provider). Тесты 2/3 ожидали тот же future синглтона `providerCatalog`, созданный в чужой зоне: ожидание не завершается никогда, `sync()` навсегда висит до `_download`. В продакшне дефекта нет — это дефект тестовой изоляции, сбросить синглтон было нечем.

## Что изменено

1. `lib/core/catalog/provider_catalog_service.dart` — добавлен `@visibleForTesting void debugResetForTest()`: `_loadFuture = null` (ключевой пункт — следующий `loadCache()` стартует заново в зоне текущего теста), очистка `_syncingById`/`_syncingIdentityById`/`_syncingForceById`/`_downloads` и кэша в памяти (`_byConnection`, `_syncedAt`, `_fingerprintById`, `_lastConnectionById`). Продакшн-поведение не тронуто — метод никто, кроме тестов, не вызывает.
2. `test/l10_model_panel_cleanup_test.dart` — вызов `providerCatalog.debugResetForTest()` в `_resetState` каждого теста, до pumpWidget; импорт сервиса добавлен (используется — analyzer чист). Все правки b9464ac сохранены: уникальные cid/apiKey, кормление ответами в цикле прокачки, идемпотентный `close()`, слив leftovers, диагностика в reason.

## Утверждения

Не ослаблены: T-CLEAN — нет трёх удалённых строк + семантическое имя dropdown; T-SELECT — `presets.active.model` и `effectiveConfig().model` равны `'m-b'`, после переоткрытия `initialValue == 'm-b'`; T-REFRESH — `requestCount` вырос после нажатия кнопки, текст «Ошибка 403» виден, dropdown не исчез. Три удалённые строки панели не возвращены.

## Как проверить живым тестом

CI `flutter test test/l10_model_panel_cleanup_test.dart`: все три теста зелёные, в каждом тесте лог `[caps] polza-l10-...: моделей 2` появляется заново (requestCount растёт от теста к тесту), полный набор и `flutter analyze` зелёные.
