// Copyright (c) 2026 Minkail. All rights reserved.
//
// L10-money-format: единый человеческий формат денег и честное
// разделение оценки и факта.
//
// L10-MONEY-T-FACT: факт 0.86105448 RUB -> '0,86 ₽'; в хранилище
// (toJson) остаётся 0.86105448 без округления.
// L10-MONEY-T-SMALL: факт 0.001234 RUB -> '0,0012 ₽' (до четырёх
// знаков), не восемь и не ноль.
// L10-MONEY-T-TINY: факт 0.000001 RUB -> '< 0,0001 ₽'; факт 0 ->
// '0,00 ₽' (ноль и «нет данных» различаются).
// L10-MONEY-T-ESTIMATE: сумма с признаком оценки (isEstimate) в чате
// помечается «(оценка)», признак переживает сериализацию — сохранённая
// оценка не выдаётся за достоверный факт.
// L10-MONEY-T-UNKNOWN: неизвестная сумма — «Стоимость неизвестна»,
// без выдуманного рубля, доллара или нуля.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/core/utils/currency_format.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

void main() {
  group('L10 — единый формат денег (форматирование)', () {
    test('L10-MONEY-T-FACT: 0.86105448 RUB -> «0,86 ₽», хранилище без '
        'округления', () {
      const cost = MessageCost(cost: 0.86105448, currency: 'RUB');

      // Отображение: два знака, восьмизнаковое «0,86105448» не видно.
      expect(cost.formatted, '0,86 ₽');

      // Хранилище: исходное число без округления.
      final json = cost.toJson();
      expect(json['cost'], 0.86105448);
      final restored = MessageCost.fromJson(json);
      expect(restored.cost, 0.86105448);
      expect(restored.formatted, '0,86 ₽');
    });

    test('L10-MONEY-T-SMALL: 0.001234 RUB -> «0,0012 ₽» '
        '(до четырёх знаков, не восемь и не ноль)', () {
      const cost = MessageCost(cost: 0.001234, currency: 'RUB');

      expect(cost.formatted, '0,0012 ₽');
      expect(cost.formatted, isNot(contains('0,001234')));
      expect(cost.formatted, isNot(contains('0,00 ₽')));
    });

    test('L10-MONEY-T-TINY: 0.000001 RUB -> «< 0,0001 ₽»; факт 0 -> '
        '«0,00 ₽»', () {
      // Положительная сумма, которая округляется в ноль, — честный
      // диапазон «меньше копейки», а не ноль и не восемь знаков.
      expect(
        const MessageCost(cost: 0.000001, currency: 'RUB').formatted,
        '< 0,0001 ₽',
      );

      // Фактический ноль — честное «0,00», «нет данных» не подставляется.
      expect(
        const MessageCost(cost: 0, currency: 'RUB').formatted,
        '0,00 ₽',
      );
      expect(
        const MessageCost(cost: 0, currency: 'RUB').formatted,
        isNot('Стоимость неизвестна'),
      );
    });

    test('L10-MONEY-T-ESTIMATE: признак оценки помечает строку и переживает '
        'сериализацию', () {
      const estimate = MessageCost(
        cost: 1.25,
        currency: 'RUB',
        isEstimate: true,
      );
      expect(estimate.formatted, '1,25 ₽ (оценка)');

      // Сериализация: сохранённая оценка не читается как факт.
      final restored = MessageCost.fromJson(estimate.toJson());
      expect(restored.isEstimate, isTrue);
      expect(restored.formatted, '1,25 ₽ (оценка)');

      // Факт без признака — без пометки.
      expect(
        const MessageCost(cost: 1.25, currency: 'RUB').formatted,
        '1,25 ₽',
      );
      // Фактический usage провайдера (fromUsage) — всегда факт.
      final usage = MessageCost.fromUsage(<String, dynamic>{
        'cost_rub': 0.86105448,
        'prompt_tokens': 10,
      });
      expect(usage!.isEstimate, isFalse);
      expect(usage.formatted, '0,86 ₽');
    });

    test('L10-MONEY-T-UNKNOWN: неизвестная сумма — не ноль и не валюта '
        'наугад', () {
      // «Нет данных» — не ноль.
      expect(const MessageCost().formatted, 'Стоимость неизвестна');
      expect(
        const MessageCost(cost: null, currency: '').formatted,
        'Стоимость неизвестна',
      );

      // Валюта неизвестна — символ не выдумывается (пустой, не «₽»).
      expect(const MessageCost(cost: 1.5).symbol, '');
      expect(const MessageCost(cost: 1.5).formatted, '1,50');
      expect(const MessageCost(cost: 1.5).formatted, isNot(contains('₽')));
      expect(const MessageCost(cost: 1.5).formatted, isNot(contains(r'$')));
    });

    test('L10 — CurrencyFormat.amountText: единая политика сумм', () {
      // Граничные значения политики.
      expect(CurrencyFormat.amountText(0), '0,00');
      expect(CurrencyFormat.amountText(0.01), '0,01');
      expect(CurrencyFormat.amountText(0.86105448), '0,86');
      expect(CurrencyFormat.amountText(2.5), '2,50');
      expect(CurrencyFormat.amountText(0.001234), '0,0012');
      expect(CurrencyFormat.amountText(0.001), '0,001');
      expect(CurrencyFormat.amountText(0.000001), '< 0,0001');
      expect(CurrencyFormat.amountText(0.0000012345), '< 0,0001');
    });
  });

  group('L10 — строка стоимости в чате (MessageView)', () {
    Widget host(ChatMessage msg) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(message: msg),
            ),
          ),
        );

    void setShowCost(bool value) {
      final was = settings.showCost;
      addTearDown(() => settings.setShowCost(was));
      settings.setShowCost(value);
    }

    testWidgets('L10-MONEY-T-FACT-UI: факт 0.86105448 под ответом — '
        '«≈ 0,86 ₽», без восьми знаков', (tester) async {
      setShowCost(true);

      await tester.pumpWidget(host(ChatMessage(
        id: 'l10-fact',
        role: 'assistant',
        content: 'Ответ',
        parts: const <MessagePart>[
          TextPart(
            '',
            cost: MessageCost(cost: 0.86105448, currency: 'RUB'),
          ),
        ],
      )));

      expect(find.text('0,86 ₽'), findsOneWidget);
      expect(find.textContaining('0,86105448'), findsNothing);
    });

    testWidgets('L10-MONEY-T-ESTIMATE-UI: оценка помечена «(оценка)»',
        (tester) async {
      setShowCost(true);

      await tester.pumpWidget(host(ChatMessage(
        id: 'l10-estimate',
        role: 'assistant',
        content: 'Ответ',
        parts: const <MessagePart>[
          TextPart(
            '',
            cost: MessageCost(cost: 1.25, currency: 'RUB', isEstimate: true),
          ),
        ],
      )));

      expect(find.text('≈ 1,25 ₽ (оценка)'), findsOneWidget);
      // Факт от помеченной оценки не отличить нельзя: факт без пометки.
      expect(find.textContaining('(оценка)'), findsOneWidget);
    });

    testWidgets('L10-MONEY-T-UNKNOWN-UI: ни суммы, ни токенов — денежная '
        'честно «Стоимость неизвестна» (L51)', (tester) async {
      setShowCost(true);

      await tester.pumpWidget(host(ChatMessage(
        id: 'l10-unknown',
        role: 'assistant',
        content: 'Ответ',
        parts: const <MessagePart>[TextPart('', cost: MessageCost())],
      )));

      // Ни выдуманного рубля, ни доллара, ни нуля.
      expect(find.textContaining('₽'), findsNothing);
      expect(find.textContaining(r'\$'), findsNothing);
      expect(find.text('Стоимость неизвестна'), findsOneWidget);
      expect(find.textContaining('0,00'), findsNothing);
    });
  });
}
