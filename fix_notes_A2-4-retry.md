НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Исправлены единственные два предупреждения анализатора, из-за которых падал шаг Analyze Code:
- `lib/core/generation/async_job_executor.dart` — сняты лишние `!` у `id` в `AsyncJobRecord(...)` в `_createJob` и `_createRouterAiJob`.
Локальный `id` уже продвигается до non-null условием `id != null && id.isNotEmpty`, поэтому `id!` больше не нужен.
Поведение не менялось: при наличии id запись создаётся точно так же, при отсутствии — `null`, как и раньше.
