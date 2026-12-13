// Copyright (c) 2026 Minkail. All rights reserved.
//
// F3-cost-line-3: строка стоимости/токенов под ответом модели.
//
// F3-T-COST-LINE-BOTH: MessageCost с суммой и токенами рендерит ОБА —
// стоимость и токены, формат «≈ X ₽ · N ток.» (приёмка F3-LIVE-COST-LINE).
//
// F3-T-COST-LINE-TOKENS-ONLY: MessageCost без суммы (null cost) рендерит
// ТОЛЬКО токены — ни «≈ 0,00 ₽», ни «$0,00», ни «Стоимость неизвестна»
// (приёмка F3-LIVE-COST-TOKENS-ONLY, контракт R4/R6 тест 2).
//
// F3-COST-TOGGLE (обновление, 2026-11-27; прецедент — обновление теста
// парсера reasoning в R4): старый тест F3-T-COST-LINE-SETTING-OFF
// зацементировал БАГ — ранний return в MessageView._costWidgets гасил
// ВСЮ строку (и стоимость, и токены) при выключенном тумблере showCost.
// Живой тест: «при выключении стоимости токены тоже уходят». Новое
// эталонное поведение (контракт R4/F3: токены — когда известны;
// стоимость — когда известна И включена):
//  - стоимость вкл + токены известны -> «≈ X ₽ · N ток.»;
//  - стоимость вкл + токенов нет -> «≈ X ₽»;
//  - стоимость выкл + токены известны -> «N ток.», без «≈ X ₽»;
//  - стоимость выкл + токенов нет -> строки нет вообще.
//
// J1-media-cost (обновление, 2026-11-29): ImagePart и VideoPart получили
// поле MessageCost? cost — фактическая стоимость генерации из usage
// ответа задачи (GET /v1/media/{id}) теперь доходит до UI. Контракт F3
// (тумблер showCost гейтит только сумму, токены — всегда) действует и
// для медиа-частей; медиа-часть без usage показывает честную строку
// «Стоимость неизвестна», без нуля и без падения.
//
// L10-money-format (обновление, 2026-12-12): денежная сумма в строке
// отображается по ЕДИНОЙ политике (CurrencyFormat.amountText): суммы
// от 0,01 — ровно два знака ('1,88 ₽'), положительные суммы меньше
// 0,01 — до четырёх знаков, ноль в округлении — '< 0,0001 ₽'. Хранилище
// сохраняет исходное число без округления; округляется только
// отображение. Прежние ожидания «полной точности в строке»
// ('1,875 ₽') зацементировали баг восьмизнакового «0,86105448 ₽»
// под картинкой — обновлены на новый контракт.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

/// Платформенный канал video_player (video_player_card): в тестовом
/// окружении нативного плеера нет, а VideoPlayerCard создаёт контроллер.
///
/// J1-media-cost-heal1: метод-канал мокается через setMockMethodCallHandler
/// (канал видео-плагина — MethodChannel с MethodCodec), а не
/// setMockDecodedMessageHandler: тот принимает MessageCodec<T>, поэтому
/// вывод T падал (could_not_infer).
///
/// J1-media-cost-heal2: setMockMethodCallHandler принимает САМ ОБЪЕКТ
/// MethodChannel, а не его .name — строка не присваивается параметру
/// типа MethodChannel (лог CI 46253420657). Импорт flutter/services
/// нужен для MethodChannel и MethodCall.
void mockVideoPlayerChannel(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _kVideoPlayerChannel,
    // «Висящий» ответ: контроллер остаётся неинициализированным, никакие
    // вызовы не декодируются в ошибки, строка стоимости рендерится
    // независимо от состояния плеера.
    (MethodCall message) async => Completer<Object?>().future,
  );
}

void unmockVideoPlayerChannel(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _kVideoPlayerChannel,
    null,
  );
}

const MethodChannel _kVideoPlayerChannel =
    MethodChannel('flutter.io/videoPlayer');

void main() {
  ChatMessage replyWithCost(MessageCost? cost) => ChatMessage(
        id: 'f3-cost-msg',
        role: 'assistant',
        content: 'Ответ модели',
        parts: cost == null
            ? const <MessagePart>[]
            : <MessagePart>[TextPart('', cost: cost)],
      );

  Widget host(ChatMessage msg) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      );

  /// Переключает showCost на [value] и возвращает прежнее значение
  /// в tearDown: тесты не должны зависеть от порядка в файле.
  void setShowCost(bool value) {
    final was = settings.showCost;
    addTearDown(() => settings.setShowCost(was));
    settings.setShowCost(value);
  }

  testWidgets(
    'F3-T-COST-LINE-BOTH: сумма и токены — оба показаны '
    '(«≈ 1,88 ₽ · 30 ток.»)',
    (tester) async {
      setShowCost(true);

      await tester.pumpWidget(host(replyWithCost(const MessageCost(
        cost: 1.875,
        currency: 'RUB',
        promptTokens: 10,
        completionTokens: 20,
      ))));

      // L10: единый формат — два знака от копейки; исходное число
      // сохраняется без округления, отображение человеческое.
      expect(find.text('≈ 1,88 ₽ · 30 ток.'), findsOneWidget);
      // Восьмизнаковое/полное значение больше не просачивается в строку.
      expect(find.text('≈ 1,875 ₽ · 30 ток.'), findsNothing);
    },
  );

  testWidgets(
    'F3-T-COST-LINE-AMOUNT-ONLY: стоимость включена, токенов нет — '
    'только сумма, без счётчиков',
    (tester) async {
      setShowCost(true);

      await tester.pumpWidget(host(replyWithCost(const MessageCost(
        cost: 1.875,
        currency: 'RUB',
      ))));

      expect(find.text('≈ 1,88 ₽'), findsOneWidget);
      expect(find.textContaining('ток.'), findsNothing);
    },
  );

  testWidgets(
    'F3-T-COST-LINE-TOKENS-ONLY: сумма неизвестна — только токены, '
    'ноль и «неизвестно» не подставляются',
    (tester) async {
      setShowCost(true);

      await tester.pumpWidget(host(replyWithCost(const MessageCost(
        promptTokens: 10,
        completionTokens: 20,
      ))));

      expect(find.text('30 ток.'), findsOneWidget);
      expect(find.text('≈ 0,00 ₽'), findsNothing);
      expect(find.text(r'$0,00'), findsNothing);
      expect(find.text('Стоимость неизвестна'), findsNothing);
    },
  );

  testWidgets(
    'F3-T-COST-TOGGLE-OFF-TOKENS-STAY: показ стоимости выключен, '
    'токены известны — показывается «30 ток.», суммы «≈ X ₽» нет',
    (tester) async {
      setShowCost(false);

      await tester.pumpWidget(host(replyWithCost(const MessageCost(
        cost: 1.875,
        currency: 'RUB',
        promptTokens: 10,
        completionTokens: 20,
      ))));

      // НОВОЕ поведение: токены остаются, стоимость скрыта.
      expect(find.text('30 ток.'), findsOneWidget);
      expect(find.textContaining('≈'), findsNothing);
      expect(find.text('≈ 1,88 ₽ · 30 ток.'), findsNothing);
      // Строка не исчезает целиком: именно это чинит живой дефект
      // «при выключении стоимости токены тоже уходят».
      expect(find.textContaining('ток.'), findsOneWidget);
    },
  );

  testWidgets(
    'F3-T-COST-TOGGLE-OFF-NO-TOKENS: показ стоимости выключен, '
    'токенов нет — строки нет вовсе',
    (tester) async {
      setShowCost(false);

      // Сумма известна, но скрыта тумблером, токенов нет: показывать
      // нечего — строка не рендерится (приёмка F3-LIVE-COST-TOGGLE).
      await tester.pumpWidget(host(replyWithCost(const MessageCost(
        cost: 1.875,
        currency: 'RUB',
      ))));

      expect(find.textContaining('ток.'), findsNothing);
      expect(find.textContaining('≈'), findsNothing);
    },
  );

  testWidgets(
    'F3-T-COST-TOGGLE-OFF-EMPTY-COST: выключенный тумблер и пустой '
    'MessageCost (ни суммы, ни токенов) — строки нет',
    (tester) async {
      setShowCost(false);

      await tester.pumpWidget(host(replyWithCost(const MessageCost())));

      expect(find.textContaining('ток.'), findsNothing);
      expect(find.textContaining('≈'), findsNothing);
    },
  );

  // ---------- J1-media-cost: стоимость медиа-генераций ----------

  const pngDataUrl =
      'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
      'AAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

  testWidgets(
    'J1-T-IMAGE-COST: ImagePart с cost из usage задачи — под картинкой '
    'строка стоимости: сумма ₽ (единый формат L10) и токены',
    (tester) async {
      setShowCost(true);

      final msg = ChatMessage(
        id: 'j1-image-cost',
        role: 'assistant',
        content: '',
        parts: <MessagePart>[
          const ImagePart.fromUrl(
            pngDataUrl,
            cost: MessageCost(
              cost: 1.875,
              currency: 'RUB',
              promptTokens: 10,
              completionTokens: 20,
            ),
          ),
        ],
      );
      await tester.pumpWidget(host(msg));
      await tester.pump(const Duration(milliseconds: 100));

      // Тот же формат и контракт, что у TextPart (F3 + L10).
      expect(find.text('≈ 1,88 ₽ · 30 ток.'), findsOneWidget);
      expect(find.text('≈ 1,875 ₽ · 30 ток.'), findsNothing);
    },
  );

  testWidgets(
    'J1-T-VIDEO-COST: VideoPart с cost из usage задачи (Seedance) — '
    'под видео строка стоимости: сумма ₽ и токены',
    (tester) async {
      setShowCost(true);
      mockVideoPlayerChannel(tester);
      addTearDown(() => unmockVideoPlayerChannel(tester));

      final msg = ChatMessage(
        id: 'j1-video-cost',
        role: 'assistant',
        content: '',
        parts: <MessagePart>[
          const VideoPart.fromUrl(
            'https://example.com/seedance.mp4',
            cost: MessageCost(
              cost: 2.5,
              currency: 'RUB',
              promptTokens: 10,
              completionTokens: 20,
            ),
          ),
        ],
      );
      await tester.pumpWidget(host(msg));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('≈ 2,50 ₽ · 30 ток.'), findsOneWidget);
      expect(find.text('≈ 0,00 ₽'), findsNothing);
    },
  );

  testWidgets(
    'J1-T-COST-OFF: показ стоимости выключен, медиа-часть с cost — '
    'сумма ₽ скрыта, токены показаны (контракт F3 и для медиа)',
    (tester) async {
      setShowCost(false);

      final msg = ChatMessage(
        id: 'j1-cost-off',
        role: 'assistant',
        content: '',
        parts: <MessagePart>[
          const ImagePart.fromUrl(
            pngDataUrl,
            cost: MessageCost(
              cost: 1.875,
              currency: 'RUB',
              promptTokens: 10,
              completionTokens: 20,
            ),
          ),
        ],
      );
      await tester.pumpWidget(host(msg));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('30 ток.'), findsOneWidget);
      expect(find.textContaining('≈'), findsNothing);
      expect(find.text('≈ 1,88 ₽ · 30 ток.'), findsNothing);
    },
  );

  testWidgets(
    'J1-T-COST-UNKNOWN: медиа-часть без usage (cost null) — строка '
    '«Стоимость неизвестна», без нуля и без падения',
    (tester) async {
      setShowCost(true);
      mockVideoPlayerChannel(tester);
      addTearDown(() => unmockVideoPlayerChannel(tester));

      final msg = ChatMessage(
        id: 'j1-cost-unknown',
        role: 'assistant',
        content: '',
        parts: <MessagePart>[
          const VideoPart.fromUrl('https://example.com/seedance.mp4'),
        ],
      );
      await tester.pumpWidget(host(msg));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Стоимость неизвестна'), findsOneWidget);
      expect(find.text('≈ 0,00 ₽'), findsNothing);
      expect(find.text('0 ₽'), findsNothing);
    },
  );
}
