НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L10-audio-result-cost-heal2: разобраны все падения лога (4 теста в
test/l10_audio_result_cost_test.dart): L10-AUDIO-T-POST (241:5, postIdx == -1),
L10-AUDIO-T-COST (278:56, whereType<GenCompleted>().single — No element),
а также L10-AUDIO-T-COST-LATE и L10-AUDIO-T-NOCOST (те же серверные сценарии).
Причина: TestWidgetsFlutterBinding.ensureInitialized() ставит глобальный
HttpOverrides-мок (все HttpClient получают 400 без сети), поэтому локальный
_AudioCostServer не получал POST/GET. Фикс — как в зелёных i1/f1-тестах:
добавлен _RealHttpOverrides; _runTts и прямой вызов
AudioSpeechExecutor.fetchGenerationCost в L10-AUDIO-T-NOCOST выполняются в
HttpOverrides.runWithHttpOverrides с настоящим HttpClient. Продакшен не менялся,
ожидания и имена тестов не ослаблены; новых импортов нет.
