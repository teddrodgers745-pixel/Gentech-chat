НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Фикс только test/i2_image_restore_chat_test.dart (продакшен lib/ не менялся):
1) I2-T-STUCK-RETRY (UI): удалён `await _settleStorage()` из testWidgets-тела —
   Future.delayed в FakeAsync-зоне биндинга не продвигается без pump, тест висел
   до 10-минутного таймаута (хранилище тесту не нужно).
2) I2-T-STUCK-RETRY (сервер): неполный фейк HttpClient (_I2Fake*) ронял
   dio/http-клиенты на noSuchMethod (нет setter'ов followRedirects/maxRedirects
   и пр.), исполнитель крутил транзиентные повторы до 30-секундного таймаута.
   Заменён на доказанный зелёным в этой же сборке паттерн i1/f1: настоящий
   локальный HttpServer + HttpOverrides.runWithHttpOverrides (_RealHttpOverrides).
   Проверки теста сохранены дословно. Удалённые фейковые классы потянули за собой
   импорт dart:async — удалён (неиспользуемый), dart:typed_data остался.
Синтаксическая ошибка heal1 (chat_screen.dart:3171) не воспроизводится:
chat_screen.dart и message_view.dart не возвращались — не менялись.
