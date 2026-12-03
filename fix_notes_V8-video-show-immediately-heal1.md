НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL V8-video-show-immediately-heal1 — минимальный фикс строго по логу шага
«Analyze Code» (CI run 47137681016). Все замечания — в одном тестовом файле
`test/v8_video_show_immediately_test.dart`; lib-файлы анализатор не задел.

1) 2 × error `argument_type_not_assignable` (183:42 и 359:44):
   `SharedPreferences.setMockInitialValues(<String, dynamic>{})` —
   сигнатура метода принимает `Map<String, Object>`. Литерал заменён
   на `<String, Object>{}` в обоих местах (`_startExecutorTest`
   и последний тест). Семантика не меняется — пустой мок.

2) warning `unused_field` (160:40, `_EventCollector._sub`):
   подписка удерживается намеренно — она не даёт одноразовому потоку
   `executor.run(...)` быть собранным GC до завершения теста
   (Completer'ы ссылаются на события, но не на подписку). Точечный
   `// ignore: unused_field` над объявлением + поясняющий комментарий.
   Поведение не изменено, удаление поля создало бы риск преждевременной
   collection потока.

3) info `unnecessary_import` (20:8, `dart:typed_data`):
   `Uint8List` в тесте используется, но уже экспортируется через
   `package:flutter/services.dart` — импорт `dart:typed_data` удалён
   (правило импортов проекта). Использование `Uint8List` сохранено.

4) info `prefer_const_constructors` (в этом и в i2-тесте) НЕ тронуты:
   запуск анализа — `flutter analyze --no-fatal-infos`, инфо-замечания
   сборку не валят; правка была бы за пределами минимального HEAL-фикса.

Остальные файлы коммита 97c04c0 (async_job_executor.dart, generation_event.dart,
chat_screen.dart) анализатором не задеты — не возвращались.
