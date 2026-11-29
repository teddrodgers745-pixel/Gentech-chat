НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# H3-reasoning-catalog: reasoning только из каталога, без усечения до 2 уровней, точная передача effort

## Причина бага (по разбору Аргона 4 + живым тестам)
1. **UI (главная причина «2 уровней»)**: капсула «Мышление» в `TextChatInput._cycleLevel` при наличии `onCycleReasoning` делегировала тап во внешний бинарный колбэк (int reasoningLevel 0/1 из chat_screen/AdaptiveChatInputBar) — цикл из 2 состояний усекал каталог до Off/High.
2. **Контроллер**: `ActiveModelController._resolve` стартовал с `reasoningLevels = ['off']`, дефолтного набора `_baseReasoningLevels = ['off','low','medium','high']`, дополнял уровни одиночным `default_effort` и при `levels.isEmpty` возвращал `'off'` вместо `''`.
3. **Парсер**: `PolzaParser.parseReasoning` создавал список из одного `default_effort`, когда каталог уровней не перечислил; `_parseReasoning` в `provider_catalog_service` для `reasoning:true` без списка возвращал `CatalogReasoning` с пустым списком (не null/unknown).
4. **Запрос**: `ChatService._buildReasoningPayload` для mandatory-моделей при `off/none` опускал блок `reasoning` целиком — у провайдера срабатывало поведение по умолчанию (reasoning_tokens = 0, что подтверждено разборами Argon).
5. **Кэш**: дисковый кэш каталога с версией схемы 2 мог отдавать уровни, записанные до фикса R4.

## Что изменено по слоям

### 1. Catalog & Controller
- `polza_parser.dart`: удалены константы-ловушки `defaultReasoningLevels` и `supportedParamsReasoningLevels`; удалён блок «только default_effort → список из одного уровня». Если `efforts.isEmpty` — всегда `(null, ...)`: `reasoning:true` без списка и «только дефолт» = уровни неизвестны/отсутствуют. Порядок перечисленных уровней сохраняется как есть (normalizeReasoningLevels, без сортировки, без none→off).
- `provider_catalog_service.dart`: `_parseReasoning` приведён к тому же правилу (map без supported_efforts, маркер `reasoning:true`, только имя параметра в supported_parameters → `(null, true)`); **версия схемы кэша поднята 2 → 3** — старые файлы кэша (до R4/H3) удаляются при чтении, уровни перечитываются из свежего каталога.
- `active_model_controller.dart`: удалён `_baseReasoningLevels`; стартовые значения `supportsReasoning=false`, `reasoningLevels=const []`, `reasoningDefault=''`. Каталог дал непустой levels (после удаления none/off при mandatory) → `supportsReasoning=true`, `reasoningLevels=levels` в порядке каталога, `reasoningDefault` = default_effort, если он входит в levels (иначе `levels.first`). `_resolveReasoningLevel`: `levels.isEmpty → ''`; сохранённый per-model уровень и default_effort проверяются на вхождение в levels регистронезависимо, возвращается каноническая строка; `'off'` больше никогда не возвращается. `settings.applyReasoningLevel(resolvedReasoningLevel)` вызывается ВСЕГДА (включая пустой) — при переключении на модель без reasoning активный уровень сбрасывается в `''`.
- `app_state.dart`: `reasoningLevel` по умолчанию `''` (и fallback в load); `applyReasoningLevel('')` теперь легален — сбрасывает уровень и уходит в `GenerationRequest.reasoningEffort = null`.

### 2. UI капсулы и шторки
- `text_chat_input.dart`: тап по капсуле больше НЕ делегирует бинарному `onCycleReasoning` — циклит ровно по `capabilities.reasoningLevels` (List<String>, порядок каталога) и сохраняет значение КАК ЕСТЬ (`'none'` не превращается в `'off'`, шторка получает levels напрямую). `formatReasoningLabel`: `none→None` (никогда не 'Off'), `xhigh→XHigh`, `max→Max`. Если `reasoningLevels.isEmpty` — капсула ОСТАЁТСЯ видимой как DISABLED, тап показывает уведомление «У этой модели нет уровней мышления», шторка не открывается. Интовый `reasoningLevel` и `onCycleReasoning` оставлены в API как устаревшие (не используются) — вызовы из chat_screen не ломаются.
- `reasoning_sheet.dart`: исправлено неверное описание для `'off'` в `_describe` (прежде «в запрос уходит none» — неверно: при 'off' блок reasoning не добавляется вовсе; теперь «Размышления выключены»).
- `reasoning_mapper.dart`: `mapToApi` больше не нормализует усилия (убрано low→medium, xhigh/max→high) — уровень уходит как есть, усечение запрещено.

### 3. Request & Executor
- `chat_service.dart`: новый статический прок `reasoningDefaultProbe` (подключается контроллером вместе с mandatoryProbe). `_buildReasoningPayload`: модель без reasoning/пустой уровень/`off` → ключ `"reasoning"` в тело POST не добавляется; `'none'` для Polza при `mandatory:false` → `{"reasoning":{"effort":"none"}}` (доки Polza: без блока сработает дефолт модели — «выключить» можно только явным none); `mandatory:true` → при null/none/off/пустом подставляется `reasoningDefault` из каталога, блок reasoning уходит ВСЕГДА с валидным уровнем; валидный уровень уходит как есть (`{"reasoning":{"effort":"<level>"}}` для Polza).
- Тест `provider_catalog_parser_test.dart` исправлен ЯВНО: новое ожидание для `reasoning:true` без списка — `entry.reasoning == isNull`, `entry.reasoningUnknown == isTrue` (решение: правило «только каталог» — отсутствующий перечень = уровней нет, капсула DISABLED; прежнее ожидание «reasoning не-null с пустым списком» противоречило правилу). Добавлен тест T-H3-PARSER-SIX-LEVELS: 6 уровней каталога (max, xhigh, high, medium, low, none) сохраняются в исходном порядке без сортировки/усечения.

## Как проверить живым тестом (приёмка)
- **H3-T-LUNA-SIX**: выбрать `openai/gpt-6-luna` → капсула ACTIVE с подписью «Medium» (лог `[caps] ... resolved=medium`); долгий тап → шторка с ровно 6 позициями Max, XHigh, High, Medium, Low, None.
- **H3-T-LUNA-POST**: выбрать в шторке XHigh → отправить сообщение → в логе/прокси тело POST содержит `{"reasoning":{"effort":"xhigh"}}`; выбрать None → `{"reasoning":{"effort":"none"}}`.
- **H3-T-NO-LEVELS**: выбрать `openai/gpt-6-luna-decisions` (или модель с reasoning:true без списка) → капсула серая DISABLED; тап → уведомление «У этой модели нет уровней мышления»; отправить сообщение → в теле POST ключа `reasoning` нет.
- **H3-T-MANDATORY**: выбрать `google/gemini-4-argon` → капсула ACTIVE (High, Medium, Low), выбран Medium; отправить сразу → в теле POST `{"reasoning":{"effort":"medium"}}`.
- **H3-T-PARSER**: `flutter test test/provider_catalog_parser_test.dart` — покрыты 6 уровней в исходном порядке и reasoning:true без списка (null + unknown).

## Примечание
`ChatService._buildReasoningPayload` при НЕЗАДАННЫХ проках сохраняет прежнее поведение (off/none → none для Polza, {} для остальных), поэтому существующие тесты, не подключающие `reasoningDefaultProbe`, продолжают проходить; подстановка default_effort для mandatory активируется автоматически контроллером в рантайме. Если `test/chat_service_reasoning_test.dart` содержит кейс «mandatory + off → пустой payload» с подключённым mandatoryProbe — его ожидание нужно дополнить кейсом с заданным `reasoningDefaultProbe` (подстановка дефолта), сам фикс этому не противоречит.
