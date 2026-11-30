НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
1. В `_ChatScreenState` не было `WidgetsBindingObserver`: восстановление живых задач запускалось один раз при холодном старте (`initState` → `restorePendingJobs`), при `resumed` никто его не перезапускал.
2. `_handleRestoredEvent` при ЛЮБОМ `GenerationFailure` (кроме «отменена») удалял PendingPart и ставил карточку ошибки, не различая `JobStatusUnknown` (задача жива) и фатальную ошибку; `store.touch` вызывался только в конце потока — UI обновлялся поздно («результат появлялся только после Настроек»); при фатальной ошибке jobId оставался в снимке, и «Повторить» опрашивал мёртвую задачу.

## Что изменено по слоям (lib/screens/chat_screen.dart)
- **UI/жизненный цикл**: `_ChatScreenState with WidgetsBindingObserver`; `addObserver/removeObserver`; `didChangeAppLifecycleState(resumed)` → `_resumePendingVideoJobsOnForeground()` → публичный `resumePendingVideoJobsOnForeground()`.
- **Сервисная прослойка**: `GenerationService` и подписка восстановления подняты на верхний уровень библиотеки (один сервис для чата, авто-возобновления и тестов); `startRestoreSubscription()/cancelRestoreSubscription()` перезапускают `restorePendingJobs()`; `resumePendingVideoJobsOnForeground()` ремонтирует остановившиеся задачи (пропуская активные через `AsyncJobExecutor.isJobActive`) и перезапускает подписку.
- **Обработчик событий**: `handleRestoredJobEvent` — `GenCompleted` и `GenProgress`/`GenerationFailure` вызывают `store.touch(chat)` сразу (UI перестраивается по смене PendingPart → VideoPart, без ожидания закрытия потока); `JobStatusUnknown` больше не превращается в карточку ошибки — PendingPart удерживается/восстанавливается, jobId остаётся в снимке; фатальная ошибка/отмена — jobId удаляется из снимка (`_clearJobIdInSnapshot`); `_restorePendingForJob` снимает код/текст ошибки и гарантирует привязку jobId.
- **Генерация**: в `_generateVideo` на `GenCompleted` добавлен `store.touch(chat)` при смене PendingPart → VideoPart.
- **Персистентность**: очистка errorCode/errorText и привязка jobId сохраняются в SharedPreferences через `store.save()` в путях ремонта/восстановления; ActiveJobsStore продолжает свою сериализацию.

## Как проверить живым тестом
`flutter test test/f1_retry_resume_test.dart`:
- **V7-T-RESUME-AUTO** — задача 'job-bg-1' жива в ActiveJobsStore, в чате карточка ошибки status_unknown; вызов публичного `resumePendingVideoJobsOnForeground()` (тот же метод, что дергает `didChangeAppLifecycleState(resumed)`) против живого локального сервера: POST /v1/media не выполняется (createPosts == 0), GET-опрос идёт, карточка ошибки автоматически сменяется на PendingPart и затем на VideoPart, errorCode/errorText пусты — без «Повторить».
- **V7-T-FATAL-CLEARS-JOBID** — восстановленная через реальный `restorePendingJobs()` задача 'job-fatal-1' получает status 'failed': jobId удалён из снимка, запись удалена из ActiveJobsStore.
- Существующие F1-T-*/J4-T-*/V7-T-NO-DOUBLE-POLLER/V7-T-429-KEEPS-JOB не изменены.

## Файлы
- `lib/screens/chat_screen.dart` — единственный боевой файл с правками (остальные прислоанные файлы не менялись).
- `test/f1_retry_resume_test.dart` — добавлены импорты и два теста V7-T-*.
