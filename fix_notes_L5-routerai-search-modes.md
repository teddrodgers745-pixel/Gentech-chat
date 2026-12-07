НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## L5-routerai-search-modes

### Диагноз (сделан ПЕРВЫМ, шаг L5-DIAG: путь tool-call + парсер источников по докам RouterAI)
Доки RouterAI получены живым web_fetch: `routerai.ru/docs/guides/overview/plugins/web-search`.

1. **Провайдер-поиск «молча ничего»** — парсер источников НЕ виноват: `SearchSourceParser.extractFromMap` корректно разбирает документированные `annotations[].url_citation`. Инструмент `routerai:web_search` тоже уходил в `tools`. Корень: **без `parameters` RouterAI применяет движок по умолчанию `native`** — «нативный поиск через инструменты провайдера модели (Anthropic, OpenAI, Perplexity, xAI)». У модели, чей провайдер нативный веб-поиск не поддерживает, поиск выполняется... никак: RouterAI отвечает 200 без аннотаций и без ошибки → «внешне штатно, результата нет» (живой тест пользователя).
2. **Нативный режим у haiku 5.5** — гейтинг отката `native → provider` был только для Polza (`effectiveSearchMode` проверял `_isPolza`), а ветка `SearchMode.native` на RouterAI вообще ничего не отправляла в тело — поиск не выполнялся молча, но UI режим предлагал.

### Что изменено по слоям
- **`lib/services/chat_service.dart`** (State/Service):
  - `effectiveSearchMode`: единое правило отката «нативный → провайдер» для Polza И RouterAI (модель без нативного поиска не получает режим, который не работает);
  - `builtinSearchTools` (RouterAI): режим «провайдер» отправляет `{"type":"routerai:web_search","parameters":{"engine":"exa"}}` — документированный собственный движок RouterAI, работает для ЛЮБОЙ модели (источники приходят url_citation); режим «нативный» у поддерживающих моделей отправляет `engine: "native"` (реальный поиск вместо молчания);
  - ошибки инструмента провайдера больше не молчат: HTTP 200 с `{"error":{...}}` без choices (не-стрим) и SSE-событие `{"error":{...}}` (стрим) бросают `ChatServiceException` с текстом провайдера → карточка ошибки в чате. Ответ с частичным контентом не разрывается.
- **`lib/screens/chat_screen.dart`** (UI): в `_onConfigChanged` добавлен откат нативного режима по ЕДИНОМУ правилу (`ChatService.effectiveSearchMode`): модель без нативного поиска → `setSearchMode('provider')` + короткое уведомление; у поддерживающих — режим и капсула не меняются. Плюс импорт `search_strategy.dart`.
- **`lib/widgets/search_settings_section.dart`** (UI): тексты подписей приведены к истине — общий текст отката без имени «Polza», для RouterAI указан инструмент `routerai:web_search` (движок Exa).

### Как проверить живым тестом
1. RouterAI + режим «провайдер» + запрос «какой курс доллара сейчас» → под ответом список источников (реальные цитаты из web), карточка инструмента не «молчит».
2. Настроить заглушку/лимит (движок падает) → карточка ошибки с текстом провайдера, не пустой ответ.
3. Выбрать anthropic haiku 5.5 при сохранённом режиме «нативный» → снек «У этой модели нет нативного поиска — включён поиск провайдера», режим переключён на «провайдер», поиск реально работает.
4. Тесты: `flutter test test/r_chat_1_routerai_chat_test.dart` — группа «L5» (L5-T-PROVIDER, L5-T-PROVIDER-ERROR, L5-T-PROVIDER-ERROR-NONSTREAM, L5-T-NATIVE-HAIKU, L5-T-NATIVE-HAIKU-SUPPORTED) зелёная; полный набор CI — зелёный.
