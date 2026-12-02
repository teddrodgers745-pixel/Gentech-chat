```markdown
НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
1) `handleRestoredJobEvent` (chat_screen.dart) в ветке GenCompleted ВСЕГДА ставил VideoPart — готовая картинка, пришедшая через restore, превращалась в видео-карточку. 2) Ремонт зависших задач (`repairStalledVideoJob`, `_restorePendingForJob`) обрабатывал только видео и чинил картинки карточкой «Генерация видео». 3) Прогресс не персистился: save выполнялся только при первом известном jobId и в конце генерации — после перезапуска карточка показывала застывшие 10%. 4) У зависшей карточки ожидания не было видимого «Повторить» — без ручного регенерата возобновления не происходило.

## Что изменено
- `lib/screens/chat_screen.dart`:
  - GenCompleted: вид задачи разрешается каскадом — `ev.kind` (исполнитель донёс с I1) → запись ActiveJobsStore по jobId → имя PendingPart → по умолчанию видео. Картинка становится `ImagePart` (рендерится изображением и попадает в галерею, как ImagePart живого пути `_generateImage`), видео — `VideoPart` как раньше.
  - Ремонт обобщён на картинки: `repairStalledVideoJob` и `_restorePendingForJob` создают PendingPart с видом-зависимым именем («Создание изображения»/«Генерация видео»); `resumePendingVideoJobsOnForeground` перебирает все записи ActiveJobsStore (видео и картинки) — зависшая карточка картинки ремонтируется при возврате из фона и на старте (авто-возобновление идёт через `restorePendingJobs` → `ImagesApiExecutor(resumeJobId)` — без нового POST).
  - Прогресс персистится с дросселем (не чаще раза в 3 с ЛИБО скачок на 10+ пунктов) в трёх местах: живая картинка (`_generateImage`), живое видео (`_generateVideo`), восстановленные/возобновлённые задачи (`handleRestoredJobEvent` GenProgress).
  - Новый публичный `resumePendingJobById` (и метод состояния `_resumePendingJobById`): кнопка «Повторить» возобновляет опрос ТОЙ ЖЕ задачи через `GenerationService.resumeJob` — без нового POST /v1/media и без новой оплаты; повторный поллер для уже опрашиваемой задачи не запускается.
- `lib/widgets/message_view.dart`: `MessageView.onResumePendingJob` + у `_PartPending` кнопка «Повторить» (ValueKey `pending_resume_<jobId>`), скрыта во время активной генерации.

## Как проверить живым тестом
`flutter test test/i2_image_restore_chat_test.dart` — покрывает все строки таблицы приёмки: I2-T-IMAGE-COMPLETED (включая фоллбэки по имени и записи ActiveJobsStore), I2-T-VIDEO-UNCHANGED (kind и фоллбэк), I2-T-PROGRESS-PERSISTED (чтение сырых сохранённых данных из SharedPreferences как «перезапуск»), I2-T-STUCK-RETRY (тап «Повторить» на карточке + полный путь до API: мок по докам Polza подтверждает GET /v1/media/{id} той же задачи, 0 POST, и появление ImagePart после completed).

Примечание к галерее: I2-T-IMAGE-COMPLETED проверяет ImagePart — это вход `GeneratedMediaCollector` (вид ImagePart уже принимается галереей, см. F5-тесты); новый тип части не вводился. Если тест i1_image_job_persistence_test утверждал VideoPart для восстановленной картинки — он подлежит обновлению под новое (исправленное) поведение.
```
