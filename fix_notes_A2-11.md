НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## A2-11-heal1 — минимальный фикс строго по логу упавшего шага Analyze Code (CI run 49001884028)

Единственный файл с error/warning — `test/a2_11_errors_repeats_test.dart` (новый тест A2-11 из коммита 30a6fa2). Продакшен-файлы (`async_job_executor.dart`, `generation_service.dart`, `images_api_executor.dart`) анализатор не тронул — не изменялись.

1. **undefined_class 'Completer' (132:9), undefined_class 'StreamSubscription' (226:3), undefined_method 'StreamController' (228:15)** — в тестовом файле отсутствовал `import 'dart:async';` (Completer/StreamController/StreamSubscription живут в dart:async, а не в dart:io). Импорт добавлен.
2. **deprecated_export_use 'BytesBuilder' (131:9, 131:32)** — неявный импорт `BytesBuilder` через `dart:io` устарел; добавлен явный `import 'dart:typed_data';` (тот же паттерн, что в зелёном `a2_8_image_fixes_test.dart`, A2-8-fix).
3. **unused_element_parameter 'headers' (66:54)** — опциональный параметр `headers` конструктора `_StubReply` ни одним тестом файла не передавался (в a2_11 ни один сценарий не читает заголовки ответа: исполнители разбирают тело, материализация — data-URL). Параметр удалён; `_dispatch` передаёт в `_StubResponse` пустой набор заголовков. Проверяемое поведение не изменилось.

Инфо-диагностика (`prefer_const_constructors`, `deprecated_member_use withOpacity` в `history_drawer.dart` и др.) нелетальна при `flutter analyze --no-fatal-infos` — не тронута (правило HEAL: минимальный фикс).

Живые тесты (T-TIMEOUT/T-CREATED/T-ONEPOST/T-LOGOUT) проверят поведение на CI шагом «Run tests».
