НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL R-AUTH-1-switch-heal2 (CI run 47546796263, шаг Run tests: T-SWITCH:358 и T-ROTATE:416 — «Expected: true / Actual: <false>» на isAuthenticated после load()). Изменён только test/r_auth_1_connection_switch_test.dart, логика тестов не тронута:
1. Токены в хранилище записывались без валидного префикса: RouterAiTokenStore.readAccessToken стирает всё, что не 'sk-...' (код приведён в КОД:), поэтому 'sk_...' давал unauthenticated; симметричный валидатор 'pza-...' Polza-сервиса стирал 'pza_...'. Токены заменены на 'pza-r_auth_1_switch_token_0001', 'sk-r_auth_1_switch_token_0001', 'sk-rotated_dead_token_0001'.
2. Фейку ответа возвращён типированный геттер `List<RedirectInfo> get redirects` (patтерн зелёного фейка из a6_oauth_live_refresh_test.dart в этом же прогоне): package:http читает redirects безусловно, noSuchMethod-фолбэк из heal1 возвращал null и ронял обмен TypeError'ом — это также снимает гипотезу сетевого сбоя внутри polzaAuth.load().
