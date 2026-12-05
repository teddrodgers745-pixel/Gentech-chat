```md
НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL R-AUTH-1-switch-heal1 (CI run 47546420095, упал шаг 9 «Analyze Code»).
Все 4 error и 1 warning указывают на ОДИН файл — test/r_auth_1_connection_switch_test.dart;
правки сделаны только там, файлы lib/ из коммита 01ce40f не тронуты.

Что исправлено (минимально, по логу):
1. :65 invalid_override — HttpClient.maxConnectionsPerHost в SDK объявлен
   как `int?`: поле фейка теперь `int? maxConnectionsPerHost = 0;`
   (неявный сеттер стал void Function(int?), как требует интерфейс).
2. :222 non_abstract_class_inherits_abstract_member — у фейка ответа не
   было метода `redirect` интерфейса HttpClientResponse; неперечисленные
   члены покрыты `@override dynamic noSuchMethod(...)` — тот же паттерн,
   что уже используется у _FakeHttpClient/_FakeHttpClientRequest/_FakeHttpHeaders.
3. :249 override_on_non_overriding_member — интерфейс HttpClientResponse
   этого SDK не объявляет `shouldFollowRedirect`: геттер удалён вместе
   с @override.
4. :252 non_type_as_type_argument (x2) — тип `RedirectRecord` не
   экспортируется dart:io (анализатор: «isn't a type»): геттер `redirects`
   удалён, член покрыт noSuchMethod (см. п.2). Использовать RedirectInfo
   вместо него опасно: точный тип члена `redirects` в SDK не подтверждён,
   несовпадение дало бы новый invalid_override.

Диагностики prefer_const_constructors (info) в i2_image_restore_chat_test.dart
и v8_video_show_immediately_test.dart НЕ тронуты: они существовали и в
предыдущих зелёных сборках, а при `flutter analyze --no-fatal-infos`
инфо не фейлят — их правка нарушила бы правило минимального HEAL.

Ожидание: шаг 9 зелёный (0 error, 0 warning, 12 info), затем шаг 10
выполняет живые тесты R-AUTH-1-T-SWITCH и R-AUTH-1-T-ROTATE (сетевые
запросы замкнуты на _FakeHttpOverrides глобально в setUpAll, включая
фоновые providerCatalog.sync, — сеть недетерминированно тест не уронит).
```
