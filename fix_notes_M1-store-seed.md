НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
`UserParamOverrideStore.save()` (lib/core/generation/user_param_override_store.dart) строил копию `ModelParameters` попольно и НЕ передавал в неё `seed` и `type`. В SharedPreferences писался JSON без ключей 'seed'/'type' (toJson пишет их только `if != null`), поэтому `load()` → `ModelParameters.fromJson` возвращал `seed == null` — тест M1-T-SEED-SAVE падал на строке 241 `expect(loaded?.seed, 12345)`. Это продакшен-баг: seed, заданный в листе, не переживал round-trip через хранилище.

## Что изменено (единственный файл)
- `lib/core/generation/user_param_override_store.dart`, метод `save()`: в копию добавлены `seed: params.seed` и `type: params.type`.

Проверка «тем же взглядом» по остальным полям класса `ModelParameters` (param_spec.dart): aspectRatios, durations, resolutions, sizes, qualities, constraints — копировались; confidence/isUserDefined — намеренно перезаписываются как 'user'/true (это семантика override, не потеря); единственные потерянные поля — `seed` и `type` (один класс бага), оба добавлены одной правкой.

## Что НЕ тронуто
- `param_spec.dart` (ModelParameters, toJson:160/fromJson:195 — seed уже учтён), `generation_schema.dart` (ParamKeys), `manual_params_sheet.dart`, тест `m1_manual_params_seed_test.dart`. Переход на copyWith/рефлексию не выполнялся — минимальная точечная правка.

## Как проверить живым тестом
`flutter test test/m1_manual_params_seed_test.dart`:
- M1-T-SEED-SAVE: после `_save()` шторки res?.seed == 12345 (уже проходило), затем `store.save()` → `store.load()` → `loaded?.seed == 12345` (раньше падало здесь; JSON в SharedPreferences теперь содержит ключ 'seed'). Legacy-проверка (строки 243–247: fromJson(toJson()) без seed → seed isNull) остаётся зелёной — fromJson терпим к отсутствию ключа.
- Ожидается: все 6 тестов файла зелёные; остальные 121 тест не затронуты (изменён только store).
