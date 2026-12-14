НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

# L10-friendly-errors-heal1 (лог CI run 49354325076, шаг 9 Analyze Code)

Упал шаг `flutter analyze --no-fatal-infos`. Все 10 error — в одном файле
`test/l10_friendly_errors_test.dart`; продакшен-код не затрагивался.

Список ошибок из лога и исправления:
1. `146:22 const_with_non_const` + `146:47 argument_type_not_assignable` —
   `_done.complete(const _StubResponse(500, 'no handler'))`: `_StubResponse`
   не const-конструктор (у него инициализатор поля `_headers`), а его
   параметр `_body` типизирован `List<int>`, не `String`.
   Исправлено: `_StubResponse(500, utf8.encode('no handler'))` (без const).
2. `335:11`, `342:11`, `350:19 undefined_identifier 'tester'` — тест
   `L10-ERR-T-DNS` использует `tester.pumpWidget/pump/widgetList`, но был
   объявлен через `test(...)`. Переведён на `testWidgets(..., (tester) async)`.
3. `373:38`, `383:9 const_eval_method_invocation` — `const _StubReply(...,
   jsonEncode(...))`: `jsonEncode` нельзя вызывать в const-выражении.
   `const` снят в обеих точках теста `L10-ERR-T-RETRY`.
4. `470:11`, `479:11 undefined_identifier 'tester'` — тест
   `L10-ERR-T-402` использует `tester.pumpWidget/pump`, но был объявлен
   через `test(...)`. Переведён на `testWidgets(..., (tester) async)`.
5. `487:50 undefined_identifier 'e'` — в строковом литерале описания
   теста `L10-ERR-T-SECRET` неэкранированный `$e` интерполировался как
   переменная. Заменено на `\$e`.

Проверяемые утверждения тестов и продакшен-код не менялись; импорты
остались используемыми (unused_import нет). Info-замечания
(prefer_const_constructors) в ci-шаге --no-fatal-infos не фатальны.
