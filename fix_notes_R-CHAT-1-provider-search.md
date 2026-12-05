НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

ЗАДАЧА: R-CHAT-1-provider-search-heal2 (CI run 47559218771, шаг 10 «Run tests»).

ЕДИНСТВЕННОЕ падение — R-CHAT-1-T-SEARCH (test/r_chat_1_routerai_chat_test.dart:548):
«Expected: contains 'https://www.cbr.ru/' / Actual: []» — sources пуст.

ПРИЧИНА — заглушка теста, не продакшен. Заглушка резала JSON-объект аннотации
на три отдельных `data:`-строки SSE («data: {"choices":[{"delta":{"annotations":[',
'{"type":"url_citation",...', '"content":...'}}]}}]}'), каждая строка —
невалидный JSON. ChatService._roundOnce декодирует каждую `data:`-строку
отдельным jsonDecode и намеренно пропускает битые строки (try/catch
«Битая строка потока: пропускаем»), поэтому аннотации никогда не разбирались.
Формат SSE/OpenAI-совместимого стрима — каждый `data:` несёт ЗАВЕРШЁННЫЙ JSON;
живой RouterAI шлёт delta.annotations одним event, и существующий парсер
SearchSourceParser.extractFromMap такие аннотации разбирает (что уже покрыто
зелёными поисковыми тестами).

ИСПРАВЛЕНИЕ (только test/r_chat_1_routerai_chat_test.dart):
- в R-CHAT-1-T-SEARCH аннотации url_citation отправляются заглушкой ОДНИМ
  валидным `data:`-событием; добавлен поясняющий комментарий heal2 в шапку
  файла и у места правки.
- Продакшен-код (lib/services/chat_service.dart и пр.) НЕ менялся.
- Проверки теста не менялись: routerai:web_search в tools, отсутствие
  legacy web_search/web_search_options, url_citation -> sources.

Проверка остальных шагов: шаг 9 Analyze Code в текущем прогоне зелёный —
импорты и const-оформление файла не тронуты, новых предупреждений правка
не создаёт (изменены только строковые литералы ответа заглушки).
