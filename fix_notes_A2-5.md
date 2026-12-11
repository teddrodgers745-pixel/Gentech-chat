НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина бага: `finally` в `ImagesApiExecutor.run` безусловно звал `_clearSyncRecord()`, поэтому таймаут (DioException без ответа сервера) стирал in-flight запись `image_sync` у живой и, возможно, оплаченной задачи. Повтор после такого исхода создавал новую платную задачу, а старая терялась.

Что изменено по слоям:
- State/Service (`lib/core/generation/images_api_executor.dart`): в `run` добавлен флаг `preserveSyncRecord`. Любой не-отменяющий `DioException` (таймаут/обрыв/unknown — серверное состояние неизвестно) выставляет флаг, и `finally` НЕ стирает `image_sync`; терминальные исходы (успех, HTTP-ошибка 400/402/429/500, отмена) стирают запись как раньше.
- Storage (`lib/core/generation/active_jobs_store.dart`): менять не потребовалось — `AsyncJobRecord.kindImageSync` уже персистится, а теперь просто не удаляется до честного исхода.
- UI (`lib/screens/chat_screen.dart`): `restoreInterruptedSyncImages()` теперь не только переименовывает PendingPart, но и восстанавливает PendingPart `«Генерация прервана»` из карточки сетевой ошибки, оставленной после таймаута. Запрос пользователя ищется по jobId снимка либо по модели+промпту записи `image_sync`; устаревшие (> 24 ч) записи ошибку в карточку не плодят.

Как проверить живым тестом: медленный фейковый POST /images -> дождаться таймаута -> убедиться, что событие `GenerationFailure(NetworkError)` пришло, а запись `imgsync-…` в `ActiveJobsStore` осталась; «перезапустить» (`ImagesApiExecutor.resetActiveForTesting()` + `restoreInterruptedSyncImages()`) -> карточка «Генерация прервана» с «Повторить»; нажать «Повторить» -> ровно один новый POST /images; HTTP 400 -> запись стёрта.
