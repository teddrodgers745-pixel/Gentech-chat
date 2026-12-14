НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L10-oauth-account-metrics-heal1 (лог CI run 49362091569, шаг 9 Analyze Code, exit code 1):
Падений тестов нет (шаг 10 Run tests не исполнялся — сборка упала на analyze).
Упавшие предупреждения (fatal при `--no-fatal-infos`):
  1) warning override_on_non_overriding_member — test/l10_oauth_metrics_test.dart:170:14
     (`@override String get method_ => method;`).
  2) warning override_on_non_overriding_member — test/l10_oauth_metrics_test.dart:173:11
     (`@override Uri get uri_ => uri;`).

Причина: у интерфейса dart:io HttpClientRequest есть геттеры `method` и `uri`,
которые уже реализованы одноимёнными полями `_FakeRequest` и используются
проверками теста. Геттеры-дубли `method_` и `uri_` с `@override` не переопределяют
ни одного члена интерфейса и нигде не читаются.

Фикс (минимальный, строго по логу): в test/l10_oauth_metrics_test.dart удалены
оба невалидных геттера (`method_` и `uri_`) вместе с их `@override`. Продакшен-код
не менялся; проверяемые сценарии и утверждения теста не затронуты.
