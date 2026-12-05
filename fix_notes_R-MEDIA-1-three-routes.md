НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL R-MEDIA-1-three-routes (лог CI run 47561810596, шаг 9 Analyze Code).

Причина падения — единственный новый файл test/r_media_1_routerai_media_test.dart:
1) error invalid_override: `_StubHttpHeaders.remove` объявлен как
   `void remove(String name, String value, {bool preserveHeaderCase})`,
   а у dart:io `HttpHeaders.remove` сигнатура
   `void remove(String name, Object value)` (named preserveHeaderCase есть
   только у add/set). Сигнатура стаба приведена к интерфейсу; тело не менялось.
2) warning override_on_non_overriding_member (та же строка блока): у
   dart:io HttpHeaders нет геттера `map` — геттер удалён вместе с
   `@override`; он нигде в файле не читался.

Библиотечный код (async_job_executor.dart, artifact_materializer.dart,
images_api_executor.dart, parameter_translator.dart, chat_service.dart)
НЕ менялся: анализатор не показал в нём ни одной проблемы — все ошибки
и предупреждения тестовые. Инфо prefer_const_constructors в
i2/v8-тестах при `flutter analyze --no-fatal-infos` фатальными не являются
и в прошлых зелёных сборках присутствовали — по правилу HEAL минимального
фикса не тронуты.

Проверка полного пути: фиксы касаются только HTTP-стаба теста, поведение
перехвата (метод/URL/заголовки/тело в _sent, ответы _handler) не изменилось —
живые доказательства R-MEDIA-1-T-IMAGE / -CHAT-IMAGE / -VIDEO / -VIDEO-BODY
сохранены в неизменном виде.
