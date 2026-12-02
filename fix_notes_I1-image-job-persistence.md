НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
ImagesApiExecutor никогда не взаимодействовал с ActiveJobsStore: асинхронная задача
картинки (POST /v1/media → jobId) после перезапуска приложения терялась — хранилище
ожидало только видео (док-комментарий «Запись асинхронной задачи генерации (видео)»),
restorePendingJobs возобновлял через AsyncJobExecutor только видео, а событие
GenCompleted не несло вида задачи. Ручной «Повторить» через снимок чата работал,
автоматическое возобновление при старте — нет.

## Изменения по слоям
1. lib/core/generation/active_jobs_store.dart — AsyncJobRecord получил поле
   kind ('image' | 'video', по умолчанию 'video') с round-trip toJson/fromJson;
   записи без kind и с неизвестным значением читаются как 'video' (обратная
   совместимость). updateProgress сохраняет kind (раньше запись воссоздавалась
   без него).
2. lib/core/generation/images_api_executor.dart — при первом известном jobId:
   (а) при создании задачи запись AsyncJobRecord(kind: 'image', jobId, baseUrl,
   apiKey, model, prompt, progress: 10) сохраняется в ActiveJobsStore (POST не
   менялся); (б) по ходу опроса updateProgress пишет растущий прогресс; (в)
   запись удаляется при завершении (URL/текстовый ответ), фатальной ошибке и
   отмене — как у видео; при истощении опроса без результата запись СОХРАНЯЕТСЯ
   (как у видео с JobTimeout — задача могла остаться жива); добавлен
   статический реестр _active + isJobActive (единый с AsyncJobExecutor паттерн
   V7-video-lifecycle) — защита от двух параллельных поллеров на один jobId.
3. lib/core/generation/generation_event.dart — GenCompleted получил поле kind
   ('image' | 'video' | '', по умолчанию ''). Все существующие потребители
   (исчерпывающий switch по типам событий) не затронуты: поле опционально;
   '' трактуется как прежнее поведение.
4. lib/core/generation/generation_service.dart — restorePendingJobs:
   kind == 'image' возобновляется через ImagesApiExecutor(resumeJobId: …)
   БЕЗ нового POST, kind == 'video' — как раньше через AsyncJobExecutor.resume;
   пропуск уже-опрашиваемых задач — AsyncJobExecutor.isJobActive И
   ImagesApiExecutor.isJobActive. resumeJob тоже диспетчеризует по kind
   (картинка больше не уходит в видео-исполнитель).

## Как проверить живым тестом
test/i1_image_job_persistence_test.dart поднимает реальный локальный HTTP-сервер
(HttpServer.bind), в который исполнители ходят по сети как в бою:
  * I1-T-SAVE — POST вернул jobId → запись есть в ActiveJobsStore (kind image,
    model/prompt/jobId совпадают, progress 10);
  * I1-T-RESUME-NO-POST — restorePendingJobs() при статусе completed с URL:
    POST не вызыван (счётчик 0), опрос GET идёт, приходит GenCompleted
    (jobId, kind == 'image', ссылка на картинку);
  * I1-T-PROGRESS — сервер отвечает processing: чтение записи на каждом
    GenProgress — прогресс из хранилища растёт (10 → …), запись не теряется;
  * I1-T-REMOVE — 404 при опросе: GenerationFailure, записи с jobId нет;
  * I1-T-OLD-RECORD-VIDEO — запись без kind в SharedPreferences читается как
    video и возобновляется через AsyncJobExecutor без POST, запись удаляется.
Запуск: flutter test test/i1_image_job_persistence_test.dart.
