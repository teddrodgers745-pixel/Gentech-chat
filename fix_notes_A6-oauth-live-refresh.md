НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

1. **Дедупликация force сломана.** `ProviderCatalogService.sync` держал в `_syncingById` только future и identity. Вызов `sync(force: true)`, пришедший на уже запущенный `sync(force: false)` с той же парой адрес/ключ, после `await running` возвращал её кэшированный результат — реальный сетевой запрос не выполнялся, TTL 24ч подавлял принудительное обновление.
2. **Кнопка обновления не обновляла аккаунт.** `ConnectionModelsPanel._loadModels` дергал только `providerCatalog.sync(force: true)`; баланс (GET /v2/balance) и данные ключа (GET /v1/key) не запрашивались. После загрузки не было ни метки времени, ни числа моделей — UI выглядел «замершим».
3. **Карточки OAuth не обновлялись при открытии настроек**, а у RouterAI-карточки не было даже значка обновления.

## Что изменено по слоям

**State-Service (`provider_catalog_service.dart`)**
- Добавлена карта `_syncingForceById`; `sync()` при `force: true` на запущенном `force: false` больше не возвращает кэш — после завершения старой задачи запускается новый `_syncOne(force: true)` с гарантированным `_download`.
- Публичный геттер `DateTime? lastSyncedAt(String connectionId)` — учитывает эквивалентные подключения (та же пара адрес/ключ) и дисковый кэш после перезапуска.

**State-Service (`polza_auth_service.dart`)**
- `refreshAccountStatus` (уже всегда идёт в сеть: /v2/balance + /v1/key + userinfo): добавлен guard от параллельного повторного вызова, тело обёрнуто в try/finally — флаг `_loadingBalance` гарантированно снимается с `notifyListeners()`.

**State-Service (`routerai_auth_service.dart`)**
- Добавлены `isLoadingBalance` и `refreshAccountStatus()`: всегда реальный сетевой запрос. Отдельного эндпоинта баланса у RouterAI не документировано, поэтому живость сессии подтверждается задокументированным `GET /api/v1/models` с текущим ключом; при успехе обновляется `updatedAt` аккаунта.

**UI (`connection_models_panel.dart`)**
- Состояние `_lastSyncedAt` (инициализация из `providerCatalog.lastSyncedAt`, обновление после каждого успешного `_loadModels`).
- Живая строка статуса `Моделей: N · обновлено ЧЧ:ММ:СС` рядом с кнопкой.
- По нажатию «Загрузить модели» параллельно с каталогом запускается обновление аккаунта: для `polza` — `polzaAuth.refreshAccountStatus()` (баланс/ключ), для `routerai` — `routerAiAuth.refreshAccountStatus()`.

**UI (`polza_auth_section.dart`)**
- `initState`: автообновление баланса/ключа/профиля при открытии настроек (postFrame, если аутентифицирован).
- Значок обновления: спиннер 18×18 вместо `Icons.refresh` пока идёт ЛЮБАЯ операция (`isLoadingBalance || _refreshingCatalog`); по нажатию — параллельно баланс/ключ И `providerCatalog.sync(force: true)`.

**UI (`routerai_auth_section.dart`)**
- Добавлен значок обновления в аутентифицированную карточку (спиннер во время запроса), автообновление при открытии настроек; кнопка обновляет сессию И каталог (`sync(force: true)`).

**Тесты (`test/a6_oauth_live_refresh_test.dart`)**
- A6-T-FORCE-REFETCH: fake-HttpClient через `HttpOverrides.global`; первый ответ держится до подачи из теста; параллельный `sync(force: true)` обязан инициировать второй сетевой запрос (requestCount ≥ 2), привезти новую модель и сдвинуть `lastSyncedAt`.
- A6-T-FORCE-TTL: свежий кэш + `force: false` — без сетевого запроса; `lastSyncedAt('unknown') == null`.
- A6-T-REFRESH-UI: виджет-тест панели — спиннер во время загрузки, после ответа строка «Моделей: 2 · обновлено …», спиннер исчез; панель размонтируется, чтобы периодический таймер не оставался pending.

## Как проверить живым тестом

`flutter test test/a6_oauth_live_refresh_test.dart` — затем полный `flutter test` (A6-T-GREEN): существующие тесты не затронуты (глобальные синглетоны не модифицируются; HttpOverrides восстанавливается в tearDown; панель в виджет-тесте размонтируется перед завершением). Живой сценарий вручную: открыть настройки → в карточке Polza сразу крутится спиннер и обновляется баланс; нажать «Загрузить модели» → статус «Моделей: N · обновлено ЧЧ:ММ:СС» меняет время при каждом нажатии (до фикса — при повторном нажатии во время идущей загрузки время не менялось вовсе).
