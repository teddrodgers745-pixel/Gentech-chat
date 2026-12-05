НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL по логу CI run 47574245570 (шаг Analyze Code), коммит 5b580d7 (R-COST-1-pricing).

1) warning invalid_null_aware_operator — lib/core/models/cost_estimate.dart:268:30.
   Внутри `_estimateRouterAiMedia` после `if (media == null) return null;` локальная
   переменная media продвинута в non-null, поэтому `media?['resolution_default']`
   — лишний null-aware оператор. Заменено на `media['resolution_default']`.
   Другие обращения `media?[...]` в методе `estimate` НЕ тронуты (там media остаётся
   nullable — предупреждений по ним нет). Остальной файл без изменений.

2) error missing_identifier — test/r_cost_1_routerai_pricing_test.dart:134:68.
   В описании теста `'(рендер без символа $)'` символ `$` внутри одинарной строки
   запускал строковую интерполяцию: после `$` парсер ждал идентификатор, а встретил
   `)`. Экранировано в `\$`. Формат проверок не менялся (`contains(r'$')` — raw-строка,
   не задета).

3) Вытекающие ошибки компиляции того же теста (минимальные правки, без изменения
   поведения): синтаксическая ошибка на строке 134 подавляла семантический анализ
   файла, поэтому анализатор их ещё не показал. `c` имеет тип `MessageCost?`
   (fromUsage возвращает nullable), а обращения `c.currency` / `c.symbol` /
   `c.formatted` шли без `!` — оператор `!` НЕ продвигает переменную, значит
   после устранения п.2 эти строки дали бы ошибку «The property ... can't be
   unconditionally accessed because the receiver can be 'null'». К каждому
   обращению добавлен `!` (`c!.currency`, `c!.symbol`, `c!.formatted`). Сами
   ожидания и типы не изменены.

4) Инфо-замечания prefer_const_constructors (test/i2_image_restore_chat_test.dart,
   test/v8_video_show_immediately_test.dart) НЕ тронуты: уровень info, шаг запускается
   с `--no-fatal-infos`, к падению не относится; эти файлы в коммите 5b580d7 не
   менялись (замечания были и в ранее зелёных сборках). Согласно правилу HEAL —
   минимальный фикс строго по фатальным пунктам лога (error + warning).
