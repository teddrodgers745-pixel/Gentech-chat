НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина бага:
1. `resumeJob` не проверял, что задача уже опрашивается живым поллером, — два быстрых тапа «Повторить» поднимали два поллера на один jobId.
2. `restorePendingJobs` возобновлял записи строго последовательно — вторая задача ждала таймаута первой.
3. `ActiveJobsStore._readAll` не удалял записи старше 24 ч, хотя `createdAt` это обещает, — stale-записи опрашивались вечно.

Что изменено по слоям:
- State/Service (`generation_service.dart`): `resumeJob` получил guard `_resuming` (закрывает гонку до регистрации в `_active`) и проверку `AsyncJobExecutor.isJobActive` / `ImagesApiExecutor.isJobActive`; `restorePendingJobs` теперь запускает все eligible-записи параллельно и сливает их события через `StreamController`; общий код возобновления вынесен в `_resumeRecord(record, {trackInRunning})`.
- Storage (`active_jobs_store.dart`): `_readAll` выбрасывает записи с `createdAt` старше 24 ч и сразу удаляет их из SharedPreferences.

Как проверить живым тестом:
- A2-7-T-DOUBLE: дернуть `resumeJob` дважды по живой видео-задаче — один поллер, один `GenCompleted`, дубля видео нет.
- A2-7-T-PARALLEL: две незавершённые видео-записи после `restorePendingJobs` показывают прогресс сразу (вторая не ждёт таймаута первой).
- A2-7-T-STALE: положить запись старше 24 ч в `active_async_jobs`, вызвать restore — запись выброшена и не опрашивается.
- A2-7-T-GREEN: полный `flutter test` зелёный.
