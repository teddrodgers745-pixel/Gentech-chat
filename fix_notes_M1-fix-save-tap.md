НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага (M1-T-SEED-SAVE, run 46450496061, 4e07c77)

Тест падал `Expected: <12345> / Actual: <null>` на строке 253 — при этом finder по key `m1_save_button` сработал (тест дошёл до expect), шторка закрылась без таймаута. Причина — порядок действий: ранний `ensureVisible(saveButton)` стоял ДО `enterText`. enterText фокусирует поле Seed, сфокусированное поле фреймворк сам прокручивает в видимую область (scroll-into-view caret'а) — поле стоит ВЫШЕ кнопки, поэтому кнопка уезжала обратно вниз из видимой области. Тап по устаревшим координатам попадал по барьеру модального шита → `Navigator.pop(null)` → `done` завершился с null → `res?.seed == null`. Это не пустое поле: enterText пишет в контроллер синхронно, `_parse()` в любом случае вернул бы не-null params (поля предзаполнены каталогом) — тап был мимо кнопки.

## Что изменено (только тело теста M1-T-SEED-SAVE)

- **UI/тест**: после `enterText` в поле Seed, после unfocus и pump(100 мс) — добавлена ПОВТОРНАЯ прокрутка кнопки в видимую область непосредственно перед тапом: `await tester.ensureVisible(saveButton); await tester.pump(const Duration(milliseconds: 300));` — и только потом `tap(saveButton, warnIfMissed: false)`. Ранний ensureVisible (до enterText) сохранён — он не мешает, но именно поздний гарантирует видимость кнопки В МОМЕНТ тапа.
- **Диагностика**: добавлен guard-expect `expect(res, isNotNull, reason: 'шторка вернула результат, а не null — тап не должен попасть по барьеру')` перед проверкой `res?.seed` — два режима отказа (null-результат от барьера vs. пустой seed) различаются с первого взгляда.
- **Не тронуто**: остальные 5 тестов файла, лист `manual_params_sheet.dart`, `ModelParameters`, `ParamKeys`, транслятор, `ActiveModelController`, `chat_screen`, `adaptive_chat_input_bar` — все доказаны зелёными тестами. Новых импортов не добавлялось, существующие используются — unused_import не возник.

## Как проверить живым тестом

`flutter test test/m1_manual_params_seed_test.dart --reporter expanded` — все 6 тестов зелёные: M1-T-SEED-SAVE вводит 12345, тапает по видимой кнопке, шторка возвращает `res.seed == 12345`, round-trip через `UserParamOverrideStore` даёт `loaded?.seed == 12345`, legacy override без seed разбирается как `seed == null`. Полный набор: шаг Run tests в CI — 127+ тестов зелёные.
