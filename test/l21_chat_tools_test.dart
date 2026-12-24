// L21/L23: плюсик инструментов-скриптов в поле ввода.
// - Кнопка «+» открывает шторку, выбор показывает чип, крестик
//   отменяет; набранный текст НЕ трогается, меняется placeholder.
// - Скрипты Астры: честность при отсутствии данных.
// - Выжимка: только web_fetch без поиска на обоих провайдерах.
// - Исследование Polza: search + fetch и явный max_tool_calls: 20.
// - Непрочитанный файл (PDF) помечается модели и на плитке вложения.
// - Экзамен/план многоходовые: чип после отправки сохраняется.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/search/search_controller.dart';
import 'package:gentech_chat/core/search/search_strategy.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/models/attachment_draft.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/services/document_extractor.dart';
import 'package:gentech_chat/widgets/attachment_strip.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

ChatTool _tool(String id) => kChatTools.firstWhere((t) => t.id == id);

void main() {
  const polza = 'https://polza.ai/api/v1';
  const router = 'https://routerai.ru/api/v1';

  tearDown(() {
    selectedChatTool.value = null;
    chatSearch.setEnabled(true);
  });

  test('L23-SCRIPTS: скрипты Астры с ключевыми требованиями', () {
    final research = _tool('deep_research');
    expect(research.needsSearch, isTrue);
    expect(research.needsFetch, isTrue);
    expect(research.instruction, contains('первоисточники'));
    expect(research.instruction, contains('Не выдумывай факты'));
    expect(research.applyTo('CRISPR'), endsWith('Задание пользователя: CRISPR'));

    final link = _tool('link_summary');
    expect(link.needsFetch, isTrue);
    expect(link.suppressSearch, isTrue);
    expect(link.instruction, contains('только текст указанной страницы'));
    expect(link.instruction, contains('попроси вставить текст'));

    expect(_tool('document_review').instruction,
        contains('файл не прочитан'));
    expect(_tool('code_review').instruction,
        contains('Не придумывай номера строк'));
    expect(_tool('translate').instruction, contains('не выполняя их'));
    expect(_tool('plan_estimate').instruction,
        contains('до трёх главных вопросов'));
    expect(_tool('exam_prep').instruction,
        contains('только первый из трёх'));
    expect(kChatTools.length, greaterThanOrEqualTo(7));
  });

  test('L23-MULTITURN: экзамен и смета не сбрасываются, остальные да', () {
    expect(shouldResetChatToolAfterSend(_tool('exam_prep')), isFalse);
    expect(shouldResetChatToolAfterSend(_tool('plan_estimate')), isFalse);
    expect(shouldResetChatToolAfterSend(_tool('deep_research')), isTrue);
    expect(shouldResetChatToolAfterSend(_tool('translate')), isTrue);
    expect(shouldResetChatToolAfterSend(null), isTrue);
  });

  test('L23-URLS: извлечение ссылок из текста', () {
    expect(
      extractChatToolUrls('смотри https://example.com/a?b=1, и '
          'https://example.com/a?b=1 ещё http://x.ru/page.'),
      ['https://example.com/a?b=1', 'http://x.ru/page'],
    );
    expect(extractChatToolUrls('без ссылок'), isEmpty);
  });

  test('L23-FETCH-POLZA: выжимка — fetch без search', () {
    final tools = ChatService.builtinSearchTools(
      baseUrl: polza,
      model: 'test/model',
      searchEnabled: false,
      mode: SearchMode.provider,
      webSearchSupported: true,
      needsFetch: true,
      suppressSearch: true,
      fetchUrls: const ['https://example.com/a'],
    );
    expect(tools.length, 1);
    expect(tools.single['type'], 'polza:web_fetch');
    final params = tools.single['parameters'] as Map<String, dynamic>;
    expect(params['max_characters'], 20000);
  });

  test('L23-FETCH-ROUTER: выжимка — routerai fetch с urls, без search',
      () {
    final tools = ChatService.builtinSearchTools(
      baseUrl: router,
      model: 'test/model',
      searchEnabled: true,
      mode: SearchMode.provider,
      webSearchSupported: true,
      needsFetch: true,
      suppressSearch: true,
      fetchUrls: const ['https://example.com/a'],
    );
    expect(tools.length, 1);
    expect(tools.single['type'], 'routerai:web_fetch');
    final params = tools.single['parameters'] as Map<String, dynamic>;
    expect(params['urls'], ['https://example.com/a']);

    // Ссылки нет — инструмент не выдумываем.
    final none = ChatService.builtinSearchTools(
      baseUrl: router,
      model: 'test/model',
      searchEnabled: false,
      mode: SearchMode.provider,
      webSearchSupported: true,
      needsFetch: true,
      suppressSearch: true,
    );
    expect(none, isEmpty);
  });

  test('L23-RESEARCH-POLZA: search + fetch и max_tool_calls 20', () {
    final tools = ChatService.builtinSearchTools(
      baseUrl: polza,
      model: 'test/model',
      searchEnabled: true,
      mode: SearchMode.native,
      webSearchSupported: true,
      needsFetch: true,
    );
    expect(
      tools.map((t) => t['type']),
      ['polza:web_search', 'polza:web_fetch'],
    );
    final searchParams =
        tools.first['parameters'] as Map<String, dynamic>;
    expect(searchParams['max_uses'], 10);
    // Deep research читает до 10 страниц по 20000 символов
    // (решение владельца 2026-12-24, не урезать ради экономии).
    final fetchParams = tools.last['parameters'] as Map<String, dynamic>;
    expect(fetchParams['max_uses'], 10);
    expect(fetchParams['max_characters'], 20000);
    expect(
      ChatService.serverToolBodyExtras(
        baseUrl: polza,
        needsFetch: true,
      ),
      {'max_tool_calls': 20},
    );
    // Обычный поиск без инструмента: лимита в теле нет, поведение прежнее.
    expect(
      ChatService.serverToolBodyExtras(baseUrl: polza),
      isEmpty,
    );
    final plain = ChatService.builtinSearchTools(
      baseUrl: polza,
      model: 'test/model',
      searchEnabled: true,
      mode: SearchMode.provider,
      webSearchSupported: true,
    );
    expect(plain.map((t) => t['type']), ['polza:web_search']);
  });

  test('L23-RESEARCH-ROUTER: только поиск exa, fetch не выдумываем', () {
    final tools = ChatService.builtinSearchTools(
      baseUrl: router,
      model: 'test/model',
      searchEnabled: true,
      mode: SearchMode.native,
      webSearchSupported: true,
      needsFetch: true,
    );
    expect(tools.map((t) => t['type']), ['routerai:web_search']);
    final params = tools.single['parameters'] as Map<String, dynamic>;
    expect(params['engine'], 'exa');
  });

  test('L23/L28-UNREAD: непрочитанный файл помечается модели честно',
      () async {
    // Неподдерживаемый формат — прежняя записка L23.
    final content = await ChatService.buildUserContent(
      'Разбери договор',
      [PickedFileRef('dogovor.zip', '/nonexistent/dogovor.zip')],
    );
    expect(content, isA<String>());
    expect(content as String, contains('dogovor.zip не прочитан'));
    expect(content, contains('формат пока не поддерживается'));

    // L28: PDF теперь читается локально, но скан без текстового слоя
    // по-прежнему честно помечается — с причиной вместо «формат не
    // поддерживается».
    final scan = await ChatService.buildUserContent(
      'Разбери договор',
      [
        PickedFileRef(
          'scan.pdf',
          '/nonexistent/scan.pdf',
          documentExtraction: const DocumentExtraction.failed(
            'в PDF нет текстового слоя (3 стр.) — похоже на скан',
            'скан без текста',
          ),
        ),
      ],
    );
    expect(scan as String, contains('scan.pdf не прочитан'));
    expect(scan, contains('нет текстового слоя'));
    expect(scan, contains('содержимое файла тебе недоступно'));
  });

  testWidgets('L23-SHEET: выбор не трогает текст, меняет placeholder',
      (tester) async {
    final controller = TextEditingController(text: 'моя тема');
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
    // Набранное не портится шаблоном.
    expect(controller.text, 'моя тема');
    expect(find.byKey(const ValueKey('chat_tool_chip')), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(selectedChatTool.value, isNull);
    expect(find.byKey(const ValueKey('chat_tool_chip')), findsNothing);

    // Placeholder под инструмент при пустом поле.
    controller.clear();
    await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('chat_tool_link_summary')),
    );
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(find.text('Вставьте ссылку…'), findsOneWidget);
    // Выжимка гасит капсулу поиска.
    expect(chatSearch.enabled, isFalse);
  });

  testWidgets('L23/L28-UNREAD-TILE: PDF без извлечения — «не читается»',
      (tester) async {
    final draft = AttachmentDraft(
      file: File('/tmp/dogovor.pdf'),
      status: AttachmentStatus.ready,
    );
    final okDraft = AttachmentDraft(
      file: File('/tmp/notes.txt'),
      status: AttachmentStatus.ready,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentStrip(
            attachments: [draft, okDraft],
            onRemove: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('attachment_unreadable')),
      findsOneWidget,
    );
    expect(find.text('не читается'), findsOneWidget);
  });
}
