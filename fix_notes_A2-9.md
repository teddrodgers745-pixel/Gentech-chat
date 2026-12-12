НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

Три слоя одной проблемы в цепочке «панель → транслятор → API»:
1. **Мёртвые ключи**: `output_format`/`background` читались в
   `toRouterAiImageBody` (:627–631), но их источник в `translated`
   не создавался никем — ключи никогда не попадали в тело.
2. **Молчаливая подмена**: `toImageBody`/`toVideoBody`/`_addQuality`
   заменяли явно выбранное значение, отсутствующее в списке модели,
   первым значением каталога — модель получала НЕ то, что выбрал/что
   умела модель.
3. **Утечки**: кэш merged-параметров контроллера был keyed только
   modelId (без connectionId) — параметры Polza-подключения читались
   для того же id в RouterAI; фоллбэк статических выборов контроллера
   применялся к любой модели (в т.ч. к модели-инструменту без каталога),
   отправляя устаревшие значения другой модели.

## Что изменено по слоям

**State/Service — parameter_translator.dart**:
- `UniversalParams` + `fromRaw`: новые поля `outputFormat`/`background`;
  пиксельный размер ('1024x1024') под ключом resolution перекладывается
  в `size` (A2-9-T-SIZE).
- `toImageBody`/`toVideoBody`/`_addQuality`: значение вне списка модели
  больше не подменяется первым — ключ не отправляется (честный дефолт
  модели Б, A2-9-T-SWITCH); `output_format`/`background` создаются в
  теле только когда заданы (A2-9-T-GIF).
- `translateWithCatalog`: фоллбэк статических выборов контроллера
  включается только для модели, последней разрешённой контроллером
  (`ActiveModelController.fallbackSelectionsBelongTo`); в ветке
  БЕЗ каталога отправляются только явно переданные параметры —
  устаревшие значения другой модели не уходят.
- `_enrichRawWithSelected`/`_normalizeRawTypes`/`translate` (schema-путь):
  то же правило + проброс output_format/background.

**State/Service — active_model_controller.dart**:
- Кэши `_publishedMerged`/`_publishedPureCatalog` keyed по
  `connectionId`+'\\u001F'+modelId; `mergedParamsFor`/`catalogParamsFor`
  читают только рамки текущего подключения (`_lastConnectionId`,
  обновляется в каждом `_resolve`) — A2-9-T-CONN.
- Синхронизация выборов дополнена `size` (пиксельные размеры),
  `output_format`/`background` — строго из mediaParams каталога
  ('output_formats'/'backgrounds' RouterAI): каталог не объявил —
  выбора нет, ключи не создаются. Всё включено в `selectedMediaParams`
  и `updateSelectedMediaParams`.
- `fallbackSelectionsBelongTo(modelId)` — публичная защита транслятора;
  тест-хуки `debugPublishFor`/`debugSetConnectionId`/
  `debugResetPublishedParams`/`paramsFromCatalogForTest`.

**State/Service — routerai_parser.dart (гипотеза IM1-7, проверена фикстурой)**:
- `supported_image_sizes` (пиксели '1024x1024') больше НЕ попадают в
  `resolutions` — сохраняются в `mediaParams['sizes']`
  (→ `ModelParameters.sizes` → тело как `size`); тиры — только
  `supported_resolutions` и `parameters.resolution.values`.

**State/Service — chat_service.dart (гипотеза IM1-8, проверена)**:
- `image_config.image_size` диалоговых image-моделей RouterAI
  подставляется ТОЛЬКО для тиров `1K`/`2K`/`4K`/`512`
  (`_isImageConfigSizeTier`); пиксельные/застоявшиеся значения не
  подменяются — поле не создаётся.

**Storage**: изменений нет (ключи кэша — в памяти контроллера, как
предписано задачей).

**UI**: панель и так строит чипы из `ActiveModelController.current`
(резолвится по каталогу ТЕКУЩЕГО подключения через `_catalogConnectionId`
из `effectiveConfig`); утечка чипов между подключениями устранена
ключеванием кэша — параметры панели теперь всегда от текущего
подключения.

## Как проверить живым тестом

`flutter test test/a2_9_params_fixes_test.dart` — 7 тестов:
- **A2-9-T-GIF**: `translateWithCatalog` с `{'output_format': 'gif'}` →
  `toRouterAiImageBody` несёт `output_format: 'gif'` (и обратное:
  без запроса ключа — ключа нет).
- **A2-9-T-SWITCH**: публикация спеки модели Б без `16:9` →
  `translateWithCatalog({'aspect_ratio': '16:9'})` в теле НЕ содержит
  `aspect_ratio` (никакой подмены первым значением); валидное `4:3`
  доходит как есть; то же для видео и quality.
- **A2-9-T-CONN**: публикация одной модели в двух подключениях с разными
  списками → переключение `connectionId` меняет то, что отдаёт
  `mergedParamsFor` (чипы панели); чужое подключение — `null` (нет утечки).
- **A2-9-T-SIZE**: фикстура каталога `supported_image_sizes:
  ["1024x1024"]` → парсер кладёт в `mediaParams['sizes']`, контроллер —
  в `ModelParameters.sizes`, транслятор — в тело `size: "1024x1024"`
  (в `resolution` пиксели не попадают; пиксель под ключом resolution
  перекладывается в size).
- **A2-9-T-GREEN**: полный набор зелёный в CI (`flutter analyze` +
  `flutter test` + `build apk`).

Дополнительные живые проверки без изменения кода: панель gpt-image-2.6-flare
на RouterAI — чипы пропорций/размеров только из каталога этого подключения;
смена подключения меняет набор чипов той же модели.
