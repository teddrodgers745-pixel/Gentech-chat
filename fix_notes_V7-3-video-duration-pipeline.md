НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL V7-3-video-duration-pipeline-heal1 (CI run 46528513814, шаг Analyze Code). lib не менялся — все 6 проблем анализатора в тестах, изменившихся из-за смены сигнатур в 79c971c (onDurationChanged → ValueChanged<int?>?).

1. test/f1_retry_resume_test.dart (4 ошибки + 1 info):
   - строки 400/454/496 (argument_type_not_assignable) и 451 (unchecked_use_of_nullable_value): результат `await tester.runAsync(...)` для вызовов ParameterTranslator.translateWithCatalog выводится анализатором Flutter 3.35.7 как `Map<String, dynamic>?`. Значение никогда не null (translateWithCatalog всегда возвращает карту), поэтому добавлен `!`: `translated!` в трёх вызовах toPolzaMediaInput и `translated!['duration']` в expect. Логика тестов не изменена.
   - строка 256 (prefer_const_constructors): PendingPart в V7-T-FATAL-CLEARS-JOBID сделан const (все аргументы константны).
2. test/m2_manual_params_flow_test.dart (1 ошибка, строка 86): поле `_Host.onDurationChanged` и параметр `_pumpBar.onDuration` переведены с `ValueChanged<int>?` на `ValueChanged<int?>?` — соответствует новому типу коллбэка AdaptiveChatInputBar. Tear-off `durations.add` (void Function(int)) больше не присваивается `void Function(int?)?` — заменён замыканием с проверкой на null; проверки `durations.last` сохранены.

Полный путь V7-3 не пострадал: панель → ActiveModelController/UserParamOverrideStore → ParameterTranslator → toPolzaMediaInput — правки только типизируют тестовые хосты под nullable-канал длительности.
