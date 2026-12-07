НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (из лога run 47708634505, шаг 10 Run tests, Analyze зелёный)

Финал: «00:48 +224 -2: Some tests failed» — падают РОВНО два виджет-теста `test/r_media_1_routerai_media_test.dart`, продакшен не упал ни разу:

1. **L3-T-VIDEO-LOADS (UI)** — `UnimplementedError: init() has not been implemented`, выброшен «but after the test had completed». Стек из лога: `VideoPlayerPlatform.init (video_player_platform_interface.dart:43)` ← `_videoPlayerPlatform (video_player.dart:35:21)` ← `VideoPlayerController.dispose (video_player.dart:574:15)`.
2. **L3-T-RETRY-NO-REPOST** — тот же `UnimplementedError` из того же стека, выброшен **дважды** (по числу контроллеров теста: упавший на первой попытке + переинициализированный retry-контроллер).

Точный expect'ы тестов НЕ нарушены — оба теста прошли свои проверки; падение приходит из незавершённого dispose контроллера ПОСЛЕ конца теста.

## Причина (проверено по исходнику flutter/packages)

Внутренний геттер пакета video_player `_videoPlayerPlatform` при **каждом обнаружении смены** `VideoPlayerPlatform.instance` вызывает `init()` у **нового** экземпляра («This will clear all open videos on the platform when a full restart is performed»), а дефолтная `VideoPlayerPlatform.init()` бросает `UnimplementedError('init() has not been implemented')`. Heal1 в finally восстанавливал `instance` на **дефолт** после `pumpWidget(shrink)+pump(50ms)`, но `VideoPlayerController.dispose()` асинхронен и не ожидается продакшен-кодом (`State.dispose()` не может await; `video_player_card.dart` вызывает `c.dispose()` без ожидания) — продолжение dispose доходит до платформенного геттера уже ПОСЛЕ восстановления дефолта → смена fake→default → `default.init()` → UnimplementedError. Это объясняет счётчик (1 throw у VIDEO-LOADS с одним контроллером; 2 throw у RETRY с двумя контроллерами) и то, почему heal1 не сработал: pump-окно teardown принципиально не может дождаться незавершённых async-продолжений, которые фреймворк разруливает после конца теста. Продакшен не виноват: на реальной платформе init() реализован и легален.

## Что изменено (только тест, точечно)

- `setUpAll`: установлен постоянный suite-fake `VideoPlayerPlatform.instance = _FakeVideoPlatform()` — **дефолтная платформа в файле не активируется никогда**; `tearDownAll` дефолт намеренно не возвращает.
- Оба виджет-теста: per-test фейки (включая `failFirstCreates: 1`) по-прежнему ставятся поверх, а `original` в finally теперь — suite-fake; восстановление возвращает фейк, а не дефолт. Любой поздний доступ к платформе (в т.ч. незавершённый dispose после конца теста) получает no-op `init()`/`dispose()` — смена экземпляра по-прежнему триггерит `init()`, но у фейка. `pumpWidget(SizedBox.shrink)` teardown из heal1 сохранён (снимает дерево и отменяет таймеры карточки при живом фейке).
- Изоляция: flutter test исполняет каждый тест-файл в собственном isolate — утечки в другие наборы (g1 и др. со своими фейками) нет. Проверяемые утверждения L3-T-VIDEO-LOADS / L3-T-RETRY-NO-REPOST / L3-T-ERROR-STAGE сохранены дословно; retry по-прежнему без нового POST /videos; продакшен (`video_player_card.dart`, `async_job_executor.dart`, `artifact_materializer.dart`) не менялся.

## Как проверить живым тестом

CI: шаг Run tests зелёный — все 224+ теста, включая L3-T-VIDEO-LOADS (юнит+UI), L3-T-RETRY-NO-REPOST (виджет+resume), L3-T-ERROR-STAGE. Локально: `flutter test test/r_media_1_routerai_media_test.dart` — финал без «Some tests failed», счётчик `-0`, ни одного UnimplementedError «after the test had completed».

| ID | Given | Action | Expected |
|---|---|---|---|
| L3-T-VIDEO-LOADS | Задача RouterAI-видео завершена (poll → completed + байты content) | Задача завершается | Видео в чате локальным файлом, проигрывается; нет «Не удалось загрузить видео» |
| L3-T-RETRY-NO-REPOST | Загрузка упала один раз | retry (кружок) | Новый POST /videos не делается; init перезапускается (createCalls 1→2) |
| L3-T-ERROR-STAGE | 401 на /content vs failed-статус задачи | Задача завершается | Ошибка называет стадию «загрузка файла, HTTP 401» vs ошибку задачи |
| L3-T-GREEN | Весь набор | flutter test (CI) | Шаг Run tests ЗЕЛЁНЫЙ |
