НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

R-AUTH-1-fix2-analyze-heal1 (лог CI run 47553047195, шаг 10 Run tests — единственное
падение R-AUTH-1-T-ROTATE, строка 511: «Expected: false / Actual: <true>» —
«протухший токен не остаётся в состоянии authenticated»).

Трассировка: исключение с statusCode 401 дошло до теста (предыдущие expect
isA<ChatServiceException> и statusCode == 401 прошли), значит обработчик 401
в ChatService._round исполнялся; routerAiAuth.logout() состояние меняет
синхронно до любых await — оставаться authenticated он мог только если
ветка RouterAI не выполнялась. Причина: ChatService._isPolza классифицировал
адрес routerai.ru как Polza через старый fallback-слой
ModelCatalogAdapter.providerIdFromBaseUrl (написан до появления RouterAI,
по умолчанию отдаёт 'polza'; тот же паттерн «адаптер || URL» страхуется
URL-проверкой в AsyncJobExecutor._createJob) — 401-обработчик заходил в
Polza-ветку и звал polzaAuth.logout(), протухший RouterAI-токен оставался
в authenticated.

Правка (только lib/services/chat_service.dart, логика тестов не менялась):
1) _isRouterAi объявлен источником правды по адресу и объявлен до _isPolza;
2) _isPolza исключает routerai.ru ЯВНО (!_isRouterAi && ...);
3) в обработчике 401 ветка RouterAI проверяется первой — маршрутизация
   logout не зависит от старого адаптера. Побочные эффекты правки: для
   routerai-запросов больше не отправляются Polza-специфичные поля
   («provider: {sort}», «web_search_options», «plugins: web», «reasoning»),
   что соответствует контрактам и не затрагивает ни один существующий тест
   (все они используют Polza-URL, для которых _isPolza не изменился).
TEMP-DIAG-UNMODIFIABLE не затронут.
