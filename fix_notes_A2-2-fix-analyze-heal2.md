НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Исправления:
- `test/chat_service_reasoning_test.dart`: в трёх живых тестах `apiKey: ''`
  заменён на `apiKey: 'fixture'` — после A2-2 `ChatService._roundOnce`
  запрещает пустой ключ до сетевого запроса, поэтому тесты payload должны
  использовать непустой ключ.
- `test/f2_settings_probe_widget_test.dart`: в `setUp` добавлен
  `settings.apiKey = 'pza_test_key'` — `effectiveConfig()` теперь бросает
  `MissingConnectionKeyException` для Polza-адреса без ключа, из-за чего
  `SearchSettingsSection` не рендерила пояснение нативного поиска.
