НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (оба сбоя — дефект ПРОДАКШНА в lib/widgets/connection_models_panel.dart)

**L10-PANEL-T-REFRESH («Expected: true, Actual: false» = errorShown=false).**
Файл `connection_models_panel.dart`, метод `_loadModels`, блок `catch (_)`.
`ProviderCatalogService.sync(force: true)` при HTTP-ошибке (403) бросает исключение, текст которого несёт статус в формате «Ошибка 403…» — том же, что использует `GlobalConnectionSection._loadModels` (`'Ошибка ${resp.statusCode}.'`). Панельный `catch (_)` затирал это сообщение константой «Не удалось загрузить модели: проверьте сеть.», поэтому статус никогда не попадал в UI: тест искал `textContaining('Ошибка 403')` и не находил. Сетевой запрос при этом выполнялся (requestCount рос), список моделей не исчезал — падала именно видимость ошибки.

**L10-PANEL-T-SELECT.**
Файл `connection_models_panel.dart`, метод `_pickModel`.
Выбор модели сохранялся только в активный пресет (`presets.updateActivePresetModel(v)`), но не в подключение. Канонический путь сохранения модели в подключение — `settings.setConnection(key:, url:, mdl:)` (именно так работает `GlobalConnectionSection`: «сохраняется в настройки (и синхронизируется в пресет)»). Без записи в настройки `effectiveConfig().model` не менялся, поэтому: (а) expect «модель стала активной для запросов» падал; (б) при переоткрытии панели `dropdownValue` считался от `config.model` и оставался null → `field.initialValue` не равнялся 'm-b'. Исправление сохраняет выбор в обе цели (пресет + подключение), что устойчиво при любом порядке merge в `effectiveConfig()`.

## Что изменено по слоям

- UI/сервис (`connection_models_panel.dart`):
  1. `_pickModel`: после `presets.updateActivePresetModel(v)` добавлена запись модели в подключение — `settings.setConnection(key: _key, url: _base, mdl: v)`. Вызов идемпотентен: реквизиты к этому моменту гарантированно совпадают с `effectiveConfig()` (matchesConnection/активация R-AUTH-1-switch).
  2. `_loadModels`, catch: исключение больше не глотается — из `e.toString()` снимается технический префикс (`Exception: ` и т.п.) и показывается «Не удалось загрузить модели: <деталь>»; при пустой детали — прежняя общая фраза. Три удалённые в L10-cleanup строки не возвращены, семантическое имя dropdown сохранено.
- Тесты (`test/l10_model_panel_cleanup_test.dart`): НЕ менялись и не ослаблялись — дефект был в продакшне.
- Потребители: новых типов/событий/полей не появилось, обновлять некому; импорты не трогались (все остаются используемыми).

## Как проверить живым тестом

`flutter test test/l10_model_panel_cleanup_test.dart`:
- L10-PANEL-T-REFRESH: нажать «Загрузить модели» при готовом 403-ответе → в панели виден текст, содержащий «Ошибка 403», dropdown со старым списком остаётся на месте, `requestCount` растёт.
- L10-PANEL-T-SELECT: выбрать вторую модель → `presets.active?.model == 'm-b'`, `effectiveConfig().model == 'm-b'`; закрыть и заново открыть панель → `DropdownButtonFormField.initialValue == 'm-b'`.
- Регресс-щит: A6-T-REFRESH-UI и L10-PANEL-T-CLEAN не зависят от изменённых веток (catch/detail и сохранение модели) и продолжают проверять отсутствие трёх удалённых строк.
