// Copyright (c) 2026 Minkail. All rights reserved.

// L60-document-types (Tedd, 2026-12-28): документы по типам.
// Тип содержимого, формат сохранения и объём разделены: тип при
// создании чипами «Создание документа» (как медиа-пресеты, тап
// открывает только свой параметр, выбор запоминается), формат
// потом в Canvas/просмотрщике из честного списка типа, длина
// словами/тезисами. Скрипты типов вшиты, локальная проверка и
// нормализация markdown перед сборкой, печатный шаблон таблиц,
// контрольный случай таблицы Хэйфлика страниц 5–6 из #1076.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart'
    show canvasExportFormats, canvasInitialExportFormat;
import 'package:gentech_chat/features/canvas/document_types.dart';
import 'package:gentech_chat/features/canvas/file_intent.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/features/chat/continuation_context.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  tearDown(() {
    selectedChatTool.value = null;
    settings.documentContentType = 'document';
    settings.documentLength = 'normal';
  });

  group('L60-SCRIPTS: общий блок и скрипты типов', () {
    test('длина словами, слайдами, явный объём приоритетнее', () {
      expect(
        documentLengthInstruction(
            DocumentContentType.document, DocumentLength.brief),
        contains('300–600 слов'),
      );
      expect(
        documentLengthInstruction(
            DocumentContentType.document, DocumentLength.normal),
        contains('800–1500 слов'),
      );
      expect(
        documentLengthInstruction(
            DocumentContentType.html, DocumentLength.detailed),
        contains('2000–3500 слов'),
      );
      expect(
        documentLengthInstruction(DocumentContentType.presentation,
            DocumentLength.brief),
        contains('5–7 слайдов'),
      );
      expect(
        documentLengthInstruction(DocumentContentType.presentation,
            DocumentLength.normal),
        contains('8–12 слайдов'),
      );
      expect(
        documentLengthInstruction(DocumentContentType.presentation,
            DocumentLength.detailed),
        contains('13–20 слайдов'),
      );
      for (final type in DocumentContentType.values) {
        final text =
            documentLengthInstruction(type, DocumentLength.normal);
        expect(text, contains('явно назвал другой объём'),
            reason: type.id);
        expect(text, isNot(contains('страниц видимого')),
            reason: 'длина не страницами: ${type.id}');
      }
      // Таблица и код: объём задачей, не страницами и не словами.
      expect(
        documentLengthInstruction(
            DocumentContentType.table, DocumentLength.normal),
        contains('Объём задаёт задача'),
      );
      expect(
        documentLengthInstruction(
            DocumentContentType.code, DocumentLength.normal),
        contains('Объём задаёт задача'),
      );
    });

    test('каждый тип: структура по назначению, честность', () {
      final doc = buildDocumentInstruction(
          DocumentContentType.document, DocumentLength.normal);
      expect(doc, contains('один цельный готовый документ'));
      expect(doc, contains('Краткий вывод'));
      expect(doc, contains('Письмо — как письмо'));
      expect(doc, contains('Формальные разделы без необходимости'));
      expect(doc, contains('перечисление одной строкой'));
      expect(doc, contains('пустая строка до таблицы'));
      expect(doc, contains('3–4 колонки'));
      expect(doc, contains('«УТОЧНЕНИЕ:»'));
      expect(doc, contains('Голый домен'));

      final html = buildDocumentInstruction(
          DocumentContentType.html, DocumentLength.brief);
      expect(html, contains('статическая HTML-страница'));
      expect(html, contains('JavaScript не пиши'));
      expect(html, contains('Интерактивные мини-приложения'));
      expect(html, contains('без CDN'));
      expect(html, contains('без двойных полей'));
      expect(html, contains('<thead>'));
      expect(html, contains('300–600 слов'));

      final pres = buildDocumentInstruction(
          DocumentContentType.presentation, DocumentLength.normal);
      expect(pres, contains('## Слайд N'));
      expect(pres, contains('Заметка:'));
      expect(pres, contains('PPTX и альбомный PDF'));
      expect(pres, contains('8–12 слайдов'));

      final table = buildDocumentInstruction(
          DocumentContentType.table, DocumentLength.detailed);
      expect(table, contains('CSV'));
      expect(table, contains('XLSX приложение не собирает'));
      expect(table, contains('Числа пиши числами'));
      expect(table, contains('ГГГГ-ММ-ДД'));
      expect(table, contains('неизвестное отдельно от нуля'));

      final code = buildDocumentInstruction(
          DocumentContentType.code, DocumentLength.brief);
      expect(code, contains('один файл'));
      expect(code, contains('без заглушек'));
      expect(code, contains('переменные окружения'));
    });

    test('max_tokens каталожный максимум не режется длиной', () {
      // Длина управляется инструкцией выше; лимит вывода — весь
      // каталожный максимум модели, как в L59.
      expect(
        ChatService.maxTokensForRequest(
          documentRequest: true,
          catalogMaxCompletionTokens: 128000,
          supportedParams: const <String>['max_tokens'],
        ),
        128000,
      );
    });
  });

  group('L60-FORMATS: тип → форматы честно', () {
    test('таблица форматов по типам, DOCX/XLSX нет, PPTX есть', () {
      expect(
        availableGeneratedFormats(CanvasDocType.markdown, '',
            contentType: 'document'),
        <String>['pdf', 'md', 'txt'],
      );
      expect(
        availableGeneratedFormats(CanvasDocType.html, 'html',
            contentType: 'html'),
        <String>['html', 'pdf'],
      );
      expect(
        availableGeneratedFormats(CanvasDocType.markdown, '',
            contentType: 'presentation'),
        <String>['pptx', 'pdf'],
      );
      expect(
        availableGeneratedFormats(CanvasDocType.markdown, '',
            contentType: 'table'),
        <String>['csv', 'pdf'],
      );
      expect(
        availableGeneratedFormats(CanvasDocType.code, 'python',
            contentType: 'code'),
        <String>['pdf', 'py', 'txt'],
      );
      for (final type in DocumentContentType.values) {
        for (final format in const <String>['docx', 'xlsx']) {
          expect(
            isSupportedGeneratedFormat(
                format, CanvasDocType.markdown, '',
                contentType: type.id),
            isFalse,
            reason: '${type.id}/$format',
          );
        }
      }
      // Родной формат типа при неназванном формате.
      expect(
        resolveGeneratedFormat('file', CanvasDocType.markdown, '',
            contentType: 'table'),
        'csv',
      );
      expect(
        resolveGeneratedFormat('file', CanvasDocType.markdown, '',
            contentType: 'presentation'),
        'pptx',
      );
      expect(
        resolveGeneratedFormat('file', CanvasDocType.html, 'html',
            contentType: 'html'),
        'html',
      );
      // Canvas-меню: тот же набор, исходный формат первым.
      expect(
        canvasExportFormats(CanvasDocType.markdown, '',
            contentType: 'table'),
        <String>['csv', 'pdf'],
      );
      expect(
        canvasExportFormats(CanvasDocType.markdown, '',
            contentType: 'presentation'),
        <String>['pptx', 'pdf'],
      );
      expect(
        canvasInitialExportFormat(
            CanvasDocType.markdown, '', 'docx',
            contentType: 'table'),
        'csv',
      );
      // Старый документ без типа — прежние форматы.
      expect(availableGeneratedFormats(CanvasDocType.html, 'html'),
          <String>['html', 'pdf', 'txt']);
    });

    test('обычный запрос: тип из слов, документ по умолчанию', () {
      expect(detectFileIntent('сделай пдф про CRISPR')?.format, 'pdf');
      expect(detectFileIntent('сделай пдф про CRISPR')?.contentType,
          'document');
      final pres = detectFileIntent('сделай презентацию про итоги');
      expect(pres?.format, 'pptx');
      expect(pres?.contentType, 'presentation');
      final pptx = detectFileIntent('сделай презентацию в pptx');
      expect(pptx?.format, 'pptx');
      expect(pptx?.contentType, 'presentation');
      final table = detectFileIntent('сделай таблицу расходов');
      expect(table?.contentType, 'table');
      final excel = detectFileIntent('сделай таблицу расходов в excel');
      expect(excel?.format, 'xlsx');
      expect(excel?.contentType, 'table');
      expect(detectFileIntent('сделай таблицу в pdf')?.contentType,
          'table');
      expect(detectFileIntent('сделай csv с расходами')?.contentType,
          'table');
      // Честная добавка называет форматы именно типа.
      expect(
        fileIntentInstructionNote('xlsx', contentType: 'table'),
        contains('CSV, PDF'),
      );
      expect(
        fileIntentInstructionNote('pptx', contentType: 'presentation'),
        contains('соберёт PPTX'),
      );
      expect(fileIntentInstructionNote('docx'), contains('пока не собирает'));
    });
  });

  group('L60-NORMALIZE: проверка и нормализация markdown', () {
    const heyflik = '# Предел Хэйфлика\n'
        'Обзор механизмов представлен в работе The telomere '
        'hypothesis: pubmed.ncbi.nlm.nih.gov.\n'
        'В него входят: цитокины; хемокины; факторы роста; протеазы.\n'
        'Сравнение основных подходов\n'
        '| Подход | Основная идея | Уровень доказательств | '
        'Главный риск |\n'
        '| --- | --- | --- | --- |\n'
        '| Активация теломеразы | Увеличить активность hTERT | '
        'Сильные данные в клетках; польза у людей не доказана | '
        'Риск опухолевого роста |\n'
        '| Сенолитики | Удалять стареющие клетки | Перспективные '
        'данные |\n'
        '| Образ жизни | Снизить стресс | Наблюдательные данные | '
        'Не доказано | лишняя ячейка |\n'
        'Современный обзор опубликован в Nature Reviews: nature.com.\n'
        '## Источники\n'
        '- nature.com\n'
        '- https://example.org/paper\n';

    test('контроль Хэйфлика: таблица, списки, источники доменами',
        () {
      final issues = validateDocumentMarkdown(heyflik,
          contentType: DocumentContentType.document);
      expect(issues, contains('broken_table'));
      expect(issues, contains('bare_domain_source'));
      expect(issues, contains('one_line_list'));

      final clean = normalizeDocumentMarkdown(heyflik);
      // Источники доменами честно убраны, адрес не выдуман.
      expect(clean, isNot(contains('nature.com')));
      expect(clean, isNot(contains('pubmed.ncbi.nlm.nih.gov')));
      expect(clean, contains('https://example.org/paper'));
      expect(clean, contains('Источник: ссылка не указана'));
      // Перечисление пунктами, каждый с новой строки.
      expect(clean, contains('- цитокины;'));
      expect(clean, contains('- протеазы.'));
      // Пустые строки вокруг таблицы, строки с равным числом ячеек.
      expect(clean, contains('Сравнение основных подходов\n\n| Подход'));
      final tables = markdownTables(clean);
      expect(tables.length, 1);
      expect(tables.single.every((r) => r.length == 4), isTrue);
      // Недостающая ячейка — пустая (неизвестное), не ноль.
      expect(tables.single[2].last, '');
      // Лишняя ячейка склеена в последнюю, данные не потеряны.
      expect(tables.single[3].last, contains('лишняя ячейка'));
      // После нормализации проверка чистая.
      expect(
        validateDocumentMarkdown(clean,
            contentType: DocumentContentType.document),
        isEmpty,
      );
    });

    test('заголовок внутри таблицы выносится, fence закрывается',
        () {
      const broken = '# Документ\n\n'
          '| ## Сравнение |  |\n'
          '| --- | --- |\n'
          '| А | 1 |\n'
          '| Б | 2 |\n\n'
          '```dart\nvoid main() {}\n';
      final issues = validateDocumentMarkdown(broken);
      expect(issues, contains('heading_in_table'));
      expect(issues, contains('unclosed_fence'));
      final clean = normalizeDocumentMarkdown(broken);
      expect(clean, contains('## Сравнение\n\n|'));
      expect(clean, isNot(contains('| ##')));
      expect(clean.trim().endsWith('```'), isTrue);
    });

    test('УТОЧНЕНИЕ и оборванная генерация названы честно', () {
      expect(
        validateDocumentMarkdown('УТОЧНЕНИЕ: для кого документ?'),
        contains('clarification'),
      );
      expect(
        validateDocumentMarkdown('# Документ\n\nТекст.',
            truncated: true),
        contains('truncated'),
      );
      expect(
        validateDocumentMarkdown('Просто текст без таблицы.',
            contentType: DocumentContentType.table),
        contains('no_table'),
      );
      expect(
        validateDocumentMarkdown('Просто текст.',
            contentType: DocumentContentType.presentation),
        contains('no_slides'),
      );
    });

    test('печатный шаблон: thead, tr, h2/h3, таблица не целиком',
        () {
      final html = markdownToPrintHtml(
          title: 'Предел Хэйфлика', text: heyflik);
      expect(html, contains('<thead>'));
      expect(html, contains('display: table-header-group'));
      expect(html, contains('tr { break-inside: avoid; }'));
      expect(html, contains('h2 {'));
      expect(html, contains('break-after: avoid'));
      // Таблица целиком не заворачивается: break-inside auto.
      expect(html, contains('break-inside: auto'));
      expect(html, isNot(contains('table { break-inside: avoid')));
      // Широкая таблица 4 колонок — уменьшенный шрифт и fixed.
      expect(html, contains('class="wide-table"'));
      expect(html, contains('table-layout: fixed'));
      // Голых доменов в печати нет.
      expect(html, isNot(contains('nature.com')));
    });
  });

  group('L60-BUILD: CSV и презентация собираются локально', () {
    test('CSV: числа числами, неизвестное пусто, инъекция закрыта',
        () {
      const table = '# Расходы\n\n'
          '| Название | Сумма, ₽ | Дата | Комментарий |\n'
          '| --- | --- | --- | --- |\n'
          '| Аренда | 12500 | 2026-01-15 |  |\n'
          '| Скидка | -500 | 2026-01-16 | =SUM(A1:A2) |\n'
          '| Формула | 0 |  | @evil |\n';
      final csv = markdownTablesToCsv(table)!;
      expect(csv, contains('Аренда,12500,2026-01-15,'));
      // Отрицательное число — данные, апострофом не портится.
      expect(csv, contains('Скидка,-500,'));
      // CSV-инъекция экранирована.
      expect(csv, contains("'=SUM(A1:A2)"));
      expect(csv, contains("'@evil"));
      expect(markdownTablesToCsv('нет таблицы'), isNull);
    });

    test('сборка CSV и PDF презентации фейковым принтером', () async {
      const tableSource = GeneratedFileSource(
        title: 'Расходы',
        text: '# Расходы\n\n| Название | Сумма |\n| --- | --- |\n'
            '| Аренда | 12500 |\n',
        type: CanvasDocType.markdown,
        language: '',
        contentType: 'table',
      );
      final csvData = await buildGeneratedFileData(
          source: tableSource, requestedFormat: 'file');
      expect(csvData.format, 'csv');
      expect(csvData.fileName, endsWith('.csv'));
      expect(utf8.decode(csvData.bytes), contains('Аренда,12500'));
      // XLSX честно не собирается.
      await expectLater(
        buildGeneratedFileData(
            source: tableSource, requestedFormat: 'xlsx'),
        throwsArgumentError,
      );

      String? printedHtml;
      const presSource = GeneratedFileSource(
        title: 'Итоги',
        text: '## Слайд 1. Итоги\n\n- Выручка выросла\n- Команда выросла\n\n'
            '## Слайд 2. Выводы\n\n- Продолжаем\n\n'
            'Заметка: сказать про план.\n',
        type: CanvasDocType.markdown,
        language: '',
        contentType: 'presentation',
      );
      final pdf = await buildGeneratedFileData(
        source: presSource,
        requestedFormat: 'pdf',
        htmlPdfPrinter: ({required html, required title}) async {
          printedHtml = html;
          return (
            bytes: Uint8List.fromList(
                utf8.encode('%PDF-1.4 fake %%EOF')),
            pageCount: 2,
          );
        },
      );
      expect(pdf.format, 'pdf');
      expect(pdf.pageCount, 2);
      expect(printedHtml, contains('class="slide"'));
      expect('class="slide"'.allMatches(printedHtml!).length, 2);
      expect(printedHtml, contains('break-after: page'));
      // L61: альбомная страница, заметка на слайд не печатается.
      expect(printedHtml, contains('size: A4 landscape'));
      expect(printedHtml, isNot(contains('сказать про план')));
    });

    test('УТОЧНЕНИЕ в файл не оформляется', () async {
      const source = GeneratedFileSource(
        title: 'Документ',
        text: 'УТОЧНЕНИЕ: для кого документ?',
        type: CanvasDocType.markdown,
        language: '',
        contentType: 'document',
      );
      await expectLater(
        buildGeneratedFileData(source: source, requestedFormat: 'pdf'),
        throwsStateError,
      );
    });

    test('кандидат по типу: код без ограждения, HTML без скриптов',
        () {
      final code = canvasCandidateFor('void main() {}',
          force: true, contentType: 'code')!;
      expect(code.type, CanvasDocType.code);
      expect(code.contentType, 'code');

      final html = canvasCandidateFor(
        '```html\n<html><head><title>Страница</title></head>'
        '<body><h1>Привет</h1><script>alert(1)</script></body></html>\n```',
        force: true,
        contentType: 'html',
      )!;
      expect(html.type, CanvasDocType.html);
      expect(html.text, isNot(contains('<script')));
      expect(html.text, contains('Привет'));
    });

    test('тип и длина переживают сериализацию сообщения и снимка',
        () {
      final message = ChatMessage(
        id: 'm1',
        role: 'assistant',
        content: 'Документ',
        chatToolId: 'create_document',
        documentContentType: 'table',
        documentLength: 'brief',
      );
      final restored = ChatMessage.fromJson(message.toJson());
      expect(restored.documentContentType, 'table');
      expect(restored.documentLength, 'brief');

      const ctx = TextRequestContext(
        chatToolId: 'create_document',
        documentContentType: 'presentation',
        documentLength: 'detailed',
        apiText: 'скрипт',
      );
      final restoredCtx =
          TextRequestContext.fromParameters(ctx.toParameters())!;
      expect(restoredCtx.documentContentType, 'presentation');
      expect(restoredCtx.documentLength, 'detailed');
    });
  });

  group('L60-UI: чипы типа и длины как медиа-пресеты', () {
    testWidgets('тап открывает только свой параметр, выбор помнится',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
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
      await tester.tap(
          find.byKey(const ValueKey('chat_tool_create_document')));
      await tester.pumpAndSettle();

      // Один пункт под плюсиком, доп. параметры чипами рядом.
      expect(find.byKey(const ValueKey('chat_tool_chip')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('document_type_chip')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('document_length_chip')),
          findsOneWidget);
      expect(find.text('Тип: Документ · PDF'), findsOneWidget);
      expect(find.text('Длина: Обычно'), findsOneWidget);
      // Варианты не вывалены все сразу.
      expect(find.byKey(const ValueKey('document_type_option_table')),
          findsNothing);

      // Тап по типу — только варианты типа.
      await tester.tap(find.byKey(const ValueKey('document_type_chip')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('document_type_option_table')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('document_length_option_brief')),
          findsNothing);
      await tester
          .tap(find.byKey(const ValueKey('document_type_option_table')));
      await tester.pumpAndSettle();
      expect(settings.documentContentType, 'table');
      expect(find.text('Тип: Таблица · CSV/PDF'), findsOneWidget);
      expect(find.byKey(const ValueKey('document_type_option_code')),
          findsNothing);

      // Тап по длине — только варианты длины.
      await tester
          .tap(find.byKey(const ValueKey('document_length_chip')));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('document_length_option_brief')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('document_type_option_code')),
          findsNothing);
      await tester.tap(
          find.byKey(const ValueKey('document_length_option_brief')));
      await tester.pumpAndSettle();
      expect(settings.documentLength, 'brief');
      expect(find.text('Длина: Кратко'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('выбор типа и длины переживает перезапуск настроек',
        () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'documentContentType': 'presentation',
        'documentLength': 'detailed',
      });
      final fresh = AppSettings();
      await fresh.load();
      expect(fresh.documentContentType, 'presentation');
      expect(fresh.documentLength, 'detailed');
      // Незнакомое значение не сохраняется.
      fresh.setDocumentContentType('docx');
      expect(fresh.documentContentType, 'presentation');
    });
  });
}
