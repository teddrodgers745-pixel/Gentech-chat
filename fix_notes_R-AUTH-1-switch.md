НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

1. `effectiveConfig()` проверял `polzaAuth.isAuthenticated` раньше `routerAiAuth.isAuthenticated` и не имел понятия «активное подключение»: при двух живых OAuth-сессиях Polza всегда перебивала RouterAI, поэтому кнопка «Использовать в чате» (routeraiAuth.applyToSettings) меняла настройки, но не меняла фактический маршрут запросов.
2. `ConnectionModelsPanel._pickModel` при несовпадении пары адрес/ключ показывал ошибку «Модель не изменена» вместо активации принадлежащего карточке подключения.
3. `ChatService._round` на 401 делал `polzaAuth.logout()` только для polza.ai — протухший (перевыпущенный) токен RouterAI оставался в состоянии authenticated. Проверка живости через GET /models не работает: каталог публичный (подтверждено доками RouterAI: sk-ключ — только для вызовов моделей, /api/v1/keys/* — только под мастер-ключ, который приложению не нужен).
4. `ActiveModelController._catalogConnectionId` собирал пару адрес/ключ независимо от effectiveConfig — при системном дефолтном пресете со снапшотнутым (застаревшим) адресом контроллер резолвил модель не из того каталога.

## Что изменено по слоям

- **State (`lib/app_state.dart`)**: в `effectiveConfig()` при авторизации Polza добавлена ветка `routerRequested` — если обе сессии живы и `settings.baseUrl` указывает на `routerai.ru`, возвращается RouterAI-подключение (routeraiBaseUrl + routerAiAuth.accessToken); иначе — Polza. Остальные ветки (явный RouterAI-пресет, одиночная сессия, пресетные/дефолтные пути) сохранены.
- **UI (`connection_models_panel.dart`)**: `_pickModel` при несовпадении подключения вызывает `_activateOwningConnection()` — для `connectionId=='polza'/'routerai'` при живой сессии выполняется `applyToSettings()`, перепроверяется совпадение и модель сохраняется без ошибки; для ручных подключений — прежняя ошибка.
- **UI (`routerai_auth_section.dart`)**: `isActive` в `_buildAuthed` считается по `effectiveConfig().baseUrl == routeraiBaseUrl` (реальный маршрут), добавлен бейдж «Активно в чате»; кнопка «Использовать в чате» видна только при неактивном подключении.
- **State-Service (`routerai_auth_service.dart`)**: `applyToSettings()` синхронизирует системный дефолтный пресет (baseUrl/apiKey); `refreshAccountStatus()` при 401/403 закрывает сессию (`logout()`), живость ключа более не считается доказанной публичным /models — она подтверждается реактивно по 401 (доки: sk-ключ только для вызовов моделей). Раздельное хранение ключей сохранено (`routerai_secure_access_token_v1` / `polza_secure_access_token_v1` / `apiKey`).
- **Service (`chat_service.dart`)**: в `_round` при 401 и baseUrl, содержащем `routerai.ru`, вызывается `await routerAiAuth.logout()` (зеркально Polza), ошибка 401 далее пробрасывается — в чате рендерится карточка AuthError (GenErrorMapper, путь уже покрыт r4-тестами).
- **Controller (`active_model_controller.dart`)**: `_catalogConnectionId()` переписан на чтение пары адрес/ключ из `effectiveConfig()` (согласован с маршрутом запроса); добавлен `@visibleForTesting catalogConnectionIdForTest()`; `// ignore: unused_import` у импорта routerai снят (импорт теперь используется).

## Как проверить живым тестом

`flutter test test/r_auth_1_connection_switch_test.dart` (и полный `flutter test` — R-AUTH-1-T-GREEN):
- **T-SWITCH**: восстановлены обе сессии из раздельных ключей хранилища, активна Polza; после `applyToSettings()` RouterAI `effectiveConfig().baseUrl == https://routerai.ru/api/v1`, `apiKey == routerAiAuth.accessToken`, модель сохраняется в пресет без ошибки, `controller.catalogConnectionIdForTest() == 'routerai'` (резолв из каталога 'routerai' при застаревшем дефолтном пресете).
- **T-ROTATE**: запрос к routerai.ru получает HTTP 401 (локальный fake-сервер через HttpOverrides, как в a6/f1/f5-тестах) → `routerAiAuth.logout()` очищает токен из состояния и хранилища, настройки чистятся от мёртвого ключа, карточка переходит в «Войти через RouterAI», в тест долетает `ChatServiceException(statusCode: 401)` для карточки AuthError.
- Сеть замкнута локально (все сторонние фоновые синхронизации каталога получают 200 с пустым каталогом), состояние сбрасывается между тестами через свежий mock SharedPreferences.

Примечание: единственное допущение — имя пакета `gentech_chat` в импортах теста (`package:gentech_chat/...`); если в pubspec оно иное, поправить только эти 7 строк импортов, остальное не зависит от имени.
