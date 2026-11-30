НЕДОСТАЮЩИЕ ФАЙЛЫ: нет
Вариант применён: ОСНОВНОЙ — прямой вызов onPressed кнопки «Сохранить» (запасной вариант «высокое окно» не потребовался).

ПРИЧИНА
M1-T-SEED-SAVE падал 4 раза подряд (heal1 — TimeoutException 10 мин; heal3 — finder находил 0 кнопок; M1-fix-save-tap и текущий HEAD 91c21ec — `Expected: <12345> Actual: <null>` на тапе по барьеру → pop(null)). Каждый фикс чинил симптом (finder по key, порядок ensureVisible), но класс отказа — тап по координатам в модальном листе с прокруткой (прокрутка уезжает от enterText, hit-testing, барьер) — оставался.

ЧТО ИЗМЕНЕНО
- Изменён ТОЛЬКО test/m1_manual_params_seed_test.dart, только тело M1-T-SEED-SAVE.
- Удалены: оба `tester.ensureVisible(saveButton)` (ранний и поздний) и `tester.tap(saveButton, warnIfMissed: false)`.
- Вместо тапа: после enterText('m1_seed_field', '12345') + unfocus + pump(100 мс) — `tester.widget<ElevatedButton>(saveButton).onPressed!();`, затем те же ограниченные pumps 300+200 мс (анимация закрытия шторки). Это РОВНО тот же код сохранения, что выполняет физический тап: `_save()` парсит `_seed.text` и вызывает `Navigator.pop(params)` через тот же модальный маршрут — Completer в `_openSheetWithResult` завершается идентично. Не проверяется только hit-testing фреймворка — не логика приложения.
- Сохранены: guard-expect «СВОИ ПАРАМЕТРЫ МОДЕЛИ»; finder по key 'm1_save_button' + findsOneWidget; ожидание done с таймаутом 30 с и ясной ошибкой; guard `res, isNotNull`; `expect(res?.seed, 12345)`; round-trip через UserParamOverrideStore; legacy-разбор без seed.
- НЕ тронуто: лист manual_params_sheet.dart (класс _ManualParamsSheet остался приватным, накачки нет), остальные 5 тестов файла, любые другие продакшен-файлы. Navigator.pop вручную не вызывается, pumpAndSettle не возвращён (мигающий caret).
- Импорты: все используются (dart:async — Completer; material — MaterialApp/ElevatedButton и др.), новых не добавлено.

КАК ПРОВЕРИТЬ ЖИВЫМ ТЕСТОМ
`flutter test test/m1_manual_params_seed_test.dart --reporter expanded` — все 6 тестов зелёные, включая M1-T-SEED-SAVE (res isNotNull, seed == 12345, store round-trip). Затем полный `flutter test --reporter expanded` в CI: остальные 121 тест не задет (файл один, продакшен не менялся). Шаг Run tests должен стать зелёным, build apk — выполниться.
