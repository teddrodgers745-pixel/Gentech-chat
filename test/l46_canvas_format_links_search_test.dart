// Copyright (c) 2026 Minkail. All rights reserved.

// L46 (Tedd, живой тест #1038): в Canvas формат изменить не
// получалось никак (выбор только запоминался для
// «Поделиться»/«Сохранить», документ на экране не менялся),
// поиск в просмотрщике находил слова без подсветки, ссылки не
// нажимались ни в PDF (аннотации Chromium в сжатых потоках
// текстовый разбор не видел), ни в HTML (навигация просто
// блокировалась).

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
import 'package:gentech_chat/features/canvas/pdf_link_annotations.dart';
import 'package:gentech_chat/models/generated_file.dart';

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
  Future<int> pageCount(String path) async => 2;

  @override
  Future<Uint8List> renderPage(String path, int page, int width) async =>
      _png;
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L46-INSPECT: разбор PDFBox-стиля', () {
    test('аннотации Chromium дают URL, прямоугольник и dest', () {
      final links = pdfLinksFromInspect(<dynamic>[
        <String, dynamic>{
          'page': 16,
          'left': 72.0,
          'bottom': 120.0,
          'right': 320.0,
          'top': 134.0,
          'pageWidth': 594.96,
          'pageHeight': 841.92,
          'uri': 'https://pmc.ncbi.nlm.nih.gov/articles/PMC4448683/',
          'destPage': null,
        },
        <String, dynamic>{
          'page': 0,
          'left': 72.0,
          'bottom': 700.0,
          'right': 200.0,
          'top': 714.0,
          'pageWidth': 595.28,
          'pageHeight': 841.89,
          'uri': null,
          'destPage': 4,
        },
        <String, dynamic>{'page': 0, 'uri': '', 'destPage': null},
      ]);
      expect(links, hasLength(2));
      expect(links.first.uri, contains('PMC4448683'));
      expect(links.first.page, 16);
      expect(links.first.containsPdfPoint(100, 127), isTrue);
      expect(links.first.containsPdfPoint(100, 300), isFalse);
      expect(links.last.destPage, 4);
    });

    test('совпадения поиска дают прямоугольники подсветки', () {
      final hits = pdfSearchHitsFromInspect(<dynamic>[
        <String, dynamic>{
          'page': 1,
          'pageWidth': 595.28,
          'pageHeight': 841.89,
          'rects': <dynamic>[
            <String, dynamic>{
              'left': 72.0,
              'top': 100.0,
              'right': 140.0,
              'bottom': 114.0,
            },
          ],
        },
        <String, dynamic>{
          'page': 1,
          'pageWidth': 595.28,
          'pageHeight': 841.89,
          'rects': <dynamic>[],
        },
      ]);
      expect(hits, hasLength(1));
      expect(hits.single.rects.single.left, 72);
      expect(hits.single.rects.single.bottom, 114);
    });

    test('HTML-ссылка: https открывается, javascript/data нет', () {
      expect(htmlPreviewExternalUri('https://example.com/x')?.host,
          'example.com');
      expect(htmlPreviewExternalUri('http://example.com'), isNotNull);
      expect(htmlPreviewExternalUri('mailto:a@b.ru'), isNotNull);
      expect(htmlPreviewExternalUri('javascript:alert(1)'), isNull);
      expect(htmlPreviewExternalUri('data:text/html,hi'), isNull);
      expect(htmlPreviewExternalUri('file:///etc/passwd'), isNull);
      expect(htmlPreviewExternalUri('/relative/path'), isNull);
    });
  });

  group('L46-CANVAS: смена формата конвертирует и показывает', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('l46_');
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

    Future<void> pumpCanvas(
      WidgetTester tester,
      String content, {
      required List<GeneratedFileMeta> metas,
      required List<String> printed,
    }) async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
        chatId: 'c46',
        messageId: 'm46',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            onMetaChanged: metas.add,
            pdfRenderer: const _FakePdfRenderer(),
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
    }

    Future<void> chooseFormat(WidgetTester tester, String format) async {
      await tester.tap(find.byKey(const ValueKey('canvas_export')));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const ValueKey('canvas_format_row')));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.byKey(ValueKey('canvas_format_$format')));
      await tester.pump(const Duration(milliseconds: 150));
      // Закрыть меню тапом снаружи.
      await tester.tapAt(const Offset(40, 400));
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets('markdown → PDF показывает страницы, обратно → markdown',
        (tester) async {
      final metas = <GeneratedFileMeta>[];
      final printed = <String>[];
      await pumpCanvas(
        tester,
        '# Гистоны\n\n${'Текст про рециклинг гистонов. ' * 20}',
        metas: metas,
        printed: printed,
      );
      expect(find.byKey(const ValueKey('canvas_preview')), findsOneWidget);

      await chooseFormat(tester, 'pdf');
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(find.byKey(const ValueKey('file_viewer_pdf_page_0')),
          findsOneWidget,
          reason: 'выбор PDF в Canvas должен показать PDF, '
              'а не оставить markdown на экране');
      expect(printed, hasLength(1));
      expect(metas.last.format, 'pdf',
          reason: 'карточка в чате обновляется новым форматом');

      await chooseFormat(tester, 'md');
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('canvas_preview')));
      expect(find.byKey(const ValueKey('canvas_preview')), findsOneWidget);
      for (var i = 0; i < 60 && metas.last.format != 'md'; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(metas.last.format, 'md');
    });

    testWidgets('HTML → PDF показывает страницы, обратно → HTML',
        (tester) async {
      final metas = <GeneratedFileMeta>[];
      final printed = <String>[];
      await pumpCanvas(
        tester,
        '<html><head><title>Гистоны</title></head><body>'
        '<h1>Гистоны</h1><p>${'Рециклинг. ' * 30}</p>'
        '<a href="https://example.com">источник</a></body></html>',
        metas: metas,
        printed: printed,
      );

      await chooseFormat(tester, 'pdf');
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(find.byKey(const ValueKey('file_viewer_pdf_page_0')),
          findsOneWidget);
      expect(metas.last.format, 'pdf');

      await chooseFormat(tester, 'html');
      for (var i = 0; i < 60 && metas.last.format != 'html'; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('file_viewer_pdf_page_0')),
          findsNothing,
          reason: 'обратно в HTML — исходное превью, не PDF');
      expect(metas.last.format, 'html');
    });
  });

  group('L46-VIEWER: подсветка поиска и ссылки PDFBox', () {
    testWidgets('совпадения подсвечены, листание по совпадениям',
        (tester) async {
      // Реальный IO в fake-async зоне testWidgets зависает.
      final tmp = (await tester
          .runAsync(() => Directory.systemTemp.createTemp('l46v_')))!;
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
      const content = '# Гистоны\n\nТекст про гистоны и старение.';
      final hash = generatedFileSourceHash(content);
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
        sourceHash: hash,
        createdAt: DateTime(2026, 12, 26),
      );

      Map<String, dynamic> hit(int page, double top) =>
          <String, dynamic>{
            'page': page,
            'pageWidth': 595.28,
            'pageHeight': 841.89,
            'rects': <dynamic>[
              <String, dynamic>{
                'left': 72.0,
                'top': top,
                'right': 150.0,
                'bottom': top + 14,
              },
            ],
          };

      await tester.pumpWidget(
        MaterialApp(
          home: FileViewerScreen(
            source: const GeneratedFileSource(
              title: 'Гистоны',
              text: content,
              type: CanvasDocType.markdown,
              language: '',
            ),
            messageId: 'm46v',
            meta: meta,
            pdfRenderer: const _FakePdfRenderer(),
            pdfInspectLoader: (path, query) async =>
                <String, dynamic>{
              'links': <dynamic>[
                <String, dynamic>{
                  'page': 0,
                  'left': 72.0,
                  'bottom': 700.0,
                  'right': 300.0,
                  'top': 714.0,
                  'pageWidth': 595.28,
                  'pageHeight': 841.89,
                  'uri': 'https://example.com/gistony',
                  'destPage': null,
                },
              ],
              'hits': query == null
                  ? <dynamic>[]
                  : <dynamic>[hit(0, 100), hit(0, 300), hit(1, 120)],
              'hasText': true,
            },
          ),
        ),
      );
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));

      await tester.tap(find.byKey(const ValueKey('file_viewer_search')));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('file_viewer_search_field')),
          'гистоны');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('Найдено: 3'), findsOneWidget);
      expect(
          find.byKey(
              const ValueKey('file_viewer_search_highlight_0_0')),
          findsOneWidget,
          reason: 'первое совпадение подсвечено на странице');
      expect(
          find.byKey(
              const ValueKey('file_viewer_search_highlight_0_1')),
          findsOneWidget,
          reason: 'остальные совпадения страницы тоже подсвечены');

      // Листание по совпадениям: третье — вторая страница.
      await tester.tap(find.byKey(const ValueKey('file_viewer_search_next')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('file_viewer_search_next')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('3 из 3'), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);
    });
  });
}
