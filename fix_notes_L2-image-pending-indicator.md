НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL L2-image-pending-indicator (по логу CI run 46300738228, коммит 4e4a6c3).

1) lib/screens/chat_screen.dart — синтаксическая ошибка (7 errors expected_token/missing_identifier на 2527–2531): в коммите 4e4a6c3 случайно изменён закрывающий токен списка `children` Column в `_showPresetsSheet` — строка `            ],` стала `            ),` (видно в диффе: `-            ],` / `+            ),`). Из-за лишней закрывающей скобки парсер ожидал `]`, получал `)`, и ошибки каскадом падали на закрывающие `);` метода и тела класса. Исправление минимальное, строго по логу: возвращён `],` на место (закрытие списка `children: [` Column внутри SafeArea → Padding → Column шторки пресетов). Логика L2 (PendingPart «Создание изображения», `_updatePending`, `_clearPendingParts`) не тронута.

2) test/l2_image_pending_test.dart — warning `unused_import` на `dart:convert` (warnings фатальны для `flutter analyze --no-fatal-infos`). Тест нигде не декодирует base64: PNG передаётся строкой data-URL в `ImagePart.fromUrl`, декодирование выполняет `_PartImage`. Импорт удалён — минимальный фикс по логу.

3) test/l1_video_timeout_test.dart — два info (unnecessary_import, prefer_const_constructors) НЕ исправлялись: шаг Analyze запускается с `--no-fatal-infos`, infos нефатальны, файл этим коммитом не менялся (правило HEAL — минимальный фикс строго по логу ошибки).

Остальные файлы (message_view.dart и пр.) не менялись и не возвращаются.
