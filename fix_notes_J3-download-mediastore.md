НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

J3-download-mediastore-heal1 — минимальный фикс строго по логу CI 46256588017 (шаг Analyze Code, 5 ошибок):

1. lib/widgets/message_view.dart:343 — синтаксическая ошибка: в коммите 0d598b0 в `_sourcesWidgets` закрывающая скобка списка `children: [` у Column была заменена `],` → `),` (случайный захват при правке строки 341). Восстановлена закрывающая `],` для `children:` Column; остальные закрытия (`),` Column, `),` Padding, `];` литерала) не тронуты. Ошибки 343:11 (expected_token), 345:7 (missing_identifier + expected_token) — все три каскад от этой одной строки, устраняются одним восстановлением.

2. test/g1_video_player_test.dart:497 и :577 — `saveVideoToDevice(context, src.path)` в J3-T-VIDEO-GALLERY и J3-T-VIDEO-FALLBACK использовал имя `context` вне BuildContext. Минимальный фикс: `body` обёрнут в `Builder(builder: (context) => ...)` — тот же паттерн, что уже применяется в f5_gallery_media_test.dart (J3-T-IMAGE-GALLERY). Логика тестов не изменена.

Другие файлы (device_media_saver.dart, video_player_card.dart, pubspec.yaml) анализатор не ругал — не изменялись.
