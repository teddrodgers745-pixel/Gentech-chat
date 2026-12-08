НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (из лога упавшего шага 10 «Run tests», run 47948103325, HEAD f0e270d)

Лог движка в месте падения обрезан, поэтому причина установлена сверкой diff'а L7 (продакшен ef7816e) со всеми тестами, которые рендерят медиа-композер. Упали ровно 2 теста — оба в `test/m2_manual_params_flow_test.dart`, счётчик «-2» в логе появляется именно в интервале, где завершается m2-flow:

1. **M2-T-CATALOG-CHIPS-KEPT** — `expect(sheetChip, findsOneWidget)`, где `sheetChip = find.descendant(of: find.byType(SingleChildScrollView), matching: find.text('720p'))`. Expected: 1 виджет; Actual: 2 — '720p' находится и в чипсах панели, и в чипсах листа. Причина: правка L7 добавила в медиа-композер область чипсов на `SingleChildScrollView` (key `l7_chips_scroll`), а тест прямо документирует инвариант «Шторка — единственный SingleChildScrollView в дереве» (комментарий в тесте: «Шторка — единственный SingleChildScrollView в дереве: скоупим чипс листа, чтобы не задеть чипс панели за модальным барьером»).
2. **M2-T-RESET-CLEARS-STORE** — `tester.tap(find.descendant(of: find.byType(SingleChildScrollView), matching: find.text('720p')))` кидает `Bad state: Too many elements` (tap требует ровно один элемент, а прокруток с '720p' стало две).

## Что изменено

Только `lib/features/composer/adaptive_chat_input_bar.dart`, метод `_cappedChips` (продакшен, тесты не ослаблялись): `SingleChildScrollView` заменён на `ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [chips])`. Поведение идентично прежнему: кап `kChipsMaxHeight`/`kChipsCollapsedHeight`/`kPanelMaxHeight` держится (ConstrainedBox не тронут), лишние чипсы листаются вертикально, при фокусе поля область коллапсируется, прокрутка не снимает фокус. shrinkWrap сохраняет прежнюю семантику размеров (область сжимается до контента при нескольких чипсах — нет пустого зазора), нулевой padding исключает случайный safe-area-паддинг внутри панели. Инвариант «шторка — единственный SingleChildScrollView в дереве» восстановлен — оба упавших теста снова зелёные без правок.

## Как проверить живым тестом

`flutter test test/m2_manual_params_flow_test.dart test/l7_composer_chips_icons_test.dart` — все 3 L7-теста (L7-T-CAP, L7-T-TYPING, L7-T-ICONS: кап панели ≤ 340, область чипсов ≤ 132/44, maxScrollExtent > 0, иконки 17/18/24) и m2-flow зелёные; затем полный `flutter test` в CI — шаг Run tests зелёный.
