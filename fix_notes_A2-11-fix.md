НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

**Причина (из лога шага 9 Analyze Code, run 49002674858, коммит a614f28).**
Ровно одна ошибка анализа: `test/a2_11_errors_repeats_test.dart:366:25 • undefined_method — The method 'extractAsyncJobIdTest' isn't defined for the type 'ImagesApiExecutor'`. В A2-11 main в продакшен был добавлен тестовый хук `extractAsyncJobIdForTest`, а тест в :366 (проверка, что терминальный статус `failed` идентификатор задачи не возвращает) вызывает второй хук — `extractAsyncJobIdTest`. Модель придумала имя хука в тесте, но алиас в продакшен не добавила. Остальные 45 замечаний лога — infos, не фатальные при `flutter analyze --no-fatal-infos`.

**Что изменено.**
- `lib/core/generation/images_api_executor.dart` — единственная правка: добавлен
  `@visibleForTesting static String? extractAsyncJobIdTest(String body) => _extractAsyncJobId(body);`
  рядом с существующим `extractAsyncJobIdForTest` (A2-11-CREATED). Сигнатура совпадает
  с приватным `_extractAsyncJobId(String) → String?` и с вызовом в тесте :366. Другой
  вариант (править тест) отклонён: хук предпочтительнее — приём статусов
  created/submitted/running/generating проверяется напрямую (A2-11-T-CREATED, парсер).
- Тест `test/a2_11_errors_repeats_test.dart` НЕ менялся (не ослаблялся и не удалялся).
- Остальной продакшен не тронут: контракт A2-11-T-TIMEOUT (JobTimeout С jobId,
  запись в ActiveJobsStore сохранена, «Повторить» резюмит ту же задачу без нового
  POST) уже реализован в `ImagesApiExecutor.run` (ветка A2-11-TIMEOUT и комментарии
  :140–143). Трасса нового триггера heal2 (GET → `completed` без ссылки и без
  контента) по коду сходится: `_pollAttempt` отдаёт `_ImagePollState(percent: 100)`,
  `_pollMediaStatus` закрывает цикл по `st.percent >= 100`, `run` попадает в ветку
  `sources.isEmpty && pollContent.isEmpty && pollJobId.isNotEmpty` →
  `GenerationFailure(JobTimeout, jobId: …)`, запись сохранена; `resumeJob` уходит в
  `ImagesApiExecutor(resumeJobId:)` — только GET той же задачи, POST нет.

**Как проверить живым тестом.**
CI (GitHub Actions, шаги 9–10) на новой ревизии:
1. Analyze Code — ЗЕЛЁНЫЙ (единственная error устранена; infos не фатальны);
2. Run tests `flutter test --reporter expanded` — набор `a2_11_errors_repeats_test`
   доказывает: A2-11-T-CREATED (id не теряется в статусах «выполняется» и в `created`),
   A2-11-T-TIMEOUT (JobTimeout с jobId, запись сохранена, повтор опрашивает ТУ ЖЕ
   задачу — тот же jobId, без нового POST), A2-11-T-ONEPOST (ровно один POST),
   A2-11-T-LOGOUT (401 медиа закрывает сессию подключения). Живая проверка 401-logout
   RouterAI — перезапуск реального ключа в настройках (как в fix_notes_A2-11.md).
