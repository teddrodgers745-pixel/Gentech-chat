НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

HEAL J1-media-cost-heal1 — минимальные фиксы строго по логу CI (запуск 46253113179, шаг Analyze Code):

1. lib/widgets/message_view.dart:265 — `unnecessary_non_null_assertion`:
   `final c = cost!;` → `final c = cost;`. После ранних return в
   `if (cost == null) {...}` тип локальной переменной уже повышен
   анализатором до non-null, «!» не имеет эффекта. Остальной код
   (включая TEMP-DIAG-UNMODIFIABLE-участки) не тронут.

2. lib/widgets/video_player_card.dart:6 — `unnecessary_import`
   (dart:typed_data): импорт удалён; Uint8List уже предоставляется
   flutter/services.dart, который импортирован в файле. Логика не менялась.

3. test/f3_cost_line_widget_test.dart:
   - добавлен `import 'package:flutter/services.dart';` — имя
     `MethodChannel` не было определено (undefined_class /
     undefined_function на 60/61; `const_initialized_with_non_constant_value`
     — каскад той же ошибки: сам конструктор MethodChannel const).
   - could_not_infer (44:41): мок платформенного канала переведён с
     `setMockDecodedMessageHandler` (принимает MessageCodec<T>, вывод T
     падал на лямбде `Future<Object?> Function(Object?)`) на
     `setMockMethodCallHandler` с обработчиком `(MethodCall message) async
     => Completer<Object?>().future` — тот же «висящий» ответ, контроллер
     video_player остаётся неинициализированным, поведение тестов
     (строка стоимости рендерится независимо от плеера) не меняется.
   - prefer_const_constructors (213/246/276/309): у четырёх
     ImagePart/VideoPart.fromUrl добавлен `const` (конструкторы const,
     аргументы const-совместимы), вложенный `const MessageCost(...)` стал
     частью const-выражения.

4. test/h1_gallery_sections_test.dart (38/39): `Duration(seconds: 6)` и
   `Size(640, 360)` внутри фиктивного VideoEvent получили `const`.

Не тронуто: lib/core/generation/async_job_executor.dart,
images_api_executor.dart, generation_event.dart, message_part.dart,
chat_screen.dart (сам код J1-media-cost компилируется — все ошибки
анализатора относились к двум виджет-файлам и двум тестам).
