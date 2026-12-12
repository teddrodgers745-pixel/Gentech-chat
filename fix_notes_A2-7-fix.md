НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (по логу шага 10 Run tests, сборка 48895243223, коммит cc5b850)

Падает РОВНО ОДИН тест: `test/l4_routerai_image_restore_test.dart` — **L4-T-STALE: устаревшая (> 24 ч) in-flight запись выбрасывается, а не воскрешается** (expect на строке 617:5). Expected: `'Генерация прердана'`, Actual: `'Создание изображения'`.

Причина: `ActiveJobsStore._readAll` при чтении молча выбрасывал stale-записи (> 24 ч) и сразу персистил список без них. `restoreInterruptedSyncImages` (чат, читает задачи через `loadAll()`) не видел stale-запись `image_sync` вовсе — карточка оставалась «Создание изображения», а не доводилась до честного «Генерация прердана». Тестовые утверждения «запись выброшена» и «запросов нет» при этом проходили: чистка stale и restore-путь не были согласованы.

## Что изменено

1. `lib/core/generation/active_jobs_store.dart`:
   - `loadAll()` теперь читает с `includeStale: true`: stale-записи удаляются из SharedPreferences при чтении (дизайн A2-7 «сброс stale за 24 ч» сохранён), но включаются в возвращаемый снимок ОДИН последний раз — restore-путь обязан их увидеть и закрыть карточку.
   - Записывающие операции (save/updateProgress/remove/markCancelled/markActive) читают fresh-only — не возвращают выброшенное в хранилище (нет «зомби»-цикла).
   - Добавлен `static bool isStale(record, {now})` — единый предикат устаревания.
2. `lib/core/generation/generation_service.dart` — все потребители записей согласованы с новым снимком:
   - `restorePendingJobs`: stale-записи пропускаются (не опрашиваются, не воскрешаются);
   - `findLiveJobId`: stale-записи не считаются живыми задачами (повтор не воскресает старую задачу по модель+промпт);
   - `_resumeJobInner`: явный `resumeJob` по устаревшей записи даёт честную `GenerationFailure` вместо опроса.

## Как проверить живым тестом

`test/l4_routerai_image_restore_test.dart` → L4-T-STALE: задать `AsyncJobRecord(kind: image_sync, createdAt: now-25h)` + карточка «Создание изображения», вызвать `restoreInterruptedSyncImages()`; ожидания: запись удалена из хранилища, `_sent` пуст, карточка — «Генерация прердана». Соседние тесты (L4-T-RESTORE, L4-T-RETRY, L4-T-ERASE-ON-ERROR, L4-T-POLZA-UNTOUCHED, A2-7-T-DOUBLE/PARALLEL/STALE) не тронуты: свежие записи ведут себя как раньше.
