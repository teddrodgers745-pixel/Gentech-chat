// Copyright (c) 2026 Minkail. All rights reserved.

// L63 (Tedd, живой тест #1084, «Приступай» / «Разрешаю работать»):
// 1) перечень типов одним главным форматом без слэшей;
// 2) ссылки-домены из абзацев документа уходят, полные адреса —
//    списком «Источники» в конце без дублей и выдуманных адресов,
//    [1] в тексте сохраняется;
// 3) слайд целиком на экран, все тезисы видны без внутреннего
//    листания, шрифт уплотняется, заметка под слайдом;
// 4) подёргивания: автоскролл чата не прыгает к неизменной
//    высоте, страницы PDF не перестраиваются от индикатора,
//    резерв высоты альбомной страницы не портретный.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_edit.dart';
import 'package:gentech_chat/features/canvas/document_types.dart';
import 'package:gentech_chat/features/canvas/file_viewer_screen.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/features/canvas/presentation_pptx.dart';
import 'package:gentech_chat/features/canvas/presentation_slides.dart';
import 'package:gentech_chat/features/canvas/presentation_slides_view.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

class _SlowPdfRenderer implements PdfPageRenderer {
  final Completer<Uint8List> gate = Completer<Uint8List>();
  @override
  Future<int> pageCount(String path) async => 2;
  @override
  Future<Uint8List> renderPage(String path, int page, int width) =>
      gate.future;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    selectedChatTool.value = null;
    settings.documentContentType = 'document';
    settings.documentLength = 'normal';
  });
  tearDown(() {
    selectedChatTool.value = null;
    settings.documentContentType = 'document';
  });

  group('L63-1: перечень типов одним форматом', () {
    test('главные форматы без слэшей', () {
      expect(documentTypeResultLabel(DocumentContentType.document), 'PDF');
      expect(documentTypeResultLabel(DocumentContentType.html), 'HTML');
      expect(documentTypeResultLabel(DocumentContentType.presentation),
          'PPTX');
      expect(documentTypeResultLabel(DocumentContentType.table), 'CSV');
      expect(documentTypeResultLabel(DocumentContentType.code),
          'файл кода');
      for (final t in DocumentContentType.values) {
        expect(documentTypeResultLabel(t), isNot(contains('/')));
      }
      // Закрытый чип в одном ряду с длиной не сломан.
      expect(documentTypeShortLabel(DocumentContentType.document), 'PDF');
      expect(documentTypeShortLabel(DocumentContentType.presentation),
          'PPTX');
    });

    testWidgets('окошко типа: пять главных форматов', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: TextChatInput(
              capabilities: const ActiveModelCapabilities(
                kind: ActiveModelKind.text,
                modelId: 'test/model',
                normalizedId: 'test/model',
              ),
              controller: TextEditingController(),
              onSend: () {},
              onAttach: () {},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat_tools_plus')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('chat_tool_create_document')));
      await tester.pumpAndSettle();
      expect(find.text('Тип: PDF'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('document_type_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Файл: PDF'), findsOneWidget);
      expect(find.text('Файл: HTML'), findsOneWidget);
      expect(find.text('Файл: PPTX'), findsOneWidget);
      expect(find.text('Файл: CSV'), findsOneWidget);
      expect(find.text('Файл кода'), findsOneWidget);
      expect(find.textContaining('/PDF'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('L63-2: источники документа', () {
    test('скриншот: домен в скобках в абзаце уходит, адрес не выдуман',
        () {
      const text = '# Предел Хэйфлика\n\n'
          'Достижение критической длины запускает ответ на '
          'повреждение ДНК, приводящий к сенесценции '
          '(pmc.ncbi.nlm.nih.gov).Однако клеточное старение может '
          'возникать и независимо от длины теломеров [1].\n';
      final clean = normalizeDocumentMarkdown(text);
      expect(clean, isNot(contains('pmc.ncbi.nlm.nih.gov')));
      expect(clean, contains('сенесценции. Однако'));
      // [1] сохранён, полный адрес из домена не выдуман.
      expect(clean, contains('[1]'));
      expect(clean, isNot(contains('https://pmc')));
      expect(
        validateDocumentMarkdown(text,
            contentType: DocumentContentType.document),
        contains('bare_domain_source'),
      );
    });

    test('доменная ссылка и голый адрес — номером, адреса в конце',
        () {
      const text = '# Документ\n\n'
          'Предел описан в работе [nature.com]'
          '(https://www.nature.com/articles/35036093), а обзор — '
          'https://example.org/review. Повтор той же ссылки '
          '[nature.com](https://www.nature.com/articles/35036093) '
          'дубля в списке не плодит.\n';
      final clean = normalizeDocumentMarkdown(text);
      final body = clean.split('## Источники').first;
      expect(body, isNot(contains('nature.com')));
      expect(body, isNot(contains('https://')));
      expect(body, contains('[1]'));
      expect(body, contains('[2]'));
      expect(clean, contains('## Источники'));
      expect(
        'https://www.nature.com/articles/35036093'
            .allMatches(clean)
            .length,
        1,
      );
      expect(clean, contains('1. https://www.nature.com'));
      expect(clean, contains('2. https://example.org/review'));
      // Нормализация идемпотентна: второй проход ничего не меняет.
      expect(normalizeDocumentMarkdown(clean), clean);
      expect(
        validateDocumentMarkdown(clean,
            contentType: DocumentContentType.document),
        isEmpty,
      );
    });

    test('существующий список задаёт нумерацию, [1] не сдвигается', () {
      const text = '# Документ\n\n'
          'Первый факт [1]. Второй факт '
          '[example.org](https://example.org/second).\n\n'
          '## Источники\n\n'
          '- https://example.org/first\n';
      final clean = normalizeDocumentMarkdown(text);
      expect(clean, contains('Первый факт [1].'));
      expect(clean, contains('Второй факт [2].'));
      expect(clean, contains('1. https://example.org/first'));
      expect(clean, contains('2. https://example.org/second'));
    });

    test('осмысленная подпись остаётся, адрес уходит в список', () {
      const text = '# Документ\n\n'
          'См. [обзор Хэйфлика](https://example.org/heyflik) '
          'и код `nature.com` в инлайн-коде.\n';
      final clean = normalizeDocumentMarkdown(text);
      expect(clean, contains('См. обзор Хэйфлика'));
      expect(clean, contains('`nature.com`'));
      expect(clean, contains('1. https://example.org/heyflik'));
    });

    test('создание и правка целиком нормализуют одинаково', () {
      const raw = '# Документ\n\n'
          'Факт [nature.com](https://www.nature.com/articles/1) '
          'и ещё текст для объёма документа, чтобы кандидат '
          'собрался без порога длины при инструменте создания.\n';
      final candidate = canvasCandidateFor(raw,
          force: true, contentType: 'document');
      expect(candidate, isNotNull);
      expect(candidate!.text, contains('## Источники'));
      expect(candidate.text.split('## Источники').first,
          isNot(contains('nature.com')));

      final edited = normalizeCanvasEditResult(
        const CanvasEditRequest(
          instruction: 'точнее',
          type: CanvasDocType.markdown,
          language: '',
          contentType: 'document',
          title: 'Документ',
          documentText: raw,
        ),
        raw,
      );
      expect(edited, contains('## Источники'));
      expect(edited.split('## Источники').first,
          isNot(contains('nature.com')));

      // Инструкция правки запрещает домены в абзацах.
      final messages = buildCanvasEditMessages(const CanvasEditRequest(
        instruction: 'точнее',
        type: CanvasDocType.markdown,
        language: '',
        contentType: 'document',
        title: 'Документ',
        documentText: raw,
        fragment: 'Факт',
      ));
      expect(messages.first['content'], contains('Ссылки-домены'));
      expect(messages.first['content'], contains('Источники'));
    });

    test('презентация: подписи на слайде, адреса слайдом источников',
        () {
      final slides = parsePresentationSlides(
        '## Слайд 1. Тема\n\n'
        '- Тезис [nature.com](https://www.nature.com/articles/1)\n',
        fallbackTitle: 'Тема',
      );
      expect(slides.first.bullets.single, contains('nature.com'));
      expect(slides.last.title, 'Источники');
      expect(slides.last.bullets.join(),
          contains('https://www.nature.com/articles/1'));
    });
  });

  group('L63-3: слайд целиком на экран', () {
    testWidgets('все тезисы видны, внутреннего скролла слайда нет',
        (tester) async {
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const bullets = <String>[
        'Репрограммирование меняет устойчивую программу клеточной идентичности.',
        'Факторы Яманаки возвращают клетку к плюрипотентному состоянию.',
        'Частичное перепрограммирование омолаживает эпигенетические метки.',
        'Главный риск — потеря идентичности и опухолевый рост.',
        'Доза и длительность воздействия решают исход эксперимента.',
        'Для медицины нужны управляемые и обратимые протоколы.',
      ];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PresentationSlidesView(
            slides: const <PresentationSlide>[
              PresentationSlide(
                title: 'Что такое репрограммирование',
                bullets: bullets,
                notes: 'В отличие от мутации, репрограммирование '
                    'перестраивает регуляцию генов.',
              ),
            ],
            palette: settings.palette,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final slideRect =
          tester.getRect(find.byKey(const ValueKey('presentation_slide_0')));
      // Слайд занимает большую часть экрана, а не окошко 16:9.
      expect(slideRect.height, greaterThan(400));
      for (final bullet in bullets) {
        final finder = find.text('•  $bullet');
        expect(finder, findsOneWidget);
        final rect = tester.getRect(finder);
        expect(rect.top, greaterThanOrEqualTo(slideRect.top));
        expect(rect.bottom, lessThanOrEqualTo(slideRect.bottom));
      }
      // Внутри слайда скролла нет.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('presentation_slide_0')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      // Заметка под слайдом.
      final noteRect = tester.getRect(
          find.byKey(const ValueKey('presentation_slide_note_0')));
      expect(noteRect.top, greaterThanOrEqualTo(slideRect.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('много тезисов — шрифт мельче, чем у короткого слайда',
        (tester) async {
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<double> bulletSize(List<String> bullets) async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: PresentationSlidesView(
              slides: <PresentationSlide>[
                PresentationSlide(title: 'Слайд', bullets: bullets),
              ],
              palette: settings.palette,
            ),
          ),
        ));
        await tester.pumpAndSettle();
        final text = tester.widget<Text>(find.text('•  ${bullets.first}'));
        return text.style!.fontSize!;
      }

      final few = await bulletSize(const <String>['Короткий тезис']);
      final many = await bulletSize(<String>[
        for (var i = 0; i < 9; i++)
          'Длинный тезис номер $i про клеточное перепрограммирование '
              'и его значение для медицины старения человека',
      ]);
      expect(many, lessThan(few));
      expect(many, greaterThanOrEqualTo(10.5));
      expect(tester.takeException(), isNull);
    });

    test('PDF презентации альбомный, шрифт уплотняется по объёму', () {
      String deck(int bullets) =>
          '## Слайд 1. Тема\n\nПодзаголовок\n\n'
          '## Слайд 2. Тезисы\n\n${List<String>.filled(bullets, '- Длинный тезис про клеточное перепрограммирование и медицину').join('\n')}\n';
      final few = presentationToPrintHtml(title: 'Т', text: deck(3));
      final many = presentationToPrintHtml(title: 'Т', text: deck(9));
      expect(few, contains('A4 landscape'));
      // Inline-стиль тезиса, а не базовый CSS слайда.
      expect(few, contains('font-size:20pt;'));
      expect(many, isNot(contains('font-size:20pt;')));
    });

    test('PPTX: много тезисов — мельче шрифт в XML слайда', () {
      String deck(int bullets) =>
          '## Слайд 1. Тема\n\nПодзаголовок\n\n'
          '## Слайд 2. Тезисы\n\n${List<String>.filled(bullets, '- Длинный тезис про клеточное перепрограммирование и медицину').join('\n')}\n';
      final few = presentationPptxParts(
          buildPresentationPptx(title: 'Т', text: deck(3)).bytes);
      final many = presentationPptxParts(
          buildPresentationPptx(title: 'Т', text: deck(9)).bytes);
      expect(few['ppt/slides/slide2.xml'], contains('sz="2800"'));
      expect(many['ppt/slides/slide2.xml'], isNot(contains('sz="2800"')));
    });
  });

  group('L63-4: подёргивания', () {
    testWidgets('PDF: страницы в RepaintBoundary, индикатор листается',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PdfPagesView(
            path: '/tmp/fake.pdf',
            renderer: const _FakePdfRenderer(),
            palette: settings.palette,
            onSave: () {},
            onShare: () {},
            horizontal: true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(RepaintBoundary), findsWidgets);
      expect(find.text('1 / 3'), findsOneWidget);
      await tester.fling(
          find.byKey(const ValueKey('file_viewer_pdf_pages_horizontal')),
          const Offset(-300, 0),
          800);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('альбомная страница до рендера не портретной высоты',
        (tester) async {
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final renderer = _SlowPdfRenderer();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PdfPagesView(
            path: '/tmp/fake.pdf',
            renderer: renderer,
            palette: settings.palette,
            onSave: () {},
            onShare: () {},
            horizontal: true,
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // Резерв под страницу: ширина ~366, высота альбомная ~259,
      // а не портретные ~517.
      final spinner = find.byType(CircularProgressIndicator);
      expect(spinner, findsWidgets);
      final container = find.ancestor(
          of: spinner.first, matching: find.byType(Container));
      final size = tester.getSize(container.first);
      expect(size.height, lessThan(size.width));
      expect(tester.takeException(), isNull);
    });
  });
}
