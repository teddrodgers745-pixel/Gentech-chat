```markdown
НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
1. Чипсы листа «Свои параметры модели» строились из методов `_available*()`, которые читают `_override` вместо каталога: выбрав один чипс, пользователь терял остальные значения каталога при следующем открытии листа.
2. `_availableDurations()` через `_durationList()` разворачивала диапазон min..max без discrete в выдуманные чипсы с шагом 5 (3/8/13 у Omni 3–15) и сбрасывала выбор на первый чипс.
3. После сохранения листа `_selectedRatio/_selectedDuration/_selectedResolution/_selectedQuality` безусловно перезаписывались на `.first` — выбранный чипс молча менялся.
4. Совпадение результата с каталогом (`_sameMediaParams`) делало `return` без `userParamOverrideStore.clear` — сброс к каталогу не удалял override.
5. Seed: `ActiveModelController._resolve` затирал `_selectedSeed` при смене модели (`modelChanged → null`), хотя `_mergeFieldLevel` уже слил seed из override в `params.seed`; `ParameterTranslator` читал только `p.seed`, игнорируя `spec.seed`.

## Что изменено по слоям
- UI (`adaptive_chat_input_bar.dart`): чипсы листа теперь собираются из КАТАЛОГОВЫХ списков (`_sheet*` = каталог ∪ пользовательские значения без дублей), в шторку передаётся `catalogDefaults: catalogParams`; `_availableDurations()` отдаёт дискретный список как есть, а для диапазона — ярлыки {min, defaultValue, max} по возрастанию (тот же список отдаёт `_discreteDurationsForSheet()`), `_durationList` с шагом 5 удалён, `_availableSizes` удалён (стал неиспользуемым); `_syncDefaultParams` и ветка сохранения берут дефолт длительности из `defaultValue` каталога (`_catalogDefaultDuration`), а не первый чипс; сохранение листа меняет выбор на `.first` только если текущего значения нет в новом списке; при совпадении с каталогом при существующем override вызывается `userParamOverrideStore.clear(normId)`, `_override = null`, seed сбрасывается и вызывается `onSeedChanged(null)`.
- Шторка (`manual_params_sheet.dart`): `_resetToCatalog` для поля длительностей пишет значение из источника (`_durationsText(source)` — '3-15' для диапазона), а не ярлыки-чипсы — иначе сброс превратил бы диапазон в дискретный список и потерял `duration_default`; для дискретных списков строка идентична прежней, поведение не меняется.
- State (`active_model_controller.dart`): в `_resolve` вместо безусловного затирания — синхронизация `_selectedSeed = params?.seed` при смене модели и подтягивание из params при пустом значении (seed из override переживает смену модели и перезапуск).
- Транслятор (`parameter_translator.dart`): в `toImageBody`/`toVideoBody` — `seedChoice = p.seed ?? spec.seed`; фоллбэк на merged-спецификацию, ключ 'seed' не создаётся когда оба null.
- Хранилище (`UserParamOverrideStore`): формат не менялся, используется существующий `clear(normId)`.

## Тесты
Новый `test/m2_manual_params_flow_test.dart` покрывает M2-T-RANGE-SHORTCUT-CHIPS, M2-T-KEEP-SELECTION, M2-T-CATALOG-CHIPS-KEPT, M2-T-SEED-SPEC-FALLBACK, M2-T-RESET-CLEARS-STORE (M2-T-GREEN — зелёный `flutter test` в CI). Тесты импортируют lib относительными путями (`../lib/...`): все исходники lib используют относительные импорты, граф не дублируется; если анализатор проекта считает `avoid_relative_lib_imports` фатальным — заменить на package-импорты. Логика reasoning (H3) и медиа-референсов (G2/K1) не тронута.

## Живая проверка
1. Видео-модель с duration_min 3 / duration_max 15 / duration_default 5: на панели ровно 3с/5с/15с, выбрана 5с; открыть «Параметры», ввести только Seed 12345, «Сохранить» — чипсы и дефолт не изменились, seed дошёл до запроса.
2. Выбрать '9:16' → лист → Seed 42 → «Сохранить»: на панели осталась '9:16'.
3. В листе тапнуть '720p', сохранить, переоткрыть — под «Разрешениями» все 4 чипса каталога.
4. Сохранив override, «Сбросить к значениям каталога» → «Сохранить» — override удалён из UserParamOverrideStore, панель снова на каталоге, seed сброшен.
```
