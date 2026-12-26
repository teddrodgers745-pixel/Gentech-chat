// Copyright (c) 2026 Minkail. All rights reserved.

// L48 (Tedd, живой тест #1047): «Правка PDF по блокам» была
// лентой карточек с подписями — «это разве пдф?». Правка прямо
// на страницах PDF нажатием на текст, HTML и markdown —
// документом нажатием на абзац. Уточнение Tedd: «По блокам,
// исходник вообще убери» — исходного кода в интерфейсе нет.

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
import 'package:gentech_chat/features/canvas/pdf_link_annotations.dart';

class _FakeBackend implements CanvasStorageBackend {
  final Map<String, String> data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L48-MATCH: строка PDF находится в блоке исходника', () {
    test('строка внутри абзаца, перенос по слогам, таблица', () {
      final blocks = <String>[
        'Связь старения с рециклингом гистонов',
        'В документе рассматриваются механизмы повторного '
            'использования гистонов и старения клеток.',
        'Основной фокус: H3/H4, H3.3, HIRA и FACT',
      ];
      expect(
          matchPdfLineToBlock(
              'механизмы повторного использования гистонов', blocks),
          1);
      expect(matchPdfLineToBlock('использования гисто- нов', blocks), 1);
      expect(matchPdfLineToBlock('H3/H4, H3.3, HIRA', blocks), 2);
      expect(matchPdfLineToBlock('совсем другой текст', blocks), isNull);
    });

    test('строка под точкой и пустое поле страницы', () {
      final lines = pdfTextLinesFromInspect(<dynamic>[
        <String, dynamic>{
          'page': 0,
          'text': 'Абзац на странице',
          'left': 72.0,
          'top': 100.0,
          'right': 520.0,
          'bottom': 116.0,
          'pageWidth': 595.28,
          'pageHeight': 841.89,
        },
      ]);
      expect(pdfLineAtPoint(lines, 0, 0.5, 108 / 841.89)?.text,
          'Абзац на странице');
      expect(pdfLineAtPoint(lines, 0, 0.5, 0.95), isNull,
          reason: 'нажатие в пустом поле блок не выдумывает');
    });
  });

  group('L48-CANVAS: правка документом, исходника нет', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('l48_');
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

    testWidgets('markdown: нажатие на абзац, отмена и сохранение',
        (tester) async {
      final store = CanvasStore(_FakeBackend());
      const content = '# Гистоны\n\nПервый абзац про гистоны.\n\n'
          'Второй абзац про старение.';
      final doc = await store.openOrCreate(
        chatId: 'c48',
        messageId: 'm48',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            pdfRenderer: const _FakePdfRenderer(),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Правка'));
      await tester.pump();
      expect(find.byKey(const ValueKey('canvas_md_document')),
          findsOneWidget);
      expect(find.text('Исходник'), findsNothing);
      expect(find.byKey(const ValueKey('canvas_editor')), findsNothing);
      expect(find.textContaining('Абзац ·'), findsNothing,
          reason: 'служебных подписей блоков нет');

      // Отмена не меняет документ.
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_2')));
      await _until(
          tester, find.byKey(const ValueKey('canvas_block_sheet_field')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_block_sheet_field')),
          'Не сохранять это.');
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_cancel')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(doc.text, content);

      // Сохранение создаёт версию с правкой.
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_2')));
      await _until(
          tester, find.byKey(const ValueKey('canvas_block_sheet_field')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_block_sheet_field')),
          'Второй абзац, изменённый нажатием.');
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_save')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(doc.text, contains('Второй абзац, изменённый нажатием.'));
      expect(doc.versions.length, greaterThan(1));
      expect(find.text('Исходник'), findsNothing);
    });
  });
}

