```markdown
НЕДОСТАЮЩИЕ ФАЙЛЫ: lib/core/generation/audio_executors.dart

## Причина бага
CostEstimator считал тир валидным только при явном поле `currency` и не
допускал ключ `variant`, которого нет в allowed-списке `_parseTier`.
Каталог RouterAI хранит медиа-цены как массивы `image_pricing`/
`video_pricing` (`{unit, variant, price}`, без `currency`, с вариантами
null/"2k"/"4k"), а плоские `pricing.image_output`/`pricing.seconds` — с
единицами из `pricing_units` ("token"/"megapixel" против "image"/"second").
В итоге `estimate()` всегда возвращал unknown для RouterAI, а без gate
по pricing_units появился бы риск ложной оценки «0,00325 ₽ за картинку»
там, где цена за токен.

## Что изменено
- **State-Service (cost_estimate.dart)**: (а) новый приоритетный путь
  `_estimateRouterAiMedia` — тиры из `mediaParams['image_pricing_raw']`/
  `['video_pricing_raw']`, валюта по умолчанию 'RUB'; variant: null —
  базовый тариф (совпадает при отсутствии выбора и при '1K'), строковый
  вариант — точное регистронезависимое совпадение с выбранным
  разрешением; неоднозначность — честный unknown; тиры с единицей
  'token'/'megapixel' отбрасываются (видео per-token, например
  seedance-2.0, не даёт ложной оценки «за секунду»), при пустом
  результате — откат к общему пути. (б) В `_parseTier` добавлен
  'variant' в allowed и трактуется как условие-разрешение (null — база).
  (в) Gate `_estimateFlatMediaPrice`: `pricing.image_output` —
  фиксированная цена ТОЛЬКО при `pricing_units['image_output']=='image'`
  (иначе unknown, поведение без pricing_units не менялось);
  `pricing.seconds` при `pricing_units['seconds']=='second'` умножается
  на durationSeconds — «от ≈ X ₽ за запрос»; смешение текстовых и
  медиа-цен — unknown. `_formatMoney` для сумм ≥ 0,01 округляет
  отображение до копеек (фактическая стоимость в MessageCost сохраняет
  полную точность) — иначе живые 14.0909158 ₽ не дают «14,09 ₽».
- **message_part.dart**: `MessageCost.fromUsage` НЕ переписан (evidence
  п.3); добавлен обратный-совместимый именованный параметр
  `providerCurrency` — фиксация RUB для ответов routerai.ru, применяется
  только когда в usage нет ни cost_rub, ни currency. Рендер пустой валюты
  проверен тестом: пустая валюта не считается долларом.
- **UI (error_bubble.dart)**: причина провайдера (GenError.details)
  показывается как есть, fallback — на `error.message`; добавлена
  подсказка `_hint` для 400 (@-дублирование провайдера, background
  transparent+JPEG, референсы >40 Мп, смешение frame_images/
  input_references), 402 (исчерпание лимита OAuth-ключа RouterAI), 403
  (запрет веб-поиска политиками команды), 404 (отсеяны фильтрами
  only/ignore) и 503 (flex / клонирование голоса).
- **Storage (routerai_parser.dart)**: изменений не требуется —
  `pricing_units`, `image_pricing_raw`, `video_pricing_raw` УЖЕ
  сохраняются в `mediaParams` (сделано на R-CAT-1) и переживают дисковый
  кэш catalog_routerai_*.json.
- **gen_error_mapper.dart**: изменений не требуется — 400→BadRequest/
  ContentFiltered, 402→InsufficientFunds, 403→AuthError, 404→
  ModelNotFoundError, 503→ServerError, details провайдера проходят до UI.

## Живой каталог (проверено web_fetch 2026-12, GET https://routerai.ru/api/v1/models)
- sourceful/riverflow-v2.5-pro: image_pricing variant null → 14.0909158,
  "2k" → 16.258749, "4k" → 18.4265822 (₽) — цифры Аргона подтверждены;
- recraft/recraft-v4-vector: pricing.image_output 8.6713328 при
  pricing_units.image_output == "image" — фиксированная цена допустима;
- openai/gpt-image-2 (цена 0.00325 из таблицы приёмки): единица 'token' —
  значение 0.0032517498 подтверждено в живом каталоге как цена за токен
  (то же у google/gemini-2.5-flash-image);
- kwaivgi/kling-v4.0: «Секунда видео: от 17 ₽» (сайт каталога) —
  подтверждает формат «от ≈ X ₽ за запрос».

## Оставшийся пункт (нужен файл)
Добор фактической стоимости для `/v1/audio/speech` (заголовок
X-Generation-Id → GET /api/v1/generation?id=<id> → data.total_cost, ₽)
должен жить в AudioSpeechExecutor — единственном месте, где доступен
заголовок ответа. Файл `lib/core/generation/audio_executors.dart` не
прислал — без него задача по этому подпункту физически невыполнима,
цепочка по протоколу останавливается до его предоставления. Прочее
выполнено полностью.

## Как проверить живым тестом
`flutter test test/r_cost_1_routerai_pricing_test.dart --reporter expanded`
— R-COST-1-T-TIERS (1K/2K/4K → «≈ 14,09/16,26/18,43 ₽ за изображение»,
RUB), R-COST-1-T-TOKEN-UNIT (нет ложной оценки до запроса; фактическая
«3,4 ₽» без умножения на курс; префикс «≈» добавляется UI-слоем
оценки), R-COST-1-T-VIDEO, R-COST-1-T-HINT (виджет-тесты подсказок).
Примечание: для передачи `providerCurrency` в боевом рендере нужен
вызов в chat_service/message_view (файлы вне области задачи, параметр
обратно-совместим, приёмочные тесты используют его напрямую).
```
