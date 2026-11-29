НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

1. **Галерея форсировала ландшафт.** `_openVideoViewer` вызывал `openFullscreenVideo` напрямую: тап по видео-плитке сразу открывал `_FullscreenVideoPage`, чей `initState` ставит landscapeLeft/landscapeRight — портретный плеер пользователь не видел вообще (в отличие от чата, где `_PartVideo` показывает инлайн-плеер с кнопкой fullscreen).

2. **Видео «спущено вниз» в полном экране.** Тело `_FullscreenVideoPage` было `Scaffold(appBar: …) > SafeArea > Center > VideoPlayerCard`. Тело Scaffold занимает экран МИНУС высоты AppBar и верхних системных отступов SafeArea, поэтому и внешний Center, и вложенный Center из `_fullscreenBody` центрировали видео в ОСТАВШЕЙСЯ области — её центр лежит ниже центра экрана на ~пол высоты AppBar + отступы (в ландшафте это особенно заметно: тело ~300px, AppBar 56px + SafeArea).

## Что изменено

- **lib/features/gallery/artifacts_gallery_screen.dart**: `_openVideoViewer` открывает ПОРТРЕТНУЮ страницу с единым `VideoPlayerCard` (контролы, перемотка, звук, скачать/поделиться, «На весь экран») — путь тот же, что у видео в чате. Ландшафтный `_FullscreenVideoPage` открывается только кнопкой «На весь экран» плеера.
- **lib/widgets/video_player_card.dart**: `_FullscreenVideoPage` без AppBar — видеослой `Positioned.fill` занимает весь экран, Center из `_fullscreenBody` теперь работает в ограничениях всего экрана (видео отцентрировано вертикально и горизонтально); имя файла + «Скачать»/«Поделиться» переехали в оверлей в SafeArea поверх видео (функциональность прежнего AppBar сохранена). В `_placeholderCard`: `Column.mainAxisSize.min` (плашка загрузки больше не растягивается на весь экран в полноэкранном режиме) и кнопки скачать/поделиться скрыты в fullscreen (их даёт оверлей — нет дублей tooltip'ов). Поведение H2 сохранено: затухание значка ~0.5 с, кнопка fullscreen внизу справа, ландшафт на входе / portraitUp на выходе.
- **test/g1_video_player_test.dart**: G1-T-GALLERY-VIDEO-OPENS-PLAYER переведён на новый контракт (тап — портрет, без `play`; кнопка — полный экран, автоплей, скачать/поделиться).
- **test/j2_gallery_video_test.dart** (новый): J2-T-GALLERY-PORTRAIT, J2-T-FULLSCREEN-CENTERED (центр видеослоя == центр экрана на ландшафтной поверхности 800x360 через `tester.view`), J2-T-EXIT.

## Приёмка (GIVEN -> ACTION -> EXPECTED)

| ID | Given | Action | Expected |
|---|---|---|---|
| J2-T-GALLERY-PORTRAIT | Видео в галерее | Тап по плитке | `VideoPlayerCard` открыт, `g1_fullscreen_video` нет, `orientationLog` пуст, «На весь экран» доступна |
| J2-T-FULLSCREEN-CENTERED | Портретный просмотр открыт | Тап «На весь экран» | Ландшафт запрошен, `|video.center − screen.center| < 1px` по обеим осям |
| J2-T-EXIT | Полноэкранный режим открыт | Тап «Свернуть» | Fullscreen закрыт, портретный просмотр виден, `orientationLog.last == [portraitUp]` |

## Живая проверка

```
flutter test test/j2_gallery_video_test.dart test/g1_video_player_test.dart test/h1_gallery_sections_test.dart
flutter analyze
```
h1_gallery_sections_test.dart остаётся зелёным без правок (не касается пути тапа), `message_view.dart` не менялся.
