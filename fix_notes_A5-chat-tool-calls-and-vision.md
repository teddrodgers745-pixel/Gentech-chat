НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

A5-chat-tool-calls-and-vision-heal1 (CI run 46283463812, упал шаг «Run tests»)

Симптом: единственный красный тест —
`r4_reasoning_catalog_order_test.dart: T-R4-REASONING-PARSERS: перечисленные уровни не нормализуются [E]`
`Unsupported operation: Cannot add to an unmodifiable list`
`package:gentech_chat/core/catalog/parsing/polza_parser.dart 123:40  PolzaParser.parseEntry`

Причина: коммит c36b672 (A5) добавил в PolzaParser.parseEntry разбор модальностей:

```dart
final modalities = asStrList(arch?['input_modalities']);
if (modalities.isEmpty) modalities.addAll(...);
```

`asStrList` возвращает `const <String>[]` для аргументов НЕ-List. У тестовой записи
(и у многих реальных записей) блока `architecture` нет → `asStrList(null)` вернул
константный (неизменяемый) пустой список → `modalities.addAll(...)` бросил
`Unsupported operation: Cannot add to an unmodifiable list`. Разбор записи падал,
тест T-R4-REASONING-PARSERS краснел.

Аналогичный код в provider_catalog_service.dart.parseEntry НЕ падает: там
используется `var modalities = ...` с переприсваиванием вместо addAll — файл не менялся.

Фикс (минимальный, строго по стеку — одна строка в PolzaParser.parseEntry):
список модальностей инициализируется гарантированно растущим через spread:
`final modalities = <String>[...asStrList(arch?['input_modalities'])];`
Семантика не меняется (те же источники, тот же порядок фоллбэков, значения как
есть из каталога), ломаться больше нечему: addAll вызывается на growable-списке.

Проверяемый путь: PolzaParser.parseEntry (record без architecture) → modalities
пустой растущий список → addAll фоллбэков безопасен → CatalogEntry создан →
T-R4-REASONING-PARSERS (все 4 парсера) зелёный; T-H3/T-R4-парсер-тесты и
provider_catalog_parser_test (записи без architecture) не затронуты поведенчески.
