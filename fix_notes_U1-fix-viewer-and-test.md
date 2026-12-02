НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

`FullscreenImageViewer` слушал только `onPointerDown`/`onPointerUp`. Когда касание
отменялось системным жестом (свайп «назад», перехват долгого нажатия, уход приложения),
`up` по определению не приходит: `_activePointers` оставался > 0, а после отмены
multi-touch-сессии `_multiTouch` залипал в `true`. Любой следующий тап читался как часть
мёртвой сессии — двойной тап переставал работать до закрытия экрана картинки.

## Что изменено по слоям

1. `lib/widgets/fullscreen_image_viewer.dart` — добавлен `_handlePointerCancel()`
   (сбрасывает `_activePointers = 0`, `_multiTouch = false`, `_skipNextUp = false`,
   `_activeDownPosition = null`) и подключён `onPointerCancel: (_) => _handlePointerCancel()`
   к Listener с ключом `fullscreen_image_double_tap`. Больше во вьюере ничего не менял.
2. `lib/app_state.dart` — `AppSettings.setFontSize`: раньше кламп был `11.0..34.0`, т.е.
   требуемый `.clamp(12.0, 30.0)` отсутствовал — приведён к диапазону жеста щипка чата
   (12.0–30.0, как в `_move` chat_screen:836); добавлен ранний выход при неизменном
   значении — слушатели не уведомляются, лишних перестроек нет (ValueNotifier и так
   молчит при равном значении, теперь это зафиксировано явно). Внимание: если слайдер
   шрифта в настройках разрешает значения вне 12–30, теперь они клампятся этим сеттером.
3. `chat_screen.dart` НЕ менялся: фикс щипка (evidence 3, 21 совпадение по символам
   U1-chat-pinch @ ab7e812) на месте и переделке не подлежал.
4. `test/u1_chat_pinch_and_viewer_cancel_test.dart` — НОВЫЙ файл (создан агентом),
   живые тесты: U1-T-VIEWER-CANCEL (cancel одиночного касания и отменённой
   multi-touch-сессии → двойной тап зумит 2.0x/возвращает fit), U1-T-FONT-CLAMP
   (кламп 12–30 + отсутствие уведомлений), U1-T-PINCH-CANCEL (cancel второго пальца →
   `_pinching == false` через физику списка, один палец не меняет шрифт, ListView
   скроллится), U1-T-PINCH-LIFECYCLE (paused → сброс, resumed → скролл штатен).
   Существующие тесты не затронуты.

## Как проверить живым тестом

`flutter test test/u1_chat_pinch_and_viewer_cancel_test.dart` — 4 теста зелёные;
в рантайме: открыть картинку, начатый щипок прервать системным жестом «назад»,
затем двойной тап — зум до ~2x работает; в чате после прерванного щипка одно касание
скроллит список и не меняет шрифт. Полный набор CI: `flutter test` (U1-T-GREEN).

## Примечания по решению

- Тесты фиксируют приватное состояние (`_pinching`, `_activePointers`, `_multiTouch`)
  поведенчески: через физику ListView, значение `settings.fontSizeN`, смещение скролла
  и масштаб `transformationController` — без залезания в приватные поля.
- Двойной тап во вьюере воспроизводится сырыми `PointerDown/Up` с явными `timeStamp`
  (пауза 70 мс: kDoubleTapMinTime ≤ 70 ≤ kDoubleTapTimeout) — детерминированно в
  fake-async.
- Чат-тесты поднимают `ChatScreen` с `SharedPreferences.setMockInitialValues({})`,
  сеют 12–18 сообщений (Listener щипка рендерится только при непустом чате) и используют
  `pump()` вместо `pumpAndSettle` (в дереве чата есть постоянные анимации); при
  переходах между тестами `KeyedSubtree(UniqueKey())` форсирует чистый remount состояния.
- Ветку stale-pointer (зависание пальца > 2.5 с) живым тестом не покрываю намеренно:
  `_ptLastSeen` использует `DateTime.now()` (реальные часы, не фейковые), воспроизвести
  2.5 с задержки в widget-тесте честно нельзя — путь `_pruneStalePointers` разделяет
  тот же код сброса, что и cancel-сценарий.
