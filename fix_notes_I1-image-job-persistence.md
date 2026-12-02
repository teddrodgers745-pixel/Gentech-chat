```markdown
НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

- Анализ CI run 46992174917: упали только тесты I1-T-SAVE / I1-T-RESUME-NO-POST /
  I1-T-PROGRESS («Actual: <null>», «pollCalls == 0») — локальный _MediaServer не
  получил ни одного запроса.
- Причина: TestWidgetsFlutterBinding.ensureInitialized() в setUp подменяет HTTP-слой
  (заглушка 400 без сети — предупреждение прямо в логе). Прод-код (ImagesApiExecutor,
  GenerationService, ActiveJobsStore) корректен — тот же путь с живым сервером в
  f1_seedance_restore_test.dart зелёный.
- Фикс (только тест): сетевые тела всех пяти I1-тестов обёрнуты в
  HttpOverrides.runWithHttpOverrides(..., _RealHttpOverrides()) с настоящим
  dart:io-клиентом — установленный проектом паттерн.
- Продакшен-код не менялся; поле `_cancelToken` в images_api_executor.dart не
  возвращалось и не дублировалось (как требует предупреждение попытки 2).
```
