НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

`saveVideoToDevice` (video_player_card.dart) и `_saveChatImage` (message_view.dart)
писали байты raw `File.writeAsBytes` в /storage/emulated/0/Download и НИКОГДА
не уведомляли MediaStore/MediaScanner. На Android 10+ файл, записанный напрямую
в общее хранилище, не индексируется — галерея системы его не показывает
(пользователь нашёл ролик только через Total Commander), хотя снекбар говорил
«Видео сохранено». В pubspec не было ни одного пакета, регистрирующего медиа
в галерее.

## Что изменено по слоям

1. **Новый сервис** `lib/core/utils/device_media_saver.dart`:
   - `saveToGalleryHook` — хук сохранения в системную галерею; в проде — пакет
     `gal` (ветка 2.x, пин `^2.3.3`: у gal 3.x минимум dart SDK ^3.11).
     `Gal.putVideo/putImage` делает insert в MediaStore — файл виден в галерее
     сразу, без пересканирования (Android 10+).
   - `saveMediaBytesToDevice` (+ обёртки `saveVideoBytesToDevice` /
     `saveImageBytesToDevice`): приоритет — галерея; фолбэки СОХРАНЕНЫ полностью
     (raw Downloads на Android -> FilePicker.saveFile -> Downloads/Documents через
     path_provider). Результат `DeviceMediaSaveResult{saved, inGallery}` честно
     различает «файл на диске» и «файл в галерее».
2. **UI-слой** (оба места бага):
   - `video_player_card.dart::saveVideoToDevice` — вызывает общий сервис; при
     `inGallery == true` — «Видео сохранено в галерею: …», при фолбэке — честное
     «Видео сохранено: … (в галерею не добавлено)». Удалён ставший неиспользуемым
     импорт file_picker.
   - `message_view.dart::saveChatImageToDevice` (публичное имя вместо приватного
     `_saveChatImage`, обновлены оба вызова: оверлей карточки и AppBar полного
     экрана) — тот же сервис и те же честные сообщения. Удалены неиспользуемые
     импорты file_picker и path_provider (правило импортов).
3. **pubspec.yaml**: добавлен `gal: ^2.3.3`, других зависимостей не добавлено.
4. **Тесты** (мок хука MediaStore = гейт «сохранение уведомляет галерею»):
   - `test/g1_video_player_test.dart`: J3-T-VIDEO-GALLERY (хук вызван с isVideo=true
     и реальными байтами, плашка «Видео сохранено в галерею»), J3-T-VIDEO-FALLBACK
     (хук false -> файл реально записан в Downloads, плашка честная «в галерею не
     добавлено», а «Видео сохранено в галерею» НЕ показывается). Существующий
     G1-T-VIDEO-DOWNLOAD остаётся зелёным: его `textContaining('Видео сохранено')`
     матчится и честным фолбэк-сообщением.
   - `test/f5_gallery_media_test.dart`: J3-T-IMAGE-GALLERY — сохранение картинки
     из чата (`saveChatImageToDevice`, источник data:image как у _PartImage)
     вызывает хук с isVideo=false и подтверждает «Изображение сохранено в галерею».

## Как проверить живым тестом

1. Тесты: `flutter test test/g1_video_player_test.dart test/f5_gallery_media_test.dart`
   — J3-T-VIDEO-GALLERY / J3-T-VIDEO-FALLBACK / J3-T-IMAGE-GALLERY + все прежние G1/H2/J2/F5 зелёные.
2. На живом устройстве (Android 10+): сгенерировать видео -> «Скачать» ->
   снекбар «Видео сохранено в галерею: …» -> открыть системную галерею (Google Фото)
   — ролик виден СРАЗУ, без файлового менеджера и без пересканирования. То же для
   картинки («Скачать» на изображении в чате).
3. Кейс фолбэка (если галерея недоступна): файл лежит в Downloads, снекбар честно
   говорит «в галерею не добавлено».

## Приёмка (GIVEN -> ACTION -> EXPECTED)

| ID теста | Given | Action | Expected |
|---|---|---|---|
| J3-T-VIDEO-GALLERY | Видео сгенерировано/открыто | Скачать видео | Хук MediaStore вызван (isVideo=true, байты не пустые); плашка «Видео сохранено в галерею» |
| J3-T-IMAGE-GALLERY | Картинка открыта в чате | Сохранить картинку | Хук MediaStore вызван (isVideo=false); плашка «Изображение сохранено в галерею» |
| J3-T-FALLBACK | Регистрация в галерее упала (хук false) | Скачать видео | Файл записан в Downloads; показано «…в галерею не добавлено», а «Видео сохранено в галерею» — НЕТ |

## Примечания

- Права: на Android 10+ gal не требует разрешений; для API <= 29 по докам gal
  нужен `WRITE_EXTERNAL_STORAGE (maxSdkVersion=29)` в манифесте (существующие
  storage-разрешения приложения его уже покрывают/заявляются отдельно); при
  отказе прав срабатывает GalException -> фолбэк + честное сообщение, падения нет.
- Хук `_saveToGalleryViaGal` пишет временный файл (расширение нужно gal для
  проверки формата) и удаляет его при любом исходе — в тестах хук подменяется,
  реальный gal не вызывается (в widget-тестах каналы недоступны — MissingPluginException
  ловится и означает «галерея недоступна»).
