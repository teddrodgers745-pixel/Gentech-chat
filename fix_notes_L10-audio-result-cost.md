НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL L10-audio-result-cost (лог CI run 49372630445, шаг 9 Analyze Code):
1. `lib/widgets/audio_result_card.dart`: `Undefined class 'ValueListenable'`
   (строки 58 и 88) — добавлен явный импорт
   `package:flutter/foundation.dart show ValueListenable`.
2. `test/l10_audio_result_cost_test.dart`:
   - `Undefined class 'ValueListenable'` (133) — добавлен такой же импорт
     `flutter/foundation.dart show ValueListenable`;
   - `Undefined name 'tester'` в L10-AUDIO-T-COST, L10-AUDIO-T-LEGACY и
     L10-AUDIO-T-ACTIONS: обычные `test()` использовали `tester`.
     UI-части COST и LEGACY вынесены в отдельные именованные `testWidgets`
     (L10-AUDIO-T-COST-UI, L10-AUDIO-T-LEGACY-UI) с сохранением всех
     проверок; ACTIONS переведён на `testWidgets`, а реальная запись файла
     выполняется через `tester.runAsync` (fake-async не завершает I/O).
3. Информационные сообщения анализатора (deprecated_member_use,
   prefer_const_constructors, unnecessary_import в chat_screen и др.) при
   `flutter analyze --no-fatal-infos` не являются падениями и по правилу
   минимального HEAL не трогались.
