НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

L10-money-format-heal1 — минимальный фикс строго по логу CI run 49053435288 (шаг 9 Analyze Code).

1) lib/screens/chat_screen.dart — 8 ошибок синтаксического разбора (expected_token /
   missing_identifier / dead_code) в строках 4159–4162. Причина — коммит 856ce28 заменил
   закрывающую скобку `]` списка `children:` (Column в `_empty`) на `)`: «Expected to find
   ']'» на 4159:11 (колонка 11 — ровно позиция `)` в `          ),`). Фикс: строка
   восстановлена в `          ],`. Попутно удалён мусорный токен `).` на отдельной строке
   после комментария M3-pure-catalog-reset-and-seed в `_onConfigChanged` — в коммите
   856ce28 этот регион не менялся, токен синтаксически невалиден и при наличии дал бы
   собственные ошибки анализатора. Остальной код файла (включая изменения L10:
   isEstimate в `_generateImage`, гейтинг `_addKnownRub`) сохранён без изменений.

2) test/l10_money_format_test.dart — 8 ошибок undefined_identifier
   'CurrencyFormatProxy' (117–124). Такого класса в проекте нет; единая политика сумм
   живёт в `CurrencyFormat.amountText` (lib/core/utils/currency_format.dart, введён
   коммитом 856ce28). Фикс: `CurrencyFormatProxy` → `CurrencyFormat` (8 вхождений,
   только в тесте 'L10 — CurrencyFormat.amountText: единая политика сумм') + добавлен
   импорт `package:gentech_chat/core/utils/currency_format.dart`. Проверяемые значения
   не менялись — все восемь ожиданий соответствуют фактическому поведению
   CurrencyFormat.amountText (0 → '0,00'; 0.01 → '0,01'; 0.86105448 → '0,86'; 2.5 →
   '2,50'; 0.001234 → '0,0012'; 0.001 → '0,001'; 0.000001 и 0.0000012345 → '< 0,0001').

Инфо-сообщения (deprecated withOpacity в history_drawer.dart, prefer_const_constructors
в тестах) при `--no-fatal-infos` сборку не роняют — не трогались (правило минимального
фикса HEAL). Предупреждение dead_code на 4161 было следствием синтаксической ошибки
и исчезает вместе с ней.
