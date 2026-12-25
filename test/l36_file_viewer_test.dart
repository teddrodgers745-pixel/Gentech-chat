// L36 (Tedd, 2026-12-25): меню экспорта — выпадающее сверху
// справа с чипами формата, «Поделиться» и «Сохранить» (не лист
// снизу); в чате одна карточка документа и файла, тап открывает
// встроенный просмотрщик (PDF страницами через PdfRenderer,
// сверху название/формат и то же меню + «Открыть в Canvas»),
// «Показать текст» просмотрщик не открывает, смена чипа
// пересобирает файл и обновляет карточку, устаревание честно
// помечается с пересборкой, ошибка рендера PDF — панель с
// «Сохранить»/«Поделиться», а не пустой экран.

import 'dart:convert';
import 'dart:io';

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
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/widgets/message_view.dart';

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
  final int pages;
  final bool fail;
  const _FakePdfRenderer({this.pages = 3, this.fail = false});

  static final Uint8List _png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=');

  @override
  Future<int> pageCount(String path) async {
    if (fail) throw StateError('render failed');
    return pages;
  }

  @override
  Future<Uint8List> renderPage(String path, int page, int width) async {
    if (fail) throw StateError('render failed');
    return _png;
  }
}

String _longMarkdown() =>
    '# CRISPR сегодня\n\n${'Абзац про редактирование генома и клинику. ' * 30}';

GeneratedFileSource _source(String text) => GeneratedFileSource(
      title: 'CRISPR сегодня',
      text: text,
      type: CanvasDocType.markdown,
      language: '',
    );

/// Ждёт появления виджета, чередуя реальное время (IO файла
/// карточки) и кадры fake-async зоны.
Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 30; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
}

Future<void> pumpUntilGone(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 30; i++) {
    if (finder.evaluate().isEmpty) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  setUp(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = await Directory.systemTemp.createTemp('l36_viewer');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => tmp.path);
  });

  tearDown(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<GeneratedFileMeta> storedMeta(
    String format,
    String sourceText, {
    int? pageCount,
  }) async {
    final file = File('${tmp.path}/doc.$format');
    await file.writeAsBytes(
        format == 'pdf' ? utf8.encode('%PDF-fake') : utf8.encode(sourceText));
    return GeneratedFileMeta(
      fileName: 'CRISPR-сегодня.$format',
      format: format,
      mimeType: format == 'pdf' ? 'application/pdf' : 'text/markdown',
      sizeBytes: 12 * 1024,
      pageCount: pageCount,
      localPath: file.path,
      sourceHash: generatedFileSourceHash(sourceText),
      createdAt: DateTime(2026, 12, 25),
    );
  }

  testWidgets(
      'просмотрщик PDF: страницы и индикатор, меню сверху с чипами, '
      'смена чипа пересобирает и обновляет карточку, сохранить — .md',
      (tester) async {
    final content = _longMarkdown();
    final meta = (await tester.runAsync(
        () => storedMeta('pdf', content, pageCount: 3)))!;
    GeneratedFileMeta? changed;
    final saved = <Map<dynamic, dynamic>>[];
    const downloads = MethodChannel('app.gentech/downloads');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(downloads, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>;
      saved.add(args);
      return <String, dynamic>{
        'path': 'Download/GenTech/${args['fileName']}',
      };
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(downloads, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: FileViewerScreen(
          source: _source(content),
          messageId: 'm1',
          meta: meta,
          onOpenCanvas: () async {},
          onMetaChanged: (m) => changed = m,
          pdfRenderer: const _FakePdfRenderer(pages: 3),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();

    expect(find.byKey(const ValueKey('file_viewer_title')), findsOneWidget);
    expect(find.text('CRISPR-сегодня.pdf'), findsOneWidget);
    expect(find.textContaining('PDF ·'), findsOneWidget);
    await pumpUntilFound(
        tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
    expect(find.byKey(const ValueKey('file_viewer_pdf_pages')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_pdf_page_0')),
        findsOneWidget);
    expect(find.text('Страница 1 / 3'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('file_viewer_actions')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(BottomSheet), findsNothing);
    final menu = find.byKey(const ValueKey('file_viewer_menu'));
    expect(menu, findsOneWidget);
    expect(tester.getRect(menu).top, lessThan(160));
    expect(find.byKey(const ValueKey('file_viewer_format_md')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_format_pdf')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_format_txt')),
        findsOneWidget);
    expect(find.text('Поделиться'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
    expect(find.text('Открыть в Canvas'), findsOneWidget);

    // Смена чипа: файл пересобирается, карточка обновляется через
    // onMetaChanged, превью становится markdown.
    await tester.tap(find.byKey(const ValueKey('file_viewer_format_md')));
    await tester.pump();
    await pumpUntilFound(
        tester, find.byKey(const ValueKey('file_viewer_markdown')));
    expect(changed?.format, 'md');
    expect(find.byKey(const ValueKey('file_viewer_markdown')),
        findsOneWidget);
    expect(find.text('CRISPR-сегодня.md'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('file_viewer_save')));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    expect(saved, hasLength(1));
    expect(saved.single['fileName'], endsWith('.md'));
    expect(find.textContaining('Сохранено: Download/GenTech/'),
        findsOneWidget);
  });

  testWidgets('просмотрщик: документ изменили — пометка и пересборка',
      (tester) async {
    final oldText = _longMarkdown();
    final newText = '$oldText\n\nНовый абзац после правки в Canvas.';
    final meta =
        (await tester.runAsync(() => storedMeta('md', oldText)))!;
    GeneratedFileMeta? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: FileViewerScreen(
          source: _source(newText),
          messageId: 'm1',
          meta: meta,
          onMetaChanged: (m) => changed = m,
          pdfRenderer: const _FakePdfRenderer(),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    expect(find.textContaining('изменён после сборки'), findsOneWidget);
    final rebuild = find.byKey(const ValueKey('file_viewer_rebuild'));
    expect(rebuild, findsOneWidget);
    await tester.tap(rebuild);
    await tester.pump();
    await pumpUntilGone(
        tester, find.textContaining('изменён после сборки'));
    expect(changed?.sourceHash, generatedFileSourceHash(newText));
    expect(find.textContaining('изменён после сборки'), findsNothing);
  });

  testWidgets('просмотрщик PDF: ошибка рендера — панель с действиями',
      (tester) async {
    final content = _longMarkdown();
    final meta = (await tester.runAsync(
        () => storedMeta('pdf', content, pageCount: 2)))!;
    await tester.pumpWidget(
      MaterialApp(
        home: FileViewerScreen(
          source: _source(content),
          messageId: 'm1',
          meta: meta,
          pdfRenderer: const _FakePdfRenderer(fail: true),
        ),
      ),
    );
    await tester.pump();
    await pumpUntilFound(
        tester, find.byKey(const ValueKey('file_viewer_pdf_error')));
    expect(find.byKey(const ValueKey('file_viewer_pdf_error')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_pdf_error_save')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_pdf_error_share')),
        findsOneWidget);
  });

  testWidgets('Canvas HTML: меню сверху без чипа PDF', (tester) async {
    final store = CanvasStore(_FakeBackend());
    final doc = await store.openOrCreate(
      chatId: 'c',
      messageId: 'm',
      candidate: canvasCandidateFor(
        '<!doctype html><html><head><title>Страница</title></head>'
        '<body><h1>Привет</h1></body></html>',
        force: true,
      )!,
    );
    await tester.pumpWidget(
      MaterialApp(home: CanvasScreen(document: doc, store: store)),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('canvas_export')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.getRect(find.byKey(const ValueKey('canvas_menu'))).top,
        lessThan(160));
    expect(find.byKey(const ValueKey('canvas_format_html')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('canvas_format_txt')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('canvas_format_pdf')), findsNothing);
    expect(find.text('Поделиться'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
  });

  testWidgets(
      'одна карточка: «Показать текст» и «Открыть в Canvas» не '
      'открывают просмотрщик, тап по телу открывает, иконки '
      'Canvas в строке действий нет', (tester) async {
    final content = _longMarkdown();
    final meta = (await tester.runAsync(
        () => storedMeta('pdf', content, pageCount: 3)))!;
    var canvasOpened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(
              message: ChatMessage(
                id: 'm1',
                role: 'assistant',
                content: content,
                chatToolId: 'create_document',
                requestedFileFormat: 'pdf',
                generatedFile: meta,
              ),
              chatId: 'c1',
              onOpenCanvas: () => canvasOpened++,
              onOpenCanvasAsync: () async {},
              onMakeFile: (_) async {},
              onRebuildFile: () async {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(find.byKey(const ValueKey('document_file_card')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('make_file_open')), findsNothing);
    expect(find.byKey(const ValueKey('canvas_open')), findsNothing);
    expect(find.text('Открыть в Canvas'), findsOneWidget);

    // Кнопка ведёт в редактор, просмотрщик не открывает.
    await tester
        .tap(find.byKey(const ValueKey('document_file_open_canvas')));
    await tester.pump();
    expect(canvasOpened, 1);
    expect(find.byKey(const ValueKey('file_viewer_actions')),
        findsNothing);

    await tester.tap(find.byKey(const ValueKey('compact_document_toggle')));
    await tester.pump();
    expect(find.text('Скрыть текст'), findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_actions')),
        findsNothing);

    await tester.tap(find.byKey(const ValueKey('compact_document_toggle')));
    await tester.pump();
    final card = find.byKey(const ValueKey('document_file_card'));
    await tester.tapAt(tester.getRect(card).topLeft + const Offset(48, 24));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    // Просмотрщик открыт (рендер PDF в тесте без канала честно
    // показывает панель ошибки, но шапка и меню на месте).
    expect(find.byKey(const ValueKey('file_viewer_actions')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('file_viewer_title')),
        findsOneWidget);
  });
}
