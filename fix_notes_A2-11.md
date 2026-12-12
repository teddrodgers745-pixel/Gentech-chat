НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

Проверенные факты аудита-2 (код agent @ 0046a13), все четыре подтверждены в исполнителях:

1. **Исчерпание опроса картинок без jobId** — в `ImagesApiExecutor.run` ветка «опрос
   исчерпан, результата нет» отдавала `UnknownGenError` БЕЗ jobId, хотя запись задачи
   оставалась в `ActiveJobsStore`: «Повторить» не знал, какую задачу опрашивать.
   Контраст — видео: `_watch` отдаёт `JobTimeout` с jobId всегда.
2. **`_extractAsyncJobId` не принимал `created`/`submitted`/`running`/`generating`** —
   ответ создания с таким статусом терял id: задача не сохранялась, не опрашивалась,
   не резюмилась.
3. **401 в медиа/аудио не закрывал OAuth-сессию** — чат закрывает (chat_service._round),
   исполнители медиа — нет: мёртвый ключ оставался authenticated, UI не предлагал
   перелогиниться.
4. **Двойной POST создания видео** — в `AsyncJobExecutor._createJob` 2xx-ответ без id
   и без прямой ссылки делал `continue` на следующий путь `_createPaths` → второй
   платный POST при неизвестном исходе первого.

## Что изменено по слоям

**State/Service (`ImagesApiExecutor`)** — ветка исчерпания опроса: если задача известна
(`asyncJobId` не пуст), отдаётся `GenerationFailure(JobTimeout(...), jobId)` — запись
сохранена, повтор резюмит ту же задачу; для синхронного `image_sync` (задачи у
провайдера нет) поведение прежнее (`UnknownGenError` без jobId). `_extractAsyncJobId`
принимает `created`/`submitted`/`running`/`generating` (+ тест-хелпер
`extractAsyncJobIdForTest`).

**State/Service (`AsyncJobExecutor`)** — `_createJob` после 2xx без id и без прямой
ссылки НЕ делает второй POST: честный `UnknownGenError` вместо `continue` (путь перебора
остался только для 404/405, где первый запрос заведомо не дошёл). RouterAI-ветка уже
бросала ошибку — не тронута.

**State/Service (`GenerationService`)** — новый единый механизм A2-11-LOGOUT:
`_with401SessionClose` оборачивает потоки `generate` и `_resumeRecord` (картинки и видео):
после `GenerationFailure(AuthError)` ключ запроса (без Bearer) сравнивается с токенами
`routerAiAuth`/`polzaAuth` (та же семантика «виновной сессии», доказанная в A2-2);
совпавший `logout()` закрывает сессию ДО доставки карточки ошибки в UI. Ключ из пресета/
настроек сессии не трогает. Тестовая проводка — `closeSessionHookForTest`. Текстовые
запросы через `ChatService` не затронуты (после их собственного logout токен пуст —
повторного logout нет).

**Storage** — без изменений (контракты `ActiveJobsStore` уже покрывают сценарии).

**UI** — отдельный код не нужен: закрытие сессии делает авторизационные секции
настроек (Polza/RouterAI) реактивными на состояние authService — они сами предлагают
повторный вход, а карточка AuthError в чате называет ошибку, как в чате.

## Живые тесты (приёмка)

| ID | Тест | Что доказывает |
|---|---|---|
| A2-11-T-TIMEOUT | `test/a2_11_errors_repeats_test.dart` (fakeAsync, 90 попыток, сервер-двойник Polza) | `GenerationFailure(JobTimeout)` с jobId; запись в ActiveJobsStore; `resumeJob` опрашивает `/media/{той же задачи}` без нового POST |
| A2-11-T-CREATED | там же (парсер + end-to-end) | создание со `status:"created"` и id сохраняется и опрашивается; терминальные статусы id не теряют контекст |
| A2-11-T-LOGOUT | там же (хук + проводка на `generate`) | 401 фатального опроса вызывает закрытие сессии с ключом запроса; живая проверка: перезапустить ключ RouterAI, отправить видео — сессия в настройках станет «выйти/войти», карточка AuthError |
| A2-11-T-ONEPOST | там же | 2xx без id — ровно один POST, `GenerationFailure` |
| A2-11-T-GREEN | CI `flutter test` | весь набор зелёный |
