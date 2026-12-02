НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL2 для задачи U1-fix-viewer-and-test (лог CI run 46898714780, шаг
Run tests, попытка 2/2).

Что падало и что исправлено — только в test/u1_chat_pinch_and_viewer_cancel_test.dart:

1) U1-T-PINCH-LIFECYCLE падал ассертом фреймворка
   AppLifecycleListener.didChangeAppLifecycleState
   (package:flutter/src/widgets/app_lifecycle_listener.dart:225),
   вызванным из тестовой строки
   `tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused)`
   (строка :356 якорь). Причина: прямой переход жизненного цикла
   resumed → paused запрещён — AppLifecycleListener фреймворка валидирует
   последовательность ассертами (в тестах приложение стартует в resumed).
   Исправление по документированному рецепту фреймворка: каноническая
   последовательность resumed → inactive → paused и обратная
   paused → inactive → resumed. Дополнительно, если lifecycleState в
   тестовой среде ещё null — он явно фиксируется как resumed до
   построения дерева (безопасно: поддерево ChatScreen ещё не привязано).
   Проверки самого теста (сброс щипка по paused, скролл по resumed) не
   изменены.

2) Второе падение набора устранено предохранителем из репозитарного
   прецедента: u1 — первый файл, накачивающий ChatScreen целиком, а
   AppBar использует fontStyle(..., weight: FontWeight.w600) — вариант
   шрифта, который google_fonts пытается догрузить из сети; сеть в
   виджет-тестах заглушена binding'ом (HTTP 400), необработанное
   исключение «Failed to load font» падает на текущий тест (точный
   режим отказа задокументирован в test/g1_video_player_test.dart,
   G1-heal2/G1-fix-tests). Установлен
   GoogleFonts.config.allowRuntimeFetching = false — тот же
   паттерн-предохранитель, что уже применён в g1/g2 тестах.

Продакшен-код (lib/) не менялся. Правило TEMP-DIAG-UNMODIFIABLE не
затронуто (участок в async_job_executor.dart не редактировался).
