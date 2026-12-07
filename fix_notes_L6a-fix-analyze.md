НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (по логу шага 9 Analyze Code, сборка 47939673184, коммит 54bf0f7)

Все ошибки Analyze из лога, дословно (файл:строка — текст):

1. `lib/screens/chat_screen.dart:3874:13` — expected_token — «Expected to find ']'»
2. `lib/screens/chat_screen.dart:3877:7` — expected_token — «Expected to find ';'»
3. `lib/screens/chat_screen.dart:3877:8` — missing_identifier — «Expected an identifier»
4. `lib/screens/chat_screen.dart:3877:8` — unexpected_token — «Unexpected text ';'»
5. `lib/screens/chat_screen.dart:3878:5` — missing_identifier — «Expected an identifier»
6. `lib/screens/chat_screen.dart:3878:5` — unexpected_token — «Unexpected text ';'»
7. `test/l6a_perchat_model_restore_test.dart:21:44` — argument_type_not_assignable — «The argument type 'Map<String, dynamic>' can't be assigned to the parameter type 'Map<String, Object>'»

Infos (`prefer_const_constructors` в старых тестах i2/l4/r*/v8) не тронуты — они не фатальны при `flutter analyze --no-fatal-infos`.

## Причина бага

- `chat_screen.dart` (3874–3878): в области хвоста `_showPresetsSheet` (закрывающий каскад `children: [...]` → `Wrap(...)` → `Column(...)` → `Padding(...)` → `SafeArea(...)` → `showModalBottomSheet(...);`) закрывающая скобка списка-литерала `]` была записана как `)`. Парсер вставил синтетический `]`, закрыл каскад скобок со сдвигом и на хвостовых `;` выдал «Expected to find ';'» / «Expected an identifier / Unexpected text ';'» (позиции 3877:7–8 и 3878:5). Это чисто синтаксическая поломка, внесённая коммитом L6a, — ни один из тестов из-за неё не запускался (шаг 10 Run tests — skipped).
- Тест: `SharedPreferences.setMockInitialValues` сигнатурно принимает `Map<String, Object>`; передача `<String, dynamic>{}` — ошибка типов (только в тесте, продакшен не затронут).

## Что изменено по слоям

- `lib/screens/chat_screen.dart` — восстановлен корректный закрывающий каскад списка `children: [...]` и вызова `showModalBottomSheet` (`],` → `),` → `],` → `),` → `),` → `);`). Дизайн L6a НЕ пересматривался: поле `Chat.modelId`, `applyChatModel`, `_chatForGeneration()` во всех маршрутах отправки (текст, картинка, видео, озвучка, STT, карточка ошибки), `_onChatActivated` с миграцией старых чатов, фиксация модели на кнопке «Новый чат», `HistoryDrawer.onChatOpening` — всё сохранено как в fix_notes L6a. Все остальные методы и импорты без изменений (`// ignore: unused_import` у stream_pacer сохранён по правилу проекта).
- `test/l6a_perchat_model_restore_test.dart` — минимальный фикс строки 21: литерал приведён к `<String, Object>{}` (строго по логу ошибки, тест не ослаблен, все expect-проверки приёмки сохранены дословно).

## Как проверить живым тестом

- `flutter test test/l6a_perchat_model_restore_test.dart` — локально прогоняет L6a-T-SERIAL, L6a-T-OLD-CHAT, L6a-T-RESTORE, L6a-T-SWITCH-BACK, L6a-T-OLD-CHAT-ACTIVATE, L6a-T-NO-OP.
- CI: шаг 9 «Analyze Code» должен стать ЗЕЛЁНЫМ (0 ошибок; infos не фатальны), после чего выполнится шаг 10 «Run tests» — приёмка L6a-T-GREEN.
- Приёмка по таблице: L6a-T-RESTORE — открытие чата B показывает Flux Klein в шапке; L6a-T-SWITCH-BACK — возврат в чат A показывает DeepSeek; L6a-T-OLD-CHAT — старый чат без modelId открывается без падения, текущая модель сохраняется (миграция); повторный вызов для уже активной модели — no-op (L6a-T-NO-OP).
