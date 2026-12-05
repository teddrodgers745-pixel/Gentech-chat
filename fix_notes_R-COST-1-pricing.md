НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL2 (лог CI run 47574518509, шаг Analyze Code): сборка падала только на
5 фатальных warning'ов `unnecessary_non_null_assertion` в
test/r_cost_1_routerai_pricing_test.dart (142:15, 143:15, 151:15, 152:15, 153:15).

Причина: flow analysis Dart моделирует `c!` как проверку null с throw и
после ПЕРВОГО `c!` продвигает локальную переменную `c` (тип `MessageCost?`)
к не-nullable. Повторные `!` на уже продвинутой переменной — warning
«The '!' will have no effect because the receiver can't be null», фатальный
в `flutter analyze --no-fatal-infos`.

Правка (минимальная, только по логу):
- сняты лишние `!` в строках 142, 143 (тест «фактическая стоимость из usage»)
  и 151, 152, 153 (тест «пустая валюта НЕ считается долларом»);
- первые `c!` в каждом тесте (`c!.cost`, `c!.currency`) СОХРАНЕНЫ — именно
  они продвигают переменную, без них обращения стали бы ошибкой
  «nullable receiver»; проверки тестов не изменены;
- шапка файла дополнена заметкой heal2, исправляющей неверный вывод heal1
  о том, что `!` не продвигает переменную (лог CI доказывает обратное).

Другие файлы НЕ изменялись:
- lib/core/models/cost_estimate.dart — warning invalid_null_aware_operator
  268:30 из предыдущего лога в текущем запуске ОТСУТСТВУЕТ: правка
  f2dbf7d (`media['resolution_default']` после `if (media == null) return null;`,
  где `media` продвинут к не-nullable) уже корректна;
- 13 info `prefer_const_constructors` в test/i2_image_restore_chat_test.dart и
  test/v8_video_show_immediately_test.dart — нефатальны при
  `flutter analyze --no-fatal-infos` (exit code определяется warning'ами),
  не тронуты по правилу минимального HEAL.
