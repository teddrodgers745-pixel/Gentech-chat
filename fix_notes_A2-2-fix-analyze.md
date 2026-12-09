НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# A2-2-fix-analyze: шаг 9 Analyze Code (run 48384654142, c3f4423)

## Что падает
`flutter analyze --no-fatal-infos` упал с exit code 1. Info-диагностика не
фатальна из-за `--no-fatal-infos`; фатальны следующие error/warning:

- error • Undefined name '_prefs' • lib/app_state.dart:559:5 • undefined_identifier
- error • Undefined name '_prefs' • lib/app_state.dart:611:15 • undefined_identifier
- warning • The receiver can't be null, so the null-aware operator '?.' is unnecessary • lib/app_state.dart:176:19 • invalid_null_aware_operator
- warning • The receiver can't be null, so the null-aware operator '?.' is unnecessary • lib/app_state.dart:178:19 • invalid_null_aware_operator
- warning • The ability to import 'BytesBuilder' indirectly is deprecated • test/a2_2_key_source_test.dart:354:9 • deprecated_export_use
- warning • The ability to import 'BytesBuilder' indirectly is deprecated • test/a2_2_key_source_test.dart:354:30 • deprecated_export_use

## Причина
1. `AppSettings.load()` присваивает `_prefs = p`, а `_persist()` читает
   `_prefs`, но поле `SharedPreferences? _prefs` в `AppSettings` не
   объявлено — отсюда оба undefined_identifier.
2. В ветке `otherProvider` внутри `effectiveConfig()` flow analysis уже
   вывел `pr` как non-null (через `isUserPreset`), поэтому `pr?.model`
   и `pr?.stream` дают invalid_null_aware_operator.
3. `_A22Request` в тесте использует `BytesBuilder` косвенно через
   re-export; прямой импорт `dart:typed_data` устраняет deprecated_export_use.

## Изменения по слоям
- `lib/app_state.dart`: добавлено поле `SharedPreferences? _prefs;` в
  `AppSettings`; в RouterAI-пресет-ветке заменены `pr?.model ??` на
  `pr.model.trim()` и `pr?.stream ?? true` на `pr.stream` (только строки
  из лога). Логика A2-2 не менялась.
- `test/a2_2_key_source_test.dart`: добавлен `import 'dart:typed_data';`,
  остальной тест не ослаблен.

## Проверка живым тестом
- CI `flutter analyze --no-fatal-infos` — шаг Analyze Code должен стать
  зелёным (error/warning устранены, info допустимы).
- Шаг Run tests: живые тесты A2-2-T-KEY и A2-2-T-LOGOUT не изменены и
  должны остаться зелёными.
