НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

1. lib/screens/chat_screen.dart — ошибки парсинга (3171–3212): в `_empty` у `FilledButton.icon` закрывающая скобка стояла на позицию раньше: `);` закрывал сам `FilledButton.icon`, а `Padding` оставался незакрытым до `;` (отсюда «Expected to find ')'» на столбце `;`), затем каскад — «Expected to find ']'» на лишней `),` и мусорные ошибки в конце файла. Исправление: `);` → `),` (закрытие FilledButton.icon) с добавлением `);` после (закрытие Padding + return). Одна скобка переставлена, больше ничего не тронуто.
2. lib/widgets/message_view.dart:1573:50 — предупреждение `unnecessary_non_null_assertion`: анализатор считает `resumeCallback` непустым в замыкании onPressed кнопки «Повторить»; лишний `!` убран → `resumeCallback(part.jobId)` (кнопка по-прежнему видна только когда колбэк есть — через `resumeVisible`).
3. test/i2_image_restore_chat_test.dart:
   - `Undefined class 'Uint8List'` → добавлен `import 'dart:typed_data';`
   - `Undefined class 'StreamSubscription'` → добавлен `import 'dart:async';`
   - `unused_field '_completed'` → неиспользуемое поле удалено из `_I2MediaServer`;
   - `invalid_override writeln` → сигнатура приведена к `void writeln([Object? object]) {}` (как у `IOSink.writeln`).
4. info-диагностики `prefer_const_constructors` в тесте не фейлят шаг (`flutter analyze --no-fatal-infos` делает info нефатальными) — по правилу минимального HEAL не трогались.
