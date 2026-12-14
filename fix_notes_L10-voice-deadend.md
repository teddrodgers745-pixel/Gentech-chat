НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# L10-voice-deadend-heal1 (CI run 49366793631, шаг 9 Analyze Code)

Упавшие проверки из лога (analyze: warning/error фатальны, info — нет,
т.к. запуск с `--no-fatal-infos`):

1. warning unused_element `_ttsVoices` — adaptive_chat_input_bar.dart:828
2. warning unused_element `_ttsFormats` — adaptive_chat_input_bar.dart:832
3. warning unused_element `_supportsVoiceClone` — adaptive_chat_input_bar.dart:836
   Причина: три приватных члена объявлены, но `_buildTtsComposer` читал
   `caps.voices/caps.formats/caps.supportsVoiceClone` напрямую.
   Фикс: `_buildTtsComposer` использует `_ttsVoices()`, `_ttsFormats()`,
   `_supportsVoiceClone` — хелперы возвращают те же значения из того же
   `_audioCaps`, поведение не менялось.

4. error undefined_identifier `tester` — test/l10_voice_deadend_test.dart
   строки 185, 188, 193, 194, 254, 255, 264, 265, 291, 292, 357, 366,
   372, 450, 451, 453, 454.
   Причина: все 5 тестов используют виджет-API (`tester.pumpWidget/tap/
   enterText`), но объявлены как `test(...)` — параметра `tester` у
   `test` нет.
   Фикс: переведены на `testWidgets`. Реальная работа (локальный
   HttpServer, временные файлы, POST /audio/speech через
   GenerationService) выполняется через `tester.runAsync` +
   `HttpOverrides.runWithHttpOverrides(_RealHttpOverrides())`:
   TestWidgetsFlutterBinding ставит глобальную 400-заглушку HTTP и
   fake-async-зону, где настоящий I/O без runAsync не завершается;
   зонный override возвращает настоящий dart:io HttpClient к локальному
   серверу-двойнику (тот же приём, что в i2/f1-тестах).

5. error undefined_identifier `AttachmentStrip` —
   test/l10_voice_deadend_test.dart:372:53.
   Фикс: добавлен импорт `../lib/widgets/attachment_strip.dart`.

Не тронуто (info, сборку не роняет, `--no-fatal-infos`):
- unnecessary_import catalog_entry.dart в chat_screen.dart;
- deprecated withOpacity/opacity, prefer_const_constructors и прочие info.

Проверяемые контракты не ослаблены: те же сценарии и ожидания
(каталог → голос → ровно один POST с Bearer; ручной ввод ID при
обязательном voice без списка; необязательный voice без поля voice;
клонирование с input_references без voice; снимок выбора при повторе
grok/eve).
