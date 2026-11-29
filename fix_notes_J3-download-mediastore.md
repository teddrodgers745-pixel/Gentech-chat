НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

J3-download-mediastore-heal2 (CI 46256960926): упали только J3-T-VIDEO-GALLERY
(хук saveToGalleryHook не вызывался — hookedIsVideo == null) и J3-T-VIDEO-FALLBACK
(файл не появился в Downloads). Причина: в пути сохранения видео вызов хука галереи
не был первым шагом и зависел от дисковых фолбэков.

Исправление (минимальное, по логу):
1) lib/widgets/video_player_card.dart — в saveVideoToDevice хук галереи
   (в проде — gal/MediaStore) вызывается СРАЗУ после чтения байтов; при
   false/исключении — прежний дисковый путь saveVideoBytesToDevice (тот же,
   что в зелёном G1-T-VIDEO-DOWNLOAD) и честное сообщение «…в галерею не добавлено».
2) test/g1_video_player_test.dart — в J3-T-VIDEO-FALLBACK цикл ожидания дополнен
   окном tester.runAsync в каждой итерации (паттерн зелёного G1-T-VIDEO-DOWNLOAD):
   дисковая запись — реальный I/O и не завершается в fake-async между окнами.

Ничего больше не менялось: message_view.dart в текущем состоянии анализатор
проходит (сломанный вариант heal1 не возвращён), путь картинок (f5) не тронут.
