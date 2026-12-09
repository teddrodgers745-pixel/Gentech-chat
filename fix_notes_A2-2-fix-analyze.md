НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL-фикс по единственному error в `flutter analyze`:
`test/a2_2_key_source_test.dart:264:46 undefined_method headerValue`.

Строка `httpClient.requests.first.headerValue('authorization')` обращалась
к методу, которого у `_A22Request` нет; заголовки запроса доступны только
через `headers.value(...)`. Исправление минимальное и строго по логу:
теперь читаем заголовок через `headers.value('authorization')`, как это
уже делает `_A22HttpHeaders.value`.
