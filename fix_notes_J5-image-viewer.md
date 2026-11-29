НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## J5-image-viewer: двойной тап зумит, картинка не мерцает при возврате в чат

### Причина бага
1. Полноэкранный просмотр (`_openFullscreenImage` в чате, `_openViewer` в галерее) использовал голый `InteractiveViewer` без double-tap — зум был только pinch.
2. `_RetryableNetworkImage` не удерживал загруженный кадр: при перестройке чата/возврате с другой вкладки вытесненный из кэша `ImageProvider` уходил в повторную HTTP-загрузку — картинка исчезала на ~1 с.

### Что изменено по слоям
- **Новый слой (общий UI):** `lib/widgets/fullscreen_image_viewer.dart` — `FullscreenImageViewer`: чёрный фон, картинка по центру (fit contain), pinch-zoom (`InteractiveViewer`, minScale 0.5 / maxScale 5.0) + ДВОЙНОЙ ТАП через `TransformationController` + анимированный `Matrix4Tween`: из fit — плавный зум к 2x с центром в точке тапа, из увеличенного — возврат к fit. Ключи `fullscreen_image_viewer` / `fullscreen_image_double_tap` — точки проверки тестов.
- **UI чата:** `message_view.dart`: `_openFullscreenImage` открывает `FullscreenImageViewer`; `_PartImage`/`_MarkdownImage` получили ключи тапа; `_RetryableNetworkImage` — удержание успешного кадра: статический LRU-реестр (≤24 URL) с `completer.keepAlive()` + «фантомный» слушатель, который держит счётчик слушателей выше нуля — ImageCache продолжает считать кадр «живым» и возвращает его при повторном resolve БЕЗ перезагрузки (документированное поведение: live = «listeners never dropped to zero», clear() живые ссылки не трогает). `_retry` сохраняет evict неудачной загрузки (F1-ретрай по-прежнему идёт в сеть; evict с includeLive снимает и live-трекинг неудавшейся загрузки).
- **UI галереи:** `artifacts_gallery_screen.dart`: `_openViewer` использует тот же `FullscreenImageViewer` (fit contain, двойной тап как в чате); плиткам добавлен ключ `gallery_tile_<path>` для теста.
- **Тесты:** `f5_image_reload_test.dart` — J5-T-DOUBLE-TAP (2x→fit), J5-T-PINCH (pinch + панорама по `entry(0,3)`), J5-T-NO-FLICKER (imageCache.clear() + уход/возврат → 1 GET, без заглушки; фикстура получила `failFirstGet: false`); `f5_gallery_media_test.dart` — J5-T-GALLERY-VIEWER.

### Как проверить живым тестом
| ID теста | Given | Action | Expected |
|---|---|---|---|
| J5-T-DOUBLE-TAP | Картинка открыта в полноэкранном просмотре из чата | Двойной тап, затем ещё двойной тап | scale 2.0 → scale 1.0 (по TransformationController) |
| J5-T-PINCH | Картинка открыта в просмотре | Pinch двумя пальцами + pan | scale > 1.5; translation изменился |
| J5-T-NO-FLICKER | Чат, картинка загружена (1 GET) | imageCache.clear(), уйти, вернуться | Заглушки нет, GET остаётся 1 |
| J5-T-GALLERY-VIEWER | Картинка открыта в просмотре галереи | Двойной тап ×2 | scale 2.0 → 1.0 |

Запуск: `flutter test test/f5_image_reload_test.dart test/f5_gallery_media_test.dart`
