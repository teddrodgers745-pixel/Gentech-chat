// Copyright (c) 2026 Minkail. All rights reserved.

// L62 (Tedd, живой тест #1082, «Тогда приступай»): чипы типа и
// длины короткими в одном ряду, выбор тёмным окошком столбцом;
// правка презентации держит слайд и короткие подписи источников
// с полными адресами последним слайдом; выделение предложения
// внутри окошка блока уходит в фрагменты; ряд кнопок ввода
// целиком внутри поля при «По умолчанию», отправка стрелкой
// вверх; презентация листается слева направо (PPTX-показ и
// PDF), обычный документ вертикально; научные базы при создании
// документа любого типа и при выключенном поиске; документ PDF
// собирается сам сразу, как остальные типы.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_edit.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/canvas_store.dart';
import 'package:gentech_chat/features/canvas/document_types.dart';
import 'package:gentech_chat/features/canvas/file_viewer_screen.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/presentation_slides.dart';
import 'package:gentech_chat/features/canvas/presentation_slides_view.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/services/research_sources.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

class _FakeBackend implements CanvasStorageBackend {
  final Map<String, String> data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _FakePdfRenderer implements PdfPageRenderer {
  const _FakePdfRenderer();
  static final Uint8List _png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII=');
  @override
  Future<int> pageCount(String path) async => 3;
  @override
  Future<Uint8List> renderPage(String path, int page, int width) async =>
      _png;
}

Widget _input({
  List<String> levels = const <String>[],
  TextEditingController? controller,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: TextChatInput(
          capabilities: ActiveModelCapabilities(
            kind: ActiveModelKind.text,
            modelId: 'test/model',
            normalizedId: 'test/model',
            reasoning: levels.isNotEmpty,
            reasoningLevels: levels,
          ),
          controller: controller ?? TextEditingController(),
          onSend: () {},
          onAttach: () {},
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    selectedChatTool.value = null;
    settings.documentContentType = 'document';
    settings.documentLength = 'normal';
    settings.reasoningLevel = '';
  });
  tearDown(() {
    selectedChatTool.value = null;
    settings.documentContentType = 'document';
    settings.documentLength = 'normal';
    settings.reasoningLevel = '';
  });

  group('L62-1: чипы типа и длины', () {
    testWidgets('короткие подписи в одном ряду, окошко столбцом',
        (tester) async {
      await tester.pumpWidget(_input());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('chat_tool_create_document')));
      await tester.pumpAndSettle();

      expect(find.text('Тип: PDF'), findsOneWidget);
      expect(find.text('Длина: Обычно'), findsOneWidget);
      expect(find.textContaining('Документ · PDF'), findsNothing);
      // Оба чипа в одном ряду: центры на одной высоте.
      final typeDy = tester
          .getCenter(find.byKey(const ValueKey('document_type_chip')))
          .dy;
      final lengthDy = tester
          .getCenter(find.byKey(const ValueKey('document_length_chip')))
          .dy;
      expect((typeDy - lengthDy).abs(), lessThan(2));
      // Варианты в поле не вывалены.
      expect(find.byKey(const ValueKey('document_type_option_table')),
          findsNothing);

      // Тап — отдельное окошко, перечень столбцом с подробностями.
      await tester.tap(find.byKey(const ValueKey('document_type_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Тип документа'), findsOneWidget);
      expect(find.text('Презентация'), findsOneWidget);
      expect(find.text('Файл: PPTX'), findsOneWidget);
      final docDy = tester
          .getCenter(
              find.byKey(const ValueKey('document_type_option_document')))
          .dy;
      final presDy = tester
          .getCenter(find.byKey(
              const ValueKey('document_type_option_presentation')))
          .dy;
      final codeDy = tester
          .getCenter(
              find.byKey(const ValueKey('document_type_option_code')))
          .dy;
      expect(docDy, lessThan(presDy));
      expect(presDy, lessThan(codeDy));

      // Выбор закрывает окошко, подпись короткая.
      await tester.tap(find.byKey(
          const ValueKey('document_type_option_presentation')));
      await tester.pumpAndSettle();
      expect(settings.documentContentType, 'presentation');
      expect(find.text('Тип: PPTX'), findsOneWidget);
      expect(find.byKey(const ValueKey('document_type_option_code')),
          findsNothing);

      // То же для длины.
      await tester
          .tap(find.byKey(const ValueKey('document_length_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Длина документа'), findsOneWidget);
      await tester.tap(
          find.byKey(const ValueKey('document_length_option_brief')));
      await tester.pumpAndSettle();
      expect(settings.documentLength, 'brief');
      expect(find.text('Длина: Кратко'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('document_length_option_detailed')),
          findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('L62-2: правка презентации и источники', () {
    const edited = '- Нормальные клетки в культуре способны '
        'разделиться лишь ограниченное число раз — это явление '
        'называют пределом Хэйфлика [nature.com]'
        '(https://www.nature.com/articles/35036093)\n'
        '- Для фибробластов характерно около 50 удвоений '
        'jidonline.org (https://www.jidonline.org/article/'
        'S0022-202X(15)45534-4/pdf)\n'
        '- Сенесцентные клетки остаются живыми '
        'https://onlinelibrary.wiley.com/doi/10.1002/example\n\n'
        'Заметка: сказать про 1961 год.';

    test('нормализация правки: подписи ссылками, адреса целы', () {
      final fixed = normalizePresentationEditText(edited);
      expect(fixed, contains('[nature.com](https://www.nature.com'));
      expect(fixed, contains('[jidonline.org](https://www.jidonline'));
      expect(
          fixed, contains('[onlinelibrary.wiley.com](https://'));
      expect(fixed, contains('Заметка: сказать про 1961 год.'));
      // Тезисы не срезаны.
      expect(fixed, contains('разделиться лишь ограниченное число раз'));
    });

    test('разбор: на слайде подписи, полные адреса последним слайдом',
        () {
      final slides = parsePresentationSlides(
        '## Слайд 1. Предел Хэйфлика\n\nПодзаголовок: деления клетки\n\n'
        '## Слайд 2. Что это\n\n$edited\n\n'
        '## Слайд 3. Выводы\n\n- Теломеры укорачиваются\n',
        fallbackTitle: 'Предел Хэйфлика',
      );
      final slide = slides[1];
      expect(slide.bullets.length, 3);
      expect(slide.bullets.join(' '), isNot(contains('https://')));
      expect(slide.bullets.first, contains('nature.com'));
      expect(
          slide.bullets.first,
          contains(
              'Нормальные клетки в культуре способны разделиться'));
      expect(slide.notes, contains('1961'));
      final sources = slides.last;
      expect(sources.title, 'Источники');
      expect(sources.bullets.join(' '),
          contains('https://www.nature.com/articles/35036093'));
      expect(sources.bullets.join(' '),
          contains('S0022-202X(15)45534-4'));
      expect(sources.bullets.join(' '),
          contains('onlinelibrary.wiley.com/doi/10.1002/example'));
    });

    test('готовый слайд источников не дублируется', () {
      final slides = parsePresentationSlides(
        '## Слайд 1. Тема\n\n- Тезис [nature.com]'
        '(https://www.nature.com/articles/35036093)\n\n'
        '## Слайд 2. Источники\n\n'
        '- https://www.nature.com/articles/35036093\n',
        fallbackTitle: 'Тема',
      );
      expect(slides.length, 2);
      expect(slides.last.bullets.length, 1);
    });

    test('инструкция правки держит структуру слайда', () {
      final messages = buildCanvasEditMessages(const CanvasEditRequest(
        instruction: 'точнее',
        type: CanvasDocType.markdown,
        language: '',
        contentType: 'presentation',
        title: 'Предел Хэйфлика',
        documentText: '## Слайд 2. Что это',
        fragment: '- Тезис',
      ));
      final system = messages.first['content'] as String;
      expect(system, contains('структуру слайда'));
      expect(system, contains('короткой подписью'));
      expect(system, contains('слайд источников'));
      expect(system, contains('не срезай'));
      // Нормализация результата одиночной правки.
      final outcome = normalizeCanvasEditResult(
        const CanvasEditRequest(
          instruction: 'точнее',
          type: CanvasDocType.markdown,
          language: '',
          contentType: 'presentation',
          title: 'Т',
          documentText: '',
          fragment: '- Тезис',
        ),
        edited,
      );
      expect(outcome, contains('[jidonline.org](https://'));
    });
  });

  group('L62-3: выделение предложения в окошке блока', () {
    Future<CanvasEditRequest?> pumpAndPick(
      WidgetTester tester, {
      required bool selectSentence,
    }) async {
      CanvasEditRequest? seen;
      final store = CanvasStore(_FakeBackend());
      const text = '# Заголовок документа\n\n'
          'Первое предложение блока про клетки. '
          'Второе предложение блока про теломеры. '
          'Третье предложение блока про выводы.\n\n'
          'Ещё абзац документа для объёма и структуры текста.';
      final doc = await store.openOrCreate(
        chatId: 'c',
        messageId: 'm',
        candidate: canvasCandidateFor(text,
            force: true, contentType: 'document')!,
      );
      await tester.pumpWidget(MaterialApp(
        home: CanvasScreen(
          document: doc,
          store: store,
          editRunner: (req) async {
            seen = req;
            return const CanvasEditOutcome(text: 'ЗАМЕНА');
          },
        ),
      ));
      await tester.pump();
      await tester.tap(find.text('Правка'));
      await tester.pump();
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_1')));
      await tester.pumpAndSettle();
      expect(
          find.textContaining('Выделите предложение'), findsOneWidget);
      if (selectSentence) {
        final field = tester.widget<TextField>(
            find.byKey(const ValueKey('canvas_block_sheet_field')));
        const block = 'Первое предложение блока про клетки. '
            'Второе предложение блока про теломеры. '
            'Третье предложение блока про выводы.';
        const sentence = 'Второе предложение блока про теломеры.';
        final start = block.indexOf(sentence);
        field.controller!.selection = TextSelection(
          baseOffset: start,
          extentOffset: start + sentence.length,
        );
        await tester.pump();
      }
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_fragment')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_instruction')), 'точнее');
      await tester.tap(find.byKey(const ValueKey('canvas_model_button')));
      await tester.pumpAndSettle();
      return seen;
    }

    testWidgets('выделенное предложение — фрагмент, не весь блок',
        (tester) async {
      final seen = await pumpAndPick(tester, selectSentence: true);
      expect(seen, isNotNull);
      expect(seen!.fragment,
          'Второе предложение блока про теломеры.');
    });

    testWidgets('без выделения — весь блок, как раньше',
        (tester) async {
      final seen = await pumpAndPick(tester, selectSentence: false);
      expect(seen, isNotNull);
      expect(seen!.fragment, contains('Первое предложение'));
      expect(seen.fragment, contains('Третье предложение'));
    });
  });

  group('L62-4/5: ряд кнопок и иконка отправки', () {
    testWidgets('единый список Minimal/Medium на узкой ширине: '
        'отправка внутри поля', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      settings.reasoningLevel = 'medium';
      await tester.pumpWidget(_input(levels: const <String>[
        'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max',
      ]));
      await tester.pumpAndSettle();
      expect(find.text('Medium'), findsOneWidget);
      expect(find.text('По умолчанию'), findsNothing);
      expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
      expect(find.byIcon(Icons.rocket_launch_rounded), findsNothing);
      final sendRect =
          tester.getRect(find.byIcon(Icons.arrow_upward_rounded));
      expect(sendRect.right, lessThanOrEqualTo(320));
      expect(sendRect.left, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  });

  group('L62-6: презентация слева направо', () {
    testWidgets('PPTX-показ: PageView, свайп меняет слайд, номер виден',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PresentationSlidesView(
            slides: const <PresentationSlide>[
              PresentationSlide(
                  title: 'Первый', bullets: <String>['а'], isTitle: true),
              PresentationSlide(
                  title: 'Второй',
                  bullets: <String>['б'],
                  notes: 'заметка второго'),
              PresentationSlide(title: 'Третий', bullets: <String>['в']),
            ],
            palette: settings.palette,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final pageView = tester.widget<PageView>(
          find.byKey(const ValueKey('presentation_slides_view')));
      expect(pageView.scrollDirection, Axis.horizontal);
      expect(find.text('1 / 3'), findsWidgets);
      await tester.fling(
          find.byKey(const ValueKey('presentation_slides_view')),
          const Offset(-300, 0),
          800);
      await tester.pumpAndSettle();
      expect(find.text('Второй'), findsOneWidget);
      expect(
          tester
              .widget<Text>(find.byKey(
                  const ValueKey('presentation_slide_indicator')))
              .data,
          '2 / 3');
      await tester.fling(
          find.byKey(const ValueKey('presentation_slides_view')),
          const Offset(300, 0),
          800);
      await tester.pumpAndSettle();
      expect(find.text('Первый'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PDF презентации горизонтально, документ вертикально',
        (tester) async {
      Widget pdf(bool horizontal) => MaterialApp(
            home: Scaffold(
              body: PdfPagesView(
                path: '/tmp/fake.pdf',
                renderer: const _FakePdfRenderer(),
                palette: settings.palette,
                onSave: () {},
                onShare: () {},
                horizontal: horizontal,
              ),
            ),
          );
      await tester.pumpWidget(pdf(true));
      await tester.pumpAndSettle();
      expect(
          find.byKey(
              const ValueKey('file_viewer_pdf_pages_horizontal')),
          findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      await tester.fling(
          find.byKey(
              const ValueKey('file_viewer_pdf_pages_horizontal')),
          const Offset(-300, 0),
          800);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.pumpWidget(pdf(false));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('file_viewer_pdf_pages')),
          findsOneWidget);
      expect(
          find.byKey(
              const ValueKey('file_viewer_pdf_pages_horizontal')),
          findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('L62-7: научные базы при создании документа', () {
    test('пустой выбор роутера — без баз, цена роутера учтена',
        () async {
      var transportCalls = 0;
      final fetcher = ResearchSourcesFetcher(
        transport: (url, headers, timeout) async {
          transportCalls++;
          return const ResearchHttpResponse(200, '');
        },
      );
      final result = await fetcher.fetchForTopic(
        topic: 'рецепт борща',
        documentMode: true,
        router: (topic) async => const ResearchRouterReply(
          '{"query_en":"borscht recipe","sources":[]}',
          usage: <String, dynamic>{'cost': 0.12},
        ),
      );
      expect(result.selectedSources, isEmpty);
      expect(result.promptSuffix, isEmpty);
      expect(result.translationUsage, isNotNull);
      expect(transportCalls, 0);
    });

    test('базы выбраны: реальные адреса, wording документа', () async {
      const atom = '<feed><entry><title>Hayflick limit study</title>'
          '<id>https://arxiv.org/abs/2401.00001</id>'
          '<published>2024-01-01</published>'
          '<summary>Cells divide limited times.</summary>'
          '<author><name>Hayflick</name></author></entry></feed>';
      final fetcher = ResearchSourcesFetcher(
        transport: (url, headers, timeout) async =>
            ResearchHttpResponse(
                200, url.host.contains('arxiv') ? atom : '{"results":[]}'),
      );
      final result = await fetcher.fetchForTopic(
        topic: 'предел Хэйфлика',
        documentMode: true,
        router: (topic) async => const ResearchRouterReply(
          '{"query_en":"Hayflick limit","sources":["science"]}',
          usage: <String, dynamic>{'cost': 0.1},
        ),
      );
      expect(result.paperCount, greaterThan(0));
      expect(result.promptSuffix,
          contains('https://arxiv.org/abs/2401.00001'));
      expect(result.promptSuffix,
          contains('документ пиши на языке задания'));
      expect(result.promptSuffix, contains('не выдумывай'));
    });

    test('проводка: документ любого типа, поиск не условие', () {
      final src =
          File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(src, contains("tool?.id == 'deep_research' || isDocumentTool"));
      expect(src, contains('documentMode: isDocumentTool'));
      // Цена роутера — preliminaryUsage в стоимость сообщения.
      expect(src, contains('preliminaryUsage = result.translationUsage'));
    });
  });

  group('L62-8: файл собирается сам по типу', () {
    test('формат по умолчанию каждого типа', () {
      expect(documentTypeDefaultFileFormat(DocumentContentType.document),
          'pdf');
      expect(documentTypeDefaultFileFormat(DocumentContentType.html),
          'html');
      expect(
          documentTypeDefaultFileFormat(
              DocumentContentType.presentation),
          'pptx');
      expect(documentTypeDefaultFileFormat(DocumentContentType.table),
          'csv');
      expect(documentTypeDefaultFileFormat(DocumentContentType.code),
          'file');
      final src =
          File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(src, contains('documentTypeDefaultFileFormat'));
      expect(src, isNot(contains("documentContentType != 'document'")));
    });

    test('документ PDF, HTML, таблица CSV, код с расширением',
        () async {
      final pdf = await buildGeneratedFileData(
        source: const GeneratedFileSource(
          title: 'Метиленовый синий',
          text: '# Метиленовый синий\n\nТекст документа про антидот.',
          type: CanvasDocType.markdown,
          language: '',
          contentType: 'document',
        ),
        requestedFormat:
            documentTypeDefaultFileFormat(DocumentContentType.document),
        htmlPdfPrinter: ({required html, required title}) async =>
            (bytes: Uint8List.fromList(utf8.encode('%PDF-1.4 x %%EOF')),
                pageCount: 1),
      );
      expect(pdf.format, 'pdf');
      expect(pdf.fileName, endsWith('.pdf'));

      final html = await buildGeneratedFileData(
        source: const GeneratedFileSource(
          title: 'Страница',
          text: '<html><body><h1>Привет</h1></body></html>',
          type: CanvasDocType.html,
          language: 'html',
          contentType: 'html',
        ),
        requestedFormat:
            documentTypeDefaultFileFormat(DocumentContentType.html),
      );
      expect(html.format, 'html');

      final csv = await buildGeneratedFileData(
        source: const GeneratedFileSource(
          title: 'Таблица',
          text: '# Таблица\n\n| Имя | Значение |\n|---|---|\n| а | 1 |',
          type: CanvasDocType.markdown,
          language: '',
          contentType: 'table',
        ),
        requestedFormat:
            documentTypeDefaultFileFormat(DocumentContentType.table),
      );
      expect(csv.format, 'csv');
      expect(utf8.decode(csv.bytes), contains('Имя'));

      final code = await buildGeneratedFileData(
        source: const GeneratedFileSource(
          title: 'Скрипт',
          text: 'void main() {}',
          type: CanvasDocType.code,
          language: 'dart',
          contentType: 'code',
        ),
        requestedFormat:
            documentTypeDefaultFileFormat(DocumentContentType.code),
      );
      expect(code.format, 'dart');
      expect(code.fileName, endsWith('.dart'));
    });
  });
}
