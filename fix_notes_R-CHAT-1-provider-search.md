НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL R-CHAT-1-provider-search-heal1 (CI run 47558967904, шаг 9 Analyze Code).

Все 6 ошибок и 1 warning — в одном файле test/r_chat_1_routerai_chat_test.dart; правки минимальные, только по логу анализатора:

1. non_abstract_class_inherits_abstract_member (_StubResponse, :102): отсутствовали redirect/connectionInfo интерфейса HttpClientResponse — добавлен `@override dynamic noSuchMethod(Invocation) => null` по образцу уже работающих заглушек того же файла (_StubHttpClientRequest, _StubHttpClient не были отмечены анализатором именно из-за noSuchMethod).
2. undefined_method '_flat' (:201): поле `_headers` в _StubHttpClientRequest было типизировано `HttpHeaders`, поэтому расширение `_FlatHeaders on _StubHttpHeaders` не применялось. Поле перек типизировано `_StubHttpHeaders`.
3. unused_element '_flat' (:288): то же следствие — расширение после п.2 становилось неиспользуемым. Метод `_flat` перенесён в класс `_StubHttpHeaders` как публичный `flat()`, расширение удалено (одной правкой закрыты обе ошибки).
4. const_constructor_with_non_const_super (:277): `const _StubHttpOverrides(...)` убран const — базовый HttpOverrides не имеет const-конструктора.
5–6. argument_type_not_assignable (_Responder? -> _Responder, :414 и :472): глобальный `_responder` объявлен `_Responder?`; в обеих точках `HttpOverrides.global = _StubHttpOverrides(_responder)` значение установлено строкой выше, добавлен `!`.

lib/services/chat_service.dart и прочие файлы приложения НЕ менялись — анализатор не указал ни на одну ошибку в lib/; правки боевого кода по этому логу не требуются.

Оставшиеся 17 предупреждений prefer_const_constructors — level info, шаг анализатора запускается с `--no-fatal-infos`, на сборку они не влияют и по ЖЁСТКОМУ ПРАВИЛУ HEAL не трогаются.
