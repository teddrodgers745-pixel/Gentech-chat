НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

Четыре независимых дефекта пути генерации картинок (аудит-2 @ 0046a13):

1. **Повтор терял референсы.** `ImagesApiExecutor` сохранял in-flight запись
   `image_sync` с `persistedParams..remove('images')`, а `retryInterruptedSyncImage`
   строил запрос из записи — референсы (data-URI) куда-либо не сохранялись, повтор
   молча выполнялся как text-to-image. Аналогично: снимок запроса в чате никогда
   не содержал референсов, поэтому `_regenerate` тоже терял их.
2. **Пустой `data` терял `usageCost`.** При 200 с `{"data": [], "usage": {...}}`
   usage парсился (`_usageFromBody`), но финальная ошибка
   `UnknownGenError('Провайдер не вернул изображение.')` была const и не несла ни
   суммы, ни причины (`error.message`).
3. **Текстовый ответ уводил в бессмысленный опрос.** `_extractAsyncJobId` принимал
   `id: "chatcmpl-…"` с пустым статусом за media-задачу → GET /media/chatcmpl-… →
   404 → «Модель не найдена».
4. **GIF/HEIC отбрасывались молча.** `mediaReferenceMime` знал только
   jpg/jpeg/png/webp; `_mediaReferenceImages` пропускал остальное без сообщений.

## Что изменено по слоям

**State/Service (`lib/core/generation/images_api_executor.dart`)**
- `_resolveReferenceImages`: если `images` (data-URI) нет, но есть `images_paths`
  — пути перекодируются в data-URI (GIF — первым кадром) перед переводом параметров;
  сырые ключи `images`/`images_paths` в тело провайдера не идут.
- `persistedParams` для `image_sync` больше не выбрасывает ссылки на референсы:
  `images_paths` сохраняется (base64 — по-прежнему нет).
- Пустой `data` при 200: ошибка называется причиной `error.message` из тела
  (`_errorReasonFromBody`) и дополняется «Оплачено: N ₽.» из usage
  (`_noImageDetails`/`_paidCostSuffix`).
- `_textContentFromBody` (+A5-content): текстовый ответ `/chat/completions`
  показывается в чате через GenCompleted+GenerationDelta.
- `_extractAsyncJobId`: ответы с `choices` и id с префиксом `chatcmpl` задачами
  не считаются — опрос не начинается.

**Storage (`lib/core/generation/active_jobs_store.dart`)**
- Конструктор `AsyncJobRecord` санитизирует параметры: ключ `images` (base64)
  отбрасывается при создании записи — base64 в SharedPreferences не попадает,
  ссылка на референс хранится локальным путём (`images_paths`).

**UI (`lib/screens/chat_screen.dart`)**
- `_mediaReferenceSelection` возвращает пары «data-URI + локальный путь»;
  `_sendImage`/`_sendVideo` пишут пути в `requestParams['images_paths']` и в
  `GenerationSnapshot.parameters` (в хранилище — только пути).
- `_warnRetryWithoutRefs` (в `_generateImage`/`_generateVideo`) и
  `_warnSyncRetryWithoutRefs` (в `_resumePendingJobById` перед явным «Повторить»
  прерванного синхронного запроса): если пути референсов сохранены, но файлы
  недоступны — предупреждение «Повтор без референсов…» показывается ДО отправки.
- `_attach`: сообщения отбора честно перечисляют gif (первый кадр) и HEIC/HEIF.

**Медиа (`lib/models/attachment_draft.dart`)**
- `kMediaReferenceExtensions` + `gif`; `mediaReferenceDataUri` для GIF декодирует
  первый кадр и кодирует его в `data:image/png;base64,…` (анимированный GIF как
  MIME провайдеры не принимают). HEIC/HEIF остаются вне референсов — отклоняются
  отбором с сообщением до отправки.

## Как проверить живым тестом

`flutter test test/a2_8_image_fixes_test.dart` (перехват HTTP через HttpOverrides):
- **A2-8-T-EMPTY** — RouterAI 200 `{"data": [], "usage": {"cost": 3.4}}` → ровно
  одна ошибка, сообщение содержит «Оплачено» и «3.4», GET-опроса нет (и вариант
  с `error.message: content policy violation` — причина в карточке);
- **A2-8-T-TEXT** — 200 с `choices` и `id: chatcmpl-…` → GenerationDelta с текстом
  модели, ни одной ошибки («Модель не найдена» отсутствует), ни одного GET;
- **A2-8-T-REFS** — `retryInterruptedSyncImage` по записи с `images_paths` →
  ровно один POST /images, тело содержит `input_references` с data-URI файла;
  запись стёрта, повторный вызов не создаёт второй запрос;
- **A2-8-T-GIF** — GIF-файл → `data:image/png;base64,…`; отбор принимает gif и
  отклоняет heic (`rejectedWrongType == 1`); исполнитель с `images_paths: [gif]`
  отправляет input_references с первым кадром;
- **A2-8-STORAGE** — запись с `images` + `images_paths` после конструктора и
  JSON-roundtrip не содержит base64.
