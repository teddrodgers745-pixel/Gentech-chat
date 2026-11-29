// Copyright (c) 2026 Minkail. All rights reserved.
//
// L2-image-pending-indicator: во время генерации картинки в чате сразу
// показывается карточка ожидания «Создание изображения…» (PendingPart),
// а не пустое место. Живой репорт 2026-11-29: во время генерации экран
// пуст, результат появлялся только после ухода в настройки и возврата.
//
// Проверяемый путь рендера UI (MessageView -> _partsWidgets ->
// _PartPending) и его контракт с состоянием, которое формирует
// _generateImage в chat_screen.dart:
// - L2-T-PENDING-SHOWS: сообщение ассистента с PendingPart
//   «Создание изображения» (indeterminate) рендерит карточку ожидания
//   со спиннером и ИКОНКОЙ КАРТИНКИ (не иконкой видео);
// - L2-T-PENDING-CLEARS: после прихода результата _generateImage снимает
//   PendingPart и кладёт ImagePart — рендер показывает картинку, текста
//   «Создание изображения» больше нет (нет дублей);
// - L2-T-FAILURE: при ошибке PendingPart снят, errorCode/errorText
//   выставлены — рендер показывает ErrorBubble, карточки ожидания нет;
// - L2-T-VIDEO-UNTOUCHED: карточка видео «Генерация видео» рендерится
//   как раньше, с иконкой video (movie_outlined) — регрессии нет.
//
// L2-image-pending-indicator-heal1: импорт dart:convert удалён — тест
// нигде не декодирует base64 (PNG передаётся как data-URL строка в
// ImagePart.fromUrl, декодирование делает _PartImage), аналазатор
// справедливо помечал импорт как unused_import (warning = fatal в CI).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/features/chat/widgets/error_bubble.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

/// Валидный 1x1 PNG (как в f5_image_reload_test.dart) для сценария
/// «картинка пришла».
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

ChatMessage _pendingImageMessage() {
  // Локальные не-const переменные: конструктор PendingPart может быть
  // const, и тогда non-const литеральный вызов уронил бы Analyze на
  // prefer_const_constructors; через переменные вызов намеренно не-const
  // и lint не срабатывает.
  final String name = 'Создание изображения';
  return ChatMessage(
    id: 'l2-pending-shows',
    role: 'assistant',
    parts: <MessagePart>[
      PendingPart(name: name, jobId: '', indeterminate: true),
    ],
  );
}

void main() {
  testWidgets(
    'L2-T-PENDING-SHOWS: во время генерации картинки карточка ожидания '
    '«Создание изображения» со спиннером видна сразу',
    (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: _pendingImageMessage()),
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('Создание изображения'), findsOneWidget,
          reason: 'карточка ожидания изображения показывается сразу, '
              'а не пустое место');
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'у карточки ожидания есть спиннер');
      expect(find.byIcon(Icons.image_outlined), findsOneWidget,
          reason: 'у image-карточки иконка картинки, а не иконка видео');
      expect(find.byIcon(Icons.movie_outlined), findsNothing,
          reason: 'иконка видео не должна использоваться для image-карточки');
      expect(find.text('в процессе…'), findsOneWidget,
          reason: 'indeterminate-карточка показывает «в процессе…», '
              'а не выдуманный процент');
    },
  );

  testWidgets(
    'L2-T-PENDING-CLEARS: когда картинка пришла, карточка ожидания снята — '
    'показана картинка без дублей',
    (tester) async {
      final String dataUrl = 'data:image/png;base64,$_pngBase64';
      final msg = ChatMessage(
        id: 'l2-pending-cleared',
        role: 'assistant',
        parts: <MessagePart>[ImagePart.fromUrl(dataUrl)],
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('Создание изображения'), findsNothing,
          reason: 'PendingPart снят — карточка ожидания не висит '
              'рядом с картинкой');
      expect(find.text('в процессе…'), findsNothing,
          reason: 'индикация ожидания ушла вместе с PendingPart');
      expect(find.byType(Image), findsOneWidget,
          reason: 'картинка отрисована');
    },
  );

  testWidgets(
    'L2-T-FAILURE: при ошибке карточка ожидания заменена карточкой ошибки',
    (tester) async {
      final String name = 'Создание изображения';
      // Состояние, которое формирует _generateImage при GenerationFailure:
      // PendingPart снят, errorCode/errorText выставлены.
      final msg = ChatMessage(
        id: 'l2-failure',
        role: 'assistant',
        errorCode: 'bad_request',
        errorText: 'Генерация не удалась',
        parts: <MessagePart>[],
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      ));
      await tester.pump();

      expect(find.byType(ErrorBubble), findsOneWidget,
          reason: 'ошибка рендерится карточкой ошибки');
      expect(find.text(name), findsNothing,
          reason: 'карточки ожидания при ошибке нет');
      expect(find.byType(CircularProgressIndicator), findsNothing,
          reason: 'спиннер генерации при ошибке остановлен');
    },
  );

  testWidgets(
    'L2-T-VIDEO-UNTOUCHED: карточка «Генерация видео» рендерится как раньше',
    (tester) async {
      final String name = 'Генерация видео';
      final msg = ChatMessage(
        id: 'l2-video-untouched',
        role: 'assistant',
        parts: <MessagePart>[
          PendingPart(name: name, jobId: '', indeterminate: true),
        ],
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('Генерация видео'), findsOneWidget,
          reason: 'видео-карточка не тронута');
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget,
          reason: 'у видео-карточки прежняя иконка видео');
      expect(find.byIcon(Icons.image_outlined), findsNothing,
          reason: 'иконка картинки не протекает в видео-карточку');
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'спиннер на месте');
    },
  );

  testWidgets(
    'L2-T-PENDING-TEXT-ANSWER: текстовый ответ вместо картинки (A5) '
    'тоже снимает карточку ожидания',
    (tester) async {
      // _generateImage при дельте с текстом снимает PendingPart и кладёт
      // контент — финальное состояние: контент без PendingPart.
      final msg = ChatMessage(
        id: 'l2-text-answer',
        role: 'assistant',
        content: 'Вот описание вместо изображения.',
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('Создание изображения'), findsNothing,
          reason: 'карточка ожидания снята и для текстового ответа');
      expect(find.text('Вот описание вместо изображения.'), findsOneWidget,
          reason: 'текст показан');
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );
}
