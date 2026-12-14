НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Локализация по логу (CI run 49294603582, шаг 10 Run tests):
- Единственная полная трасса ошибки в логе — MissingPluginException
  (No implementation found for method getApplicationDocumentsDirectory
  on channel plugins.flutter.io/path_provider) из
  ArtifactMaterializer.materializeVideo (artifact_materializer.dart:339)
  через AsyncJobExecutor._materializeInBackground (async_job_executor.dart:856)
  ← AsyncJobExecutor._watch (async_job_executor.dart:734) во время
  V7-T-RESUME-AUTO (test/f1_retry_resume_test.dart). Тот же
  MissingPluginException печатает «AsyncJobExecutor: debug log init failed».
- Причина — тестовое окружение, не прод: файл f1_retry_resume_test.dart
  не мокает платформенный канал path_provider, поэтому фоновое
  скачивание готового видео (контракт V8-video-show-immediately) и
  DebugLog не могли обратиться к Documents. Зелёный файл-близнец
  f1_seedance_restore_test.dart мокает ровно этот канал в setUp —
  тот же приём применён здесь.

Правка (минимальная, только test/f1_retry_resume_test.dart):
- добавлен import 'package:flutter/services.dart' (MethodChannel);
- в main() добавлены setUp (temp-каталог + мок
  plugins.flutter.io/path_provider) и tearDown (удаление каталога);
- логика всех тестов и продакшен-код не менялись.

Если после этого фикса сборка упадёт повторно с другими именованными
тестами — пришлите полный лог: по текущему усечённому логу другие
сообщения об отказах (кроме указанной трассы) в вырезанной части
(75401 символов) недоступны.
