// L21: плюсик инструментов-скриптов в поле ввода.
// - Кнопка «+» открывает шторку, выбор показывает чип и
//   подставляет шаблон, крестик отменяет.
// - Глубокое исследование включает поиск и добавляет скрипт
//   к заданию при отправке (v1: один запрос с инструкцией).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/search/search_controller.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

void main() {
  tearDown(() {
    selectedChatTool.value = null;
    chatSearch.setEnabled(true);
  });

  test('L21-SCRIPT: инструкция добавляется к заданию', () {
    final tool = kChatTools.firstWhere((t) => t.id == 'deep_research');
    expect(tool.needsSearch, isTrue);
    final applied = tool.applyTo('Исследуй тему: CRISPR');
    expect(applied.contains('подвопросов'), isTrue);
    expect(applied.endsWith('Исследуй тему: CRISPR'), isTrue);
    expect(kChatTools.length, greaterThanOrEqualTo(7));
  });

  testWidgets('L21-SHEET: плюсик, выбор инструмента, отмена чипом',
      (tester) async {
    final controller = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: TextChatInput(
              capabilities: const ActiveModelCapabilities(
                kind: ActiveModelKind.text,
                modelId: 'test/model',
                normalizedId: 'test/model',
              ),
              controller: controller,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat_tools_plus')), findsOneWidget);
    expect(find.byIcon(Icons.mic), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
    await tester.pumpAndSettle();
    expect(find.text('Глубокое исследование'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('chat_tool_deep_research')),
    );
    await tester.pumpAndSettle();

    expect(selectedChatTool.value?.id, 'deep_research');
    expect(chatSearch.enabled, isTrue);
    expect(controller.text, 'Исследуй тему: ');
    expect(find.byKey(const ValueKey('chat_tool_chip')), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(selectedChatTool.value, isNull);
    expect(find.byKey(const ValueKey('chat_tool_chip')), findsNothing);
  });
}
