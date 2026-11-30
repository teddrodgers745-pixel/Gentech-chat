НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
1. `_pollOnce` (AsyncJobExecutor) трактовал 429 как фатальный код (в одной ветке с 401/402/403): `GenErrorMapper.fromStatusCode` давал RateLimited → фатальный `_PollResult` → `_watch` удалял ОПЛАЧЕННУЮ задачу из ActiveJobsStore. Коды 408/5xx и 400 попадали в «прочие»: 400/408/5xx → indeterminate-прогресс (150 попыток ≈ 12.5 мин), затем JobTimeout безвозвратно удалял запись.
2. AsyncJobExecutor держал статическую карту `_active`, но не давал способа узнать, что задача уже опрашивается: `restorePendingJobs()` (вызывается при возврате из фона) создавал второй параллельный поллер для того же jobId — два исполнителя били в одну задачу.
3. При исчерпании лимита попыток (JobTimeout) запись задачи безусловно удалялась, хотя сервер ни разу не сообщал failed/404 (те дали бы фатальный исход раньше). Неперехваченное исключение из `materializeVideo` улетало в `run()` как GenerationFailure(NetworkError) со сбросом jobId — готовое видео терялось.

## Что изменено по слоям
- **lib/core/generation/async_job_executor.dart**:
  - добавлен публичный `static bool isJobActive(String jobId)` по карте `_active`;
  - `_pollOnce`: 429/408/5xx → `throw PollTransientFailure('HTTP $code: ...')` (транзиентный повтор бюджетом MediaStatusPoller: 12 повторов, паузы 2..8 с); 400 → фатальный `return _PollResult(fatal: GenErrorMapper.fromStatusCode(...))`; 401/402/403/404/405 — без изменений (действительно фатальные);
  - `_watch`: при исчерпании лимита попыток (JobTimeout) запись БОЛЬШЕ не удаляется — сервер не сообщал failed/404, задача, возможно, жива; «Повторить»/restorePendingJobs продолжат опрос той же задачи без повторной оплаты; `materializeVideo` обёрнут try/catch — сбой скачивания не роняет поток NetworkError со сбросом jobId, а отдаёт GenCompleted с remoteUrl (тот же fallback, что и при null);
  - то же для мгновенной генерации (directUrl) в `run()`.
- **lib/core/generation/generation_service.dart**: `restorePendingJobs()` пропускает задачи, уже опрашиваемые в текущем процессе (`AsyncJobExecutor.isJobActive(record.jobId)` → `continue`) — второй параллельный поллер не создаётся.
- **lib/core/generation/active_jobs_store.dart**: НЕ менялся — сериализация (очередь `_synchronized`) уже корректна, а сохранность записи при транзиентных сбоях обеспечивает исполнитель: `remove()` вызывается только на фатальном исходе (failed-статус, 404/405, 400, 401/402/403, отмена).
- **test/f1_retry_resume_test.dart**: добавлены V7-T-NO-DOUBLE-POLLER и V7-T-429-KEEPS-JOB (+импорт async_job_executor); существующие F1-T-*/J4-T-* не тронуты.

## Как проверить живым тестом
`flutter test test/f1_retry_resume_test.dart --reporter expanded`
- **V7-T-NO-DOUBLE-POLLER**: `resumeJob` даёт первый GenProgress (исполнитель в `_active`, `isJobActive == true`) → `restorePendingJobs()` завершается БЕЗ единственного события и без создания второго поллера; после отмены подписки исполнитель снимается с учёта.
- **V7-T-429-KEEPS-JOB**: локальный сервер отвечает на GET /media/job-429 последовательно 429 → 503 → completed. Проверяется, что в момент 429/503 запись жива в ActiveJobsStore (снимок прямо из обработчика сервера), поток завершается `GenCompleted(jobId: 'job-429')` без GenerationFailure. Дискриминатор старого бага: раньше 429 давал фатальный RateLimited и удаление оплаченной задачи.
