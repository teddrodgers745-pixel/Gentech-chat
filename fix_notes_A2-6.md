НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина: аудио-исполнители RouterAI теряли стоимость STT (не читали usage.cost/X-Generation-Id), молча брали только первое прикреплённое аудио, пустой PCM оборачивали в беззвучный WAV, а TTS без voice/референсов уходил «голым». Повтор (_regenerate) для tts/stt вообще не обрабатывался.

Что изменено:
- State/Service (audio_executors.dart): voice обязателен до отправки TTS; пустое тело 200 проверяется до WAV-обёртки; STT читает usage.cost (фоллбэк X-Generation-Id -> /generation) и отдаёт цену в GenCompleted; несколько аудио распознаются по очереди, тексты объединяются.
- UI (chat_screen.dart): _regenerate теперь перезапускает маршруты tts/stt; _generateAudioTranscription кладёт стоимость STT в TextPart под ответом и в totalCost.
- Тесты: r_audio_1_routerai_audio_test.dart дополнен A2-6-T-STT-COST, A2-6-T-MULTI, A2-6-T-EMPTY, A2-6-T-VOICE; TTS-тесты с HTTP-доставкой явно выбирают голос.

Проверка живым тестом: `flutter test test/r_audio_1_routerai_audio_test.dart` (executor-level T/STT/empty/multi/voice) и `flutter test test/l1_tts_send_test.dart` (маршруты и auth). UI-стоимость STT/повтор закрываются трассой ChatScreen._generateAudioTranscription/_regenerate.
