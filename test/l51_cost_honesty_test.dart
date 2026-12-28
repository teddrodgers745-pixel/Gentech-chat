// L51-cost-honesty: частичный итог «от X ₽», подтверждённый без
// «≈»/«от», подтверждённый ноль, неизвестная стоимость.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

void main() {
  test('частичный итог форматируется «от X ₽» и переживает JSON', () {
    const c = MessageCost(cost: 1.35, currency: 'RUB', isPartial: true);
    expect(c.formatted, 'от 1,35 ₽');
    final back = MessageCost.fromJson(c.toJson());
    expect(back.isPartial, isTrue);
    expect(back.formatted, 'от 1,35 ₽');
  });

  test('подтверждённый итог и ноль без «от»', () {
    expect(const MessageCost(cost: 1.35, currency: 'RUB').formatted, '1,35 ₽');
    expect(const MessageCost(cost: 0, currency: 'RUB').formatted, '0,00 ₽');
  });

  testWidgets('строка частичного итога под ответом', (tester) async {
    final was = settings.showCost;
    addTearDown(() => settings.setShowCost(was));
    settings.setShowCost(true);
    final msg = ChatMessage(
      id: 'l51',
      role: 'assistant',
      content: 'Ответ',
      parts: const <MessagePart>[
        TextPart('',
            cost: MessageCost(
                cost: 1.35,
                currency: 'RUB',
                promptTokens: 10,
                completionTokens: 20,
                isPartial: true)),
      ],
    );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: MessageView(message: msg)))));
    expect(find.text('от 1,35 ₽ · 30 ток.'), findsOneWidget);
  });

  testWidgets('нет суммы — стоимость неизвестна, не ноль', (tester) async {
    final was = settings.showCost;
    addTearDown(() => settings.setShowCost(was));
    settings.setShowCost(true);
    final msg = ChatMessage(
      id: 'l51u',
      role: 'assistant',
      content: 'Ответ',
      parts: const <MessagePart>[TextPart('', cost: MessageCost())],
    );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: MessageView(message: msg)))));
    expect(find.text('Стоимость неизвестна'), findsOneWidget);
    expect(find.text('0,00 ₽'), findsNothing);
  });
}
