НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L3-fix-runtests-heal1 — правился ТОЛЬКО test/r_media_1_routerai_media_test.dart (продакшен не тронут, TEMP-DIAG-UNMODIFIABLE не затронут).

Два падения в CI run 47706147407 (шаг 10 Run tests), обе причины — в самом тесте:

1) L3-T-VIDEO-LOADS (UI): TimeoutException «Test timed out after 10 minutes».
   Причина: `Directory.systemTemp.createTemp` + `File.writeAsBytes` — реальный
   ввод-вывод прямо в теле testWidgets; в fake-async реальный I/O не
   завершается никогда (документированное поведение testWidgets, тот же факт
   зафиксирован в зелёном g1_video_player_test.dart). Первый await зависал
   навсегда, тест тайм-аутил, finally не выполнялся. Фикс: файл создаётся и
   записывается в окне `tester.runAsync`. Проверяемые expect'ы не менялись.

2) L3-T-RETRY-NO-REPOST: UnimplementedError «init() has not been implemented»
   из VideoPlayerPlatform.init через VideoPlayerController.dispose (стек лога:
   init ← _videoPlayerPlatform ← dispose), выброшено «после завершения теста».
   Причина: teardown-фреймворк снимал дерево ПОСЛЕ восстановления в finally
   VideoPlayerPlatform.instance на дефолтную (unimplemented) реализацию, а
   dispose живого контроллера обращается к платформенному интерфейсу. Фикс:
   перед восстановлением instance дерево снимается явно
   (`pumpWidget(SizedBox.shrink())` + pump) — контроллер dispose'ится и
   таймеры контролов отменяются при живом фейке. Тот же teardown добавлен
   в L3-T-VIDEO-LOADS (UI) по той же причине.

Нових импортов нет, анализатору передаются только уже используемые члены.
