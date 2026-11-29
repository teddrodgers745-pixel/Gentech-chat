НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

1. **Лишний `input.size`.** `ParameterTranslator.toPolzaMediaInput` добавлял `out['size']`, хотя в OpenAPI-схемах `ImageInputDto`/`VideoInputDto` (api-reference/media/create.md) поля `size` нет (у картинок — `aspect_ratio`+`image_resolution`, у видео — `resolution`). Просочившийся `size` ('1024x1024') Polza получал как неизвестное поле `input.size` → warning/400.
2. **Опрос мёртвой задачи.** `ImagesApiExecutor._pollAttempt` при 400/404/405/429 возвращал `processing` (фатальны только AuthError/InsufficientFunds) — 90 попыток × 4 с ≈ 6 минут зависания. `AsyncJobExecutor._publicPollAttempt` считал фатальными только 401/403 — 402/404/405/429 крутились все 150 попыток. При этом `_pollOnce` (внутренний цикл) уже был образцом: 401/402/403/429 и 404/405 фатальны.
3. **Потерянные `error.metadata.raw`.** По схеме `MediaErrorPresenter` (api-reference/media/status.md) Polza отдаёт причину апстрима в `error.metadata.raw` (`'content policy violation'`, `provider_name: alibaba`) — читался только `message`, и пользователь видел «Ошибка генерации медиа контента» без причины.
4. **Игнорируемые `warnings`.** `MediaStatusPresenter.warnings` («Параметр isEnhance не поддерживается и будет проигнорирован») не читался нигде — сервер молча игнорировал параметры, и пользователь не знал почему.
5. **Текст вместо изображения = ошибка.** При `status: completed` без `data.url`, но с непустым `content` (текстовый ответ модели по доке) исполнитель бросал `UnknownGenError('Провайдер не вернул изображение.')` вместо показа текста.

## Что изменено по слоям

**State/Service — `parameter_translator.dart`:**
- `toPolzaMediaInput`: удалено добавление ключа `'size'`; `size` остаётся только в `toImageBody`/`toVideoBody` для не-Polza REST провайдеров. Логика `images` НЕ тронута (её меняет K1 в resume40).

**State/Service — `images_api_executor.dart`:**
- `_pollAttempt`: добавлен `static const Set<int> _fatalPollCodes = {400, 401, 402, 403, 404, 405, 429}` — при совпадении немедленно бросается `GenErrorMapper.fromStatusCode(code, body)` (401→AuthError, 402→InsufficientFunds, 429→RateLimited, 404/400/403/405 — по карте GenErrorMapper); исключение проходит сквозь `MediaStatusPoller` (он ловит только PollCancelled/PollTransientFailure) и попадает в `on GenError` ветку `run` → карточка ошибки сразу. 408/409/413/5xx остаются транзиентными.
- `_ImagePollState`: новое поле `content`; в ветке `completed/succeeded/success/done` без извлечённых источников читается `json['content']`.
- `run`: в цикле опроса запоминается `st.content`; при пустых `sources` и непустом тексте вместо ошибки выдаётся `GenCompleted(..., localPath: '', remoteUrl: '')` + `GenerationDelta(content: текст)` — текст виден в чате.
- Создание (`run` после `_requestImage`) и `_pollAttempt`: `warnings` читаются и пишутся в `debugPrint` (`_logWarningsFromBody`/`_logWarnings`).
- `_errorDetails`: если `error` — Map, читается `error.metadata.raw`; при непустом raw, не входящем в message, текст = `'message (raw)'` (+ helpers `_metadataRaw`, `_combineMessageAndRaw`).

**State/Service — `async_job_executor.dart`:**
- `_publicPollAttempt`: фатальные коды `{400,401,402,403,404,405,429}` теперь бросают `GenErrorMapper.fromStatusCode(code, resp.body)` немедленно (GenError реализует контракт «типизированная ошибка опроса»; plain `Exception` остался для остальных неудач — перепроверено, что все потребители ловят общий тип). Doc-комментарий `pollMediaJob` обновлён. Внутренний `_pollOnce` не менялся: для не-Polza он обязан перебирать префиксы, 404/405 там обрабатываются `notFound++` (для Polza один префикс → фатально после первой же попытки).
- `_errorFieldText` (`_pollErrorText`): добавлен `error.metadata.raw` — тот же формат `'message (raw)'`.
- Warnings: новый `_handleWarnings(json, phase:)` — `debugPrint` + `_addSnippet('warnings: …')` + `_logJson({phase: 'warnings', ...})`; вызывается в `_createJob` (после декодирования ответа создания) и в `_parsePollBody`; в `_publicPollAttempt` — тоже (phase: 'poll_public').

**Storage/Serialization:** формат `ActiveJobsStore` не менялся. При фатальном коде опроса внутреннего цикла задача, как и раньше, удаляется из `ActiveJobsStore` (`_watch` → `res.isFatal` → `remove`); при фатальном публичном опросе задача также провалена и не остаётся висеть (исполнители модели-инструмента не пишут её в ActiveJobsStore). Участок `TEMP-DIAG-UNMODIFIABLE` не тронут. Импорты не изменились (неиспользуемых не появилось).

## Как проверить живым тестом

| ID | Проверка |
|---|---|
| A5-3-T-NO-SIZE | Юнит: `ParameterTranslator.toPolzaMediaInput('кот', {'aspect_ratio':'16:9','size':'1792x1024','image_resolution':'2K'}, isVideo: false)` → `expect(map.containsKey('size'), isFalse)`, `expect(map['image_resolution'], '2K')`. |
| A5-3-T-FATAL-POLL | Интеграционный с mock-HTTP (по образцу `f5_image_reload_test.dart` / `_MockHttpOverrides`): GET /media/{id} отвечает 429 → `await for` по `ImagesApiExecutor.run` получает `GenerationFailure` с `RateLimited` на 1-й попытке; 404 → `BadRequestError`/`UnknownGenError`; для `AsyncJobExecutor.pollMediaJob` — `expect(throwsA(isA<GenError>()))` без паузы в 12 минут. |
| A5-3-T-ERROR-RAW | `ImagesApiExecutor.run` против mock-ответа `{"status":"failed","error":{"code":"BAD_GATEWAY","message":"Ошибка генерации медиа контента","metadata":{"raw":"content policy violation","provider_name":"alibaba"}}}` → в карточке ошибки (`GenerationFailure.g.details` / `ErrorBubble`) текст содержит и `'Ошибка генерации медиа контента'`, и `'content policy violation'`. |
| A5-3-T-WARNINGS | `AsyncJobExecutor` (через `run` с mock-клиентом, POST→job, GET→`{"status":"processing","warnings":["Параметр isEnhance не поддерживается"]}`) → первый `GenProgress.debugSnippets` содержит строку `'warnings: Параметр isEnhance не поддерживается'`; JSONL-лог содержит запись `{"phase":"warnings",...}`. |

Живой сценарий руками: включить debug-режим, отправить запрос на генерацию с параметром, который провайдер не поддерживает — в логах появится `[AsyncJob] provider warnings (create/poll): Параметр ... не поддерживается` и сниппет в карточке ожидания; остановить сеть во время опроса — появляется карточка «Статус задачи неизвестен» (JobStatusUnknown), задача возобновляется кнопкой «Повторить»; после 404 от Polza карточка ошибки появляется немедленно, без 6-минутного зависания.
