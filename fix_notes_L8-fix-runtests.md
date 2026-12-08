НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (по полному логу шага 10 Run tests, run 48159372933, HEAD 69ed90d)

Падающих тестов РОВНО ОДИН: `L8-T-COPY: выделение всего сообщения и копирование` — единственная строка с `[E]` в логе (`00:38 +199 -1: ... l8_select_all_white_test.dart: L8-T-COPY ... [E]`), итог шага `+250 -1: Some tests failed.`. Значит:
- **L8-T-REPRO — ЗЕЛЁНЫЙ**: фикс heal2 (`findsWidgets` + внешний `DefaultSelectionStyle` через `tester.widgetList(...).first`) сработал; продакшен-обёртка `DefaultSelectionStyle` в `MessageView.build` валидна и сохранена.
- Пинч U1 (L8-T-PINCH-KEPT) — зелёный, не затронут.
- Предупреждение heal2 подтвердилось: «второй падающий тест» из run 48158060228 существовал — это и есть L8-T-COPY (в присланную часть того лога он не попал). Сейчас в прогоне 48159372933 он единственный красный.

## Причина L8-T-COPY

Исключение происходит **до expect'ов**. Тело исключения в присланном логе обрезано («вырезано 51023 символов»), поэтому причина установлена по коду теста, сверенному с исходниками Flutter **3.35.7** — точно того SDK, под которым идёт CI (`FLUTTER_ROOT: /opt/hostedtoolcache/flutter/stable-3.35.7-x64/flutter`):

- Падающая строка теста: `final region = tester.state<SelectableRegionState>(find.byType(SelectionArea).first);`
- Факт из исходника 3.35.7 (`packages/flutter/lib/src/material/selection_area.dart`): `SelectionArea.createState() => SelectionAreaState()`, а `class SelectionAreaState extends State<SelectionArea>` — состояние `SelectionArea` **не является** `SelectableRegionState`.
- `SelectableRegionState` — состояние ВНУТРЕННЕГО `SelectableRegion`, который `SelectionArea` строит в своём `build` (с общим ключом `_selectableRegionKey`); факт из `packages/flutter/lib/src/widgets/selectable_region.dart`: `SelectableRegion.createState() => SelectableRegionState()`.
- `tester.state<T>()` возвращает `element.state as T` — приведение `SelectionAreaState` к `SelectableRegionState` невозможно, в рантайме бросается `TypeError` («type 'SelectionAreaState' is not a subtype of type 'SelectableRegionState' in type cast»). Тест падал детерминированно на этой строке во всех прогонах, где он исполнялся, — до `selectAll`, до `copySelection` и до буфера обмена.

Точные expect'ы теста (которые далее не достигались и НЕ менялись):
- `expect(_clipboardText, isNotNull, reason: 'после «Выбрать всё» и копирования буфер обмена не должен быть пустым')`
- `expect(_clipboardText, contains(text), reason: 'в буфер обмена попал именно текст сообщения')`

## Что изменено (минимальный фикс — только тест)

- `test/l8_select_all_white_test.dart`, тест L8-T-COPY: поиск состояния движка выделения исправлен с `find.byType(SelectionArea).first` на `find.byType(SelectableRegion).first` — у `SelectableRegion` `createState()` возвращает ровно `SelectableRegionState` (проверено по исходнику 3.35.7; тот же паттерн используют и тесты самого Flutter). Тест не ослаблен: действия `selectAll(SelectionChangedCause.toolbar)` и `copySelection(SelectionChangedCause.toolbar)` — это те же методы `TextSelectionDelegate`, которые фреймворк вызывает из контекстного меню (`handleSelectAll`/`handleCopy` → `delegate.selectAll/copySelection(SelectionChangedCause.toolbar)`, подтверждено исходником 3.35.7); замоканный канал `SystemChannels.platform` и оба expect'а сохранены дословно.
- Продакшен НЕ менялся: `lib/widgets/message_view.dart` не тронут — обёртка `DefaultSelectionStyle(selectionColor: p.accent.withValues(alpha: 0.2))` остаётся, «Выбрать всё» по-прежнему не заливает экран бледным (L8-T-REPRO).
- Правило импортов соблюдено: новых импортов нет (`SelectableRegion`/`SelectableRegionState` экспортируются уже импортированным `flutter/material.dart`), неиспользуемых импортов не появилось.
- TEMP-DIAG-UNMODIFIABLE и мёртвые дубли не затрагивались.

## Как проверить живым тестом

1. `flutter test test/l8_select_all_white_test.dart --reporter expanded` — оба теста зелёные:
   - L8-T-REPRO: явный `DefaultSelectionStyle` в поддереве `MessageView`, цвет отличен от системного дефолта, не белый, альфа ≤ 0.25;
   - L8-T-COPY: `region.selectAll(toolbar)` + `region.copySelection(toolbar)` через состояние внутреннего `SelectableRegion` → в замоканном буфере обмена содержится текст сообщения.
2. Пинч: `flutter test test/u1_chat_pinch_and_viewer_cancel_test.dart` — поведение U1 сохранено.
3. CI: шаг 10 Run tests целиком зелёный (L8-T-GREEN), Analyze не задет (правка не добавляет новых символов верхнего уровня).
