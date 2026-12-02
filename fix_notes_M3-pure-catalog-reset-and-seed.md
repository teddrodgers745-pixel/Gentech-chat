НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

`ActiveModelController._resolve` публиковал в `ActiveModelCapabilities.params`
только СЛИТЫЕ параметры (`_mergeFieldLevel(user: userOverride, ...)`). Лист и
панель читали это слитое как «каталог», поэтому:
1) после сохранения override `durations=[4]` чипсы панели и листа сжимались до
   одного значения;
2) `_resetToCatalog` откатывал к слитому `[4]` и лишь перерисовывал поля, ничего
   не сохраняя; пустой `_parse()` блокировался снекбаром — у модели без
   параметров каталога (или с одним seed) сохранённый override физически нельзя
   было удалить;
3) `size` не отправляется в Polza Media API (подтверждено
   api-reference/media/create.md: в `ImageInputDto`/`VideoInputDto` поля `size`
   нет), а helper врал «свободный ввод» без предупреждения;
4) seed терялся при смене модели: `_syncDefaultParams` не вызывал
   `onSeedChanged`, а кнопка отправки передавала `updateSelectedMediaParams`
   без seed.

## Что изменено по слоям

- **State-Service (active_model_capabilities.dart, active_model_controller.dart)**:
  в `ActiveModelCapabilities` добавлено поле `catalogParams` (чистый каталог
  без userOverride); в `_resolve` оно вычисляется тем же `_mergeFieldLevel`,
  но с `user: null`, плюс `defaultMediaParams` для не-Polza медиа при пустом
  каталоге; публикуется рядом с merged (`_publishParams` общий) и доступно
  через статический `ActiveModelController.catalogParamsFor(modelId)` —
  зеркально `mergedParamsFor`.
- **UI (adaptive_chat_input_bar.dart)**: геттер `_pureCatalogParams`
  (`catalogParams ?? params` — обратная совместимость со старыми caps/тестами
  M1/M2); чипсы листа и «Сбросить к значениям каталога» строятся по чистому
  каталогу; на панели одиночное override-значение, входящее в чистый каталог,
  НЕ съедает остальные чипсы (полный ряд + выбранное значение; 2+ значений или
  кастом вне каталога — пользовательские чипсы); `_syncDefaultParams`
  вычисляет `effectiveSeed = _override?.seed ?? caps.params?.seed`, передаёт
  его с `clearNulls: true` и обязательно вызывает `onSeedChanged(effectiveSeed)`
  (null тоже) в postFrame — seed переживает A → B → A; кнопка отправки медиа
  тоже передаёт seed; добавлен флаг `_clearingOverride` — в окне между
  удалением override и пере-резолвом стэйл `caps.params.seed` не возвращается
  обратно; путь удаления override расширен: `!res.hasAny` (полная очистка) ИЛИ
  совпадение с чистым каталогом → `userParamOverrideStore.clear(normId)`,
  `_override = null`, сброс seed, `_syncDefaultParams(forceReset)`,
  `onSeedChanged(null)`, `onParamsOverrideSaved`.
- **UI (manual_params_sheet.dart)**: флаг `_wasResetToCatalog`; `_resetToCatalog`
  при `catalogDefaults == null` очищает ВСЕ контроллеры и снимает ошибки
  (сбросить «к каталогу» не к чему); `_save()` при `_parse() == null`, но
  `_wasResetToCatalog || (initial != null && initial!.hasAny)` закрывает лист
  с `ModelParameters.unknown(confidence: 'user')` (hasAny == false — сигнал
  полной очистки) вместо снекбара; честные helper'ы: «Размеры» — «Нет в каталоге
  модели — в Polza Media API не отправляется (используйте Пропорции и
  Разрешения)», «Качество» — «Нет в каталоге модели — свободный ввод (модель
  может не принять значение)».
- **State-Service (chat_screen.dart)**: `_validateGenParams` приоритетно берёт
  `spec = ActiveModelController.mergedParamsFor(modelId) ?? _activeModel.current.params`
  (resolveParams — только фоллбэк) и передаёт `resolution: _mediaResolution`
  в `UniversalParams.fromRaw` (валидация комбинаций «1080p only with 6s» видит
  выбранный пользователь). `_onConfigChanged` сохраняет сброс `_mediaSeed`
  при смене модели — панель заново сообщает актуальный seed.
- **Storage-Serialization**: поведение `userParamOverrideStore.clear()` не
  менялось (файл не прислан, изменений не требует) — контракт покрыт тестом
  `M3-T-STORE-CLEAR`: save → loadForModel не-null → clear → loadForModel null.
- **Тесты**: новый `test/m3_pure_catalog_reset_and_seed_test.dart` покрывает
  M3-T-PANEL-KEEPS-CHIPS, M3-T-SHEET-KEEPS-CHIPS, M3-T-RESET-CLEARS (оба
  варианта: durations override и seed-only), M3-T-SEED-SURVIVES (A → B → A:
  selectedSeed и события onSeedChanged), M3-T-SIZE-QUALITY-HINTS и
  M3-T-STORE-CLEAR. Ключи `m1_seed_field`, `m2_reset_catalog_button`,
  `m1_save_button` не тронуты — тесты M1/M2 совместимы (импорты без изменений).

## Как проверить живым тестом

`flutter test test/m3_pure_catalog_reset_and_seed_test.dart` (в CI — полный
`flutter test`): сохранение одного чипса 4с оставляет на панели ряд
4с/8с/12с с подсвеченным 4с; повторное открытие листа показывает все чипсы
каталога; «Сбросить к значениям каталога» + «Сохранить» закрывает лист без
снекбара, удаляет override из SharedPreferences и обнуляет selectedSeed;
seed 12345 у модели A переживает переключение A → B → A без повторного
открытия листа (события onSeedChanged: 12345 → null → 12345); у полей
«Размеры»/«Качество» отображаются честные подсказки.
