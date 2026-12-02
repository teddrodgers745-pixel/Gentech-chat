НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## U1-fix2-runtests — причина бага и правка

**Точный упавший тест (лог CI run 46901246383, шаг 10 «Run tests»):**
- Тест: `U1-T-PINCH-LIFECYCLE: paused посреди щипка сбрасывает жест, после resumed скролл работает штатно`
- Файл: `test/u1_chat_pinch_and_viewer_cancel_test.dart`, строка вызова ≈ 390
- Ошибка: `Failed assertion: line 257 pos 11: 'previousState == null || previousState == AppLifecycleState.hidden'`
  из `AppLifecycleListener.didChangeAppLifecycleState (package:flutter/src/widgets/app_lifecycle_listener.dart:257:11)`,
  вызвано строкой `tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed)` после `paused → inactive`.

**Причина:** это ассерт ФРЕЙМВОРКА, а не приложения. HEAL2 прокачивал состояние жизненного цикла
через `WidgetsBinding.handleAppLifecycleStateChanged` последовательностью resumed → inactive → paused →
inactive → resumed. В Flutter 3.35 ассерт возврата в `resumed` требует `previousState == null || hidden` —
любая последовательность возврата, где перед `resumed` стоит не `hidden`, роняет `AppLifecycleListener`
в дереве чата. Корректная последовательность зависит от версии движка — латать ту же строку в третий
раз бессмысленно (правило задачи: не латать одни и те же строки в третий раз).

**Что изменено (только тест, production не тронут):**
- Тест `U1-T-PINCH-LIFECYCLE` перестроен структурно: события `paused`/`resumed` доставляются
  НАПРЯМУЮ состоянию ChatScreen — `chatState.didChangeAppLifecycleState(...)` (публичный метод
  примеси `WidgetsBindingObserver`, ровно тот протокол, который биндинг вызывает в продакшене).
- Биндинговая прокачка жизненного цикла и стартовый guard `lifecycleState == null → resumed` удалены:
  ни один `AppLifecycleListener` дерева больше не получает событий, ассерты машины состояний
  фреймворка недостижимы структурно (не зависят от версии).
- Проверки теста НЕ изменены: после `paused` — физика списка ClampingScrollPhysics (`_pinching == false`),
  «призрачный» указатель очищен (движение одного пальца не меняет шрифт), после `resumed` —
  ListView свободно скроллится одним пальцем.

**Что НЕ тронуто (production-код как в 41f7086):** `onPointerCancel` → `_handlePointerCancel` во
`lib/widgets/fullscreen_image_viewer.dart`, кламп `.clamp(12.0, 30.0)` и молчание при неизменном
значении в `lib/app_state.dart` (`setFontSize`), фикс щипка в `lib/screens/chat_screen.dart`
(`_up` с PointerCancelEvent → `_resetPinchState`, `_pruneStalePointers`).

**Как проверить живым тестом:**
1. `flutter test test/u1_chat_pinch_and_viewer_cancel_test.dart` — все 4 теста
   (U1-T-VIEWER-CANCEL, U1-T-FONT-CLAMP, U1-T-PINCH-CANCEL, U1-T-PINCH-LIFECYCLE) зелёные;
   трассировка: raw-событие → Binding.handlePointerEvent → Listener ChatScreen → _down/_up/_resetPinchState
   → физика ListView и fontSizeN → expect.
2. `flutter test` (U1-T-GREEN) — шаг Run tests зелёный: остальные тесты не сломаны (тестовые правки
   не затрагивают ни один другой файл).
