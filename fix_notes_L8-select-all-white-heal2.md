НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## L8-select-all-white-heal2 — фикс падения Run tests (CI run 48158060228, шаг 10)

Ошибка (единственная из секции «КЛЮЧЕВЫЕ ОШИБКИ ИЗ ЛОГА»):

```
Expected: exactly one matching candidate
  Actual: _DescendantWidgetFinder:<Found 5 widgets with widget matching predicate
  descending from widgets with type "MessageView": [DefaultSelectionStyle ×5]>
```

### Причина
После продакшен-фикса L8 поддерево `MessageView` в рантайме содержит НЕСКОЛЬКО экземпляров
`DefaultSelectionStyle` (на CI — пять): внешний — обёртка, введённая фиксом
(`MessageView.build` оборачивает тело сообщения), остальные добавляют вложенные виджеты.
Ожидание теста `findsOneWidget` не учитывает это и падает, хотя сам фикс корректен и
проверяемое поведение выполнено.

### Правка (только тест, продакшен не тронут)
- `expect(styleFinder, findsOneWidget, ...)` → `expect(styleFinder, findsWidgets, ...)`
  — проверяется НАЛИЧИЕ явного стиля в поддереве сообщения.
- `tester.widget<DefaultSelectionStyle>(styleFinder)` →
  `tester.widgetList<DefaultSelectionStyle>(styleFinder).first` — проверяемым виджетом
  берётся внешний по обходу экземпляр: именно он задан фиксом (MessageView.build
  оборачивает тело, всё остальное — его потомки), поэтому проверки цвета
  (отличен от системного дефолта, не белый, альфа ≤ 0.25) проверяют именно стиль фикса.

Контракт L8-T-REPRO сохранён: до фикса в поддереве `MessageView` экземпляров
`DefaultSelectionStyle` нет (0 найдено) — тест по-прежнему падает до фикса.

Замечание по «-2» в счётчике: лог показывает два идентичных блока исключения с одной и той
же трассой на строку 131 (`main.<anonymous closure>` — первый expect L8-T-REPRO) — второй
падающий тест в присланной части лога не виден. Если после этой правки сборка упадёт снова
на ДРУГОМ тесте — прислать полный лог упавшего шага без вырезаний.
