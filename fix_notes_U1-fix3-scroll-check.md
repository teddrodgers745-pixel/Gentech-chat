НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# U1-fix3-scroll-check — только проверка скролла в двух щипковых тестах

## Причина падения (CI run 46909501087, HEAD e9beef7)
Оба упавших теста (U1-T-PINCH-CANCEL, U1-T-PINCH-LIFECYCLE) падали на одной и той же
проверке шага 4 «ListView свободно скроллится»: `expect(scrollable.position.pixels, greaterThan(before))`
при `before = 0.0` и `after = 0.0`. Сырые события (PointerDown/Move/Up, отправляемые через
`tester.binding.handlePointerEvent` без корректных меток времени) Listener щипка видит
исправно (все предыдущие expect физики и шрифта прошли), но жестовая арена Scrollable
их как drag НЕ принимает — ListView не сдвигался. Продакшен не виноват (проверен по коду
@ e9beef7: сброс щипка по cancel и по paused, клампы 12..30 — всё работает); это шестая
попытка латать те же строки — проверка перестроена структурно.

## Что изменено (только test/u1_chat_pinch_and_viewer_cancel_test.dart)
1. Шаг 4 «ListView свободно скроллится» в U1-T-PINCH-CANCEL и U1-T-PINCH-LIFECYCLE:
   сырой drag указателем заменён на штатный `await tester.drag(listFinder, const Offset(0, -120))`
   (TestGesture с корректными метками времени, который жестовая арена Scrollable принимает).
2. После drag — явные pump вместо pumpAndSettle (в дереве чата постоянные анимации):
   первый `pump()` применяет скролл, затем `pump(1s)` завершает баллистическую анимацию
   ClampingScrollPhysics, чтобы не осталось висящих таймеров.
3. Добавлен диагностический предохранитель ПЕРЕД drag:
   `expect(scrollable.position.maxScrollExtent, greaterThan(0.0))` — если вдруг список
   не имеет прокручиваемого диапазона, ошибка падения будет сразу объяснимой
   (нет скролла вовсе), а не вводящим в заблуждение «pixels == before».
4. Итоговое ожидание осталось прежним: `expect(scrollable.position.pixels, greaterThan(before))`.

## Что НЕ тронуто
- Все остальные expect обоих тестов (NeverScrollable во время щипка, ClampingScrollPhysics
  после cancel/paused/resumed, шрифт 25.5 / 17) — без изменений.
- Тесты U1-T-VIEWER-CANCEL и U1-T-FONT-CLAMP — без изменений.
- Продакшен-файлы (chat_screen.dart, fullscreen_image_viewer.dart, app_state.dart) —
  только чтение как контекст, правок нет.
- Сырые указательные события `_pointer` сохранены для щипка (шаги 1–3) и вьюера —
  там они работают корректно и нужны (контроль pointer id и timeStamp).
- Импорты не менялись: все остаются используемыми (PointerEvent-типы нужны щипку и вьюеру),
  `flutter analyze` чист.

## Как проверить живым тестом
`flutter test test/u1_chat_pinch_and_viewer_cancel_test.dart` — оба щипковых теста должны
пройти целиком: щипок меняет шрифт, cancel/paused сбрасывает жест, физика возвращается к
ClampingScrollPhysics, а `tester.drag` реально сдвигает список (pixels > before).
Полный набор: `flutter test` — шаг Run tests в CI зелёный (149 ранее проходивших +
исправленные 2). Если по какой-то причине и `tester.drag` не сдвинет список — в тесте
останется диагностический expect на maxScrollExtent, и по его результату проверка
перестраивается на подтверждаемое средой (maxScrollExtent > 0 + ClampingScrollPhysics),
как оговорено в п.2 задания (отмечено здесь для heal-шага).

## Приёмка (GIVEN -> ACTION -> EXPECTED)
| ID теста | Given | Action | Expected |
|---|---|---|---|
| U1-T-PINCH-CANCEL | В ChatScreen есть сообщения; щипок сброшен PointerCancelEvent, физика ClampingScrollPhysics | tester.drag по списку вверх на 120 | pixels > before; прежние expect (физика, шрифт 25.5) проходят |
| U1-T-PINCH-LIFECYCLE | В ChatScreen есть сообщения; щипок сброшен paused, после resumed физика ClampingScrollPhysics | tester.drag по списку вверх | pixels > before; прежние expect (физика, шрифт 17) проходят |
| U1-T-GREEN | Весь набор тестов | flutter test (CI) | Run tests зелёный, остальные тесты не сломаны |
