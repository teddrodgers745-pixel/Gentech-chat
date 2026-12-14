НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина бага: голоса TTS выбирались не из каталога/документации, а из
захардкоженных шаблонов по id модели (`_ttsVoices` в
adaptive_chat_input_bar.dart). Для остальных TTS-моделей (AssemblyAI,
ByteDance seed-audio и др.) список был пуст, `_normalizeAudioSelection`
сбрасывал голос в null, а `AudioSpeechExecutor` при пустом голосе и
отсутствии образца отклонял запрос локально ДО POST — получался тупик
«выберите голос, но выбрать негде». Дополнительно ChatScreen передавал
`mediaAttachments` в композер TTS только при `supportsReferenceImages`,
поэтому образец клонирования был не виден/не удалялся; исполнитель читал
изменяемую глобальную сессию AudioSelectionStore вместо снимка запроса;
TTS-повтор не сохранял выбор в снимок.

Что изменено по слоям:
1. UI (`adaptive_chat_input_bar.dart`): голоса/форматы/клонирование берутся
   из `AudioVoiceCapabilities` (передаётся из ChatScreen). Удалены
   захардкоженные наборы 'eve'/'Kore'/'Charon' и ложный «Голос: авто».
   При обязательном voice без списка — ручной ввод ID голоса
   (`l10_voice_id_input`) с пояснением и ссылкой на документацию; при
   клонировании — видимый и удаляемый образец; для необязательного voice
   есть «Без голоса» и поле voice не отправляется. При наличии образца
   voice не показывается/не отправляется.
2. State/Service: `AudioVoiceCapabilities` (новый файл) различает
   required / optional / unknown и строит снимок параметров
   (`requestParameters`: voice_contract, voice, response_format,
   audio_sample_paths). Правило RouterAI («voice обязателен, кроме
   input_references») применяется только к подключению RouterAI, Polza —
   к Polza; для прочих провайдеров без данных каталога контракт unknown.
   `chat_screen.dart` резолвит возможности из `providerCatalog.lookup`
   для активной модели, передаёт их в композер и в `GenerationRequest`;
   при обязательном voice без выбора объясняет ДО POST. `audio_executors.dart`
   читает снимок из request.parameters (глобальный AudioSelectionStore —
   только фоллбэк для старых вызовов без контракта), optional пропускает
   voice, required/unknown без голоса отклоняет локально с понятным
   текстом, образец уходит в `input_references` с корректным data URI
   (`audio/mpeg` для mp3) и без `voice`.
3. Storage/Serialization: `GenerationSnapshot.parameters` хранит voice,
   response_format, voice_contract и только безопасные ЛОКАЛЬНЫЕ пути
   образца (`audio_sample_paths`), без base64. Повтор TTS в
   `chat_screen._regenerate` идёт по снимку (не по текущему выбору другой
   модели); если файл образца пропал — повтор останавливается с явным
   сообщением, платный запрос молча не отправляется. Старые снимки без
   новых ключей читаются совместимо (пустой снимок -> прежний фоллбэк).
4. Кодирование образца выполняется
   `AudioVoiceCapabilities.buildUserContentWithAudioSample` (чтение файла
   + base64 + формат) и НЕ зависит от глобального
   `ChatService.activeModelAcceptsAudioInput`.

Сверка с живой документацией (2026-12-13):
- https://routerai.ru/docs/guides/overview/multimodal/text-to-speech ,
  раздел «Синтез речи (TTS)»: параметры `voice` — «Да*» (не передаётся
  вместе с `input_references`), `response_format` — mp3 или pcm,
  набор голосов зависит от модели (списков по моделям нет), реальные
  model ID из примеров/документации: `x-ai/grok-voice-tts-1.0`,
  `google/gemini-3.8-flash-tts`, `microsoft/mai-voice-2`.
  Раздел «Клонирование голоса по образцу»: клонирование да у
  `bytedance-seed/seed-audio-1-0`, `fish-audio/s2.1-pro`,
  `fish-audio/drama-3`, `heygen/heygen-voice-1` (-turbo); нет у
  `fish-audio/s2-pro`, `mistralai/voxtral-mini-tts-*`, `elevenlabs/*`,
  `google/gemini-*-tts`. Раздел «Формат ответа»: Gemini TTS только pcm
  (16 бит, 24 кГц, моно), heygen — pcm 44.1 кГц.
- https://routerai.ru/llms-full.txt (получен, раздел TTS соответствует
  странице выше).
- https://polza.ai/docs/api-reference/audio/speech : `voice` — «Да»,
  `response_format` — mp3/opus/aac/flac/wav/pcm (приложение передаёт
  поддерживаемые mp3/pcm), голоса — из параметров каталога/ручной ID.

Как проверить живым тестом:
- `flutter test test/l10_voice_deadend_test.dart` — именованные тесты
  L10-VOICE-T-CATALOG / NOLIST / OPTIONAL / CLONE / GROK на локальном
  сервере-двойнике проверяют ровно один POST, Authorization: Bearer
  ключа подключения, model/input/voice/response_format, отсутствие
  другого голоса, отсутствие voice при optional и при клонировании,
  input_references с data URI образца, удаление образца и повтор по
  снимку после смены глобального выбора.
- Живой сценарий: выбрать AssemblyAI/ByteDance seed-audio в композере
  «Озвучка» — при отсутствии списка голосов появляется поле ID голоса и
  ссылка на документацию (у seed-audio также скрепка образца и его
  удаление); grok с eve из каталога/ручного ввода отправляет POST
  /audio/speech с `voice: eve`, повтор после переключения модели
  использует сохранённый снимок; на обычных ответах ассистента
  on-device TtsService не затронут и в API не ходит.
