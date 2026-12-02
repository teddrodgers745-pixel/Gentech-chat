НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## U1-fix2-runtests-heal1 (CI run 46908989903, шаг Analyze Code)

Ошибка анализатора:
```
warning • The Dart language version override number must begin with '@dart'
• test/u1_chat_pinch_and_viewer_cancel_test.dart:54:1 • invalid_language_version_override
```

Причина: в шапке-комментарии FIX2 строка 54 файла начиналась с
`// dart:257:` (путь к исходнику фреймворка был разорван переносом:
`...app_lifecycle_listener.` на строке 53 и `dart:257: ...` на строке 54).
Сканер Dart распознаёт комментарий вида `// dart:...` / `// dart=...`
как ПОПЫТКУ language version override и требует, чтобы она начиналась с
`@dart` — отсюда invalid_language_version_override и падение
`flutter analyze --no-fatal-infos`.

Правка (минимальная, только указанные логом строки 53–54):
- строка 53: `... (flutter 3.35, app_lifecycle_listener.` → `... (flutter 3.35,`
- строка 54: `// dart:257: «previousState == null || ...` →
  `// app_lifecycle_listener.dart, строка 257: «previousState == null ||`

«dart» больше не стоит в начале содержимого комментария и не
сопровождается двоеточием — паттерн language version override
исключён. Смысл комментария, весь код теста и продакшен-файлы
(chat_screen.dart, fullscreen_image_viewer.dart, app_state.dart)
НЕ менялись — фикс в комментарии для полноты вынесен в блок HEAL3.

Шаги 10 (Run tests) и 11 (build apk) не выполнялись из-за падения шага 9,
после фикса шаг 9 станет зелёным и тесты U1-T-PINCH-LIFECYCLE
(FIX2-подход: доставка lifecycle напрямую в State) прогонятся как есть.
