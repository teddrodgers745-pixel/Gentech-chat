// Copyright (c) 2026 Minkail. All rights reserved.

// L57 (Tedd, живой тест): три замечания по Canvas.
// 4. Глазик «Просмотр» при правке в формате «Текст» показывал
//    сырую разметку со знаками и штрихами таблиц, как txt с
//    разметкой. Вид по формату: PDF страницами, markdown
//    отрисованный, HTML документом (код явной кнопкой в версиях),
//    «Текст» — plain text без разметки. Экспортный .txt прежний.
// 5. Поле «Что изменить?» маленькое окошко, текст уходит влево
//    одной строчкой. При фокусе поле почти во всю ширину, как в
//    чате, текст переносится и растёт до предела, кнопка
//    «Переписать» под полем, клавиатура их не перекрывает.
// 7. В PDF Canvas нельзя было выделить текст: страницы —
//    картинки. Долгое нажатие выделяет строку текстового слоя
//    PDFBox, протягивание расширяет по строкам, копирование в
//    буфер, сброс нажатием в пустое место. Короткое нажатие на
//    блок для правки, зум, скролл, ссылки и поиск не ломаются.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_edit.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/canvas_store.dart';
import 'package:gentech_chat/features/canvas/file_viewer_screen.dart';
import 'package:gentech_chat/features/canvas/pdf_link_annotations.dart';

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
  Future<int> pageCount(String path) async => 1;
  @override
  Future<Uint8List> renderPage(String path, int page, int width) async =>
      _png;
}

Future<void> _until(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 80; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
  fail('не дождались: $finder');
}

PdfTextLine _line(int page, String text, double top) => PdfTextLine(
      page: page,
      text: text,
      rect: PdfPageRect(left: 72, top: top, right: 520, bottom: top + 16),
      pageWidth: 595,
      pageHeight: 842,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('l57_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => tmp.path);
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  tearDown(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('L57-4: plain text без сырой разметки', () {
    test('markdown: заголовок, жирный, ссылка, таблица, список', () {
      const md = '# Гистоны\n\n'
          '**Жирный** абзац и [ссылка](https://example.com), '
          '`код` внутри.\n\n'
          '| Подход | Цель |\n'
          '|---|---|\n'
          '| Полное | iPSC |\n\n'
          '- первый пункт\n'
          '- второй пункт\n\n'
          '> Цитата без знака.\n\n'
          '---\n\n'
          '```dart\nfinal x = 1;\n```';
      final plain =
          canvasPlainTextPreview(md, CanvasDocType.markdown);
      expect(plain, contains('Гистоны'));
      expect(plain, contains('Жирный абзац и ссылка, код внутри.'));
      expect(plain, contains('Подход · Цель'));
      expect(plain, contains('Полное · iPSC'));
      expect(plain, contains('• первый пункт'));
      expect(plain, contains('Цитата без знака.'));
      expect(plain, contains('final x = 1;'));
      expect(plain, isNot(contains('#')));
      expect(plain, isNot(contains('**')));
      expect(plain, isNot(contains('|')));
      expect(plain, isNot(contains('](')));
      expect(plain, isNot(contains('```')));
      expect(plain, isNot(contains('> ')));
    });

    test('HTML: текст блоков, тегов нет; код как есть', () {
      const html = '<html><head><style>p{color:red}</style></head>'
          '<body><h1>Гистоны</h1><p>Абзац <b>жирный</b> &amp; '
          'ещё.</p><ul><li>пункт</li></ul>'
          '<script>alert(1)</script></body></html>';
      final plain = canvasPlainTextPreview(html, CanvasDocType.html);
      expect(plain, contains('Гистоны'));
      expect(plain, contains('Абзац жирный & ещё.'));
      expect(plain, contains('• пункт'));
      expect(plain, isNot(contains('<')));
      expect(plain, isNot(contains('alert')));
      expect(plain, isNot(contains('color:red')));

      const code = 'final x = a < b ? 1 : 2; // # не заголовок';
      expect(canvasPlainTextPreview(code, CanvasDocType.code), code);
    });

    test('экспортный .txt не меняется: файл содержит исходник',
        () async {
      const md = '# Гистоны\n\n**Жирный** абзац.';
      final data = await buildCanvasExportData(
        title: 'Гистоны',
        text: md,
        type: CanvasDocType.markdown,
        language: '',
        format: 'txt',
      );
      expect(utf8.decode(data.bytes), md);
    });

    testWidgets(
        'глазик «Просмотр» из правки в формате «Текст» — plain '
        'text, не разметка', (tester) async {
      final store = CanvasStore(_FakeBackend());
      const content = '# Гистоны\n\n'
          '**Жирный** абзац про гистоны и старение клеток.\n\n'
          '| Подход | Цель |\n|---|---|\n| Полное | iPSC |';
      final doc = await store.openOrCreate(
        chatId: 'c57t',
        messageId: 'm57t',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            initialExportFormat: 'txt',
            pdfRenderer: const _FakePdfRenderer(),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Правка'));
      await tester.pump();
      expect(find.byKey(const ValueKey('canvas_md_document')),
          findsOneWidget);
      // Глазик: сегмент «Просмотр».
      await tester.tap(find.text('Просмотр'));
      await _until(
          tester, find.byKey(const ValueKey('canvas_text_preview')));
      final shown = tester
          .widget<SelectableText>(find.descendant(
            of: find.byKey(const ValueKey('canvas_text_preview')),
            matching: find.byType(SelectableText),
          ))
          .data!;
      expect(shown, contains('Гистоны'));
      expect(shown, contains('Жирный абзац'));
      expect(shown, contains('Полное · iPSC'));
      expect(shown, isNot(contains('#')));
      expect(shown, isNot(contains('**')));
      expect(shown, isNot(contains('|')));
    });
  });

  group('L57-5: поле инструкции расширяется при фокусе', () {
    testWidgets(
        'фокус: поле почти во всю ширину, кнопка под ним, текст '
        'переносится, клавиатура не перекрывает', (tester) async {
      tester.view.physicalSize = const Size(412, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
      });
      final store = CanvasStore(_FakeBackend());
      const content = '# Гистоны\n\n'
          'Первый абзац про гистоны и старение клеток человека.';
      final doc = await store.openOrCreate(
        chatId: 'c57i',
        messageId: 'm57i',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            editRunner: (req) async =>
                const CanvasEditOutcome(text: 'НОВЫЙ ТЕКСТ'),
            pdfRenderer: const _FakePdfRenderer(),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Правка'));
      await tester.pump();

      final field = find.byKey(const ValueKey('canvas_instruction'));
      final button = find.byKey(const ValueKey('canvas_model_button'));
      final collapsedWidth = tester.getSize(field).width;
      // Свёрнуто: прежняя строка, кнопка справа от поля.
      expect(tester.getRect(button).left,
          greaterThanOrEqualTo(tester.getRect(field).right - 1));
      expect(find.byKey(const ValueKey('canvas_instruction_expanded')),
          findsNothing);

      await tester.tap(field);
      await tester.pump();
      // Развёрнуто: почти до конца вправо, кнопка под полем.
      expect(find.byKey(const ValueKey('canvas_instruction_expanded')),
          findsOneWidget);
      expect(tester.getSize(field).width, greaterThan(412 * 0.92));
      expect(tester.getSize(field).width,
          greaterThan(collapsedWidth + 100));
      expect(tester.getRect(button).top,
          greaterThanOrEqualTo(tester.getRect(field).bottom - 1));
      expect(tester.getRect(button).right,
          greaterThan(412 * 0.9),
          reason: 'кнопка доступна справа под полем');

      // Длинный текст переносится по словам и виден целиком,
      // рост ограничен пределом строк.
      const longText = 'сделай короче и понятнее, убери все '
          'повторы, сохрани факты и ссылки, добавь короткий вывод '
          'в конце документа, пожалуйста';
      await tester.enterText(field, longText);
      await tester.pump();
      final editable = tester.widget<EditableText>(
          find.descendant(of: field, matching: find.byType(EditableText)));
      expect(editable.maxLines, 5);
      expect(editable.controller.text, longText);
      expect(tester.getSize(field).height, greaterThan(70),
          reason: 'текст в несколько строк, а не уходит влево '
              'одной строчкой');

      // Клавиатура 300: поле и кнопка целиком над ней.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(800 - 300));
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(800 - 300));
      expect(tester.getRect(button).top, greaterThan(0));
    });
  });

  group('L57-7: логика выделения по координатам строк', () {
    final lines = <PdfTextLine>[
      _line(0, 'третья строка', 148),
      _line(0, 'первая строка', 100),
      _line(0, 'вторая строка', 124),
      _line(1, 'строка второй страницы', 100),
    ];

    test('долгое нажатие в строку, протягивание вниз и вверх', () {
      final down = pdfSelectionBetween(
        lines,
        anchorPage: 0,
        anchorNx: 0.5,
        anchorNy: 108 / 842,
        extentPage: 0,
        extentNy: 156 / 842,
      );
      expect(down, isNotNull);
      expect(down!.lines.length, 3);
      expect(down.text,
          'первая строка вторая строка третья строка');

      final up = pdfSelectionBetween(
        lines,
        anchorPage: 0,
        anchorNx: 0.5,
        anchorNy: 156 / 842,
        extentPage: 0,
        extentNy: 108 / 842,
      );
      expect(up!.text, down.text,
          reason: 'диапазон в любую сторону в порядке чтения');

      final one = pdfSelectionBetween(
        lines,
        anchorPage: 0,
        anchorNx: 0.5,
        anchorNy: 132 / 842,
        extentPage: 0,
        extentNy: 132 / 842,
      );
      expect(one!.text, 'вторая строка');
    });

    test('пустое место строку не выдумывает, край страницы — '
        'последняя строка', () {
      expect(pdfLineForSelection(lines, 0, 0.5, 0.9), isNull);
      expect(
        pdfSelectionBetween(
          lines,
          anchorPage: 0,
          anchorNx: 0.5,
          anchorNy: 0.9,
          extentPage: 0,
          extentNy: 0.9,
        ),
        isNull,
      );
      final toEnd = pdfSelectionBetween(
        lines,
        anchorPage: 0,
        anchorNx: 0.5,
        anchorNy: 108 / 842,
        extentPage: 1,
        extentNy: 0.99,
      );
      expect(toEnd!.lines.length, 4);
      expect(toEnd.text, contains('\n\nстрока второй страницы'),
          reason: 'смена страницы — разрыв абзаца');
    });

    test('перенос по слогам и разрыв абзаца в тексте копирования',
        () {
      final hyphen = PdfTextSelection(<PdfTextLine>[
        _line(0, 'рециклинг гисто-', 100),
        _line(0, 'нов и старение', 124),
        _line(0, 'Новый абзац.', 180),
      ]);
      expect(hyphen.text,
          'рециклинг гистонов и старение\n\nНовый абзац.');
    });
  });

  group('L57-7: выделение в Canvas PDF', () {
    testWidgets(
        'долгое нажатие выделяет, протягивание расширяет, '
        'копирование в буфер, сброс нажатием, правка блока жива',
        (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform,
              (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding
            .instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final store = CanvasStore(_FakeBackend());
      const content = '# Гистоны\n\n'
          'Первая строка про гистоны вторая строка про старение '
          'третья строка про клетки.';
      final doc = await store.openOrCreate(
        chatId: 'c57p',
        messageId: 'm57p',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      final pdfBytes =
          Uint8List.fromList(utf8.encode('%PDF-1.4\n%%EOF'));
      Map<String, dynamic> lineMap(String text, double top) =>
          <String, dynamic>{
            'page': 0,
            'text': text,
            'left': 72.0,
            'top': top,
            'right': 520.0,
            'bottom': top + 16,
            'pageWidth': 595.0,
            'pageHeight': 842.0,
          };
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            initialExportFormat: 'pdf',
            htmlPdfPrinter: ({required html, required title}) async =>
                (bytes: pdfBytes, pageCount: 1),
            pdfRenderer: const _FakePdfRenderer(),
            onMetaChanged: (_) {},
            pdfInspectLoader: (path) async => <String, dynamic>{
              'links': <dynamic>[],
              'lines': <dynamic>[
                lineMap('Первая строка про гистоны', 100),
                lineMap('вторая строка про старение', 124),
                lineMap('третья строка про клетки', 148),
              ],
            },
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Правка'));
      await _until(
          tester, find.byKey(const ValueKey('canvas_pdf_edit')));
      await _until(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      await tester.pump(const Duration(milliseconds: 100));

      final pageRect =
          tester.getRect(find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      Offset atLine(double top) => Offset(
            pageRect.left + pageRect.width * 0.5,
            pageRect.top + pageRect.height * ((top + 8) / 842),
          );

      // Долгое нажатие на первую строку: выделение и плашка.
      final gesture = await tester.startGesture(atLine(100));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('pdf_selection_bar')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('pdf_selection_highlight_0_0')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('pdf_selection_highlight_0_1')),
          findsNothing);

      // Протягивание до третьей строки расширяет выделение.
      await gesture.moveTo(atLine(148));
      await tester.pump();
      expect(
          find.byKey(const ValueKey('pdf_selection_highlight_0_2')),
          findsOneWidget);
      await gesture.up();
      await tester.pump();

      // Копирование в буфер обмена.
      await tester.tap(find.byKey(const ValueKey('pdf_selection_copy')));
      await tester.pump();
      expect(
        copied,
        'Первая строка про гистоны вторая строка про старение '
        'третья строка про клетки',
      );

      // Нажатие в пустое место сбрасывает выделение и не
      // открывает редактор блока этим же нажатием.
      await tester.tapAt(Offset(
        pageRect.left + pageRect.width * 0.5,
        pageRect.top + pageRect.height * 0.4,
      ));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('pdf_selection_bar')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('canvas_block_sheet_field')),
          findsNothing);

      // Короткое нажатие на текст по-прежнему правит блок.
      await tester.tapAt(atLine(100));
      await tester.pump(const Duration(milliseconds: 400));
      await _until(
          tester, find.byKey(const ValueKey('canvas_block_sheet_field')));
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_cancel')));
      await tester.pump(const Duration(milliseconds: 350));
    });
  });
}
