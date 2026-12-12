НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (из лога шага 9 Analyze Code, run 48905698216, коммит 2bd9602)

Все падения — синтаксические, в `lib/screens/chat_screen.dart`, один и тот же сломанный паттерн дважды (~97 строк друг от друга):

```
error • Expected to find ']' • lib/screens/chat_screen.dart:4051:13 • expected_token
error • Expected to find ';' • lib/screens/chat_screen.dart:4054:7 • expected_token
error • Expected an identifier • lib/screens/chat_screen.dart:4054:8 • missing_identifier
error • Unexpected text ';' • lib/screens/chat_screen.dart:4054:8 • unexpected_token
error • Expected an identifier • lib/screens/chat_screen.dart:4055:5 • missing_identifier
error • Unexpected text ';' • lib/screens/chat_screen.dart:4055:5 • unexpected_token
error • Expected to find ']' • lib/screens/chat_screen.dart:4148:11 • expected_token
error • Expected to find ';' • lib/screens/chat_screen.dart:4150:7 • expected_token
warning • Dead code • lib/screens/chat_screen.dart:4150:8 • dead_code
error • Expected an identifier • lib/screens/chat_screen.dart:4150:8 • missing_identifier
error • Expected to find ';' • lib/screens/chat_screen.dart:4150:8 • expected_token
error • Unexpected text ';' • lib/screens/chat_screen.dart:4150:8 • unexpected_token
error • Expected an identifier • lib/screens/chat_screen.dart:4151:5 • missing_identifier
error • Unexpected text ';' • lib/screens/chat_screen.dart:4151:5 • unexpected_token
warning • A value for optional parameter 'headers' isn't ever given • test/a2_8_image_fixes_test.dart:56:54
warning • The ability to import 'BytesBuilder' indirectly is deprecated • test/a2_8_image_fixes_test.dart:121:9, :121:32
```

## Причина бага

Правка A2-8 сломала синтаксис в двух регионах `chat_screen.dart`: записи карты референсов `'images': refs` / `'images_paths': refPaths` оказались внутри СПИСОК-литерала `[...]` вместо map-литерала `<String, dynamic>{...}`. Парсер, встретив `:` внутри `[`, даёт «Expected to find ']'» (то самое `:4051:13` и `:4148:11`), дальше recovery даёт каскад «Expected to find ';'» / «Expected an identifier» / «Unexpected text ';'» и ложный «Dead code». Второй дефект — тестовые warning'и: опциональный параметр `headers` у `_StubReply` ни разу не передаётся (`unused_element_parameter`), а `BytesBuilder` разрешался через устаревший неявный реэкспорт `dart:io` вместо `dart:typed_data` (`deprecated_export_use`).

## Что изменено по слоям

- **UI (`lib/screens/chat_screen.dart`)** — оба сломанных региона приведены к валидному синтаксису: параметры запроса с референсами — корректные map-литералы `<String, dynamic>{...}` с `if (...) 'images': refs` / `'images_paths': refPaths` (и в `requestParams` отправки, и в `GenerationSnapshot.parameters` для повтора). Логика A2-8 (повтор с референсами, цена пустого ответа, текстовый ответ, GIF/HEIC) не пересматривалась — только синтаксис и восстановление корректной структуры блоков.
- **Тест (`test/a2_8_image_fixes_test.dart`)** — 1) у `_StubReply` убран никогда не передаваемый опциональный параметр `headers` (поле сохранено с const-инициализацией `: headers = const {}` — потребителей `reply.headers` поведение не меняет); 2) добавлен явный `import 'dart:typed_data'` — `BytesBuilder` и `Uint8List` разрешаются из `dart:typed_data`, deprecated-реэкспорт через `dart:io` больше не используется (тот же паттерн, что в зелёном `r_media_1_routerai_media_test.dart`). Проверки приёмки (A2-8-T-EMPTY / T-TEXT / T-REFS / T-GIF / A2-8-STORAGE) сохранены дословно.

## Как проверить живым тестом

- `flutter analyze --no-fatal-infos` — шаг Analyze Code зелёный: 0 error / 0 warning (info-строки `history_drawer.dart`/`prefer_const` в тестах — нефатальны, `--no-fatal-infos`).
- `flutter test test/a2_8_image_fixes_test.dart` — полный путь UI/исполнителя против перехваченного HTTP:
  - **A2-8-FIX-ANALYZE / A2-8-T-GREEN** — Analyze и Run tests зелёные;
  - **A2-8-T-REFS** — «Повторить» прерванного image-to-image: ровно один POST /images с `input_references` (data-URI референса), запись стёрта, повторный тап — без второго POST; предупреждение «повтор без референсов» показывается до отправки, если файлы недоступны (молчаливого text-to-image нет);
  - **A2-8-T-EMPTY** — 200 `{"data": [], "usage": {"cost": 3.4}}`: ошибка называет причину и показывает «Оплачено: 3.4 ₽», опроса нет;
  - **A2-8-T-TEXT** — текстовый ответ `chatcmpl-…` в чате, ни одного GET /media/chatcmpl-…, «Модель не найдена» отсутствует;
  - **A2-8-T-GIF** — GIF → `data:image/png;base64,…` (первый кадр) в `input_references`, HEIC честно отклонён отбором.
