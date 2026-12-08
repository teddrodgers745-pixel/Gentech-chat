НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Задача L8-select-all-white-heal1 (CI run 48156568448, шаг 9 Analyze Code).
Упавшая сборка содержала три error — все ТОЛЬКО в новом test/l8_select_all_white_test.dart (продакшен-правка MessageView валидна, ошибок не даёт):
1) undefined_function 'newId' (44:26) — newId недостижим из импорта models.dart; идентификатор сообщения поведению теста не важен — фиксированная строка, лишний импорт удалён (правило неиспользуемых импортов).
2) undefined_method 'getSelectedContent' (102:28) и 'copy' (108:12) — во Flutter 3.35 у SelectableRegionState нет getSelectedContent (удалён из SDK) и нет copy; копирование переделано на документированный путь системного меню SelectionArea: selectAll → copySelection(SelectionChangedCause.toolbar) (TextSelectionDelegate, реализуемый SelectableRegionState), результат читается из буфера обмена, канал 'flutter/platform' замокан в setUp — детерминированно.
3) Сопутствующая защита живого исполнения (Run tests) того же файла: GoogleFonts.config.allowRuntimeFetching = false (MessageView с непустым контентом рендерит fontStyle → google_fonts, приём зелёного l7-теста) и адресный поиск явного DefaultSelectionStyle через find.descendant внутри MessageView (MaterialApp может ставить свой системный DefaultSelectionStyle выше сообщения — прежний findsOneWidget по всему дереву дал бы ложное падение; assert «до фикса 0 найдено» сохранён).
Возвращён полный файл test/l8_select_all_white_test.dart; lib-файлы не менялись.
