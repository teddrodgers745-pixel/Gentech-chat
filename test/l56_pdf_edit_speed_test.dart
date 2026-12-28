// Copyright (c) 2026 Minkail. All rights reserved.

// L56 (Tedd, живой тест #1068): «Сделал правку блоком в пдф и
// теперь долго грузится обновление с изменениями». Причины по
// коду: после правки хэш не совпадал и экран правки заменялся
// спиннером на всю перепечатку; перед показом новых страниц
// ждали разбор PDFBox всех глифов/строк; ключ страниц по пути
// сбрасывал масштаб/позицию/кэш рендера. Теперь прежние
// страницы остаются на экране с честной подписью обновления,
// новые показываются сразу после печати, ссылки и строки
// догружаются фоном.

import 'dart:async';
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
  Future<int> pageCount(String path) async => 17;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('l56_');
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

  testWidgets(
      'правка блока PDF: страницы на экране во время перепечатки, '
      'подпись обновления, новые страницы без ожидания разбора',
      (tester) async {
    final store = CanvasStore(_FakeBackend());
    const content = '# Гистоны\n\nПервый абзац про гистоны.\n\n'
        'Второй абзац про старение.';
    final doc = await store.openOrCreate(
      chatId: 'c56',
      messageId: 'm56',
      candidate: canvasCandidateFor(content, force: true)!,
    );
    final pdfBytes =
        Uint8List.fromList(utf8.encode('%PDF-1.4\n%%EOF'));
    final printCalls = <Completer<({Uint8List bytes, int? pageCount})>>[];
    Future<({Uint8List bytes, int? pageCount})> printer({
      required String html,
      required String title,
    }) {
      final completer =
          Completer<({Uint8List bytes, int? pageCount})>();
      printCalls.add(completer);
      return completer.future;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: CanvasScreen(
          document: doc,
          store: store,
          initialExportFormat: 'pdf',
          htmlPdfPrinter: printer,
          pdfRenderer: const _FakePdfRenderer(),
          onMetaChanged: (_) {},
          pdfInspectLoader: (path) async => <String, dynamic>{
            'links': <dynamic>[],
            'lines': <dynamic>[
              <String, dynamic>{
                'page': 0,
                'text': 'Первый абзац про гистоны.',
                'left': 0.0,
                'top': 0.0,
                'right': 595.0,
                'bottom': 842.0,
                'pageWidth': 595.0,
                'pageHeight': 842.0,
              },
            ],
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Правка'));
    await tester.pump();
    expect(printCalls, hasLength(1));
    printCalls[0].complete((bytes: pdfBytes, pageCount: 17));
    await _until(tester, find.byKey(const ValueKey('canvas_pdf_edit')));
    await _until(
        tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
    await tester.pump(const Duration(milliseconds: 100));

    // Нажатие на текст страницы открывает редактор блока.
    await tester.tap(find.byKey(const ValueKey('file_viewer_pdf_page_0')));
    await tester.pump(const Duration(milliseconds: 350));
    await _until(
        tester, find.byKey(const ValueKey('canvas_block_sheet_field')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('canvas_block_sheet_field')),
        'Первый абзац, изменённый в PDF.');
    await tester.tap(find.byKey(const ValueKey('canvas_block_sheet_save')));
    await tester.pump(const Duration(milliseconds: 350));

    // Перепечатка ещё идёт: прежние страницы на экране, подпись
    // честная, документ уже сохранён версией.
    expect(printCalls, hasLength(2));
    expect(doc.text, contains('Первый абзац, изменённый в PDF.'));
    expect(find.byKey(const ValueKey('canvas_pdf_edit')), findsOneWidget,
        reason: 'страницы не заменяются спиннером на время печати');
    expect(find.byKey(const ValueKey('canvas_pdf_updating')),
        findsOneWidget);
    expect(find.textContaining('Правка сохранена'), findsOneWidget);

    // Печать готова: новые страницы сразу, подпись ушла.
    printCalls[1].complete((bytes: pdfBytes, pageCount: 17));
    for (var i = 0;
        i < 80 &&
            find
                .byKey(const ValueKey('canvas_pdf_updating'))
                .evaluate()
                .isNotEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('canvas_pdf_edit')), findsOneWidget);
    expect(find.byKey(const ValueKey('canvas_pdf_updating')), findsNothing);
    expect(printCalls, hasLength(2),
        reason: 'повторной печати без изменений нет');
  });

  testWidgets(
      'версии HTML: просмотр документом, код только явной кнопкой, '
      'откат без кода на экране', (tester) async {
    final store = CanvasStore(_FakeBackend());
    const html = '<html><body><h1>Гистоны</h1>'
        '<p>Первый абзац про гистоны.</p></body></html>';
    final doc = await store.openOrCreate(
      chatId: 'c56h',
      messageId: 'm56h',
      candidate: canvasCandidateFor(html, force: true)!,
    );
    expect(doc.type, CanvasDocType.html);
    await store.appendVersion(doc,
        text: html.replaceAll('Первый', 'Изменённый'),
        origin: 'Ручная правка');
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
    await tester.tap(find.byKey(const ValueKey('canvas_history')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('canvas_version_preview_0')));
    await tester.pumpAndSettle();
    // Отрисованный документ, а не код неожиданно.
    expect(find.byKey(const ValueKey('canvas_version_html')),
        findsOneWidget);
    expect(find.textContaining('<html>'), findsNothing);
    // Код HTML — явным выбором.
    await tester.tap(find.byKey(const ValueKey('canvas_version_code_toggle')));
    await tester.pumpAndSettle();
    expect(find.textContaining('<html>'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    // Откат возвращает документ, кода на экране нет.
    await tester.tap(find.byKey(const ValueKey('canvas_rollback_0')));
    await tester.pumpAndSettle();
    expect(doc.text, contains('Первый абзац'));
    expect(find.textContaining('<html>'), findsNothing);
  });
}
