НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага (по evidence @ 2f28cc7)

1. **Seed задать негде**: в `ModelParameters` (param_spec.dart) не было поля `seed`, в `ParamKeys` не было ключа `'seed'`, парсеры каталога и транслятор seed не пропускали — хотя `seed` легален в Polza Media API (`ImageInputDto`/`VideoInputDto`, тип number; подтверждено живым fetch `api-reference/media/create.md`).
2. **Предзаполнение отсутствовало**: `_openManualParamsDialog` открывал лист с `initial: _override` — без сохранённого override все 5 полей пусты, при этом значения каталога доступны тут же как `widget.capabilities.params`.
3. **Чипсы были только у разрешений/качества** (старая секция MEDIA); у пропорций, длительностей и размеров чипсов значений модели не было.

## Что изменено по слоям

**UI (`manual_params_sheet.dart`, полностью перестроен):**
- Пять полей чипсов (Пропорции, Длительности, Разрешения, Размеры, Качество) остались; у КАЖДОГО поля теперь чипсы значений именно этой модели (переиспользован `_mediaChip`); пустой список каталога — чипсов нет.
- Для длительностей чипсы — только дискретные значения каталога; при диапазоне min-max чипсов нет, показывается подсказка «от 3 до 15 с» (значения не выдумываются).
- Новая секция «ПАРАМЕТРЫ БЕЗ ЧИПСОВ» с числовым полем Seed (`ValueKey('m1_seed_field')`), подсказка «например, 12345». Валидация: `FilteringTextInputFormatter.digitsOnly` + проверка в `_save` (нечисловой/отрицательный → снек «Seed — целое неотрицательное число», сохранение отменено). Пустое поле — seed не задан.
- Предзаполнение: вызывающий код теперь передаёт `initial: _override ?? caps.params`; подпись листа обновлена (обе секции). Разбор диапазона, совпадающего с исходным, сохраняет исходный `DurationRange` (не теряется `duration_default` каталога).

**State/Service:**
- `ModelParameters`: поле `int? seed` (+ конструктор, toJson/fromJson — старые override без seed читаются как null; `hasAny` учитывает `seed != null`).
- `ParamKeys.seed = 'seed'`.
- `ActiveModelController`: статика `selectedSeed` по образцу `selectedDuration`, параметр `seed` в `updateSelectedMediaParams` (с guard `>= 0`), `seed` в `selectedMediaParams`; при смене модели и на текстовых моделях seed сбрасывается; seed копируется в `_publishMergedParams`, `_mergeFieldLevel` (только от пользователя), `defaultMediaParams`, `_withConfidence`.
- Бар: лист открывается с предзаполнением из каталога и новыми списками allowed* (включая `_availableSizes`, дискретные длительности листа и диапазон для подсказки); после сохранения seed пишется в `updateSelectedMediaParams(seed:)` и уходит через новый колбэк `onSeedChanged` в ChatScreen (тот же канал, что duration); `_syncDefaultParams` сохраняет текущий seed от затирания clearNulls. Дешёвый пропуск сохранения: если без prior-override разобранный результат идентичен каталогу (списки + диапазон + seed) — override не создаётся.
- `chat_screen`: поле `_mediaSeed`, сброс при смене модели, `if (_mediaSeed != null) ParamKeys.seed: _mediaSeed!` в params `_sendImage` и `_sendVideo` (попадает и в снимок повтора), подключён `onSeedChanged`.
- Транслятор: `UniversalParams.seed` (+ фоллбэк на контроллер); `toImageBody`/`toVideoBody` добавляют `ParamKeys.seed` только когда задан; `translateWithCatalog` (fallback-ветка) пропускает seed; `toPolzaMediaInput` выводит `out['seed']` как int для обоих типов input; seed также проходит через `_normalizeRawTypes` и `_standardFlat`; `_userOverBase` переносит `user.seed ?? base.seed`. Логика `images` (K1) и удаление `size` (A5-3) не тронуты.

**Storage/Serialization:** override по-прежнему сохраняется через `UserParamOverrideStore` автоматически (`ModelParameters.toJson/fromJson`); старые записи без `seed` разбираются терпимо.

**Тест:** `test/m1_manual_params_seed_test.dart` покрывает M1-T-SEED-FIELD, M1-T-SEED-SAVE (ввод 12345 → «Сохранить» → override.seed + store round-trip + терпимость старых override), M1-T-SEED-REQUEST (params → toVideoBody/toImageBody → toPolzaMediaInput, 'seed': 12345; и пустой случай M1-T-SEED-EMPTY), M1-T-PREFILL («16:9, 9:16, auto» / «3-15» / «360p, 720p, 1080p, 4k», пустой Seed) и M1-T-PER-FIELD-CHIPS (чипсы всех пяти полей, тап заполняет поле, у диапазона длительности — «от 3 до 15 с» без чипсов). M1-T-CHIPS-KEPT обеспечен сохранением существующего потока override: вписанное «2.35:1» попадает в `UserParamOverrideStore`, `_availableAspectRatios` берёт override и чипс появляется на панели.

**Примечание для CI/heal:** в тесте использовано имя пакета `gentech_chat` (в присланном материале pubspec отсутствовал) — если фактическое `name:` в pubspec.yaml иное, заменить префикс импортов `package:gentech_chat/` на фактический (одно место на импорт, файл test/m1_manual_params_seed_test.dart).

## Как проверить живым тестом

1. `flutter test test/m1_manual_params_seed_test.dart` — все 6 тестов зелёные.
2. Ручной путь: Polza → медиа-модель без override (google/gemini-omni-1.2-flash) → «Параметры» → поля предзаполнены каталогом, у длительности подсказка «от 3 до 15 с» → ввести Seed 12345 → «Сохранить» → отправить промпт → в теле POST /v1/media `input.seed: 12345` (видно в debugSnippets/логах запроса). Сменить модель — seed сброшен, в новом запросе ключа `seed` нет.
