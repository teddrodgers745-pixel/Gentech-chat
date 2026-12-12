НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## A2-9-fix — причина бага, изменения, проверка

**Упавший тест:** `A2-9-T-SWITCH` (`test/a2_9_params_fixes_test.dart:116`) — `Expected: false`, `Actual: <true>` на `translated.containsKey('aspect_ratio')`.

**Причина.** Корень — в ТЕСТЕ, а не в продакшене. `setUp` вызывает `debugResetPublishedParams()`, который обнуляет `_lastConnectionId = null`. Тест A2-9-T-SWITCH публикует спецификацию модели Б (`['1:1', '4:3']`) под подключением 'polza' через `debugPublishFor('polza', ...)`, но не вызывает `debugSetConnectionId('polza')` — это делает только соседний тест A2-9-T-CONN. В итоге `mergedParamsFor` ищет в кэше с префиксом `__none__\u001F`, промахивается, `spec = null`, и `translateWithCatalog` уходит в ветку «без каталога», где ручное значение '16:9' честно проходит в тело. Продакшен-гварды (`contains` в трансляторе) написаны правильно — именно поэтому предыдущие хилы, правившие продакшен, проблему не закрывали.

**Что изменено.** Единственная правка — `test/a2_9_params_fixes_test.dart`: в тесте A2-9-T-SWITCH сразу после `debugPublishFor(...)` добавлена строка `ActiveModelController.debugSetConnectionId('polza');` с поясняющим комментарием. Продакшен (`parameter_translator.dart`, `active_model_controller.dart`) не тронут; GIF-тесты (:61, :86), которые проходят через тот же fallback pass-through, намеренно не тронуты (минимальный скоуп). Примечание: в присланном тексте `parameter_translator.dart` есть артефакт пересылки в `toVideoBody` (строка вида `out['ParamKeys.seed] = seedChoice;`); в репозитории на HEAD 82c41ad строка синтаксически корректна — иначе шаг «Analyze Code» падал бы, а он зелёный, поэтому файл не возвращался и не менялся.

**Как проверить живым тестом.** `flutter test test/a2_9_params_fixes_test.dart` — ожидание: 8 тестов зелёные, в A2-9-T-SWITCH `translated.containsKey('aspect_ratio') == false` для '16:9' (ключ отброшен каталогом модели Б) и `ok['aspect_ratio'] == '4:3'` для валидного значения. Далее CI: шаг 9 «Analyze Code» — success, шаг 10 «Run tests» — ЗЕЛЁНЫЙ (+288 -0), шаг 12 «Run flutter build apk --release» — success.
