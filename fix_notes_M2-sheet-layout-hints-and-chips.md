НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
1) Раскладка: `_paramField` строил Column [Wrap(чипсы) → TextField] — чипсы параметра N визуально прилипали к полю N-1, а подзаголовок листа утверждал противоположное («Под полями — чипсы»).
2) Hint'ы без «например:» («low, medium, high» и т.п.) выглядели как пресет модели; у полей без каталога не было честного helperText.
3) Подсветка чипсов сравнивала всю строку поля (`target.text.trim() == value`) — при предзаполненном списке не подсвечивался ни один чипс.
4) Сброса к каталогу из UI не существовало: `_save` блокировал пустой результат, override нельзя было вернуть к каталогу.

## Что изменено по слоям
- UI (`lib/features/composer/widgets/manual_params_sheet.dart`, точечные правки, формат ModelParameters/UserParamOverrideStore НЕ тронут — `_parse()` разбирает значение, список и диапазон как раньше):
  - `_paramField`: порядок «TextField → SizedBox(8) → Wrap(чипсы) → SizedBox(16)»; helperText-фолбэк «Нет в каталоге модели — свободный ввод» при `helper == null && chips.isEmpty`.
  - build: подзаголовок заменён на точное описание раскладки; все 5 hint'ов теперь с «например: »; кнопка `TextButton.icon` `ValueKey('m2_reset_catalog_button')` «Сбросить к значениям каталога» (видна при `catalogDefaults != null || initial != null`), восстановление контроллеров из `catalogDefaults ?? initial` (поля с чипсами — из `_chip*`), Seed очищается.
  - `_extraSection`: Seed получил helperText «Целое число ≥ 0; пусто — не отправляется» и `errorText: _seedError`; `_save()` при невалидном seed делает `setState(_seedError)` (ошибка на самом поле) и дублирует `_snack`. Ошибка снимается при вводе и при сбросе.
  - Импорты не тронуты — все используются (`flutter analyze` чист по unused_import).
- State-Service: `_mediaChip(p, v, controller, allChips: chips)` — подсветка по токенам поля (split(','), trim, пустые отброшены); onTap: единственный выбранный токен + `allChips.length > 1` → возврат полного списка каталога, иначе — ровно `value` (контракт M1-T-PER-FIELD-CHIPS сохранён).
- Вызывающий код не менялся: параметр `catalogDefaults` опционален, старые вызовы работают как раньше. Для полного «сброса к каталогу» при наличии override рекомендуется в точке вызова передать `catalogDefaults: caps.params` (одна строка; сейчас fallback — на `initial`).

## Живая проверка
Новый файл `test/m2_manual_params_layout_test.dart` (создан агентом):
- M2-T-LAYOUT-ORDER — вертикальные координаты: чипс «16:9» строго между своим полем «Пропорции» и полем «Разрешения» (`getTopLeft/getBottomRight`), плюс проверка честной подсветки 2 чипсов у списка.
- M2-T-EMPTY-HELPER — ровно 2 строки «Нет в каталоге модели — свободный ввод» (Размеры, Качество), hint «Качество» = «например: high», строки «low, medium, high» нет.
- M2-T-CHIP-TOGGLE — первый тап по «9:16» при списке «16:9, 9:16, auto» даёт ровно «9:16», повторный тап возвращает «16:9, 9:16, auto».
- M2-T-RESET — после изменения полей и ввода Seed 999 кнопка сброса восстанавливает catalogDefaults (включая «3-15» у длительностей-диапазона) и очищает Seed.
- M2-T-M1-KEPT — ключи `m1_seed_field` / `m1_save_button` на месте.
Все 6 тестов M1-T-* из `test/m1_manual_params_seed_test.dart` сохраняют поведение: prefill-тексты, чипсы per-field (`findsNWidgets(2)`), ключи и `_save`/`_parse` не менялись. Запуск: `flutter test test/m2_manual_params_layout_test.dart test/m1_manual_params_seed_test.dart`.
