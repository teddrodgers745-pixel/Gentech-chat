НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Диагноз по логу CI run 46277981678 (шаг Analyze Code):
- warning • unused_element_parameter • test/f5_image_reload_test.dart:99:23 —
  «A value for optional parameter 'failFirstGet' isn't ever given».

Минимальный фикс (строго по логу, только тест-файл):
- В `_FixtureState` удалён именованный параметр конструктора
  `{this.failFirstGet = true}` — после перехода на ОБЩУЮ фикстуру файла
  (J5-fix-tests) ни один вызов `_FixtureState(...)` не передаёт этот
  параметр: сценарий J5-T-NO-FLICKER мутирует ПОЛЕ напрямую
  (`state..failFirstGet = false`). Поле осталось мутабельным с тем же
  значением по умолчанию (`bool failFirstGet = true;` через инициализатор
  поля) — поведение всех трёх тестов не изменилось.
- `lib/widgets/fullscreen_image_viewer.dart` и остальные файлы НЕ менялись:
  анализатор указал ровно на одну диагностику, других findings в логе нет.

Ожидание: `flutter analyze --no-fatal-infos` — 0 findings, шаги test и
build apk проходят дальше по цепочке.
