НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

CostEstimator был написан под абстрактную схему цен и не понимал `ModelPricingPresenter` каталога Polza:
1. При наличии ОБОИХ блоков цен (`model_pricing_raw` + `top_provider_pricing_raw`, которые catalog_parsing сохраняет всегда) — `estimate` безусловно возвращал `CostEstimate.unknown`.
2. Ключ цены `cost_rub` не распознавался (только `price`/`amount`/`cost`).
3. `conditions` в Polza — список строк `key=value` (`["image_resolution=1K"]`), а оценщик требовал `Map`.
4. Требовалось явное поле `currency` в каждом тире, хотя у Polza медиа-цены — рубли и поле не передаётся.
5. Вложенный список `tiers` на верхнем уровне `pricing` вообще не разбирался.

Итог: бейдж предварительной оценки стоимости для Polza никогда не показывал цену.

## Что изменено (lib/core/models/cost_estimate.dart, точечно, другие файлы не тронуты)

- `estimate`: при обоих блоках цен выбирается `providerPrices ?? modelPrices` (top_provider — основной источник цены в `PublicModelPresenter`) вместо безусловного `unknown`.
- `_collectTiers`: добавлена ветка `map['tiers'] is List` — рекурсивный сбор тиров с наследованием `unit`/`unitParam`/`currency` с верхнего уровня `pricing`; добавлены параметры `inheritedUnit`/`inheritedCurrency`.
- `_parseTier`: поддержан ключ `cost_rub` (валюта RUB по умолчанию, если `currency` не указан); `conditions` в виде `List<String> "key=value"` конвертируется в карту перед валидацией (неизвестные ключи условий, как и раньше, делают оценку unknown — консервативный контракт сохранён); унаследованные unit/currency учитываются, конфликт собственных и унаследованных значений — invalid.
- `estimate`: если `resolution` не передан, используется `mediaParams['resolution_default']` (каталог-дефолт, сохраняемый `catalog_parsing.dart`), чтобы бейдж работал и при дефолтных параметрах.
- Вспомогательный `_unitParamUnit` вынесен; форматирование и `_formatMoney` не менялись (`7.0 RUB` → `≈ 7 ₽ за изображение`).
- Импорты не изменились (существующий `// ignore: unused_import` сохранён).

## Проверка живым тестом

Добавить в `test/r4_honest_cost_estimator_test.dart` (или отдельный файл) два случая приёмки:
- A5-4-T-IMAGE-TIER: `CostEstimator.estimate(modelId: 'seedream-3', providerPricingRaw: {"unit": "image", "tiers": [{"conditions": ["image_resolution=1K"], "cost_rub": "3.50"}, {"conditions": ["image_resolution=2K"], "cost_rub": "7.00"}]}, resolution: '2K')` → `isKnown`, `estimatedUsd == 7.0`, `currency == 'RUB'`, `formatted == '≈ 7 ₽ за изображение'`.
- A5-4-T-VIDEO-TIER: `CostEstimator.estimate(modelId: 'wan-2.6', providerPricingRaw: {"unit": "second", "tiers": [{"conditions": ["resolution=720p"], "cost_rub": "5.00"}]}, resolution: '720p', durationSeconds: 10)` → `isKnown`, `estimatedUsd == 50.0`, `currency == 'RUB'`, `formatted == '≈ 50 ₽ за запрос'`.

Полный трассируемый путь UI: `cost_estimate_badge.dart` → `CostEstimator.estimate` (mediaParams из `CatalogEntry.mediaParams` через `ActiveModelController`) → бейдж `≈ X ₽ за изображение/запрос` перед отправкой; сериализация/кэш (`top_provider_pricing_raw`, `pricing_tiers`) не менялись, потребители нового поведения — только бейдж, остальные потребители `CostEstimate.unknown` сохраняют прежнюю семантику (консервативный контракт: неизвестные условия по-прежнему дают unknown).
