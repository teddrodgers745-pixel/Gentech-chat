// Copyright (c) 2026 Minkail. All rights reserved.
//
// L59 (живой скрин Tedd 2026-12-28): запрос «Салют бро, сделай
// небольшой пдф файл на тему частичного репрограммирования», поиск и
// размышления включены, приложение сворачивали — итогом была карточка
// «Ошибка генерации. Ответ модели неполный: провайдер завершил поток
// с finish_reason «length»» с кнопкой «Повторить».
//
// Причина по коду: max_tokens в запрос не отправлялся вовсе, действовало
// умолчание провайдера, которое размышления+поиск+документ съели до
// лимита; length превращался в UnknownGenError, карточка ошибки прятала
// частичный текст и стоимость, interrupted-путь знал только
// network/timeout в фоне.
//
// Здесь фиксируется: length/обрыв — типизированная неполнота с
// человеческим текстом, частичный текст и usage доходят до чата,
// документальному запросу уходит лимит вывода из каталога, а стриминг
// документа показывает прогресс вместо сырого текста, который потом
// сворачивался в карточку. Обычный ответ стримится текстом как раньше.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/widgets/message_view.dart';

String _longDocument() {
  final buf = StringBuffer()
    ..writeln('# Частичное репрограммирование')
    ..writeln()
    ..writeln('Частичное репрограммирование возвращает клеткам '
        'признаки молодости без потери их специализации.');
  for (var i = 0; i < 12; i++) {
    buf
      ..writeln()
      ..writeln('Абзац $i про факторы Яманаки, эпигенетические часы '
          'и безопасность подхода для тканей организма.');
  }
  buf
    ..writeln()
    ..writeln('ФИНАЛЬНЫЙМАРКЕР в самом конце документа.');
  return buf.toString();
}

GeneratedFileMeta _meta(String sourceText) => GeneratedFileMeta(
      fileName: 'Частичное-репрограммирование.pdf',
      format: 'pdf',
      mimeType: 'application/pdf',
      sizeBytes: 24576,
      pageCount: 2,
      localPath: '/nonexistent/reprogramming.pdf',
      sourceHash: generatedFileSourceHash(sourceText),
      createdAt: DateTime(2026, 12, 28, 6, 59),
    );

void main() {
  group('L59-LENGTH: вид и текст неполного ответа', () {
    test('length: человеческий текст без finish_reason', () {
      expect(
        ChatService.incompleteKindOf(sawDone: true, finishReason: 'length'),
        'length',
      );
      final reason = ChatService.incompleteReasonOf(
        sawDone: true,
        finishReason: 'length',
      );
      expect(reason, contains('лимита длины ответа'));
      expect(reason, isNot(contains('finish_reason')));
      expect(reason, isNot(contains('[DONE]')));
    });

    test('оборванный поток и фильтр — свои виды, stop/tool_calls полны',
        () {
      expect(
        ChatService.incompleteKindOf(sawDone: false, finishReason: ''),
        'broken_stream',
      );
      expect(
        ChatService.incompleteReasonOf(sawDone: false, finishReason: ''),
        contains('оборвалось'),
      );
      expect(
        ChatService.incompleteKindOf(
            sawDone: true, finishReason: 'content_filter'),
        'content_filter',
      );
      for (final fr in <String>['stop', 'tool_calls', 'function_call']) {
        expect(
          ChatService.incompleteKindOf(sawDone: false, finishReason: fr),
          '',
          reason: fr,
        );
        expect(
          ChatService.incompleteReasonOf(sawDone: true, finishReason: fr),
          '',
          reason: fr,
        );
      }
    });

    test('max_tokens: только документ и только значение каталога', () {
      expect(
        ChatService.maxTokensForRequest(
          documentRequest: true,
          catalogMaxCompletionTokens: 16384,
        ),
        16384,
      );
      // Обычный ответ: поле не добавляется, умолчание провайдера.
      expect(
        ChatService.maxTokensForRequest(
          documentRequest: false,
          catalogMaxCompletionTokens: 16384,
        ),
        isNull,
      );
      // Каталог лимит не сообщил — не выдумываем.
      expect(
        ChatService.maxTokensForRequest(
          documentRequest: true,
          catalogMaxCompletionTokens: null,
        ),
        isNull,
      );
      // Каталог перечислил параметры и max_tokens среди них нет.
      expect(
        ChatService.maxTokensForRequest(
          documentRequest: true,
          catalogMaxCompletionTokens: 16384,
          supportedParams: const <String>['temperature', 'tools'],
        ),
        isNull,
      );
      expect(
        ChatService.maxTokensForRequest(
          documentRequest: true,
          catalogMaxCompletionTokens: 16384,
          supportedParams: const <String>['max_tokens', 'tools'],
        ),
        16384,
      );
    });
  });

  group('L59-LENGTH-STREAM: частичный текст и usage не теряются', () {
    late HttpServer server;
    late Map<String, dynamic> lastRequest;

    setUp(() async {
      // flutter_test мокает HttpClient на 400; локальной фикстуре нужен
      // настоящий клиент (как в l10_reasoning_e2e).
      HttpOverrides.global = null;
      lastRequest = <String, dynamic>{};
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async {
      await server.close(force: true);
    });

    void startFixture(String sse) {
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        lastRequest = Map<String, dynamic>.from(jsonDecode(body) as Map);
        request.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        request.response.write(sse);
        await request.response.close();
      });
    }

    Future<(List<StreamChunk>, Object?)> collect({
      int? maxTokens,
    }) async {
      final chunks = <StreamChunk>[];
      Object? error;
      try {
        await for (final chunk in ChatService().sendMessage(
          baseUrl: 'http://127.0.0.1:${server.port}',
          apiKey: 'fixture',
          model: 'example',
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'Сделай пдф'},
          ],
          stream: true,
          maxTokens: maxTokens,
        )) {
          chunks.add(chunk);
        }
      } catch (e) {
        error = e;
      }
      return (chunks, error);
    }

    test('length с частичным текстом: текст и usage дошли, вид length, '
        'max_tokens каталога в теле запроса', () async {
      startFixture(
        'data: {"choices":[{"delta":{"content":"Частичный текст '
        'документа"}}]}\n\n'
        'data: {"choices":[{"delta":{},"finish_reason":"length"}],'
        '"usage":{"prompt_tokens":10,"completion_tokens":20,'
        '"total_tokens":30,"cost_rub":0.5}}\n\n'
        'data: [DONE]\n\n',
      );
      final (chunks, error) = await collect(maxTokens: 16384);

      expect(lastRequest['max_tokens'], 16384);
      expect(chunks.map((c) => c.content).join(),
          contains('Частичный текст документа'));
      final usages = <Map<String, dynamic>>[
        for (final c in chunks)
          if (c.usage != null) c.usage!,
      ];
      expect(usages, hasLength(1));
      expect(usages.first['cost_rub'], 0.5);
      expect(error, isA<ChatServiceException>());
      final e = error! as ChatServiceException;
      expect(e.incompleteKind, 'length');
      expect(e.isIncomplete, isTrue);
      expect(e.message, contains('лимита длины ответа'));
      expect(e.message, isNot(contains('finish_reason')));
    });

    test('length без текста (лимит ушёл на размышления): вид length, '
        'без maxTokens поле в запрос не добавляется', () async {
      startFixture(
        'data: {"choices":[{"delta":{"reasoning":"думаю про '
        'репрограммирование"}}]}\n\n'
        'data: {"choices":[{"delta":{},"finish_reason":"length"}]}\n\n'
        'data: [DONE]\n\n',
      );
      final (chunks, error) = await collect();

      expect(lastRequest.containsKey('max_tokens'), isFalse);
      expect(chunks.map((c) => c.content).join().trim(), isEmpty);
      expect(chunks.map((c) => c.reasoning).join(),
          contains('репрограммирование'));
      expect(error, isA<ChatServiceException>());
      expect((error! as ChatServiceException).incompleteKind, 'length');
    });
  });

  group('L59-CARD: карточка документа сразу, без сырого стриминга', () {
    Future<void> pumpMessage(
      WidgetTester tester,
      ChatMessage message, {
      bool streaming = false,
      VoidCallback? onContinueInterrupted,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(
                message: message,
                streaming: streaming,
                chatId: 'c1',
                onOpenCanvas: () {},
                onMakeFile: (_) async {},
                onRebuildFile: () async {},
                onContinueInterrupted: onContinueInterrupted,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('стриминг документа: прогресс, сырого текста и карточки '
        'ещё нет; по завершении — сразу карточка', (tester) async {
      final content = _longDocument();
      final message = ChatMessage(
        id: 'm-doc',
        role: 'assistant',
        content: content,
        chatToolId: 'create_document',
        requestedFileFormat: 'pdf',
        errorCode: 'streaming',
      );
      await pumpMessage(tester, message, streaming: true);
      expect(find.byKey(const ValueKey('document_streaming_progress')),
          findsOneWidget);
      expect(find.textContaining('Готовлю документ'), findsOneWidget);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
      expect(find.byKey(const ValueKey('document_file_card')),
          findsNothing);

      // Завершение: тот же текст, карточка итогом, хвост скрыт.
      message
        ..errorCode = ''
        ..generatedFile = _meta(content.trim());
      await pumpMessage(tester, message);
      expect(find.byKey(const ValueKey('document_streaming_progress')),
          findsNothing);
      expect(find.byKey(const ValueKey('document_file_card')),
          findsOneWidget);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('маркер streaming на сообщении прячет сырой документ, '
        'даже когда флаг списка погас (карточка инструмента ниже)',
        (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm-doc2',
          role: 'assistant',
          content: _longDocument(),
          requestedFileFormat: 'pdf',
          errorCode: 'streaming',
        ),
      );
      expect(find.byKey(const ValueKey('document_streaming_progress')),
          findsOneWidget);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('обычный ответ стримится текстом как раньше',
        (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm-plain',
          role: 'assistant',
          content: 'Обычный ответ с МАРКЕРОМ внутри.',
          errorCode: 'streaming',
        ),
        streaming: true,
      );
      expect(find.byKey(const ValueKey('document_streaming_progress')),
          findsNothing);
      expect(find.textContaining('МАРКЕРОМ'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('length с частичным текстом: не «Ошибка генерации», '
        'текст виден, «Продолжить» зовёт продолжение', (tester) async {
      var continued = false;
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm-length',
          role: 'assistant',
          content: 'Частичный текст документа, оборвавшийся на лимите.',
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
          errorCode: 'interrupted',
          errorText: 'Модель достигла лимита длины ответа и не успела '
              'закончить. Частичный текст сохранён; «Продолжить» '
              'допишет его с того же места новым платным запросом.',
        ),
        onContinueInterrupted: () => continued = true,
      );
      expect(find.text('Ошибка генерации'), findsNothing);
      expect(find.textContaining('Частичный текст документа'),
          findsWidgets);
      expect(find.textContaining('лимита длины ответа'), findsWidgets);
      expect(find.textContaining('finish_reason'), findsNothing);
      await tester.tap(
          find.byKey(const ValueKey('message_interrupted_continue')));
      await tester.pump();
      expect(continued, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('length без текста: честное объяснение лимита и '
        '«Продолжить» как новый платный запрос', (tester) async {
      var continued = false;
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm-length-empty',
          role: 'assistant',
          content: '',
          reasoning: 'Размышления съели весь лимит вывода.',
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
          errorCode: 'interrupted',
          errorText: 'Модель достигла лимита длины ответа, не успев '
              'написать текст: лимит мог уйти на размышления и поиск. '
              '«Продолжить» отправит новый платный запрос; если '
              'повторится, отключите размышления или поиск либо '
              'попросите документ короче.',
        ),
        onContinueInterrupted: () => continued = true,
      );
      expect(find.text('Ошибка генерации'), findsNothing);
      expect(find.textContaining('не успев написать текст'),
          findsWidgets);
      expect(find.textContaining('новый платный запрос'), findsWidgets);
      await tester.tap(
          find.byKey(const ValueKey('message_interrupted_continue')));
      await tester.pump();
      expect(continued, isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
