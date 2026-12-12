НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## A2-9-heal1: падение шага Run tests после коммита a26e2d4 (A2-9)

**Падение из лога (видимое):** `f1_retry_resume_test.dart` → V7-T-DUR-CHIP
«тап по чипсу дискретной длительности доходит до контроллера и тела POST /v1/media»
— `Expected: '10'`, `Actual: <null>`.

**Трассировка:** тап по чипсу `10с` → `ActiveModelController.updateSelectedMediaParams(duration: 10)`
(оба первых expect теста проходят) → `ParameterTranslator.translateWithCatalog(modelId: 'test/chip-dur', rawParams: {})`
→ у модели БЕЗ каталога (`spec == null`: mergedParamsFor пуст, override/curated нет)
A2-9 закрыл резервный канал фоллбэка условием `spec != null && spec.hasAny`,
поэтому `useControllerFallback: false` → ключ `duration` в тело не попал.

**Причина:** A2-9 добавил к защите A2-9-T-SWITCH лишнее ограничение —
фоллбэк выборов панели стал запрещён для любой модели без каталога,
хотя собственная документация A2-9 для выборов (`selected*`) обещает:
«резервный источник для ТОЙ модели, которая последней разрешалась
контроллером ([fallbackSelectionsBelongTo])» — без условия spec != null.

**Фикс (2 точечных правки):**
1. `parameter_translator.dart` — `allowControllerFallback` гейтится ТОЛЬКО
   `ActiveModelController.fallbackSelectionsBelongTo(modelId)`. Для `spec != null`
   поведение НЕ изменилось (было `spec!=null && hasAny && belonging`, belonging
   уже был решающим). Для `spec == null` — фоллбэк возвращён.
2. `active_model_controller.dart` — `fallbackSelectionsBelongTo` возвращает
   `true`, когда контроллер ещё НИ РАЗУ не разрешал модель
   (`_activeReasoningNorm` пуст): принадлежность не определена → «чужих»
   устаревших значений другой модели существовать не может → прежний контракт.
   Защита A2-9-T-SWITCH сохранена полностью: когда принадлежность ИЗВЕСТНА
   и указывает на другую модель — фоллбэк по-прежнему выключен
   (устаревшие значения не отправляются).

**Проверка сценария теста:** чипс 10с → selectedDuration=10 → belonging=true
(принадлежность не определена) → фоллбэк применён → `translated['duration']=10`
→ `toPolzaMediaInput(..., isVideo: true)` → `input.duration = '10'`. V7-T-DUR-CHIP
снова доказывает поведение. Соседние V7-T-DUR-KEEP-DEFAULT / V7-T-DUR-NORMID
не задеты (их значения идут из override/каталожного дефолта и явных rawParams).

**Важно:** в логе CI счётчик `-2` (два упавших теста), но в присланном фрагменте
лога присутствует блок падения ТОЛЬКО V7-T-DUR-CHIP — второй провал.isHidden
в вырезанной части (61822 символов). Оба исправления нацелены на корневую
причину регрессии фоллбэк-канала A2-9; если после этого фикса второй тест
продолжит падать — пришлите, пожалуйста, полный лог его блока для следующего
шага HEAL.
