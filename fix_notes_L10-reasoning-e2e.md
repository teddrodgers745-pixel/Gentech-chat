НЕДОСТАЮЩИЕ ФАЙЛЫ: lib/screens/chat_screen.dart

ПРИЧИНА ПАДЕНИЯ:
Коммит d92ed25 в diff показывает, что `lib/screens/chat_screen.dart` был
обрезан с 4464 строк до одной пустой строки. Файл в присланном блоке `КОД:`
присутствует как ПУСТОЙ (`=== lib/screens/chat_screen.dart ===` без кода), а
полный diff обрезан. Именно поэтому анализатор выдал каскад ошибок:

- `lib/main.dart:234` — `The name 'ChatScreen' isn't a class`;
- `test/u1_chat_pinch_and_viewer_cancel_test.dart:146,412` — `ChatScreen` не определён;
- `test/a2_8_image_fixes_test.dart:443,463` — `retryInterruptedSyncImage` не определена;
- `test/f1_retry_resume_test.dart:279,307,386` — `resumePendingVideoJobsOnForeground`,
  `cancelRestoreSubscription`, `handleRestoredJobEvent` не определены;
- `test/i2_image_restore_chat_test.dart:238,269,301,322,346,369,370,469` —
  `handleRestoredJobEvent`, `resumePendingJobById` не определены;
- `test/l4_routerai_image_restore_test.dart:478,527,548,577,604` —
  `restoreInterruptedSyncImages`, `kInterruptedImagePendingName`,
  `resumePendingJobById` не определены;
- `test/l6a_perchat_model_restore_test.dart:65,71,86,99` — `applyChatModel` не определена;
- `test/v8_video_show_immediately_test.dart:405,419` — `handleRestoredJobEvent` не определена.

Все перечисленные символы объявляются именно в `lib/screens/chat_screen.dart`
(см. КАРТУ АРХИТЕКТУРЫ: стриминг чата живёт в `chat_screen.dart`, там же
восстановление задач и `applyChatModel`). Без исходного содержимого файла
восстановить 4464 строки продакшен-кода невозможно; заглушка сломала бы
приложение и не прошла бы живые тесты. Нужен полный файл
`lib/screens/chat_screen.dart` до коммита d92ed25 (или полный diff).

ИСПРАВЛЕНО В ПРИСЛАННЫХ ФАЙЛАХ (по логу Analyze Code):
1) `test/l10_reasoning_e2e_test.dart:354:20` — warning
   `unnecessary_non_null_assertion`: `final e = entry!;` заменён на
   `final e = entry;` (parseEntry в текущей ветке возвращает не-null).
2) `test/l10_reasoning_e2e_test.dart:8:8` — `unnecessary_import`:
   удалён дублирующий импорт `core/catalog/catalog_entry.dart`
   (все используемые типы реэкспортируются `provider_catalog_service.dart`).
3) `test/l10_audio_result_cost_test.dart:18:8` — `unnecessary_import`:
   удалён неиспользуемый импорт `dart:async`.

После возврата `lib/screens/chat_screen.dart` весь каскад ошибок CatScreen /
функций восстановления исчезнет. Сами проверяемые тесты не ослаблены.
