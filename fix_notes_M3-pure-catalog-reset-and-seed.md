НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL по логу CI run 46858371916 (шаг Run tests, 2 падения, exit code 1):

1) V7-T-DUR-NORMID (`test/f1_retry_resume_test.dart:472`, «Expected: <12> Actual: <5>») — ПРОДАКШЕН.
   Файл: `lib/features/composer/adaptive_chat_input_bar.dart`, метод `_openManualParamsDialog`, ветка
   сохранения ДИСКРЕТНОГО override длительности (`else` после диапазонной ветки `rd`).
   Причина: M3-расширение `_availableDurations()` (полный ряд каталога при одиночном override,
   входящем в чистый каталог) сделало прежнюю проверку
   `durs.contains(_selectedDuration)` истинной для дефолта каталога (5), поэтому выбранной
   оставалась длительность 5 вместо сохранённого override 12 — потеря «выбранная длительность =
   одиночное override-значение», которую `_syncDefaultParams` уже реализует (ветка M3).
   Фикс минимальный: в этой ветке повторена та же логика `_syncDefaultParams` — одиночное
   override-значение (`ovSingle.length == 1 && durs.contains(ovSingle.first)`) становится
   выбранным, иначе прежний фоллбэк на `_catalogDefaultDuration() ?? durs.first`.
   Соседние методы не тронуты; `_catalogDefaultDuration()` уже учитывает `_override = res`,
   выставленный в начале setState.

2) M2-T-EMPTY-HELPER (`test/m2_manual_params_layout_test.dart:158`, «Found 0 widgets with text
   "Нет в каталоге модели — свободный ввод"») — ТЕСТ. M3 заменил общую подсказку полей
   «Размеры»/«Качество» на честные специализированные («...в Polza Media API не отправляется» /
   «...модель может не принять значение») — это подтверждено зелёным M3-T-SIZE-QUALITY-HINTS.
   Ожидание теста обновлено на новые подсказки (find.textContaining по обеим + findsNothing
   для прежней общей строки); смысл проверки «честная подсказка вместо псевдопресета» сохранён.

Остальные записи в логе («debug log init failed: MissingPluginException», «materializeVideo:
ошибка...») — отладочный debugPrint, тесты V7-T-RESUME-AUTO/V7-T-FATAL-CLEARS-JOBID прошли.
