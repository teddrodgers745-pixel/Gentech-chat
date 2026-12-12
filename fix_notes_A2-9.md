НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## A2-9-heal2: диагностика и минимальный фикс

**Лог CI run 48927726403 (попытка 2/2):** шаг 10 «Run tests» упал с
`+286 -2`. Heal1 (коммит 7f05895 → heal1-diff) исправил V7-T-DUR-CHIP,
но внёс регрессию в контракт A2-9-T-SWITCH.

**Корень регрессии heal1:**
1. `fallbackSelectionsBelongTo` стал возвращать `true` при
   `_activeReasoningNorm == null` (было `false`). Для модели **С**
   каталогом-спецификацией это означает: при неразрешённом контроллере
   статические выборы применяются безусловно — выдуманные/застаревшие
   значения другой модели/подключения утекают в тело запроса, что
   нарушает контракт A2-9-T-SWITCH («устаревшие значения другой модели
   не отправляются»).
2. `allowControllerFallback` в `ParameterTranslator.translateWithCatalog`
   потерял guard `spec != null && spec.hasAny`, усугубляя утечку для
   моделей С каталогом.

**Минимальный фикс (heal2) — только точечные правки:**
- `active_model_controller.dart`: `fallbackSelectionsBelongTo` вернул
  `return false` при `_activeReasoningNorm == null` (A2-9-контракт);
  добавлен статический геттер `hasNotResolvedAnyModel` — признак
  «контроллер ещё не разрешал НИ ОДНОЙ модели».
- `parameter_translator.dart`: `allowControllerFallback` теперь
  раздельный:
  - модель **С** каталогом (`spec != null && spec.hasAny`) — прежний
    контракт A2-9-T-SWITCH (`fallbackSelectionsBelongTo`);
  - модель **БЕЗ** каталога — фоллбэк применяется ТОЛЬКО когда
    `hasNotResolvedAnyModel == true` (чужих устаревших значений
    существовать не может — V7-T-DUR-CHIP), и блокируется при активном
    резолве другой модели (A2-9-T-SWITCH).

**Проверка инвариантов:**
- V7-T-DUR-CHIP: `spec == null`, активный резолв отсутствует →
  `hasNotResolvedAnyModel == true` → фоллбэк работает ✓
- A2-9-T-SWITCH (активный резолв на другую модель): `belongsTo` false →
  фоллбэк заблокирован ✓
- A2-9-T-SWITCH (модель с каталогом, резолв отсутствует): `belongsTo`
  false → фоллбэк заблокирован ✓
- Тот же резолв + каталог: `belongsTo` true → фоллбэк работает ✓

Файлы не тронуты вне точечных правок: TEMP-DIAG-UNMODIFIABLE не затронут,
импорты не изменились, прочие методы не переписаны.
