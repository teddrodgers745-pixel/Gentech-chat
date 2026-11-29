НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

1. **Tool Calling сломан finish_reason.** `ChatService.incompleteReasonOf` возвращал ошибку при любом `finish_reason != 'stop'`, включая стандартный `'tool_calls'`/`'function_call'`. Поскольку непустой `incompleteReason` в `sendMessage` бросает `ChatServiceException` ДО проверки `res.toolCalls.isEmpty`, любой ответ модели с вызовом инструмента падал в карточку ошибки «...finish_reason «tool_calls»» — tool calls не исполнялись никогда.
2. **Vision=false у всех моделей Polza.** `PolzaParser.parseEntry` не читал `architecture.input_modalities` (схема PublicModelPresenter → ModelArchitecturePresenter, api-reference/models/list.md) — `CatalogEntry.modalities` всегда пуст, `ActiveModelController._resolve` давал `vision == false` даже у GPT-4o/Claude/Gemini.
3. **supportsTools недооценён.** Проверялся только по `supported_parameters.contains('tools')`, без `top_provider.capabilities.tools.status == 'supported'` (TopProviderPresenter).
4. **providers/capabilities не приходили.** `ProviderCatalogService._download` запрашивал `$base/models` без `?include_providers=true&include_capabilities=true`, поэтому `top_provider.capabilities` в ответе вообще отсутствовал.
5. **Проба поиска ложно «unsupported».** `probeWebSearchSupport` всегда слал `{'type': 'web_search'}`, а документированное имя серверного инструмента Polza — `polza:web_search` → 400 → ложный unsupported.

## Что изменено по слоям

**UI (без изменений кода):** капсула/иконка изображений активируется сама — `AdaptiveChatInputBar`/`TextChatInput` читают `vision` из `ActiveModelController`, который уже считает `entry.modalities.any((m) => m.toLowerCase() == 'image')`; теперь `modalities` реально заполняется из каталога. `ToolCallStarted`/`ToolCallFinished` уже рендерятся (`tool_call_card.dart`); фикс убирает ложное исключение до их генерации.

**State/Service:**
- `lib/services/chat_service.dart` — `incompleteReasonOf`: `'stop'`, `'tool_calls'`, `'function_call'` считаются полным завершением раунда; `'length'`, `'content_filter'` и оборванный поток — по-прежнему ошибка. После фикса `sendMessage` исполняет tool calls и добавляет `role: 'tool'` в историю.
- `lib/services/search_probe.dart` — для `*.polza.ai` проба шлёт `{'type': 'polza:web_search'}`, для остальных — `web_search`.

**Storage/Serialization (парсеры каталога):**
- `lib/core/catalog/parsing/polza_parser.dart` — `modalities` из `architecture.input_modalities` (фоллбэк: корневые `input_modalities`, `modalities`), передаётся в `CatalogEntry`; `supportsTools = true` при `capabilities.tools.status == 'supported'`.
- `lib/core/catalog/provider_catalog_service.dart` — тот же разбор `modalities` (и тот же tools-capability апгрейд) в универсальном `parseEntry` (fallback-путь); `_download` добавляет `?include_providers=true&include_capabilities=true` (существующие query-параметры сохраняются); `_cacheSchemaVersion` 3 → 4 — старый дисковый кэш с пустыми `modalities` инвалидируется и перечитывается из свежего каталога.

## Живая проверка

| ID | Как проверить |
|---|---|
| A5-1-T-TOOL-CALLS | Мок POST /v1/chat/completions с `finish_reason: "tool_calls"` + массивом `tool_calls`: `ChatService.incompleteReasonOf(sawDone: true, finishReason: 'tool_calls') == ''`; раунд `sendMessage` не бросает `ChatServiceException`, исполняет вызов и пишет `{'role': 'tool', 'tool_call_id': ..., 'content': ...}`. |
| A5-1-T-LENGTH | `incompleteReasonOf(sawDone: true, finishReason: 'length')` возвращает непустую строку, содержащую «finish_reason «length»». |
| A5-1-T-VISION | Запись с `"architecture": {"input_modalities": ["text","image"], "output_modalities": ["text"]}` через `PolzaParser.parseEntry` → `entry.modalities == ['text','image']`; в `ActiveModelController` для этой модели `current.vision == true`. |
| A5-1-T-PROBE | `probeWebSearchSupport(baseUrl: 'https://polza.ai/api/v1', ...)` отправляет тело с `tools: [{'type': 'polza:web_search'}]` (проверяется мок-клиентом/перехватом http). |

Дополнительно руками: Settings → синк каталога Polza → в панели ввода для GPT-4o/Gemini капсула скрепки активна; чат с инструментом больше не падает с «finish_reason «tool_calls»».
