НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина: локальная отмена («стоп») трактовалась как удаление записи из
`ActiveJobsStore`, хотя задача на сервере Polza уже создана и оплачена.
После удаления `resumeJob`/`restorePendingJobs` не находили запись, и
«Повторить» создавал новый `POST` с новым списанием.

Изменения по слоям:
- Storage: в `AsyncJobRecord` добавлен флаг `cancelled` с сериализацией;
  `ActiveJobsStore.markCancelled()/markActive()` сохраняют запись до
  терминального исхода, `updateProgress` и `save` флаг не затирают.
- State/Service: `GenerationService.resumeJob` снимает флаг отмены и
  возобновляет ту же задачу; `restorePendingJobs(includeCancelled:)` по
  умолчанию НЕ авто-возобновляет намеренно остановленные задачи,
  а `findLiveJobId` их пропускает.
- Executors: `AsyncJobExecutor._watch` при `PollCancelled` и
  `ImagesApiExecutor.run` в `finally` больше не удаляют запись — помечают
  её отменённой; `GenerationFailure` при отмене несёт `jobId`.
- UI-путь: ошибка отмены теперь имеет `jobId`, по которому существующая
  карточка задачи предлагает «Возобновить» (resume той же задачи) вместо
  нового POST.

Живой тест: запустить видео/картинку, дождаться первого опроса, нажать
«стоп», перезапустить приложение; `ActiveJobsStore.loadAll()` должен
вернуть запись с `cancelled == true`, затем `GenerationService.resumeJob(jobId)`
без нового `POST /media`/`/videos` доводит задачу до `GenCompleted`.
