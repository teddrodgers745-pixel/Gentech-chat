НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз из лога сборки 839 (commit f2d01b4)
Упал **шаг 9 «Analyze Code»** (`flutter analyze --no-fatal-infos`, exit 1); шаги 10–13 (Run tests, Restore keystore, Build APK 839, upload-artifact) — skipped, то есть до тестов и сборки дело не дошло. Ошибок — ровно 3, все в `test/l4_routerai_image_restore_test.dart`:

- `455:11` и `581:11` — `The function 'restoreInterruptedSyncImages' isn't defined` (undefined_function);
- `504:20` — `Undefined name 'kInterruptedImagePendingName'` (undefined_identifier).

Остальные 25 замечаний — info (`prefer_const_constructors`), при `--no-fatal-infos` фатальными не являются. Это подтверждает гипотизу: L4 реализовал Storage/Executor-слои (in-flight записи `image_sync` в `ActiveJobsStore`, честная ошибка `resumeJob`), но UI-слой из fix_notes_L4 не был реализован — `chat_screen.dart` агент не менял, и функции, которые вызывает тест, не существовали нигде. Тест импортирует `../lib/screens/chat_screen.dart` без префикса, поэтому символы обязаны быть top-level в этой библиотеке. Вызовы из теста НЕ удалялись, тесты НЕ ослаблялись — реализованы недостающие функции по дизайну fix_notes_L4.

## Что изменено по слоям
1. **lib/screens/chat_screen.dart** (слой UI/хранилище чата):
   - `const String kInterruptedImagePendingName = 'Генерация прервана'` — честное имя карточки прерванного запроса.
   - `restoreInterruptedSyncImages()` — холодный старт: находит записи `kind == 'image_sync'`, переименовывает карточку ожидания в «Генерация прервана» (jobId сохраняется), записи старше 24 ч выбрасывает из `ActiveJobsStore`; НИ ОДНОГО запроса провайдеру не отправляет (L4-T-NO-SILENT-RESEND).
   - `retryInterruptedSyncImage(jobId)` — явный «Повторить»: читает запись, стирает её ДО отправки, отправляет РОВНО ОДИН новый POST /images по сохранённым данным (baseUrl/apiKey/model/prompt/parameters, routeHint image); GenCompleted адресуется старым идентификатором → карточка заменяется ImagePart (стоимость из usage), jobId снимка очищается; GenerationFailure → честная карточка ошибки. Повторный вызов по стёртому id — бездействие.
   - `resumePendingJobById` переадресует записи `image_sync` в retry (после проверки «исполнитель уже жив» — защита от второго POST при повторном тапе).
   - Холодный старт подключён: `initState` → postFrameCallback вызывает `restoreInterruptedSyncImages()` до `startRestoreSubscription()`.
   - `resumePendingVideoJobsOnForeground` пропускает `image_sync`-записи (вид «видео» таким записям не назначается).
2. **lib/core/generation/images_api_executor.dart**: новый опциональный параметр `syncJobId` — явный повтор переиспользует ТОТ ЖЕ локальный идентификатор in-flight записи (карточка ↔ запись остаются связанными; если убить приложение во время самого повтора, холодный старт снова найдёт запись). Обычные запросы получают новый `imgsync-...`, как раньше.
3. **lib/core/generation/generation_service.dart**: `findLiveJobId` пропускает `image_sync` — они не являются живыми задачами провайдера, «Повторить запрос» обязан создать новую генерацию, а не «возобновить» локальный идентификатор.

Путь Polza не тронут: `restorePendingJobs`/`resumeJob` возобновляют `kind == 'image'` опросом GET /media/{id} без нового POST (L4-T-POLZA-UNTOUCHED).

## Проверка живым тестом
`flutter test test/l4_routerai_image_restore_test.dart` (6 тестов): L4-T-RESTORE (карточка «Генерация прервана» после перезапуска, запись сохранена, POST не отправлен), L4-T-NO-SILENT-RESEND, L4-T-RETRY (ровно один POST, ImagePart, снимок очищен, запись стёрта, повторный тап — без второго POST), L4-T-STALE (запись >24 ч выброшена, запросов нет), L4-T-ERASE-ON-ERROR, L4-T-POLZA-UNTOUCHED. Затем полный CI: Analyze → Run tests → Build APK 839+ (L4-T-GREEN).
