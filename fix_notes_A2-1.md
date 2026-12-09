НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага (P0: живой TTS 401)
`AudioSpeechExecutor.run()` и `AudioTranscriptionExecutor.run()` отправляли POST только с `Content-Type` — ключ подключения (`GenerationRequest.apiKey`, он приходит из chat_screen) не попадал в заголовки. Живой RouterAI отвечает 401. Эталон был в том же файле: `_AudioCommon.fetchCost()` уже ставил `Authorization: Bearer` для `GET /generation`.

## Что изменено по слоям
- **Service/исполнитель (`lib/core/generation/audio_executors.dart`)**:
  - добавлены общие помощники `_AudioCommon.bearerKey()` (снимает префикс `Bearer ` тем же `replaceFirst(RegExp(r'^Bearer\s+'))`, что в `fetchCost`) и `_AudioCommon.authHeaders()` — заголовок ставится ТОЛЬКО при непустом ключе;
  - `fetchCost()` переведён на тот же помощник (поведение идентично прежнему);
  - POST `/audio/speech` и POST `/audio/transcriptions` теперь несут `Authorization: Bearer <ключ>`;
  - Storage и UI не затронуты (слой не требуется).
- **Тесты (`test/l1_tts_send_test.dart`, `test/r_audio_1_routerai_audio_test.dart`)**: серверы-двойники начали записывать `Authorization` каждого запроса (`authHeaders`); ассерты на `Bearer test-key` добавлены для POST `/audio/speech` (обычный, pcm-ветка, клонирование голоса, ошибочный), POST `/audio/transcriptions` и GET `/generation?id=...`; добавлены живые тесты 401 → событие `GenerationFailure` с `AuthError` (и в L1, и в R-AUDIO-1, включая STT-401).

## Как проверить живым тестом
1. `flutter test test/r_audio_1_routerai_audio_test.dart test/l1_tts_send_test.dart` — все ассерты `Authorization: Bearer test-key` зелёные, 401-тесты показывают `AuthError`.
2. Живой прогон на реальном RouterAI: выбрать TTS-модель → отправить озвучку → 200, аудио в чате; затем STT → транскрипт в чате; стоимость по X-Generation-Id подтягивается. CI: шаг `Run tests` зелёный.
