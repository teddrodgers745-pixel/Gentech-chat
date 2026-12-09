НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

`_findAnyMediaUrl` при обходе JSON-дерева completed-ответа встречал
`polling_url` раньше `unsigned_urls` и возвращал адрес СТАТУСА задачи как
`directUrl`/`videoUrl`. Скачивание шло по адресу статуса: 200-ответ с JSON
(а не видео) → «Космос, планета» завершился, но скачать не удалось.
`unsigned_urls` из ответа поллинга не читался вовсе.

## Что изменено по слоям

1. **State/Service (`async_job_executor.dart`)**
   - `_extractCompletedUrl` теперь читает `unsigned_urls` (первый элемент)
     через `_extractUnsignedUrl`/`_firstUnsignedUrl` ДО `_findAnyMediaUrl`.
   - `_findAnyMediaUrl` исключает ключ `polling_url` из перебора.
   - Fallback RouterAI: `{base}/videos/{id}/content?index=0` вместо голого
     `/content` (`_pollOnce`).
   - Тот же порядок в `_createRouterAiJob` и `extractMediaUrl`.
   - Создание со `status: completed` возвращает и `directUrl` из
     unsigned_urls, и `record`; при прямом результате запись сохраняется
     ДО скачивания, при неудаче сохраняется для резюма (`_createResult` +
     `run`), «Повторить» не делает новый POST.
   - `_materializeForeground` пробрасывает `onFailure` в materializeVideo;
     ошибка стадии «загрузка файла» несёт реальную причину
     (`_downloadFailureSuffix`/`_downloadFailureText`), `_addSnippet` и
     `_logJson(phase: 'materialize_failed', reason: ...)`.

2. **Storage** — изменений нет (запись уже живёт в `ActiveJobsStore`,
   используется прежний механизм резюма).

3. **UI (`artifact_materializer.dart` передаёт причину)** — текст
   GenerationFailure теперь называет стадию «загрузка файла» И причину:
   нет ответа / 200 с не-видео телом / пустое тело / превышение лимита;
   исправление доходит до карточки через существующий `ErrorBubble`.

4. **Тесты (`r_media_1_routerai_media_test.dart`)**
   - Фикстуры опроса приведены к форме RouterAI: `polling_url` ПЕРЕД
     `unsigned_urls`.
   - Добавлены `A2-4-T-UNSIGNED`, `A2-4-T-FALLBACK`, `A2-4-T-DIRECT`,
     `A2-4-T-ERROR`; 200 с JSON вместо видео проверяет причину без
     «HTTP», сохранение записи и резюм без нового POST.

## Как проверить живым тестом

Запустить `flutter test test/r_media_1_routerai_media_test.dart` (весь
набор в CI): видео скачивается по `unsigned_urls[0]` с `Authorization`,
fallback несёт `?index=0`, прямой completed идёт в content-URL, а ошибка
скачивания называет стадию и причину при сохранении записи и честном
резюме без повторного POST.
