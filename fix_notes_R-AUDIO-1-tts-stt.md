НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
- ActiveModelKind не имел видов tts/stt; оба типа каталога RouterAI сидели в unsupportedCatalogTypes → панель ввода показывала «неподдерживаемый тип» вместо рабочих композиторов.
- GenerationService._executorFor не имел маршрутов tts/stt → генерация падала «Не удалось определить тип модели по каталогу».
- ChatService.buildUserContent кодировал только картинки/текст: прикреплённые аудиофайлы молча терялись — ни input_audio в чате, ни образца голоса для клонирования.
- ArtifactMaterializer сохранял только картинки/видео — синтезированному аудио некуда было деться.

## Что изменено по слоям
- **Enum/State**: `ActiveModelKind` + `tts`/`stt`; `ModelTypes` + константы `tts`/`stt`, override-хранилище их сохраняет; ActiveModelController резолвит 'tts'/'stt' в свои kinds, выводит их из unsupportedCatalogTypes (остались embedding/music/classification), добавляет их в _supportedRouteTypes и выставляет новый флаг `ChatService.activeModelAcceptsAudioInput` (модальность 'audio' каталога ИЛИ kind tts/stt).
- **UI (adaptive_chat_input_bar)**: TTS-композер — чипсы голоса (ТОЛЬКО документированные RouterAI значения: `eve` для x-ai/grok-voice-tts-1.0, `Kore`/`Charon` для google/*-tts, `en-US-Harper:MAI-Voice-2` для microsoft/mai-voice-2; «Голос: авто» = поле voice не отправляется), чипсы формата mp3/pcm с принудительным pcm у google/*-tts и heygen, скрепка образца голоса только для моделей клонирования из доков (bytedance-seed/seed-audio-1-0, fish-audio/s2.1-pro, fish-audio/drama-3, heygen/heygen-voice-1*; fish-audio/s2-pro — НЕТ клонирования, 503); STT-композер — скрепка аудио + отправка (кнопка активна только с вложением). Выбор хранится в новом AudioSelectionStore (статика сессии, сброс при смене модели).
- **State-Service**: GenerationService._executorFor → AudioSpeechExecutor ('tts') / AudioTranscriptionExecutor ('stt') — и по routeHint снимка повтора, и по каталогу/override. AudioSpeechExecutor: POST $base/audio/speech {model, input, voice?, response_format, input_references?}; при образце поле voice НЕ отправляется (иначе 400 — сверно с живыми доками routerai.ru/docs/guides/overview/multimodal/text-to-speech); ответ — сырые байты: mp3 сохраняется как есть, pcm оборачивается в 44-байтный WAV (16 бит, mono; 24 кГц Gemini, 44.1 кГц heygen); не-200 парсится как JSON-ошибка (AuthError/402/429/400...); X-Generation-Id → GET $base/generation?id= → total_cost (рубли) → GenCompleted.cost через MessageCost.fromUsage. AudioTranscriptionExecutor: POST $base/audio/transcriptions {model, input_audio:{data: сырой base64 без data:-префикса, format}} → GenerationDelta(content: text) — распознанный текст приходит ответом в чат. ChatService.buildUserContent кодирует wav/mp3/m4a/ogg/flac/aac/webm в {'type':'input_audio',...} (сырой base64) только при activeModelAcceptsAudioInput=true — поведение чата для моделей без аудио-входа не изменилось.
- **Storage**: ArtifactMaterializer.materializeAudioBytes сохраняет .mp3/.wav в Documents/GenTech/audio (+documentsDirOverride для тестов, +wrapPcmInWav) и возвращает путь в GenCompleted(kind: 'audio') — путь доходит до медиа-части сообщения.
- **Локальная озвучка не тронута**: динамик под ответами и settings.autoTts работают строго через on-device TtsService (flutter_tts, ru-RU); AudioSpeechExecutor этим путём не вызывается никогда — тест T-LOCAL доказывает ноль сетевых соединений.

## Как проверить живым тестом
`flutter test test/r_audio_1_routerai_audio_test.dart` (и весь набор в CI):
- **T-TTS**: POST /api/v1/audio/speech {model:'x-ai/grok-voice-tts-1.0', input, voice:'eve', response_format:'mp3'} → файл .mp3 с байтами ответа; GET /api/v1/generation?id=gen_777 → cost != null.
- **T-TTS-PCM**: google/gemini-3.8-flash-tts → response_format 'pcm' принудительно; файл .wav с RIFF-заголовком (sampleRate 24000) и исходным PCM внутри.
- **T-CLONE**: при input_audio-части образца в теле есть input_references: [{type:'input_audio', input_audio:{data:'data:audio/wav;base64,...'}}] и ОТСУТСТВУЕТ 'voice'.
- **T-STT**: POST /api/v1/audio/transcriptions {model, input_audio:{data,format}} → GenerationDelta с распознанным текстом.
- **T-LOCAL**: ttsService.speakAuto под HttpOverrides-счётчиком — 0 соединений.
- **T-CHAT-INPUT-AUDIO**: buildUserContent кодирует .wav в input_audio при флаге и не трогает при false.

Примечание: полный список голосов RouterAI держит на странице каждой модели (не в статических доках) — чипсы показываются только для задокументированных значений; у остальных моделей поле voice не отправляется (дефолт провайдера), выдуманных голосов нет.
