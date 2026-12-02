НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

Все 10 замечаний лога шага «Analyze Code» (run 46861762438, коммит 472c366) — в новом тест-файле
`test/a6_oauth_live_refresh_test.dart` из задачи A6-oauth-live-refresh. Ни один файл `lib/` не виноват:
боевой код A6 (фикс дедупликации `force: true` в `ProviderCatalogService.sync`, живой баланс/ключ,
спиннер и метка «обновлено ЧЧ:ММ:СС») корректен. Фейковый HTTP-слой теста устарел относительно
Dart SDK, который ставит CI (Flutter 3.35.7 → Dart 3.9.x). Сверено с api.dart.dev/stable/3.9.4:

1. `HttpOverrides.global` в Dart 3.9 — только СЕТТЕР (геттер удалён из SDK): «The getter 'global'
   isn't defined for the type 'HttpOverrides'» (261:34). Паттерн «прочитать прежнее значение и
   вернуть в tearDown» больше не компилируется (поэтому же зелёные старые тесты f1/f5 его не
   используют).
2. `HttpHeaders.set`/`add` — сигнатура `void f(String name, Object value, {bool preserveHeaderCase
   = false})`, `HttpHeaders.remove` — `void remove(String name, Object value)`; фейк объявлял
   `set/add` без `preserveHeaderCase` и `remove` с `{bool keepFirst}` → 3× invalid_override
   (41:8, 46:8, 51:8).
3. `_FakeRequest(this._client, this.uri)` — инициализирующий формальный параметр для несуществующего
   поля: `uri` в `HttpClientRequest` — геттер, а не поле → initializing_formal_for_non_existent_field
   (120:30). Фейк хранил захардкоженный URL вместо реального из `openUrl`.
4. `bool _closed` записывался, но никогда не читался → unused_field (125:8).
5. `@override bool autoDecompress` — у `HttpClientRequest` такого члена нет (это поле `HttpClient`)
   → override_on_non_overriding_member (141:8).
6. `SharedPreferences.setMockInitialValues` принимает `Map<String, Object>`; `<String, dynamic>{}`
   не проходит → argument_type_not_assignable (358:44).
7. Два info prefer_const_constructors (278:18, 334:18) на `CatalogConnection(...)` — конструктор
   const, все аргументы константны.

## Что изменено (только test/a6_oauth_live_refresh_test.dart, lib/ не тронут)

- `_FakeHttpHeaders.set/add`: добавлен именованный `{bool preserveHeaderCase = false}`; `remove`
  приведён к `void remove(String name, Object value)` (снятие по имени для фейка эквивалентно).
- `_installOverrides`: чтение геттера убрано — тест ставит свои `HttpOverrides.global = overrides`,
  tearDown обнуляет (`global = null`). Каждый тест файла устанавливает подмену заново, поэтому
  восстановления прежнего значения не требуется (комментарий в коде объясняет это для будущих
  правок).
- `_FakeRequest`: конструктор `_FakeRequest(this._client, this._uri)` с `final Uri _uri;` — реквест
  теперь несёт реальный URL из `openUrl` (раньше дублировал захардкоженный); геттер `uri` сохранён.
- Удалены неиспользуемое `bool _closed` и его присваивание в `close()`.
- Удалён `@override bool autoDecompress` (не член `HttpClientRequest`).
- `SharedPreferences.setMockInitialValues(<String, Object>{})`.
- Оба `CatalogConnection(...)` в тестах 1 и 2 помечены `const` (info-level чистота).

Поведение тестов не изменено: сценарии A6-T-FORCE-REFETCH / A6-T-FORCE-TTL / A6-T-REFRESH-UI,
проверки requestCount, lastSyncedAt и UI-экспекты — как в 472c366. Файлы
`provider_catalog_service.dart`, `connection_models_panel.dart`, `polza_auth_*`, `routerai_*`,
`settings_screen.dart` не менялись — спиннер, метка времени и force-обновление остались как были.

## Как проверить живым тестом

- Шаг «Analyze Code»: `flutter analyze --no-fatal-infos` — 0 issues.
- `flutter test test/a6_oauth_live_refresh_test.dart`:
  - A6-T-FORCE-REFETCH — force:true на запущенном force:false даёт второй сетевой запрос
    (requestCount >= 2), приносит model-b и сдвигает lastSyncedAt;
  - A6-T-FORCE-TTL — свежий кэш не порождает сетевой запрос, lastSyncedAt неизвестного id — null;
  - A6-T-REFRESH-UI — спиннер во время загрузки, затем «Моделей: 2 · обновлено ЧЧ:ММ:СС»;
  - Полный CI: шаги Run tests и flutter build apk --release проходят.
