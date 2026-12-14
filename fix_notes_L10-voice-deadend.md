НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L10-voice-deadend-heal2 (лог CI run 49367645634, шаг 10 Run tests):
Упавшие тесты из лога:
  - test/l10_voice_deadend_test.dart: L10-VOICE-T-CATALOG —
    единственное падение прогона (+327 -1: Some tests failed).
    Исключение: google_fonts «Failed to load font with url:
    https://fonts.gstatic.com/... Literata-Regular ...».

Причина: набор использует testWidgets (после heal1) и рендерит
AdaptiveChatInputBar → TTS-композер → TextField со стилем
fontStyle(settings.bodyFont). fontStyle обращается к google_fonts,
который при включённом runtime-fetching пытается скачать шрифт по
сети. В виджет-тестах TestWidgetsFlutterBinding подменяет HTTP
заглушкой 400, загрузка падает необработанным исключением и валит
текущий тест. В g1_video_player_test / g2_media_references_test /
r_media_1_routerai_media_test это уже решено флагом
GoogleFonts.config.allowRuntimeFetching = false.

Фикс (только тест, минимальный): добавлен импорт
package:google_fonts/google_fonts.dart и установка
GoogleFonts.config.allowRuntimeFetching = false в main() сразу после
TestWidgetsFlutterBinding.ensureInitialized() — документированный
способ тестировать google_fonts без сети (шрифт тихо подменяется
fallback'ом). Проверяемые контракты не менялись, продакшен-код
(adaptive_chat_input_bar.dart и др.) не трогался.

Проверка без локального Flutter: analyze в предыдущем прогоне зелёный
(warning '_ttsVoices isn't referenced' отсутствует — метод используется
в _buildTtsComposer); новый импорт google_fonts используется
(GoogleFonts.config), unused_import не добавляется.
