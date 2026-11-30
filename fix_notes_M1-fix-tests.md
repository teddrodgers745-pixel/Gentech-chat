НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

**Причина (M1-T-FIX-LOG).** Лог run 46412194207: единственное падение — M1-T-SEED-SAVE на строке 221, `find.widgetWithText(ElevatedButton, 'Сохранить')` находит 0 кнопок. Кнопка в дереве есть (безусловный рендер ElevatedButton.icon с label 'Сохранить' в manual_params_sheet.dart) — падение вызвано хрупкостью finder'а: кнопка стоит ниже видимой области шторки в окне теста 800×600. Два предыдущих хила правили симптомы вокруг этого finder'а, а не сам finder.

**Изменено по слоям.**
- UI (`lib/features/composer/widgets/manual_params_sheet.dart`, одна строка): кнопке «Сохранить» добавлен `key: const ValueKey('m1_save_button')`. Текст, onPressed, порядок полей, чипсы и seed-поле не тронуты.
- State/Service (`test/m1_manual_params_seed_test.dart`, только тело M1-T-SEED-SAVE): finder заменён на `find.byKey(const ValueKey('m1_save_button'))` — тот же приём, что у поля Seed ('m1_seed_field'). Добавлен guard-expect `find.text('СВОИ ПАРАМЕТРЫ МОДЕЛИ'), findsOneWidget` ДО поиска кнопки — при незакрывшемся листе падение ясно укажет на это. Поток heal2 сохранён: ensureVisible кнопки до ввода seed, enterText по ключу поля, unfocus до тапа, тап по виджету кнопки с `warnIfMissed: false`, ограниченные pumps вместо pumpAndSettle, ожидание `env.done.future` с таймаутом 30 с и ясной ошибкой, затем `expect(res?.seed, 12345)` и round-trip через UserParamOverrideStore + проверка legacy-override (seed == null).
- Storage/Serialization: без изменений (round-trip seed уже покрыт).

**Как проверить живым тестом (M1-T-SEED-SAVE, M1-T-GREEN).** `flutter test test/m1_manual_params_seed_test.dart`: все 6 тестов зелёные; в CI шаг Run tests проходит — 126 прошедших тестов без падений, остальные 5 тестов файла и весь остальной набор не сломаны. Импорты не менялись — unused_import не появился.
