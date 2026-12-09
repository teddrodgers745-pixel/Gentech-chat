НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Диагноз (A2-1-heal1, CI run 48376143953, шаг Run tests, единственное падение A2-1-T-STT-401 на 453:5):
«Expected: an object with length of <1> / Actual: []» — список GenerationFailure был пуст.

Причина — фикстура теста, а не продакшен: в обработчике _AudioServer ветка `/transcriptions`
всегда отвечала 200 с transcriptionJson и не читала ни speechStatus, ни errorJson
(эти поля управляют только веткой `/speech`). Тест STT-401 не мог воспроизвести 401:
исполнитель получил 200, честно отдал GenerationDelta — failures остался пустым.

Правки (только test/r_audio_1_routerai_audio_test.dart, продакшен не тронут):
 1. Добавлено поле `int transcriptionStatus = 200;` в _AudioServer.
 2. Ветку `/transcriptions` обработчика: statusCode = transcriptionStatus,
    тело — transcriptionJson при 200, иначе errorJson.
 3. В A2-1-T-STT-401 вместо отсутствовавшей настройки статуса ставится
    `server.transcriptionStatus = 401` (errorJson — как было).

Продакшен корректен: AudioTranscriptionExecutor маппит 401 в AuthError через
_AudioCommon.errorFor — тест теперь это доказывает живым сервером. Остальные тесты
(включая A2-1-T-TTS-401, R-AUDIO-1-T-STT) не затронуты; MissingPluginException-строки
в логе других тестов — штатные debugPrint-логи обработанных ошибок, тесты зелёные.
