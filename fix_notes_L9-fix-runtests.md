НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Диагноз (из лога run 48166696092, шаг 10 Run tests, HEAD 310bb4b)

Падают ровно 2 теста, оба на ОДИН и тот же expect:
- `test/l9_settings_sections_test.dart:147` — L9-T-OAUTH-CARD;
- `test/l9_settings_sections_test.dart:159` — L9-T-ACTIONS-KEPT.

Точный expect:
```
Expected: exactly one matching candidate
Actual: _AncestorWidgetFinder:<Found 0 widgets with type "FilledButton"
        that are ancestors of widgets with text "Войти через RouterAI": []>
```
Все предшествующие проверки карточки RouterAI (имя, «Не подключено»,
«OAuth 2.0 PKCE», «Статус», «Ключ») в обоих тестах проходят — карточка
в дереве и отрисована. Не находится только FilledButton с надписью
«Войти через RouterAI».

## Причина — хрупкий finder в тесте, НЕ продакшен

- В бою кнопка входа создаётся через `FilledButton.icon(...)`.
- Flutter 3.35.7 (ровно тег CI, `packages/flutter/lib/src/material/filled_button.dart`):
  `factory FilledButton.icon(...)` возвращает `_FilledButtonWithIcon`,
  а `class _FilledButtonWithIcon extends FilledButton` — приватный
  подкласс с другим runtimeType.
- `find.byType(FilledButton)` сравнивает runtimeType ТОЧНО
  (док: «This does not do subclass tests»), а `find.widgetWithText`
  построен на `find.ancestor(of: find.text(...), matching: find.byType(...))`.
  Поэтому .icon-кнопка не матчится никогда: «Found 0 widgets with
  type FilledButton» — поведение finder-а, а не отсутствие кнопки.
- Проверка «Войти через Polza» (полностью аналогичная) упала бы так же,
  если бы тест добирался до неё — она переведена на тот же фикс.

Heal2-гипотеза (нужен отдельный файл/другой тест) не подтвердилась —
лог указывает только на эти два expect.

## Что изменено (по слоям)

- Продакшен: НЕ тронут вообще. Кнопки входа — рабочие FilledButton.icon,
  их `onPressed` привязан к обработчикам auth-сервисов; дизайн L9
  (заголовки-разделители, бейджи, инфобоксы, mounted-фикс из heal1)
  сохранён как есть.
- `test/l9_settings_sections_test.dart`:
  - добавлен helper `filledButtonWithText(String)` =
    `find.ancestor(of: find.text(...), matching: find.byWidgetPredicate((w) => w is FilledButton))` —
    матчит и FilledButton, и подкласс _FilledButtonWithIcon;
  - оба падающих expect (RouterAI) и обе проверки Polza переведены на
    этот helper. Строгость НЕ снижена: по-прежнему требуется РОВНО одна
    FilledButton с нужной надписью, а `tester.widget<FilledButton>(...)`
    по-прежнему валидирует тип и проверяет `onPressed != null`
    (каст `is FilledButton` валиден для подкласса);
  - тест не ослаблялся, acceptance-проверки (карточка показывает имя/
    статус/действия; кнопки входа включены и на месте после rebuild)
    сохранены дословно по смыслу и полноте.

## Как проверить живым тестом

1. `flutter test test/l9_settings_sections_test.dart` — все 3 теста:
   L9-T-SECTIONS, L9-T-OAUTH-CARD, L9-T-ACTIONS-KEPT.
2. Ожидаемо зелёные: OAUTH-CARD находит ровно одну FilledButton с
   надписью «Войти через RouterAI» внутри routerai_auth_card;
   ACTIONS-KEPT дополнительно проверяет `onPressed != null` у RouterAI
   и Polza кнопок и их живость после rebuild (прокрутки).
3. Полный шаг Run tests в CI (`flutter test --reporter expanded`)
   должен пройти: правка изолирована в тестовом файле, остальные
   250 тестов не затронуты.
