// Copyright (c) 2026 Minkail. All rights reserved.

// L47 (Tedd, живой тест #1042 + аудит): правка HTML была
// исходным кодом, подпись под названием после смены на PDF
// оставалась HTML, пометки поиска оставались после закрытия.
// Уточнение Tedd: конвертировал в PDF — правка тоже PDF по
// блокам с пересборкой, исходник только явной кнопкой.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/canvas_store.dart';
import 'package:gentech_chat/features/canvas/file_viewer_screen.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/html_blocks.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/models/generated_file.dart';

class _FakeBackend implements CanvasStorageBackend {
  final Map<String, String> data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
}

class _FailingBackend extends _FakeBackend {
  bool failWrites = false;
  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('disk full');
    return super.write(key, value);
  }
}

class _FakePdfRenderer implements PdfPageRenderer {
  const _FakePdfRenderer();
  static final Uint8List _png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII=');
  @override
  Future<int> pageCount(String path) async => 2;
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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L47-BLOCKS: HTML текстом по блокам', () {
    const html = '<html><head><style>h1{color:navy}</style></head>'
        '<body><h1 class="t">Гистоны &amp; старение</h1>'
        '<p>Первый <b>абзац</b> текста.</p>'
        '<ul><li>Пункт один</li><li>Пункт два</li></ul>'
        '<table><tr><th>Колонка</th><td>Ячейка</td></tr></table>'
        '<script>var x = "<p>не блок</p>";</script>'
        '</body></html>';

    test('блоки извлекаются без скриптов и контейнеров', () {
      final blocks = extractHtmlTextBlocks(html);
      expect(blocks.map((b) => b.text), <String>[
        'Гистоны & старение',
        'Первый абзац текста.',
        'Пункт один',
        'Пункт два',
        'Колонка',
        'Ячейка',
      ]);
      expect(blocks[1].hasInlineMarkup, isTrue);
      expect(blocks[0].label, 'Заголовок');
    });

    test('правка блока сохраняет остальной HTML байт-в-байт', () {
      final blocks = extractHtmlTextBlocks(html);
      final out = applyHtmlBlockEdits(
          html, blocks, <int, String>{0: 'Новый <заголовок>'});
      expect(out, contains('<h1 class="t">Новый &lt;заголовок&gt;</h1>'));
      expect(out, contains('<style>h1{color:navy}</style>'));
      expect(out, contains('<p>Первый <b>абзац</b> текста.</p>'));
      expect(out, contains('<script>var x = "<p>не блок</p>";</script>'));
    });

    test('несколько правок и пустая правка', () {
      final blocks = extractHtmlTextBlocks(html);
      expect(applyHtmlBlockEdits(html, blocks, const {}), html);
      final out = applyHtmlBlockEdits(html, blocks,
          <int, String>{2: 'Пункт 1', 3: 'Пункт 2\nвторая строка'});
      expect(out, contains('<li>Пункт 1</li>'));
      expect(out, contains('<li>Пункт 2<br>вторая строка</li>'));
    });
  });

  group('L47-AUDIT: находки перечитывания кода', () {
    test('санитизация: обходы javascript: не проходят', () {
      final cases = <String>[
        '<a href=javascript:alert(1)>x</a>',
        '<a href="java&#115;cript:alert(1)">x</a>',
        '<a href=" java\tscript:alert(1)">x</a>',
        '<svg/onload=alert(1)></svg>',
        '<button formaction="javascript:alert(1)">x</button>',
        '<img srcset="https://tracker.example/x.png 1x">',
        '<a href="file:///etc/passwd">x</a>',
      ];
      for (final c in cases) {
        final out = sanitizeHtmlForPdfPrint(c).toLowerCase();
        expect(out, isNot(contains('javascript:')), reason: c);
        expect(out, isNot(contains('onload')), reason: c);
        expect(out, isNot(contains('tracker.example')), reason: c);
        expect(out, isNot(contains('file:///')), reason: c);
      }
      expect(
          sanitizeHtmlForPdfPrint(
              '<a href="https://example.com">ok</a>'),
          contains('https://example.com'));
    });

    test('markdown в печать: опасные ссылки и внешние картинки срезаны',
        () {
      final html = markdownToPrintHtml(
        title: 'T',
        text: '# T\n\n[x](javascript:alert(1)) '
            '[y](file:///etc/passwd) '
            '![img](https://tracker.example/x.png) '
            '[ok](https://example.com)',
      );
      expect(html.toLowerCase(), isNot(contains('javascript:')));
      expect(html, isNot(contains('file:///')));
      expect(html, isNot(contains('tracker.example')));
      expect(html, contains('https://example.com'));
      expect(html, contains('Content-Security-Policy'));
    });

    test('валидация PDF: обрезанный без EOF отклоняется', () {
      expect(
          () => validateGeneratedPdf(
              Uint8List.fromList('%PDF-1.4 обрезанный'.codeUnits), 1),
          throwsStateError);
      validateGeneratedPdf(
          Uint8List.fromList('%PDF-1.4 ok\n%%EOF'.codeUnits), 1);
    });

    test('хранилище: битая запись не затирается, откат при ошибке',
        () async {
      final backend = _FakeBackend();
      final store = CanvasStore(backend);
      final candidate = canvasCandidateFor(
          '# Документ\n\n${'Текст документа. ' * 10}',
          force: true)!;
      final id = CanvasDocument.idFor('c47s', 'm47s');
      backend.data['canvas_doc_$id'] = '{"битая": запись';
      final doc = await store.openOrCreate(
          chatId: 'c47s', messageId: 'm47s', candidate: candidate);
      expect(backend.data['canvas_doc_${id}_corrupt_backup'],
          '{"битая": запись',
          reason: 'битая запись сохранена копией, не уничтожена');

      final failing = _FailingBackend();
      final store2 = CanvasStore(failing);
      final doc2 = await store2.openOrCreate(
          chatId: 'c47s', messageId: 'm47s', candidate: candidate);
      failing.failWrites = true;
      await expectLater(
          store2.appendVersion(doc2,
              text: '${doc2.text}\nПравка.', origin: 'Ручная правка'),
          throwsStateError);
      expect(doc2.versions, hasLength(1),
          reason: 'незаписанная версия не всплывёт позже');
      expect(doc.versions, hasLength(1));
    });
  });

  group('L47-CANVAS: формат, шапка и правка PDF', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('l47_');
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

    Future<CanvasDocument> pumpCanvas(
      WidgetTester tester,
      String content, {
      required List<GeneratedFileMeta> metas,
      required List<String> printed,
    }) async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
        chatId: 'c47',
        messageId: 'm47',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            onMetaChanged: metas.add,
            pdfRenderer: const _FakePdfRenderer(),
            pdfInspectLoader: (path) async => <String, dynamic>{
              'links': <dynamic>[],
              'hits': <dynamic>[],
              'hasText': true,
              'lines': <dynamic>[
                <String, dynamic>{
                  'page': 0,
                  'text': 'Второй абзац документа.',
                  'left': 72.0,
                  'top': 400.0,
                  'right': 520.0,
                  'bottom': 430.0,
                  'pageWidth': 595.28,
                  'pageHeight': 841.89,
                },
              ],
            },
            htmlPdfPrinter: ({required html, required title}) async {
              printed.add(html);
              return (
                bytes: Uint8List.fromList('%PDF-1.4 fake\n%%EOF'.codeUnits),
                pageCount: 2,
              );
            },
          ),
        ),
      );
      await tester.pump();
      return doc;
    }

    Future<void> chooseFormat(WidgetTester tester, String format) async {
      await tester.tap(find.byKey(const ValueKey('canvas_export')));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const ValueKey('canvas_format_row')));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.byKey(ValueKey('canvas_format_$format')));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tapAt(const Offset(40, 400));
      await tester.pump(const Duration(milliseconds: 200));
    }

    const htmlDoc = '<html><head><title>Гистоны</title>'
        '<style>h1{color:navy}</style></head><body>'
        '<h1>Гистоны</h1><p>Текст про рециклинг гистонов и старение '
        'клеток организма, длинный абзац для документа.</p>'
        '<p>Второй абзац документа.</p></body></html>';

    testWidgets(
        'HTML: правка по блокам, шапка PDF после конвертации, '
        'правка PDF не показывает код', (tester) async {
      final metas = <GeneratedFileMeta>[];
      final printed = <String>[];
      final doc =
          await pumpCanvas(tester, htmlDoc, metas: metas, printed: printed);
      expect(find.textContaining('HTML · версий:'), findsOneWidget);

      // L48: правка HTML — документ, не код и не лента карточек;
      // исходника в интерфейсе нет вообще.
      await tester.tap(find.text('Правка'));
      await tester.pump();
      expect(find.byKey(const ValueKey('canvas_editor')), findsNothing,
          reason: 'исходный код не показывается');
      expect(find.text('Исходник'), findsNothing);
      expect(find.textContaining('оформление внутри блока'),
          findsNothing);

      // Конвертация в PDF: шапка про PDF, не HTML.
      await tester.tap(find.text('Просмотр'));
      await tester.pump();
      await chooseFormat(tester, 'pdf');
      await _until(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(find.textContaining('PDF ·'), findsOneWidget,
          reason: 'под названием текущий формат PDF');
      expect(find.textContaining('HTML · версий:'), findsNothing);
      expect(printed.last, contains('color:navy'),
          reason: 'дизайн сохранён');

      // Правка после конвертации — сами страницы PDF, нажатие
      // на текст открывает блок, сохранение пересобирает PDF.
      await tester.tap(find.text('Правка'));
      await tester.pump();
      await _until(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(find.text('Исходник'), findsNothing);
      expect(find.textContaining('Абзац'), findsNothing,
          reason: 'служебных подписей блоков нет');
      await tester.tap(
          find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      await tester.pump(const Duration(milliseconds: 450));
      await _until(
          tester, find.byKey(const ValueKey('canvas_block_sheet_field')));
      await tester.enterText(
          find.byKey(const ValueKey('canvas_block_sheet_field')),
          'Второй абзац, правка на странице PDF.');
      final printsBefore = printed.length;
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_save')));
      await tester.pump();
      for (var i = 0; i < 80 && printed.length == printsBefore; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(printed.length, greaterThan(printsBefore),
          reason: 'сохранение правки на странице пересобирает PDF');
      expect(printed.last,
          contains('Второй абзац, правка на странице PDF.'));
      expect(doc.text, contains('Второй абзац, правка на странице PDF.'),
          reason: 'правка сохранена версией документа');
      // Остались в правке страницами, исходника нет.
      await _until(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(find.text('Исходник'), findsNothing);
  });

  group('L47-SEARCH: выход из поиска убирает пометки', () {
    testWidgets('закрытие и очистка запроса снимают подсветку',
        (tester) async {
      final tmp = (await tester
          .runAsync(() => Directory.systemTemp.createTemp('l47v_')))!;
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => tmp.path);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const content = '# Гистоны\n\nТекст про гистоны.';
      final file = File('${tmp.path}/doc.pdf');
      await tester
          .runAsync(() => file.writeAsBytes(utf8.encode('%PDF-fake')));
      final meta = GeneratedFileMeta(
        fileName: 'gistony.pdf',
        format: 'pdf',
        mimeType: 'application/pdf',
        sizeBytes: 9,
        pageCount: 2,
        localPath: file.path,
        sourceHash: generatedFileSourceHash(content),
        createdAt: DateTime(2026, 12, 26),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: FileViewerScreen(
            source: const GeneratedFileSource(
              title: 'Гистоны',
              text: content,
              type: CanvasDocType.markdown,
              language: '',
            ),
            messageId: 'm47v',
            meta: meta,
            pdfRenderer: const _FakePdfRenderer(),
            pdfInspectLoader: (path) async => <String, dynamic>{
              'links': <dynamic>[],
              'hits': <dynamic>[],
              'hasText': true,
              'lines': <dynamic>[
                <String, dynamic>{
                  'page': 0,
                  'text': 'Второй абзац документа.',
                  'left': 72.0,
                  'top': 400.0,
                  'right': 520.0,
                  'bottom': 430.0,
                  'pageWidth': 595.28,
                  'pageHeight': 841.89,
                },
              ],
            },
            pdfInspectLoader: (path, query) async =>
                <String, dynamic>{
              'links': <dynamic>[],
              'hits': query == null
                  ? <dynamic>[]
                  : <dynamic>[
                      <String, dynamic>{
                        'page': 0,
                        'pageWidth': 595.28,
                        'pageHeight': 841.89,
                        'rects': <dynamic>[
                          <String, dynamic>{
                            'left': 72.0,
                            'top': 100.0,
                            'right': 150.0,
                            'bottom': 114.0,
                          },
                        ],
                      },
                    ],
              'hasText': true,
            },
          ),
        ),
      );
      await _until(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      await tester.tap(find.byKey(const ValueKey('file_viewer_search')));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('file_viewer_search_field')),
          'гистоны');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
          find.byKey(
              const ValueKey('file_viewer_search_highlight_0_0')),
          findsOneWidget);

      // Закрытие поиска: пометок не остаётся.
      await tester.tap(
          find.byKey(const ValueKey('file_viewer_search_close')));
      await tester.pump();
      expect(
          find.byKey(
              const ValueKey('file_viewer_search_highlight_0_0')),
          findsNothing,
          reason: 'после закрытия поиска подсветка исчезает');

      // Повторный поиск подсвечивает заново, очистка снимает.
      await tester.tap(find.byKey(const ValueKey('file_viewer_search')));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('file_viewer_search_field')),
          'гистоны');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
          find.byKey(
              const ValueKey('file_viewer_search_highlight_0_0')),
          findsOneWidget);
      await tester.enterText(
          find.byKey(const ValueKey('file_viewer_search_field')), '');
      await tester.pump();
      expect(
          find.byKey(
              const ValueKey('file_viewer_search_highlight_0_0')),
          findsNothing,
          reason: 'очистка запроса снимает подсветку');
    });
  });
}
