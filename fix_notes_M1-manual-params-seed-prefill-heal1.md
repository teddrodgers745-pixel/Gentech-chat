НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL M1-manual-params-seed-prefill-heal1 (упавший шаг: «Run tests» запуска 46408077543).

Оба падения — в test/m1_manual_params_seed_test.dart. Код приложения (manual_params_sheet,
param_spec, parameter_translator, active_model_controller) НЕ менялся: его поведение
подтверждено зелёными тестами того же файла (M1-T-SEED-REQUEST, M1-T-SEED-EMPTY,
M1-T-PREFILL) и прошедшим шагом flutter analyze.

1) M1-T-SEED-SAVE — TimeoutException «Test timed out after 10 minutes».
   Причина (в связке): кнопка «Сохранить» стоит ниже видимой области шторки (окно
   виджет-теста 800×600, содержимое листа прокручивается) — тап промахивался
   (warnIfMissed лишь предупреждает), шторка не закрывалась, future от
   showModalBottomSheet не завершался; при этом после enterText поле Seed сфокусировано,
   курсор мигает, и pumpAndSettle после тапа продолжал качать кадры, накручивая фейковое
   время теста до 10-минутного таймаута.
   Фикс: перед enterText — tester.ensureVisible(find.text('Сохранить')) (+2 pump на
   завершение прокрутки), после тапа — ограниченные pumps (300+200 мс) вместо
   pumpAndSettle.

2) M1-T-PER-FIELD-CHIPS — «Expected: no matching candidates; Found 1 widget with text "5"»
   на строке 277 (expect(find.text('5'), findsNothing)).
   Причина: pumpWidget в _openSheet ОБНОВЛЯЕТ тот же MaterialApp/Navigator
   (Widget.canUpdate: одинаковый runtimeType без ключа — State сохраняется), поэтому
   ОТКРЫТАЯ первая шторка переживала замену дерева; второй showModalBottomSheet
   открывался ПОВЕРХ первой, и чипс «5» первой шторки находился finder'ом.
   Фикс: перед вторым _openSheet первый лист закрывается
   (tester.state<NavigatorState>(find.byType(Navigator)).pop() + pumpAndSettle).

Правило импортов соблюдено: новых импортов нет, все существующие используются.
Изменён только test/m1_manual_params_seed_test.dart; TEMP-DIAG-UNMODIFIABLE отсутствует.
