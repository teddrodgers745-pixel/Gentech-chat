НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## L6b-history-ui-heal1 — что сломалось и что исправлено

Сборка run 47944985194 упала на шаге 9 «Analyze Code» с ЕДИНСТВЕННЫМ error
(остальные 28 находки — info-уровень `prefer_const_constructors` и
deprecated `withOpacity`, которые при `flutter analyze --no-fatal-infos`
НЕ фатальны — тем же уровнем уже прошли все предыдущие зелёные сборки,
поэтому они не тронуты по правилу минимального HEAL):

- `test/l6b_history_drawer_test.dart:18:44` — `argument_type_not_assignable`:
  `SharedPreferences.setMockInitialValues` принимает `Map<String, Object>`,
  а тест передавал `<String, dynamic>{}`.

## Исправление

- `test/l6b_history_drawer_test.dart`: тип мока изменён на
  `<String, Object>{}` (сигнатура метода). Комментарий-объяснение добавлен
  в шапку файла. Продакшен (`lib/screens/history_drawer.dart`) не менялся —
  там только нефатальные info о `withOpacity`.

Проверяемое поведение всех пяти тестов L6b не ослаблено.
