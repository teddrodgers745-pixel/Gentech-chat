НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

Три медиа-пути RouterAI работали по Polza/OpenRouter-контрактам:

1. **Диалоговые image-модели** (`google/gemini-2.5-flash-image`) ходят через
   `/chat/completions` с `modalities: ["image","text"]`, но ChatService не
   отправлял `modalities` и не читал `message.images`/`delta.images` —
   картинка (часто при `content: null`) просто пропадала.
2. **Синхронные изображения** (`/api/v1/images`) шли в `ImageDialectResolver
   .primaryPath()` (`/images/generations`) — а у RouterAI эндпоинт строго
   `$base/images`, ответ синхронный (`data[0].b64_json` + `usage.cost`),
   референсы — в корне тела `input_references`.
3. **Асинхронное видео**: `AsyncJobExecutor._createJob` перебирал пути
   (`/media`, `/videos/generations`, …) с `async: true` и вложенным
   `input`, а RouterAI требует строго `POST $base/videos` с плоским телом
   (duration INT, без async), ответ 202 с `id`/`polling_url`; опрос —
   строго `GET $base/videos/{id}`; при отсутствии прямой ссылки ролик
   берётся через `$base/videos/{id}/content` с `Authorization` — а
   `ArtifactMaterializer.materializeVideo` не принимал заголовков (401).

## Верификация (живые источники)

- `GET https://routerai.ru/api/v1/models` (HTTP 200): `recraft/recraft-v4-pro`
  — `output_modalities: ["image"]`, `supported_parameters`:
  `aspect_ratio/n/input_references`, `max_image_references: 1`.
- Доки RouterAI (routerai.ru/docs/guides/overview/multimodal/video-generation):
  `x-ai/grok-imagine-video` **существует** (утверждение Аргона подтверждено);
  создание `POST /api/v1/videos` → `202 {"id","status":"pending","polling_url"}`
  (polling_url — **абсолютный** HTTPS-URL); опрос `GET /api/v1/videos/{id}`;
  скачивание через content-эндпоинт; тело плоское (`duration` integer,
  `seed` integer, `generate_audio`, `negative_prompt`);
  `frame_images`/`input_references` взаимоисключающие (Seedance 2.x — 400).
- Модели в тестах: `recraft/recraft-v4-pro`, `bytedance/seedance-2.0`,
  `google/gemini-2.5-flash-image` — все из живого каталога.

## Что изменено по слоям

**Storage (parameter_translator.dart)** — добавлены
`ParameterTranslator.toRouterAiImageBody` (плоское `{model, prompt, n:1}` +
aspect_ratio/resolution/size/quality/seed(int)/output_format/background +
`input_references` из `translated['images']`) и
`ParameterTranslator.toRouterAiVideoBody` (плоское `{model, prompt}` + duration
СТРОГО int + resolution/aspect_ratio/size/seed(int)/generate_audio/negative_prompt;
референсы → `input_references` ИЛИ `frame_images` (при явном `frame_type`) —
никогда оба).

**State-Service**:
- `images_api_executor.dart`: в `_requestImage` ветка RouterAI по адресу
  (`base.contains('routerai.ru')`) — ВСТАВЛЕНА ДО проверки `isPolza`
  (критично: старый адаптер отвечает 'polza' и для routerai.ru, поэтому
  без перестановки ветка RouterAI была бы мёртвой). Синхронный POST
  `$base/images`, без fallback-перебора путей; существующий разбор
  `b64_json`/`usage.cost` переиспользован; в ActiveJobsStore ничего не
  пишется (нет jobId).
- `async_job_executor.dart`: `_createRouterAiJob` — один POST `$base/videos`
  через `toRouterAiVideoBody`; polling_url (только абсолютный URL) хранится
  в исполнителе и используется опросом текущего процесса, после
  перезапуска — канонический `GET $base/videos/{jobId}`; `_parsePollBody`
  получил `fallbackContentUrl` — для RouterAI при completed без ссылки
  отдаётся `$base/videos/$jobId/content`; `_materializeVideoHeaders`
  передаёт `Authorization: Bearer` при скачивании с routerai.ru;
  `materializeVideo` теперь принимает `headers`.
- `chat_service.dart`: `_roundOnce` при RouterAI +
  `_chatImageOutputEnabled(model)` добавляет `modalities: ["image","text"]`
  и (при выбранных значениях) `image_config {aspect_ratio, image_size}`.
  Признак берётся из probe `ChatService.chatImageOutputProbe`
  (mediaParams['chat_image_output'], R-CAT-1) → output_modalities резолвера →
  консервативный паттерн id (`...-image`, `gpt-image-...`; `grok-imagine` не
  совпадает). Ответные картинки из `message.images`/`delta.images`
  материализуются через `ArtifactMaterializer` (файл → `![изображение](file://…)`,
  fallback — markdown с исходным data-URL) и идут в content — рендер в чате
  идёт тем же конвейером, что у ImagesApiExecutor; стоимость `usage.cost`
  доходит в чат штатно.

**UI-слой (chat_completions_executor.dart)** — не изменён: картинки доходят
через `GenerationDelta(content: markdown)`/StreamChunk, executor уже
пробрасывает их; новые типы событий не вводились, все потребители
(MessageView, галерея) работают без изменений.

## Тесты

`test/r_media_1_routerai_media_test.dart` (новый): перехват HTTP через
HttpOverrides (единая заглушка для package:http и Dio), мок path_provider
и SharedPreferences; R-MEDIA-1-T-IMAGE / T-CHAT-IMAGE (non-stream +
streaming delta.images) / T-VIDEO (+ отдельная проверка эксклюзивности
frame_images/input_references и int-duration). Существующие тесты не
затронуты, механика опроса Polza не менялась.

## Живая проверка (пользователем)

1. RouterAI + `recraft/recraft-v4-pro` + 1 референс → промпт: в логе виден
   один POST `…/api/v1/images` c `input_references`; картинка в чате
   с карточкой стоимости usage.cost.
2. RouterAI + `google/gemini-2.5-flash-image` → «Нарисуй закат над горами»:
   картинка отображается в ответе ассистента.
3. RouterAI + `bytedance/seedance-2.0`, 4 с, 720p → POST `/videos` (202),
   опрос `/videos/{id}`, mp4 воспроизводится и сохранён в галерее.
