НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL1 по логу CI run 46898225561 (шаг «Analyze Code», flutter analyze --no-fatal-infos).

Правки — ТОЛЬКО в test/u1_chat_pinch_and_viewer_cancel_test.dart, минимальные, строго по логу:

1. info unnecessary_import (32:8, 34:8): удалены импорты
   `package:flutter/gestures.dart` и `package:flutter/services.dart` — все
   используемые элементы (PointerEvent, PointerDown/Move/Up/CancelEvent,
   AppLifecycleState) предоставляются импортом material.dart. Изменений
   кода не потребовалось: типов хватает из material.

2. warning unused_local_variable (111:18): удалена неиспользуемая
   переменная `final Offset center = tester.getCenter(...)` в тесте
   U1-T-VIEWER-CANCEL — события двойного тапа отправляются по
   фиксированным координатам (400,300) через handlePointerEvent и
   координаты Listener'а не читаются.

3. error argument_type_not_assignable (230:44, 311:44):
   `SharedPreferences.setMockInitialValues(<String, dynamic>{})` заменён
   на `setMockInitialValues(<String, Object>{})` в обоих pinch-тестах —
   в текущей версии shared_preferences параметр типизирован как
   Map<String, Object>.

Файлы lib/app_state.dart и lib/widgets/fullscreen_image_viewer.dart по
логу ошибок анализатора чисты — не менялись (правило HEAL: минимальный
фикс строго по логу).
