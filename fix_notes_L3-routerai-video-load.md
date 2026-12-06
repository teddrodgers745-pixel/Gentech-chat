НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL L3-routerai-video-load-heal2 (лог CI run 47700999717, шаг 9 Analyze Code, ошибки ТОЛЬКО в test/r_media_1_routerai_media_test.dart; lib-файлы чистые — не менялись).

1) Ошибки undefined_named_parameter 'width' (359:9) и 'height' (360:9): у `VideoEvent` из video_player_platform_interface нет полей width/height. Минимальный фикс — эти два аргумента удалены из конструктора события; `eventType` и `duration` анализатор подтвердил валидными. Проверяемое поведение тестов размер события не использует: карточка `VideoPlayerCard` при отсутствующем размере сама фоллбэчится на 16/9 (`(ar.isFinite && ar > 0) ? ar : 16 / 9`), виджет-тесты L3-T-VIDEO-LOADS (UI) и L3-T-RETRY-NO-REPOST проверяют только отсутствие текста «Не удалось загрузить видео» и наличие тултипов «Повторить»/«Скачать».

2) Warning override_on_non_overriding_member `position` (366:20): в этом разрешении video_player_platform_interface у `VideoPlayerPlatform` нет члена `position(int)`, поэтому `@override` ссылался на несуществующий член (и предупреждение возвращает exit code 1 вместе с ошибками). Аннотация `@override` снята, сам метод `Future<Duration> position(int textureId)` оставлен: если член с той же сигнатурой существует — он неявно переопределяется (поведение прежнее), если нет — это собственный метод фейка. Реальный контроллер video_player получает позицию из событий `VideoEvent` (тестируемый путь platform.position() не вызывает), так что поведение виджет-тестов не изменилось.

3) Импорт `package:video_player_platform_interface/...` (heal1) сохранен; использован, новых неиспользуемых импортов не появилось. Остальные 18 замечаний анализатора — info (prefer_const_constructors), которые при `flutter analyze --no-fatal-infos` сборку не роняют.
