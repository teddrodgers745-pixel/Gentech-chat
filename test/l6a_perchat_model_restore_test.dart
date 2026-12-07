// L6a-perchat-model-restore: живые тесты восстановления модели чата.
//
// L6a-T-RESTORE      — открыт чат B (Flux Klein) → активная модель Flux Klein;
// L6a-T-SWITCH-BACK  — открыт чат A (DeepSeek) → активная модель снова DeepSeek;
// L6a-T-OLD-CHAT     — чат без поля модели (старое хранилище) открывается без
//                      падения и сохраняет текущую модель (миграция);
// L6a-T-GREEN        — весь набор зелёный в CI (flutter test).

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/generation/active_model_controller.dart';
import '../lib/models/chat.dart';
import '../lib/screens/chat_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    // L6a-fix-analyze: setMockInitialValues принимает Map<String, Object>,
    // а не Map<String, dynamic> — литерал приведён к требуемому типу.
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('L6a-T-SERIAL: modelId сохраняется в JSON и читается обратно', () {
    final chat = Chat(id: 'c1')..modelId = 'flux-klein';
    final restored = Chat.fromJson(chat.toJson());
    expect(restored.modelId, 'flux-klein');
  });

  test('L6a-T-OLD-CHAT: чат без поля модели читается без падения', () {
    // Чат, сохранённый до появления поля modelId: ключа 'modelId' в
    // JSON нет вообще — миграция обязана вернуть '' без падения.
    final chat = Chat.fromJson(<String, dynamic>{
      'id': 'old',
      'title': 'Старый чат',
      'updatedAt': '2026-01-01T10:00:00.000',
      'createdAt': '2026-01-01T10:00:00.000',
      'totalCost': 0,
      'messages': <Map<String, dynamic>>[
        <String, dynamic>{'id': 'm1', 'role': 'user', 'content': 'привет'},
      ],
    });
    expect(chat.modelId, '');
    expect(chat.messages.length, 1);
    expect(chat.messages.first.content, 'привет');
  });

  test('L6a-T-RESTORE + L6a-T-SWITCH-BACK: смена чатов меняет модель', () async {
    final controller = ActiveModelController(presetController: presets);
    addTearDown(controller.dispose);

    // Чат A создан с текстовым DeepSeek.
    final chatA = Chat(id: 'a')..modelId = 'deepseek-chat';
    // Чат B создан с Flux Klein (генерация картинок).
    final chatB = Chat(id: 'b')..modelId = 'flux-klein';

    await controller.setModel('deepseek-chat');
    expect(presets.activePreset?.model, 'deepseek-chat');
    expect(effectiveConfig().model.trim(), 'deepseek-chat');

    // Открываем чат B из истории: активная модель становится Flux Klein
    // — шапка быстрого доступа (effectiveConfig().model) показывает её.
    final restoredB = await applyChatModel(chatB, controller);
    expect(restoredB, isTrue);
    expect(presets.activePreset?.model, 'flux-klein');
    expect(effectiveConfig().model.trim(), 'flux-klein');

    // Возвращаемся в чат A: шапка снова показывает DeepSeek.
    final restoredA = await applyChatModel(chatA, controller);
    expect(restoredA, isTrue);
    expect(presets.activePreset?.model, 'deepseek-chat');
    expect(effectiveConfig().model.trim(), 'deepseek-chat');
  });

  test('L6a-T-OLD-CHAT-ACTIVATE: чат без модели сохраняет текущую модель',
      () async {
    final controller = ActiveModelController(presetController: presets);
    addTearDown(controller.dispose);

    await controller.setModel('deepseek-chat');

    // Старый чат без поля модели: restore-вызов обязан бездействовать.
    final oldChat = Chat(id: 'old'); // modelId == ''
    final changed = await applyChatModel(oldChat, controller);
    expect(changed, isFalse);
    expect(presets.activePreset?.model, 'deepseek-chat');
    expect(effectiveConfig().model.trim(), 'deepseek-chat');
  });

  test('L6a-T-NO-OP: модель чата уже активна — повторной смены нет', () async {
    final controller = ActiveModelController(presetController: presets);
    addTearDown(controller.dispose);

    await controller.setModel('deepseek-chat');
    final chatA = Chat(id: 'a')..modelId = 'deepseek-chat';

    final changed = await applyChatModel(chatA, controller);
    expect(changed, isFalse);
    expect(presets.activePreset?.model, 'deepseek-chat');
  });
}
