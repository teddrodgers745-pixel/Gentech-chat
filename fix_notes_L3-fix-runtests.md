НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## L3-fix-runtests (HEAD agent 60823c4 → сборка 47701349551, шаг 10 Run tests)

### Названный сбой из лога
Падают виджет-тесты L3 (лог: `10:07 +224 -2: Some tests failed`):
1. **L3-T-RETRY-NO-REPOST** (виджет) — назван в логе явно, с двумя необработанными исключениями:
   - `Exception: Failed to load font with url: https://fonts.gstatic.com/s/a/fc344...ttf` (google_fonts, JetBrainsMono-Regular) — выброшено «running a test» и повторно «after the test had completed»;
   - `A RenderFlex overflowed by 256 pixels on the bottom` — Column в `lib/widgets/video_player_card.dart` (creator: Column ← … ← VideoPlayerCard ← _BodyBuilder ← Scaffold body), constraints `w=798.0, 0.0<=h<=598.0`, size 798×598.
2. **L3-T-VIDEO-LOADS (UI)** — второе падение счётчика «-2»; тот же виджет и та же фикстура, тот же набор исключений (отчёт — в обрезанной части лога; текущие события набора с этим именем видны в хвосте лога).

Exact expect'ы не менялись: в RETRY это `expect(find.text('Не удалось загрузить видео'), findsNothing)` + `expect(platform.createCalls, 2)` + отсутствие POST /videos; в VIDEO-LOADS (UI) — `findsNothing` по карточке ошибки, `find.byTooltip('Скачать'), findsOneWidget`.

### Причина (не продакшен)
- **google_fonts**: подписи карточки видео рендерятся через `fontStyle(settings.codeFont)`; google_fonts пытается достать JetBrainsMono-Regular по сети. В этом наборе `HttpOverrides.global = _StubHttpOverrides` — ЛЮБОЙ HTTP (и шрифт тоже) уходит в заглушку и получает 500 → google_fonts бросает необработанное исключение → тест помечается упавшим (даже когда собственные expect'ы верны).
- **overflow**: `_FakeVideoPlatform.videoEventsFor` отдавал `VideoEvent(initialized, duration)` БЕЗ `size`. Heal2 удалил width/height (их у VideoEvent нет), но и без `size` контроллер получает вырожденный размер: aspectRatio = 1.0, который `ar.isFinite && ar > 0` признаёт «валидным» и НЕ заменяет на 16/9 → высота видео 798px при доступных 598px → переполнение 256px, ошибка лейаута роняет тест. У реальной платформы размер в `initialized` приходит ВСЕГДА — продакшен-код корректен.

### Изменено (только test/r_media_1_routerai_media_test.dart, продакшен не тронут)
1. `_FakeVideoPlatform.videoEventsFor`: в событие `initialized` добавлен `size: Size(1920, 1080)` — детерминированные 16:9, как у реальной платформы. Устраняет overflow.
2. `setUpAll`: `GoogleFonts.config.allowRuntimeFetching = false` — документированный способ тестировать google_fonts без сети (шрифт тихо подменяется fallback'ом, рендер и проверки не меняются). Устраняет необработанное исключение загрузки шрифта.
3. В историю файла добавлен комментарий L3-fix-runtests. Проверяемые утверждения L3-T-VIDEO-LOADS / L3-T-RETRY-NO-REPOST / L3-T-ERROR-STAGE сохранены дословно, поведение приложения (включая «retry без нового POST /videos») не тронуто.

### Как проверить живым тестом
CI (flutter test): шаг Run tests зелёный; `L3-T-VIDEO-LOADS (UI)`, `L3-T-RETRY-NO-REPOST`, `L3-T-RETRY-NO-REPOST (resume)`, `L3-T-ERROR-STAGE` проходят; остальные тесты не сломаны (замены касаются только фейк-платформы и запрета сетевой загрузки шрифта в этом наборе).
