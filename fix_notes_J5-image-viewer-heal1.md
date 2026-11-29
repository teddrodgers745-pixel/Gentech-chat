НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL J5-image-viewer-heal1 — минимальные правки строго по логу шага «Analyze Code»:

1. lib/widgets/fullscreen_image_viewer.dart
   - :124 `The named parameter 'controller' isn't defined` → у InteractiveViewer
     параметр называется `transformationController`, а не `controller`. Заменено
     `controller: _transform` → `transformationController: _transform`. Ключи
     виджета (`fullscreen_image_viewer`, `fullscreen_image_double_tap`) не менялись —
     тесты по-прежнему находят и виджет, и зону двойного тапа.
   - :86/:90 `deprecated_member_use` на `translate`/`scale` → заменены на
     рекомендованные анализатором `translateByDouble(x, y, 0, 1)` и
     `scaleByDouble(s, s, 1, 1)` (математика трансформации не изменена:
     t = (1 − s)·p, масштаб ~2x).

2. lib/widgets/message_view.dart
   - :1126 `duplicate_definition` — `dispose` в `_RetryableNetworkImageState`
     был объявлен дважды (новый dispose J5 с _detachFrameStream и старый
     из F1). Удалён ВТОРОЙ (дублирующий) блок; первый dispose с
     `_detachFrameStream(); _timer?.cancel(); super.dispose();` сохранён —
     функционально идентичен, утечек нет.

3. test/f5_gallery_media_test.dart
   - :230 `The name 'Chat' isn't a type` — тип `Chat` объявлен в
     lib/models.dart (его импортирует и artifacts_gallery_screen.dart).
     Добавлен `import 'package:gentech_chat/models.dart' show Chat;`
     (`show` — чтобы не создавать пересечений имён с уже импортированными
     библиотеками теста).
   - :246 `undefined_getter` для `controller` → заменено на публичное поле
     `transformationController` виджета InteractiveViewer.

4. test/f5_image_reload_test.dart
   - :66 `unnecessary_import` — прежний ignore-комментарий называл неверный
     lint (`unused_import` вместо `unnecessary_import`) и не гасил диагностику.
     Имя lint в комментарии исправлено на `unnecessary_import`; сам импорт
     сохранён по правилам проекта.
   - :330/:375 `undefined_getter` для `controller` → заменено на
     `transformationController` (обе точки: J5-T-DOUBLE-TAP и J5-T-PINCH).

Инфо-диагностика с `--no-fatal-infos` не фатальна; затронуты только строки из
лога. Логика тестов и продакшн-поведение (двойной тап ~2x/fit, pinch, удержание
кадра, ретрай) не изменены — исправлена только точка чтения контроллера зума.
