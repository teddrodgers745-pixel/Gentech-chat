// Copyright (c) 2026 Minkail. All rights reserved.

// L61-presentation-formats (Tedd, живой тест #1079): презентация
// итогом PPTX (локальный OOXML на существующем archive, заметки
// докладчика в notes слайда) и альбомный PDF слайдами без заметок
// на слайде; подпись итога формата у чипов типа; голый doi.org
// вторым слайдом Хэйфлика убирается/помечается, адрес не
// выдумывается. Документ и остальные типы печать не ломают.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_pdf.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart'
    show canvasExportFormats, canvasExportFormatLabel;
import 'package:gentech_chat/features/canvas/document_types.dart';
import 'package:gentech_chat/features/canvas/file_intent.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/features/canvas/presentation_pptx.dart';
import 'package:gentech_chat/features/canvas/presentation_slides.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/services/document_extractor.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

const String _heyflikSlides = '## Слайд 1. Предел Хэйфлика\n\n'
    'Подзаголовок: конечное число делений, теломеры и клеточное '
    'старение\n\n'
    'Заметка: начать с вопроса залу.\n\n'
    '## Слайд 2. Открытие Хэйфлика\n\n'
    '- Нормальные клетки делятся ограниченное число раз\n'
    '- Предел около 50 делений для фибробластов\n'
    '- doi.org\n\n'
    'Заметка: сказать про эксперимент 1961 года и не читать '
    'тезисы вслух.\n\n'
    '## Слайд 3. Выводы\n\n'
    '- Теломеры укорачиваются при делении\n'
    '- Следующий шаг: обсудить сенолитики\n';

Future<CanvasPdfFonts> _fonts() async {
  Future<pw.Font> load(String name) async => pw.Font.ttf(
        ByteData.sublistView(await File('assets/fonts/$name').readAsBytes()),
      );
  return CanvasPdfFonts(
    regular: await load('NotoSerif-Regular.ttf'),
    bold: await load('NotoSerif-Bold.ttf'),
    italic: await load('NotoSerif-Italic.ttf'),
    mono: await load('NotoSansMono-Regular.ttf'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  tearDown(() {
    selectedChatTool.value = null;
    settings.documentContentType = 'document';
    settings.documentLength = 'normal';
  });

  group('L61-SLIDES: разбор слайдов и заметок', () {
    test('заголовок, тезисы, заметка отдельно, doi.org не тезис', () {
      final slides = parsePresentationSlides(
        _heyflikSlides,
        fallbackTitle: 'Предел Хэйфлика',
      );
      expect(slides.length, 3);
      expect(slides[0].title, 'Предел Хэйфлика');
      expect(slides[0].isTitle, isTrue);
      expect(slides[0].bullets.single, startsWith('конечное число делений'));
      expect(slides[0].notes, 'начать с вопроса залу.');
      expect(slides[1].title, 'Открытие Хэйфлика');
      expect(slides[1].bullets.length, 3);
      expect(slides[1].bullets.join(' '), isNot(contains('doi.org')));
      expect(slides[1].bullets.last, contains('ссылка не указана'));
      expect(slides[1].notes, contains('эксперимент 1961 года'));
      expect(slides[2].bullets.length, 2);
    });

    test('контроль doi.org: нормализация и проверка', () {
      const text = '## Слайд 2. Открытие\n\n- doi.org\n'
          '- Источник: doi.org\n- Тезис по делу\n';
      final issues = validateDocumentMarkdown(
        text,
        contentType: DocumentContentType.presentation,
      );
      expect(issues, contains('bare_domain_source'));
      final clean = normalizeDocumentMarkdown(text);
      expect(clean, isNot(contains('doi.org')));
      expect(clean, contains('Источник: ссылка не указана'));
      expect(clean, contains('- Тезис по делу'));
      // Полная ссылка и DOI с адресом не трогаются.
      const linked = '- https://doi.org/10.1016/example\n';
      expect(normalizeDocumentMarkdown(linked), contains('10.1016'));
    });
  });

  group('L61-PPTX: локальный OOXML и round-trip парсером', () {
    test('слайды/тезисы/заметки/кириллица открываются обратно', () {
      final pptx = buildPresentationPptx(
        title: 'Предел Хэйфлика',
        text: _heyflikSlides,
      );
      expect(pptx.slideCount, 3);
      expect(pptx.bytes.sublist(0, 2), <int>[0x50, 0x4B]); // PK zip

      final parts = presentationPptxParts(pptx.bytes);
      expect(parts.keys, contains('[Content_Types].xml'));
      expect(parts.keys, contains('ppt/presentation.xml'));
      expect(
        parts['ppt/presentation.xml'],
        contains('cx="12192000" cy="6858000"'),
      ); // 16:9
      expect(parts['ppt/slides/slide2.xml'], contains('Открытие Хэйфлика'));
      // Заметка не на слайде, а в notes того же слайда.
      expect(
        parts['ppt/slides/slide2.xml'],
        isNot(contains('эксперимент 1961 года')),
      );
      expect(
        parts['ppt/notesSlides/notesSlide2.xml'],
        contains('эксперимент 1961 года'),
      );
      expect(parts['ppt/theme/theme1.xml'], contains('Calibri'));
      expect(parts.values.join(), isNot(contains('doi.org')));

      // Round-trip собственным парсером приложения.
      final result = extractZipDocument(DocumentKind.pptx, pptx.bytes);
      expect(result.ok, isTrue, reason: result.failure ?? '');
      final doc = result.document!;
      expect(doc.totalUnits, 3);
      expect(doc.sections[0].text, contains('Предел Хэйфлика'));
      expect(
        doc.sections[0].text,
        contains('Заметки докладчика: начать с вопроса залу.'),
      );
      expect(doc.sections[1].text, contains('около 50 делений'));
      expect(
        doc.sections[1].text,
        contains('Заметки докладчика: сказать про эксперимент'),
      );
      expect(doc.sections[2].text, contains('сенолитики'));
    });

    test(
      'карточка презентации: PPTX итогом, PDF рядом, смена формата',
      () async {
        const source = GeneratedFileSource(
          title: 'Предел Хэйфлика',
          text: _heyflikSlides,
          type: CanvasDocType.markdown,
          language: '',
          contentType: 'presentation',
        );
        final pptxData = await buildGeneratedFileData(
          source: source,
          requestedFormat: 'file',
        );
        expect(pptxData.format, 'pptx');
        expect(pptxData.fileName, endsWith('.pptx'));
        expect(pptxData.mimeType, contains('presentationml'));
        expect(pptxData.pageCount, 3);
        expect(generatedFileCountLabel('pptx', 3), '3 слайда');
        expect(generatedFileCountLabel('pdf', 3), '3 страницы');

        String? printedHtml;
        final pdfData = await buildGeneratedFileData(
          source: source,
          requestedFormat: 'pdf',
          htmlPdfPrinter: ({required html, required title}) async {
            printedHtml = html;
            return (
              bytes: Uint8List.fromList(utf8.encode('%PDF-1.4 fake %%EOF')),
              pageCount: 3,
            );
          },
        );
        expect(pdfData.format, 'pdf');
        expect(printedHtml, contains('size: A4 landscape'));
        expect(printedHtml, isNot(contains('эксперимент 1961 года')));
        expect(printedHtml, isNot(contains('doi.org')));

        // Форматы Canvas/просмотрщика: PPTX и PDF, DOCX/XLSX нет.
        expect(
          canvasExportFormats(
            CanvasDocType.markdown,
            '',
            contentType: 'presentation',
          ),
          <String>['pptx', 'pdf'],
        );
        expect(
          canvasExportFormatLabel('pptx', CanvasDocType.markdown, ''),
          'PPTX',
        );
        expect(
          isSupportedGeneratedFormat(
            'docx',
            CanvasDocType.markdown,
            '',
            contentType: 'presentation',
          ),
          isFalse,
        );
        expect(
          isSupportedGeneratedFormat(
            'xlsx',
            CanvasDocType.markdown,
            '',
            contentType: 'table',
          ),
          isFalse,
        );
      },
    );
  });

  group('L61-PDF: альбомные слайды, документ не сломан', () {
    test('печатный HTML презентации альбомный и без заметок', () {
      final html = presentationToPrintHtml(
        title: 'Предел Хэйфлика',
        text: _heyflikSlides,
      );
      expect(html, contains('@page { size: A4 landscape; margin: 0; }'));
      expect('class="slide"'.allMatches(html).length, 3);
      expect(html, contains('Открытие Хэйфлика'));
      expect(html, isNot(contains('Заметка')));
      expect(html, isNot(contains('doi.org')));
    });

    test('печатный HTML документа книжный A4 как раньше', () {
      final html = markdownToPrintHtml(
        title: 'Документ',
        text: '# Документ\n\nТекст документа.',
      );
      expect(html, contains('@page { size: A4;'));
      expect(html, isNot(contains('landscape')));
    });

    test(
      'запасной PDF презентации альбомный, документа книжный',
      timeout: const Timeout(Duration(seconds: 90)),
      () async {
        final fonts = await _fonts();
        final slidePdf = await buildCanvasPdf(
          title: 'Предел Хэйфлика',
          text: presentationTextWithoutNotes(_heyflikSlides),
          type: CanvasDocType.markdown,
          fonts: fonts,
          compress: false,
          landscape: true,
        );
        final slideRaw = latin1.decode(slidePdf, allowInvalid: true);
        final slideBox =
            RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)\s*\]').firstMatch(slideRaw);
        expect(slideBox, isNotNull);
        expect(
          double.parse(slideBox!.group(1)!),
          greaterThan(double.parse(slideBox.group(2)!)),
        );

        final docPdf = await buildCanvasPdf(
          title: 'Документ',
          text: '# Документ\n\nТекст документа.',
          type: CanvasDocType.markdown,
          fonts: fonts,
          compress: false,
        );
        final docRaw = latin1.decode(docPdf, allowInvalid: true);
        final docBox =
            RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)\s*\]').firstMatch(docRaw);
        expect(docBox, isNotNull);
        expect(
          double.parse(docBox!.group(1)!),
          lessThan(double.parse(docBox.group(2)!)),
        );
      },
    );
  });

  group('L61-CHIPS: подпись итога формата у типа', () {
    test('итог каждого типа одной подписью', () {
      expect(documentTypeResultLabel(DocumentContentType.document), 'PDF');
      expect(documentTypeResultLabel(DocumentContentType.html), 'HTML/PDF');
      expect(
        documentTypeResultLabel(DocumentContentType.presentation),
        'PPTX/PDF',
      );
      expect(documentTypeResultLabel(DocumentContentType.table), 'CSV/PDF');
      expect(documentTypeResultLabel(DocumentContentType.code), 'код/PDF');
    });

    testWidgets('чип типа показывает итог, варианты тоже', (tester) async {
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
      await tester.tap(find.byKey(const ValueKey('chat_tool_create_document')));
      await tester.pumpAndSettle();
      // Тип «Документ» — итог PDF виден сразу.
      expect(find.text('Тип: PDF'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('document_type_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Презентация'), findsOneWidget);
      expect(find.text('Файл: PPTX/PDF'), findsOneWidget);
      expect(find.text('HTML'), findsOneWidget);
      expect(find.text('Файл: HTML/PDF'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('document_type_option_presentation')),
      );
      await tester.pumpAndSettle();
      expect(settings.documentContentType, 'presentation');
      expect(find.text('Тип: PPTX'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
