НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Минимальный heal-фикс строго по логу CI 46253420657 (5 ошибок analyze):

1. lib/widgets/message_view.dart (синтаксис, строки 344/346):
   В _sourcesWidgets коммит e126f6d ошибочно заменил закрывающую
   скобку `]` списка children колонки на `)` — из-за этого три
   синтаксические ошибки (expected_token / missing_identifier).
   Возвращена закрывающая `],` для children колонки; всё остальное
   в файле не тронуто (в т.ч. `final c = cost;` — flow analysis
   подтверждён предупреждением 265:19 прошлой сборки, «!» там
   действительно не нужен).

2. test/f3_cost_line_widget_test.dart (строки 52 и 62):
   TestDefaultBinaryMessenger.setMockMethodCallHandler принимает
   сам объект MethodChannel, а не его имя-строку — heal1 передавал
   `_kVideoPlayerChannel.name` (String), отсюда
   argument_type_not_assignable. Теперь передаётся `_kVideoPlayerChannel`;
   импорт flutter/services сохранён (MethodChannel/MethodCall).
