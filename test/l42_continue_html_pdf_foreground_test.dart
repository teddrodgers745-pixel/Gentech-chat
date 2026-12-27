// Copyright (c) 2026 Minkail. All rights reserved.

// L42 (живой кейс Tedd 2026-12-26): запрос «Создай пдф…» прервался
// в фоне, «Продолжить» потерял контекст документа и модель написала
// преамбулу с HTML и инструкцией по ручной печати вместо карточки
// PDF. Решение Tedd: HTML не вырезать, дать перевод в PDF одним
// кликом; остальное разрешено.
// - «Продолжить» несёт снимок исходного запроса: инструмент,
//   формат, поиск, модель и настройки; инструкция запрещает
//   преамбулу «не могу прикрепить PDF»;
// - HTML → PDF печатью WebView, меню форматов содержит PDF,
//   возврат к HTML даёт исходник как есть, ошибка печати честная;
// - foreground service: одно уведомление на параллельные
//   генерации, стоп при нуле, отказ в уведомлении деградирует.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_downloads/gentech_downloads.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/file_intent.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/features/chat/continuation_context.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('L42-CONTEXT: снимок запроса для «Продолжить»', () {
    const context = TextRequestContext(
      chatToolId: 'create_document',
      requestedFileFormat: 'pdf',
      apiText: 'скрипт документа\n\nЗадание пользователя: Создай пдф '
          'про гистоны',
      searchEnabled: true,
      searchMode: 'provider',
      searchToolModel: 'search-model',
      webSearchSupported: true,
      reasoningLevel: 'low',
      systemPrompt: 'системный промпт',
      temperature: 0.4,
      stream: true,
      toolNeedsFetch: true,
      toolFetchUrls: <String>['https://example.org/a'],
      attachments: <ContinuationAttachment>[
        ContinuationAttachment(name: 'статья.pdf', path: '/tmp/a.pdf'),
      ],
      preliminaryUsage: <String, dynamic>{
        'prompt_tokens': 10,
        'completion_tokens': 2,
        'cost': 0.05,
      },
      capsReasoning: true,
      capsReasoningLevels: <String>['minimal', 'low', 'high'],
      capsReasoningDefault: 'low',
    );

    test('контекст переживает сериализацию сообщения и перезапуск', () {
      final message = ChatMessage(
        id: 'u1',
        role: 'user',
        content: 'Создай пдф про гистоны',
        generationSnapshot: GenerationSnapshot(
          route: 'text',
          modelId: 'minimax/m4',
          connectionId: 'polza',
          connectionBaseUrl: 'https://polza.ai/api/v1',
          prompt: 'Создай пдф про гистоны',
          parameters: context.toParameters(),
        ),
      );
      final restored = ChatMessage.fromJson(
        jsonDecode(jsonEncode(message.toJson())) as Map<String, dynamic>,
      );
      final snap = restored.generationSnapshot;
      expect(snap, isNotNull);
      expect(snap!.modelId, 'minimax/m4');
      final ctx = TextRequestContext.fromParameters(snap.parameters);
      expect(ctx, isNotNull);
      expect(ctx!.chatToolId, 'create_document');
      expect(ctx.requestedFileFormat, 'pdf');
      expect(ctx.isDocument, isTrue);
      expect(ctx.searchEnabled, isTrue);
      expect(ctx.searchMode, 'provider');
      expect(ctx.reasoningLevel, 'low');
      expect(ctx.attachments.single.path, '/tmp/a.pdf');
      expect(ctx.preliminaryUsage?['cost'], 0.05);
      expect(ctx.capsReasoningLevels, <String>['minimal', 'low', 'high']);
    });

    test('старый снимок без маркера контекста даёт null, не выдумку', () {
      expect(
        TextRequestContext.fromParameters(
            <String, dynamic>{'chatToolId': 'create_document'}),
        isNull,
      );
    });

    test('инструкция документа: дописать, файл собирает приложение, '
        'без преамбулы и ручной печати', () {
      final text = continuationInstruction(context, hasPartial: true);
      expect(text, contains('Продолжи ровно с того места'));
      expect(text, contains('не повторяй уже написанное'));
      expect(text, contains('формате PDF'));
      expect(text, contains('Готовый файл собирает само приложение'));
      expect(text, contains('Не пиши, что не можешь прикрепить'));
      expect(text, contains('HTML-документ допустим'));
    });

    test('обычный чат: продолжение без документа и карточки', () {
      const plain = TextRequestContext(apiText: 'расскажи про гистоны');
      final text = continuationInstruction(plain, hasPartial: false);
      expect(text, contains('Выполни исходное задание целиком'));
      expect(text, isNot(contains('карточку файла')));
    });
  });

  testWidgets('L42-CONTINUE: кнопка зовёт продолжение, а не повтор',
      (tester) async {
    var continued = false;
    var regenerated = false;
    final msg = ChatMessage(
      id: 'l42-int',
      role: 'assistant',
      content: 'Частичный документ, оборвавшийся в фоне.',
      errorCode: 'interrupted',
      errorText: 'Ответ прервался, пока приложение было свёрнуто. '
          'Частичный текст сохранён; «Продолжить» допишет его с того '
          'же места.',
      chatToolId: 'create_document',
      requestedFileFormat: 'pdf',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(
              message: msg,
              onRegenerate: () => regenerated = true,
              onContinueInterrupted: () => continued = true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Частичный документ'), findsWidgets);
    await tester.tap(
        find.byKey(const ValueKey('message_interrupted_continue')));
    await tester.pump();
    expect(continued, isTrue);
    expect(regenerated, isFalse);
  });

  group('L42-HTML-PDF: HTML одним кликом в PDF, HTML не вырезается', () {
    const html = '<!doctype html><html><head><title>Гистоны</title>'
        '<style>@page { size: A4; margin: 18mm; }'
        '.document { width: 210mm; padding: 20mm; }</style></head>'
        '<body><div class="document"><h1>Связь старения</h1>'
        '<p>Текст со ссылкой '
        '<a href="https://pmc.ncbi.nlm.nih.gov/articles/PMC4448683/">'
        'PMC4448683</a>.</p></div></body></html>';
    const source = GeneratedFileSource(
      title: 'Связь старения с рециклингом гистонов',
      text: html,
      type: CanvasDocType.html,
      language: 'html',
    );

    test('PDF есть в форматах карточки и меню Canvas, HTML рядом', () {
      expect(availableGeneratedFormats(CanvasDocType.html, 'html'),
          <String>['html', 'pdf', 'txt']);
      expect(canvasExportFormats(CanvasDocType.html, 'html'),
          <String>['html', 'pdf', 'txt']);
      expect(
          isSupportedGeneratedFormat('pdf', CanvasDocType.html, 'html'),
          isTrue);
      // Готовый файл без формата из HTML по-прежнему HTML:
      // PDF выбирается одним кликом, а не подменяет документ молча.
      expect(resolveGeneratedFormat('file', CanvasDocType.html, 'html'),
          'html');
    });

    test('печатная нормализация убирает двойные поля, исходник цел',
        () {
      final prepared = prepareHtmlForPdfPrint(html);
      expect(prepared, contains('gentech-print-normalize'));
      expect(prepared, contains('@page { size: A4; margin: 12mm; }'));
      expect(prepared, contains('.document, .page, .sheet'));
      expect(prepared, contains('print-color-adjust: exact'));
      // Исходный HTML не изменён: нормализация только в копии печати.
      expect(html, isNot(contains('gentech-print-normalize')));
      expect(prepared, contains('PMC4448683'));
    });

    test('сборка PDF из HTML идёт печатью и даёт мету со страницами',
        () async {
      String? printedHtml;
      String? printedTitle;
      final data = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'pdf',
        htmlPdfPrinter: ({required html, required title}) async {
          printedHtml = html;
          printedTitle = title;
          return (
            bytes: Uint8List.fromList('%PDF-fake\n%%EOF'.codeUnits),
            pageCount: 7,
          );
        },
      );
      expect(data.format, 'pdf');
      expect(data.mimeType, 'application/pdf');
      expect(data.pageCount, 7);
      expect(data.fileName, endsWith('.pdf'));
      expect(printedHtml, contains('gentech-print-normalize'));
      expect(printedTitle, contains('Связь старения'));
    });

    test('возврат к HTML: документ цел, экспорт изолирован (L49-B4)', () async {
      final data = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'html',
      );
      expect(data.format, 'html');
      // L49-B4: экспортируемый HTML санитизируется и несёт CSP
      // script-src 'none'; содержимое документа сохраняется.
      final exported = utf8.decode(data.bytes);
      expect(exported, contains('Связь старения'));
      expect(exported, contains('PMC4448683'));
      expect(exported, contains("script-src 'none'"));
    });

    test('ошибка печати честная, HTML не теряется', () async {
      await expectLater(
        buildGeneratedFileData(
          source: source,
          requestedFormat: 'pdf',
          htmlPdfPrinter: ({required html, required title}) async =>
              throw StateError('Печать HTML не отдала PDF'),
        ),
        throwsStateError,
      );
      final back = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'html',
      );
      expect(utf8.decode(back.bytes), contains('Связь старения'));
    });

    test('экспорт Canvas HTML в PDF той же печатью', () async {
      final data = await buildCanvasExportData(
        title: 'Гистоны',
        text: html,
        type: CanvasDocType.html,
        language: 'html',
        format: 'pdf',
        htmlPdfPrinter: ({required html, required title}) async => (
          bytes: Uint8List.fromList('%PDF-canvas\n%%EOF'.codeUnits),
          pageCount: 3,
        ),
      );
      expect(data.name, endsWith('.pdf'));
      expect(data.mime, 'application/pdf');
      expect(String.fromCharCodes(data.bytes), '%PDF-canvas\n%%EOF');
    });
  });

  group('L42-FOREGROUND: служба генерации', () {
    const channel = MethodChannel('app.gentech/downloads');
    final calls = <MethodCall>[];
    var permissionGranted = true;

    setUp(() {
      calls.clear();
      permissionGranted = true;
      GenerationForegroundService.resetForTest();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'notificationPermission' => permissionGranted,
          'generationService' => true,
          _ => null,
        };
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      GenerationForegroundService.resetForTest();
    });

    test('параллельные генерации — одна служба со счётчиком, '
        'стоп при нуле', () async {
      await GenerationForegroundService.sync(1);
      await GenerationForegroundService.sync(2);
      await GenerationForegroundService.sync(1);
      expect(GenerationForegroundService.runningForTest, isTrue);
      await GenerationForegroundService.sync(0);
      expect(GenerationForegroundService.runningForTest, isFalse);

      final serviceCalls = calls
          .where((c) => c.method == 'generationService')
          .map((c) => (c.arguments as Map)['count'])
          .toList();
      expect(serviceCalls, <int>[1, 2, 1, 0]);
      // Разрешение спрашивается один раз, не на каждую генерацию.
      expect(
        calls.where((c) => c.method == 'notificationPermission').length,
        1,
      );
    });

    test('отказ в уведомлении: служба не стартует, генерация цела',
        () async {
      permissionGranted = false;
      await GenerationForegroundService.sync(1);
      await GenerationForegroundService.sync(2);
      expect(GenerationForegroundService.runningForTest, isFalse);
      expect(
        calls.where((c) => c.method == 'generationService'),
        isEmpty,
      );
      // Повторно диалог в том же процессе не дёргаем.
      expect(
        calls.where((c) => c.method == 'notificationPermission').length,
        1,
      );
    });

    test('в простое служба не запускается', () async {
      await GenerationForegroundService.sync(0);
      expect(calls, isEmpty);
    });
  });
}
