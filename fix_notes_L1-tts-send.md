НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L1-tts-send-heal2 (лог CI run 47696867321, шаг 10 Run tests).

Симптом: единственное падение — L1-T-TTS-SEND (test/l1_tts_send_test.dart,
156:5): «Expected: empty / Actual: [GenerationFailure(unknown)]».
Шаг 9 Analyze Code — зелёный: правка chat_screen.dart из коммита 4207aa2
(закрывающая скобка `]` вместо `)`) починила синтаксис чата, к падению
теста отношения не имеет — тест chat_screen не касается.

Причина — фикстура теста, не продакшен. AudioSpeechExecutor (R-AUDIO-1)
материализует ответ POST /audio/speech в файл через
ArtifactMaterializer.materializeAudioBytes. Тест L1-T-TTS-SEND создавал
temp-каталог и снимал documentsDirOverride в teardown, но НИКОГДА не
задавал `ArtifactMaterializer.documentsDirOverride = temp.path`:
материализация шла через path_provider, в тест-окружении получала
MissingPluginException, materializeAudioBytes возвращал null, и
исполнитель честно отдавал последним событием UnknownGenError
(«Не удалось сохранить синтезированное аудио», код 'unknown') — ровно
GenerationFailure(unknown) из лога. Тест до этого прогона никогда не
выполнялся: heal1 правил ошибку компиляции самого тест-файла (каскад
`AudioSelectionStore..voice` на Type-литерале), поэтому падение
проявилось впервые.

Фикс (только тест-файл, продакшен не тронут): перед вызовом
GenerationService.generate в L1-T-TTS-SEND каталог аудио переопределяется
на temp-каталог теста — точный паттерн зелёных R-AUDIO-1-тестов
(test/r_audio_1_routerai_audio_test.dart, функция tempDirFor).
Остальные тесты файла от материализации не зависят: L1-T-STT-SEND отдаёт
текст транскрипции дельтой, L1-T-GUARD-KEPT — чистые проверки функций,
L1-T-TTS-ERROR падает на ошибке провайдера до материализации.

Проверяемый путь не изменился: UI → audioSendRouteFor(tts) →
GenerationService(routeHint tts) → AudioSpeechExecutor →
POST /audio/speech (model/input/voice/response_format) →
X-Generation-Id → GET /generation (total_cost) → GenCompleted
(kind 'audio', локальный .mp3, cost).
