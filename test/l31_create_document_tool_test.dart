// L31 «Создание документа» (Tedd, 2026-12-25): вход в Canvas через
// плюс-шторку. Инструмент отдаёт один цельный документ (markdown /
// самодостаточный HTML без CDN / один файл кода), приложение само
// открывает его в Canvas по завершении запроса, даже короткий.
// Уточняющий вопрос вместо документа помечен маркером «УТОЧНЕНИЕ:»
// в скрипте и Canvas не открывает. Обычные ответы сами не
// открываются, кнопка «В Canvas» у длинных ответов сохраняется.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/document_types.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';
import 'package:gentech_chat/widgets/message_view.dart';

ChatTool _tool(String id) => kChatTools.firstWhere((t) => t.id == id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  tearDown(() {
    selectedChatTool.value = null;
  });

  group('L31-TOOL: инструмент в шторке', () {
    test('восемь инструментов, создание документа открывает Canvas', () {
      expect(kChatTools.length, 8);
      final tool = _tool('create_document');
      expect(tool.title, 'Создание документа');
      expect(tool.subtitle, 'Документ, презентация или код — с правкой внутри');
      expect(tool.placeholder, 'Что создать? Документ, страницу, код…');
      expect(tool.opensCanvas, isTrue);
      expect(tool.multiTurn, isFalse);
      // Одноходовой: чип сбрасывается после отправки.
      expect(shouldResetChatToolAfterSend(tool), isTrue);
      // Остальные инструменты Canvas сами не открывают.
      for (final other in kChatTools.where((t) => t.id != tool.id)) {
        expect(other.opensCanvas, isFalse, reason: other.id);
      }
    });

    test('скрипт: один документ, HTML без CDN, маркер уточнения', () {
      // L60: скрипт собирается по типу и длине; дефолт инструмента —
      // документ+обычно, HTML/код — свои скрипты типов.
      final instruction = _tool('create_document').instruction;
      expect(instruction, contains('один цельный готовый документ'));
      expect(instruction, contains('только его'));
      expect(instruction, contains('без вступлений'));
      expect(instruction, contains('800–1500 слов'));
      expect(instruction, contains('«УТОЧНЕНИЕ:»'));
      expect(instruction, contains('один главный вопрос'));
      final html = buildDocumentInstruction(
          DocumentContentType.html, DocumentLength.normal);
      expect(html, contains('самодостаточный HTML'));
      expect(html, contains('без CDN'));
      expect(html, contains('JavaScript не пиши'));
      final code = buildDocumentInstruction(
          DocumentContentType.code, DocumentLength.normal);
      expect(code, contains('один файл'));
      expect(code, contains('указанием языка'));
    });

    testWidgets('шторка на маленьком экране: выбор, чип, placeholder',
        (tester) async {
      tester.view.physicalSize = const Size(480, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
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

      await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
      await tester.pumpAndSettle();
      // Восемь инструментов не разваливают шторку при высоте 480:
      // переполнения нет, список прокручивается до последнего.
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('chat_tool_exam_prep')),
        80,
        scrollable: find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('chat_tool_create_document')),
        -80,
        scrollable: find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat_tool_create_document')));
      await tester.pumpAndSettle();
      expect(selectedChatTool.value?.id, 'create_document');
      expect(find.byKey(const ValueKey('chat_tool_chip')), findsOneWidget);
      expect(find.text('Создание документа'), findsOneWidget);
      expect(
        find.text('Что создать? Документ, страницу, код…'),
        findsOneWidget,
      );

      // Крестик чипа отменяет, как у остальных инструментов.
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(selectedChatTool.value, isNull);
    });
  });

  group('L31-AUTOOPEN: решение авто-открытия', () {
    bool decide({
      bool opensCanvas = true,
      bool success = true,
      bool sameChat = true,
      String content = '# Письмо\n\nУважаемый арендодатель!',
    }) =>
        shouldAutoOpenCanvas(
          opensCanvas: opensCanvas,
          success: success,
          sameChat: sameChat,
          content: content,
        );

    test('инструмент + успех + тот же чат — открыть, даже короткий', () {
      expect(decide(), isTrue);
      expect(decide(content: 'Короткое письмо.'), isTrue);
      expect(
        decide(content: '```html\n<button>0</button>\n```'),
        isTrue,
      );
    });

    test('обычный ответ, ошибка и другой чат — не открывать', () {
      expect(decide(opensCanvas: false), isFalse);
      expect(decide(success: false), isFalse);
      expect(decide(sameChat: false), isFalse);
      expect(decide(content: '   '), isFalse);
    });

    test('уточняющий вопрос по маркеру — не открывать', () {
      expect(
        decide(content: 'УТОЧНЕНИЕ: для кого письмо и о чём?'),
        isFalse,
      );
      expect(isCanvasClarification('  уточнение: какой срок?'), isTrue);
      expect(isCanvasClarification('**УТОЧНЕНИЕ:** какой срок?'), isTrue);
      // Документ, лишь содержащий вопрос, уточнением не считается.
      expect(
        isCanvasClarification('# Письмо\n\nКогда вернёте залог?'),
        isFalse,
      );
    });
  });

  group('L31-CANDIDATE: короткий документ в обход порога', () {
    test('force открывает короткий markdown и код, без force — нет', () {
      expect(canvasCandidateFor('Короткое письмо.'), isNull);
      final letter = canvasCandidateFor('Короткое письмо.', force: true)!;
      expect(letter.type, CanvasDocType.markdown);

      const code = '```dart\nvoid main() {}\n```';
      expect(canvasCandidateFor(code), isNull);
      final forced = canvasCandidateFor(code, force: true)!;
      expect(forced.type, CanvasDocType.code);
      expect(forced.language, 'dart');
      expect(forced.text, 'void main() {}');

      expect(canvasCandidateFor('', force: true), isNull);
    });

    test('chatToolId переживает сериализацию, старая история — пустой', () {
      final message = ChatMessage(
        id: 'm1',
        role: 'assistant',
        content: 'Письмо.',
        chatToolId: 'create_document',
      );
      final restored = ChatMessage.fromJson(message.toJson());
      expect(restored.chatToolId, 'create_document');

      final old = ChatMessage.fromJson(<String, dynamic>{
        'id': 'm0',
        'role': 'assistant',
        'content': 'Старый ответ.',
      });
      expect(old.chatToolId, '');
    });
  });

  group('L31-ENTRY: кнопка переоткрытия короткого документа', () {
    testWidgets('документ инструмента — кнопка есть, уточнение — нет',
        (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  MessageView(
                    message: ChatMessage(
                      id: 'doc',
                      role: 'assistant',
                      content: 'Короткое письмо арендодателю.',
                      chatToolId: 'create_document',
                    ),
                    onOpenCanvas: () => opened++,
                  ),
                  MessageView(
                    message: ChatMessage(
                      id: 'ask',
                      role: 'assistant',
                      content: 'УТОЧНЕНИЕ: о чём письмо?',
                      chatToolId: 'create_document',
                    ),
                    onOpenCanvas: () => opened++,
                  ),
                  MessageView(
                    message: ChatMessage(
                      id: 'plain',
                      role: 'assistant',
                      content: 'Короткий обычный ответ.',
                    ),
                    onOpenCanvas: () => opened++,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('canvas_open')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('canvas_open')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('canvas_open')));
      await tester.pump();
      expect(opened, 1);
    });
  });
}
