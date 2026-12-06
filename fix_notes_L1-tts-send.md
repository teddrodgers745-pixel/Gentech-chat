НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

R-AUDIO-1 завела аудио-исполнителей (`AudioSpeechExecutor` / `AudioTranscriptionExecutor`) и резолвит каталог tts/stt в `ActiveModelKind.tts/stt` (панель показывает «Озвучка» с чипами голоса/формата), но интеграция оборвалась на `_send()`: guard R6-audio-robustness-3 (chat_screen.dart:1415-1420, `_unsupportedCatalogType` :885-891) перехватывал ЛЮБОЙ тип, кроме text/image/video, ДО маршрутизации — пользователь получал «Модель типа «tts» пока не поддерживается в чате», а метода `_sendAudio` в chat_screen не было. Тесты R-AUDIO-1 проверяли только исполнителя, не путь отправки.

## Что изменено по слоям

- **UI/маршрутизация (lib/screens/chat_screen.dart)**:
  - В `_send()` ДО guard'а R6 добавлена маршрутизация через новую точку решения `audioSendRouteFor()`: `genType == 'tts'` → `_sendAudioSpeech` (текст + голос/формат из панели), `genType == 'stt'` → `_sendAudioTranscription` (вложение → `input_audio` → транскрипция). Guard НЕ удалён: music/embedding/classification/unknown по-прежнему получают ту же понятную карточку ошибки (текст вынесен в `unsupportedChatTypeMessage`; формулировка «аудио-режим ещё не реализован» убрана — теперь аудио-режим реализован).
  - Новые методы `_sendAudioSpeech` / `_generateAudioSpeech` и `_sendAudioTranscription` / `_generateAudioTranscription` — по образцу `_sendImage`/`_generateVideo`: user-сообщение со снимком (`GenerationSnapshot.route = 'tts'/'stt'`), карточка «Озвучка»/«Распознавание речи» сразу, `GenerationRequest` с `routeHint` в GenerationService (он уже маршрутизирует tts/stt в аудио-исполнителей), `GenCompleted` (kind 'audio') → проигрываемая аудио-часть в чате + стоимость по X-Generation-Id (`_addKnownRub`), `GenerationFailure` → карточка ошибки. `_stop()` и стриминг-флаг работают без изменений (общий `_genService`).
  - `_regenerate()`: повтор снимка с route 'tts' воспроизводит аудио-маршрут; для 'stt' — честное сообщение (аудиовложение в снимок не сохраняется — base64 раздувает хранилище, как у референсов G2).
  - Комментарии `_effectiveModelType`/`_unsupportedCatalogType` обновлены: tts/stt больше не «блокируются», а маршрутизируются. Поведение панели не менялось — она и так показывала аудио-режим по `caps.kind`.
- **Точка решения (новый lib/core/generation/audio_send_route.dart)**: `audioSendRouteFor` + `unsupportedChatTypeMessage` — единая точка маршрутизации, доступная живому тесту (по паттерну `handleRestoredJobEvent`).
- **Storage**: аудио сохраняется исполнителем под Documents/GenTech/audio (материализация R-AUDIO-1 не менялась) и появляется в чате как проигрываемая медиа-часть.
- **Панель/чипы** (adaptive_chat_input_bar, AudioSelectionStore) не тронуты — они уже работали.

Примечание о рендере аудио: отдельного AudioPart в message_part.dart нет; его добавление потребовало бы правки сериализации (chat_message.dart) и рендера (message_view.dart) — файлов, не присланных в задании. Поэтому локальный аудиофайл играется существующим медиа-плеером чата (`VideoPart.fromPath` — video_player воспроизводит mp3/wav). Побочный эффект: аудио попадает в галерею как медиа-элемент; выделение AudioPart — логичный следующий шаг.

## Как проверить живым тестом

1. **L1-T-TTS-SEND**: выбрать TTS-модель (x-ai/grok-voice-tts-1.0), набрать текст, в панели «Озвучка» выбрать голос eve и формат mp3, нажать отправку → карточки ошибки нет, в чате появляется проигрываемая аудио-часть (файл в Documents/GenTech/audio), под ней строка стоимости (X-Generation-Id).
2. **L1-T-STT-SEND**: выбрать STT-модель (openai/whisper-large-v3), прикрепить wav/mp3, отправить → в чате появляется текст транскрипции.
3. **L1-T-GUARD-KEPT**: выбрать модель типа music/embedding, отправить → та же понятная карточка «пока не поддерживается в чате».
4. **L1-T-GREEN**: `flutter test` — все 7 тестов r_audio_1 остаются зелёными + новые L1-T-* (test/l1_tts_send_test.dart: маршрут tts/stt с payload'ом text+voice+format на сервер-двойник, input_audio для STT, guard-kept для music/embedding, доносимость ошибки провайдера).
