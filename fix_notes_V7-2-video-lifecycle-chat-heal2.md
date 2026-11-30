НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина падения (CI run 46524222145, шаг «Run tests»)

Оба упавших теста (V7-T-RESUME-AUTO и V7-T-FATAL-CLEARS-JOBID) в
`test/f1_retry_resume_test.dart` падали с «Binding has not yet been
initialized»: они вызывают `store.save()` (ChatStore.save →
`SharedPreferences.getInstance`), а файл не инициализировал binding —
в отличие от соседнего f1_seedance_restore_test.dart, где первой
строкой main стоит `TestWidgetsFlutterBinding.ensureInitialized()`.
Стек трейс в логе прямо указывает на эту точку
(shared_preferences_legacy.dart → ChatStore.save → test ...:97/:197).

Анализатор (шаг 9) зелёный — все остальные 130 тестов зелёные.
Всё остальное — совпадение по времени, не связано с правкой.

## Исправление (минимальное, только тест-файл)

В `test/f1_retry_resume_test.dart`:
1. Добавлен `import 'package:shared_preferences/shared_preferences.dart';`.
2. В `main()` до объявления тестов:
   - `TestWidgetsFlutterBinding.ensureInitialized();` (документированный
     приём из текста самой ошибки);
   - `SharedPreferences.setMockInitialValues(<String, Object>{});` —
     без мока канал `getAll` в тест-окружении отвечает
     MissingPluginException (ChatStore.save ошибки чтения не глотает —
     видно по исходному стеку, ошибка вышла наружу теста).

Реальный HTTP не задет: `HttpOverrides.runWithHttpOverrides` с
`_RealHttpOverrides` (зона) перекрывает любые глобальные подмены
клиента, локальный HttpServer на 127.0.0.1 доступен как раньше.
Тела обоих тестов, их ожидания и lib-код не менялись.
