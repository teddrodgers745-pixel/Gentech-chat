НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL L7-composer-chips-icons-heal1 (лог CI run 47947850363, шаг 9 Analyze Code).

Анализатор указал РОВНО две фатальные проблемы, обе — в test/l7_composer_chips_icons_test.dart (продакшен не тронут):

1) error missing_required_argument (35:10): конструктор ActiveModelCapabilities требует именованный параметр `normalizedId` (его читают adaptive_chat_input_bar.dart и тест), а тестовый хелпер `_videoCapsWithManyChips()` его не передавал. Добавлен `normalizedId: 'polza/test-video-model'` — то же значение, что и modelId этого фейкового хелпера; проверяемое поведение (капы высоты, прокрутка, размеры иконок) не менялось.

2) warning unnecessary_non_null_assertion (151:27): `field.focusNode!.hasFocus` — во Флаттере 3.35 геттер EditableText.focusNode НЕ nullable, `!` не имеет эффекта и является фатальным warning'ом при `flutter analyze --no-fatal-infos` (инфо-level замечания — prefer_const_constructors/withOpacity — не фатальны и не трогались по правилу минимального фикса). `!` снят.

Остальные 29 замечаний — info (`--no-fatal-infos`), в предыдущих зелёных сборках присутствовали, поведение не меняли.
