НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина: тестовый фейк `_A22HttpHeaders` реализовал только `add` и `value`; `ChatService` пишет заголовки через `addAll(requestHeaders)` и `headers['Content-Type'] = ...`, но эти методы у фейка проваливались в `noSuchMethod` и молча теряли `Authorization`. Поэтому живой expect `headers.value('authorization')` получал `null`.

Изменения:
- Только `test/a2_2_key_source_test.dart`, класс `_A22HttpHeaders`: добавлены `addAll(Map<String, Object>)`, `set(...)` и `operator []=` с той же нормализацией ключа в нижний регистр, что у существующего `add`.
- Продакшен-код (`lib/services/chat_service.dart`, `lib/app_state.dart`) не тронут.

Проверка живым тестом: `flutter test test/a2_2_key_source_test.dart` — тест `A2-2-T-LOGOUT` на строке 265 должен получить `'Bearer sk-foreign-key-not-session-9876'`, строка 266 зелёная (`auth` не содержит `pza-`); в CI шаг Run tests должен стать зелёным (266 тестов, 0 падений).
