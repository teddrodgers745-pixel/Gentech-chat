НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага (по логу CI 46257676896, HEAD 2f3664f)

Упал ровно один тест: `J3-T-VIDEO-GALLERY` (test/g1_video_player_test.dart:535) — `Expected: true, Actual: <null>` на `expect(hookedIsVideo, isTrue)`, т.е. мок хука `saveToGalleryHook` не был вызван к моменту проверки. `J3-T-VIDEO-FALLBACK` и `J3-T-IMAGE-GALLERY` в том же прогоне зелёные — значит продовый код корректен: хук галереи действительно вызывается ПЕРВЫМ шагом пути сохранения видео (фикс heal2 работает).

Настоящая причина — в самом тесте: `readVideoBytes()` для локального файла — реальный ввод-вывод, который в fake-async виджет-теста завершается только внутри окон `tester.runAsync`. В J3-T-VIDEO-GALLERY после тапа было лишь ОДНО окно `runAsync` (300 мс), а цикл ожидания плашки делал только `pump()` (fake-время реальному I/O не помогает). На медленном CI-раннере чтение файла не укладывалось в единственное окно — асинхронная цепочка «прочитать байты → вызвать хук» не доходила до хука, `hookedIsVideo` оставался `null`. Зелёный J3-T-VIDEO-FALLBACK отличается именно наличием `runAsync`-окна в каждой итерации цикла (fix heal2).

## Что изменено по слоям

- **Прод (lib/core/utils/device_media_saver.dart, lib/widgets/video_player_card.dart, lib/widgets/message_view.dart) — БЕЗ ИЗМЕНЕНИЙ.** Архитектура J3 сохранена: хук галереи (gal/MediaStore) — первый шаг; при false/исключении — дисковые фолбэки; честное сообщение «в галерею не добавлено».
- **test/g1_video_player_test.dart — J3-T-VIDEO-GALLERY:** цикл ожидания дополнен окном `tester.runAsync` в каждой итерации (паттерн зелёных J3-T-VIDEO-FALLBACK / G1-T-VIDEO-DOWNLOAD) и условием выхода «хук вызван (hookedIsVideo != null) И плашка 'Видео сохранено в галерею' показана»; добавлен `pump()` сразу после тапа. Остальные тесты файла не тронуты.

## Проверка живым тестом

`flutter test test/g1_video_player_test.dart test/f5_gallery_media_test.dart` — все зелёные: J3-T-VIDEO-GALLERY ждёт вызова мока хука с isVideo: true и плашку «Видео сохранено в галерею»; J3-T-VIDEO-FALLBACK (файл в Downloads + честное сообщение), J3-T-IMAGE-GALLERY и G1-T-VIDEO-DOWNLOAD остаются без изменений и зелёными.

| ID | Given | Action | Expected |
|---|---|---|---|
| J3-T-VIDEO-GALLERY | Видео + мок хука галереи | Скачать | Мок вызван (isVideo: true, байты, имя vid_*); «Видео сохранено в галерею» |
| J3-T-VIDEO-FALLBACK | Хук возвращает false | Скачать | Файл в Downloads; «в галерею не добавлено» |
| J3-T-IMAGE-GALLERY | Картинка + мок хука | Сохранить | Мок вызван (isVideo: false); «Изображение сохранено в галерею» |
| J3-T-NO-REGRESSION | Оба тестовых файла | flutter test | Все тесты зелёные |
