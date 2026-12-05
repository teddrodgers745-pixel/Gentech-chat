НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Падающий тест (по логу run 47547435485, HEAD 7b82117)
Только два падения, оба «Expected: true / Actual: <false>»:
- `R-AUTH-1-T-SWITCH` — expect `polzaAuth.isAuthenticated` (reason «сессия Polza восстановлена из хранилища»);
- `R-AUTH-1-T-ROTATE` — expect `routerAiAuth.isAuthenticated` (без reason).
Таймаутов и исключений нет. Шапка heal2 (префиксы `pza-`/`sk-`) диагноз не подтвердила: падение повторилось с теми же точками.

## Точная причина
1. **Harness: `storage.init()` не вызывался.** `Storage` (lib/core/storage.dart) хранит `SharedPreferences? _prefs`, присваиваемый только в `init()`. В `_resetState()` его не было → `storage.setString` молча возвращал `false` (записи нет), `storage.getString` всегда `null`. Токены не попадали в хранилище → оба OAuth-сервиса не восстанавливали сессию → оба теста падали детерминированно. Продакшен не виноват: в приложении `init()` вызывает стартер.
2. **Каноническая форма токена Polza — `pza_...` (подчёркивание).** `SecureTokenStore.readAccessToken` стирает токены без `startsWith('pza_')`; heal2 записывал `pza-...` — такой токен стирался при чтении. RouterAI-форма `sk-...` верна.

## Что изменено (только test/r_auth_1_connection_switch_test.dart)
- `_resetState()`: добавлен `await storage.init()` после `setMockInitialValues` (комментарий с трассировкой);
- токен Polza в T-SWITCH: `pza-r_auth_1_switch_token_0001` → `pza_r_auth_1_switch_token_0001`;
- комментарии шапки и тела приведены к проверенным фактам (heal1/heal2 сохранены, где верны).
Продакшен не менялся: `effectiveConfig()`, `RouterAiTokenStore`, `ChatService._round` (401→logout) проверены по коду и логике тестов — корректны.

## Как проверить живым тестом
- `R-AUTH-1-T-SWITCH`: storage.init → токены записываются → `polzaAuth.load()`/`routerAiAuth.load()` восстанавливают сессии → expect isAuthenticated true, переключение effectiveConfig на routerai, каталог 'routerai' — зелёный.
- `R-AUTH-1-T-ROTATE`: 401 от fake-сервера → `ChatService._round` вызывает `routerAiAuth.logout()` → токен очищен в состоянии/хранилище/настройках, `ChatServiceException.statusCode == 401` — зелёный.
- Шаг Run tests на CI: все тесты зелёные, Analyze не задет (импорты не менялись).
