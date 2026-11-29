НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## J5-fix-tests — что падало (источник правды: приложенный лог Run tests, CI run 46272757206, HEAD ae42dbf)

Ровно 4 падения, все в области просмотра картинки (J5):
1. `J5-T-GALLERY-VIEWER` (test/f5_gallery_media_test.dart:272) — Expected 2.0, Actual 1.0: двойной тап в просмотре галереи не зумил.
2. `J5-T-DOUBLE-TAP` (test/f5_image_reload_test.dart) — Warning «would not hit test» при тапе по `part_image_tap` (Offset 340,16): просмотр не открылся.
3. `J5-T-PINCH` (строка 375) — тот же тап мимо.
4. `J5-T-NO-FLICKER` (строка 450) — Expected length 1, Actual []: счётчик GET фикстуры пуст.

Analyze уже зелёный (heal1) — трогаем только то, на что указывает лог.

## Причины

1. **Нулевой размер зоны жеста.** У `InteractiveViewer` в `FullscreenImageViewer` ребёнок не был привязан к вьюпорту: пока картинка не декодирована, её размер нулевой, вьюер и обёртка жеста двойного тапа сжимаются до нуля, тапы уходят в тело Scaffold — двойной тап не срабатывает (галерея), а в чате тап по `part_image_tap` вообще мимо. Это же ломало реальное требование «картинка по центру, fit contain на весь экран».
2. **Декодирование — реальный async.** ui-кодек не завершается в fake-async виджет-теста (документированная ловушка runAsync), поэтому data-URL картинка в чате оставалась с нулевой высотой.
3. **Арена жестов.** `GestureDetector.onDoubleTap` вокруг InteractiveViewer конкурирует с его пан/скейл-распознавателями за одиночный тап; распознавание по сырым событиям Listener детерминировано.
4. **Переиспользование `NetworkImage._sharedHttpClient`.** Клиент создаётся один раз на файл тестов (в HttpOverrides-зоне первого теста) и живёт дальше: GET в J5-T-NO-FLICKER шёл через мок первого теста со старым состоянием — счётчик нового состояния пуст (что и показал лог). Удержание кадра (`_holdFrame`) включается только по факту пришедшего кадра, поэтому тесту нужно ещё и декодирование через runAsync.

## Изменения

**lib/widgets/fullscreen_image_viewer.dart** (точечно):
- ребёнок InteractiveViewer обёрнут в `SizedBox.expand` — зона жеста и вьюер занимают весь экран, картинка (все вызывающие передают `fit: contain`) вписывается в экран без искажений;
- двойной тап распознаётся по сырым событиям `Listener` (down/up, тайминги kDoubleTapTimeout/kDoubleTapMinTime/kDoubleTapSlop, отсечение драгов по kTouchSlop, игнор мультитача-пинча) вместо `GestureDetector.onDoubleTap` — работает независимо от исхода жестовой арены, в тестах и в рантайме;
- сохранены: чёрный фон, AppBar, pinch-zoom (minScale 0.5/maxScale 5.0), плавная анимация 220 мс, зум-центр в точке тапа, ключи `fullscreen_image_viewer` и `fullscreen_image_double_tap`. Новых импортов нет (типы параметров выводятся, константы локальные) — риска unused_import нет.

**test/f5_image_reload_test.dart** (только фикстуры и ожидание декодирования):
- `_FixtureState.failFirstGet` стал мутабельным; один общий экземпляр на файл, т.к. `NetworkImage._sharedHttpClient` переиспользуется между тестами;
- в J5-T-DOUBLE-TAP, J5-T-PINCH и J5-T-NO-FLICKER добавлено окно `tester.runAsync` на декодирование кадра + `pumpAndSettle` перед тапами;
- J5-T-NO-FLICKER настраивает общую фикстуру (`failFirstGet = false`, сброс счётчиков) перед сценарием.

**test/f5_gallery_media_test.dart, message_view.dart, artifacts_gallery_screen.dart** — не менялись: галерейный тест чинится продакшн-фиксом `SizedBox.expand` (ребёнок вьюера получает жёсткие вьюпорт-констрейнты и имеет полный размер даже без декодирования).

## Как проверить живым тестом

`flutter analyze` (0 находок) и `flutter test --reporter expanded test/f5_image_reload_test.dart test/f5_gallery_media_test.dart`: J5-T-DOUBLE-TAP — первый двойной тап даёт `getMaxScaleOnAxis() ≈ 2.0`, повторный — 1.0; J5-T-PINCH — pinch > 1.5 и панорама меняет трансляцию; J5-T-NO-FLICKER — после `imageCache.clear()` и ремоунта счётчик GET остаётся 1 и заглушки нет; J5-T-GALLERY-VIEWER — то же в галерее. Затем полный `flutter test` и `build apk` в CI.
