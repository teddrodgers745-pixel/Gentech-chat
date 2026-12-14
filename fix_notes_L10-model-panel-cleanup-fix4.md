НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

T-REFRESH падал на `tap()` (строка ~527): `Found 0 widgets with type OutlinedButton that are ancestors of widgets with text Загрузить модели`. Кнопка в продакшн-панели — `OutlinedButton.icon` (`lib/widgets/connection_models_panel.dart`, метка `Text('Загрузить модели')`). Такая фабрика создаёт виджет подкласса `_OutlinedButtonWithIcon`, а `find.widgetWithText(OutlinedButton, ...)` в конечном счёте сравнивает `runtimeType` **точно** (как `find.byType`) — подкласс не матчится, finder пуст. Это дефект finder-а теста, панель исправна.

## Что изменено

Только тест: `test/l10_model_panel_cleanup_test.dart`.

- Тап теперь по тексту метки: `final refreshLabel = find.text('Загрузить модели')` → `tester.ensureVisible(refreshLabel)` → `tester.tap(refreshLabel)`. Жест по метке доходит до `InkWell` кнопки — `onPressed` срабатывает как раньше. Продакшн-кнопка не менялась.
- Перед тапом добавлен guard `expect(refreshLabel, findsOneWidget)` — раньше и диагностика была бесполезной (0 виджетов у finder-а); теперь падение будет сразу и с ясной причиной, а не на tap().
- **Остальной сценарий T-REFRESH сохранён как есть**: `clearResponses` + один 403 перед нажатием, цикл ожидания «Ошибка 403» без подкармливания 200, три утверждения не ослаблены (ошибка видна, `requestCount` вырос, dropdown не исчез).
- T-CLEAN и T-SELECT не тронуты; `debugResetForTest` (fix3) и правки b9464ac сохранены; три удалённые строки панели не возвращены.

## Как проверить живым тестом

`flutter test test/l10_model_panel_cleanup_test.dart --reporter expanded`:
1. T-REFRESH находит метку, тапает, кнопка запускает новый `sync(force: true)` → второй HTTP-запрос к фейку (`requestCount` > before).
2. Фейк отдаёт 403 → в панели появляется «Не удалось загрузить модели: … Ошибка 403…», dropdown остаётся на экране.
3. T-CLEAN/T-SELECT — зелёные без изменений. Полный CI: `flutter analyze` + весь `flutter test` + `build apk`.

## Альтернатива (если когда-нибудь понадобится finder именно по кнопке)

`find.bySubtype<OutlinedButton>()` (CommonFinders.bySubtype) матчит и подклассы, либо `find.widgetWithIcon(OutlinedButton, Icons.keyboard_double_arrow_down)` — но текущее решение по метке надёжнее и не зависит от иконки.
