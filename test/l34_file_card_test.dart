// L34 карточка готового файла в чате (Tedd, 2026-12-25): Canvas —
// источник документа, из него сохранение в разные форматы; в
// обычном чате запрос файла приложение улавливает правилами (не
// вызовом функции моделью — модели каталога инструменты
// поддерживают неравномерно); не уловило — кнопка «Сделать файлом»
// под ответом, файл собирается локально без нового запроса к
// модели. В самом чате появляется карточка файла; документ изменили
// в Canvas — карточка честно показывает устаревание и даёт
// пересобрать. DOCX/XLSX пока не собираются и не изображаются.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_pdf.dart';
import 'package:gentech_chat/features/canvas/file_intent.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/widgets/message_view.dart';

String _longMarkdown() =>
    '# CRISPR сегодня\n\n${'Абзац про редактирование генома и клинику. ' * 30}';

Future<CanvasPdfFonts> _fonts() async {
  Future<pw.Font> load(String name) async => pw.Font.ttf(
      ByteData.sublistView(await File('assets/fonts/$name').readAsBytes()));
  return CanvasPdfFonts(
    regular: await load('NotoSerif-Regular.ttf'),
    bold: await load('NotoSerif-Bold.ttf'),
    italic: await load('NotoSerif-Italic.ttf'),
    mono: await load('NotoSansMono-Regular.ttf'),
  );
}

GeneratedFileMeta _meta({
  required String localPath,
  required String sourceText,
}) {
  return GeneratedFileMeta(
    fileName: 'CRISPR-сегодня.pdf',
    format: 'pdf',
    mimeType: 'application/pdf',
    sizeBytes: 12345,
    pageCount: 3,
    localPath: localPath,
    sourceHash: generatedFileSourceHash(sourceText),
    createdAt: DateTime(2026, 12, 25, 11, 30),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L34-INTENT: запрос файла в обычном чате', () {
    test('позитивы: глагол создания + формат или файловый маркер', () {
      final cases = <String, String>{
        'сделай PDF про CRISPR': 'pdf',
        'Создай пдф-файл на тему CRISPR сегодня на 2500 токенов': 'pdf',
        'подготовь готовый файл со сметой ремонта': 'file',
        'напиши документ о поставках оборудования': 'file',
        'собери файл для скачивания с итогами квартала': 'file',
        'оформи это в PDF': 'pdf',
        'нужен PDF про налоги': 'pdf',
        'пришли PDF с отчётом': 'pdf',
        'сделай docx с договором': 'docx',
        'оформи договор в ворде': 'docx',
        'сделай таблицу расходов в excel': 'xlsx',
        'сделай презентацию про итоги года': 'pptx',
        'напиши html страницу с калькулятором': 'html',
        'сделай markdown файл с конспектом': 'md',
        'make a PDF about cats': 'pdf',
        'сделай анализ рынка и оформи в PDF': 'pdf',
      };
      for (final entry in cases.entries) {
        expect(detectFileIntent(entry.key)?.format, entry.value,
            reason: entry.key);
      }
    });

    test('негативы: вопросы, обсуждение, разбор, отрицания', () {
      final cases = <String>[
        'как сделать PDF из Word',
        'что такое PDF',
        'чем PDF лучше DOCX',
        'расскажи про формат PDF',
        'объясни, как устроен PDF',
        'сделай анализ документа',
        'сделай разбор этого файла',
        'сделай вывод по этому документу',
        'не надо PDF, просто расскажи про CRISPR',
        'нужно ли делать PDF из этого текста?',
        'можно ли сделать PDF из чата?',
        'напиши статью про CRISPR',
        'сделай обзор рынка',
        'хочу PDF про CRISPR',
        'PDF про CRISPR',
        '',
      ];
      for (final text in cases) {
        expect(detectFileIntent(text), isNull, reason: text);
      }
    });

    test('вложения, явный инструмент и медиа-модель не перехватываются',
        () {
      expect(
        detectFileIntent('сделай PDF из этого', hasAttachments: true),
        isNull,
      );
      expect(
        detectFileIntent('сделай PDF про CRISPR', hasExplicitTool: true),
        isNull,
      );
      expect(
        detectFileIntent('сделай PDF про CRISPR', mediaModel: true),
        isNull,
      );
    });

    test('формат в инструменте создания: только названный явно', () {
      expect(
        detectRequestedFileFormat('PDF про CRISPR', explicitOnly: true),
        'pdf',
      );
      expect(
        detectRequestedFileFormat('документ про кошек', explicitOnly: true),
        isNull,
      );
      expect(detectRequestedFileFormat('готовый файл про кошек'), 'file');
      expect(detectRequestedFileFormat('письмо арендодателю'), isNull);
    });

    test('доступные форматы по типу документа, DOCX честно нет', () {
      expect(availableGeneratedFormats(CanvasDocType.markdown, ''),
          <String>['pdf', 'md', 'txt']);
      expect(availableGeneratedFormats(CanvasDocType.html, 'html'),
          <String>['html', 'txt']);
      expect(availableGeneratedFormats(CanvasDocType.code, 'dart'),
          <String>['pdf', 'dart', 'txt']);
      expect(
          isSupportedGeneratedFormat('docx', CanvasDocType.markdown, ''),
          isFalse);
      expect(
          isSupportedGeneratedFormat('pdf', CanvasDocType.html, 'html'),
          isFalse);
      expect(resolveGeneratedFormat('file', CanvasDocType.markdown, ''),
          'pdf');
      expect(resolveGeneratedFormat('file', CanvasDocType.html, 'html'),
          'html');
      expect(resolveGeneratedFormat('file', CanvasDocType.code, 'python'),
          'py');
      // Модель не обещает несобираемый формат и не пишет фейковых ссылок.
      expect(fileIntentInstructionNote('docx'), contains('пока не собирает'));
      expect(fileIntentInstructionNote('docx'),
          contains('Не обещай готовый DOCX'));
      expect(fileIntentInstructionNote('pdf'),
          contains('Не пиши ссылок на скачивание'));
    });
  });

  group('L34-META: метаданные, сериализация, устаревание', () {
    test('метаданные переживают сериализацию, старая история читается',
        () {
      final content = _longMarkdown();
      final message = ChatMessage(
        id: 'm1',
        role: 'assistant',
        content: content,
        chatToolId: 'create_document',
        requestedFileFormat: 'pdf',
        generatedFile: _meta(localPath: '/tmp/x.pdf', sourceText: content),
      );
      final restored = ChatMessage.fromJson(message.toJson());
      expect(restored.requestedFileFormat, 'pdf');
      expect(restored.generatedFile?.fileName, 'CRISPR-сегодня.pdf');
      expect(restored.generatedFile?.pageCount, 3);
      expect(restored.generatedFile?.sizeBytes, 12345);

      final old = ChatMessage.fromJson(<String, dynamic>{
        'id': 'm0',
        'role': 'assistant',
        'content': 'Старый ответ.',
      });
      expect(old.requestedFileFormat, '');
      expect(old.generatedFile, isNull);

      final broken = ChatMessage.fromJson(<String, dynamic>{
        'id': 'm2',
        'role': 'assistant',
        'content': 'Ответ.',
        'generatedFile': <String, dynamic>{'fileName': 'x.pdf'},
      });
      expect(broken.generatedFile, isNull);
    });

    test('хэш исходника: правка документа = устаревание', () {
      final meta = _meta(localPath: '/tmp/x.pdf', sourceText: 'текст');
      expect(isGeneratedFileStale(meta, 'текст'), isFalse);
      expect(isGeneratedFileStale(meta, 'текст изменён'), isTrue);
      expect(generatedFileSizeLabel(12345), '12 КБ');
      expect(generatedFilePagesLabel(1), '1 страница');
      expect(generatedFilePagesLabel(3), '3 страницы');
      expect(generatedFilePagesLabel(12), '12 страниц');
    });
  });

  group('L34-BUILD: сборка файла локально, без модели', () {
    test('markdown/txt/html байты и имена, PDF настоящий со страницами',
        timeout: const Timeout(Duration(seconds: 90)), () async {
      const source = GeneratedFileSource(
        title: 'CRISPR сегодня',
        text: '# CRISPR сегодня\n\nТекст с кириллицей и β.',
        type: CanvasDocType.markdown,
        language: '',
      );
      final md = await buildGeneratedFileData(
          source: source, requestedFormat: 'md');
      expect(md.fileName, 'crispr-segodnya.md');
      expect(String.fromCharCodes(md.bytes), contains('CRISPR'));
      final txt = await buildGeneratedFileData(
          source: source, requestedFormat: 'txt');
      expect(txt.fileName, 'crispr-segodnya.txt');

      const htmlSource = GeneratedFileSource(
        title: 'Страница',
        text: '<!doctype html><html><body>привет</body></html>',
        type: CanvasDocType.html,
        language: 'html',
      );
      final html = await buildGeneratedFileData(
          source: htmlSource, requestedFormat: 'file');
      expect(html.format, 'html');
      expect(html.fileName, 'stranitsa.html');

      final pdf = await buildGeneratedFileData(
        source: GeneratedFileSource(
          title: 'CRISPR сегодня',
          text: _longMarkdown(),
          type: CanvasDocType.markdown,
          language: '',
        ),
        requestedFormat: 'file',
        fontsLoader: _fonts,
      );
      expect(pdf.format, 'pdf');
      expect(pdf.fileName, 'crispr-segodnya.pdf');
      expect(String.fromCharCodes(pdf.bytes.take(5)), '%PDF-');
      expect(pdf.pageCount, isNotNull);
      expect(pdf.pageCount, greaterThanOrEqualTo(1));
    });

    test('несобираемый формат не изображается готовым', () async {
      const source = GeneratedFileSource(
        title: 'Договор',
        text: '# Договор\n\nТекст.',
        type: CanvasDocType.markdown,
        language: '',
      );
      await expectLater(
        buildGeneratedFileData(source: source, requestedFormat: 'docx'),
        throwsArgumentError,
      );
      const htmlSource = GeneratedFileSource(
        title: 'Страница',
        text: '<html><body>x</body></html>',
        type: CanvasDocType.html,
        language: 'html',
      );
      await expectLater(
        buildGeneratedFileData(source: htmlSource, requestedFormat: 'pdf'),
        throwsArgumentError,
      );
    });

    test('хранение байтов и пересборка после правки', () async {
      final dir = await Directory.systemTemp.createTemp('l34_file_card');
      addTearDown(() => dir.delete(recursive: true));
      const source = GeneratedFileSource(
        title: 'Заметка',
        text: '# Заметка\n\nПервая версия.',
        type: CanvasDocType.markdown,
        language: '',
      );
      final meta = await generateAndStoreFile(
        messageId: 'msg/1',
        source: source,
        requestedFormat: 'md',
        baseDirectory: dir,
      );
      expect(await File(meta.localPath).exists(), isTrue);
      expect(meta.sizeBytes, await File(meta.localPath).length());
      expect(isGeneratedFileStale(meta, source.text), isFalse);

      const edited = GeneratedFileSource(
        title: 'Заметка',
        text: '# Заметка\n\nВторая версия после правки в Canvas.',
        type: CanvasDocType.markdown,
        language: '',
      );
      expect(isGeneratedFileStale(meta, edited.text), isTrue);
      final rebuilt = await generateAndStoreFile(
        messageId: 'msg/1',
        source: edited,
        requestedFormat: 'md',
        baseDirectory: dir,
      );
      expect(rebuilt.localPath, isNot(meta.localPath));
      expect(isGeneratedFileStale(rebuilt, edited.text), isFalse);
      expect(await File(rebuilt.localPath).readAsString(),
          contains('Вторая версия'));
    });

    test('источник пересборки: документ Canvas с правками важнее ответа',
        () {
      final candidate = canvasCandidateFor(_longMarkdown())!;
      final doc = CanvasDocument.fromCandidate(
        chatId: 'c1',
        messageId: 'm1',
        candidate: candidate,
      );
      doc.versions.add(CanvasVersion(
        text: '# Отредактированный документ',
        createdAt: DateTime(2026, 12, 25),
        origin: 'Ручная правка',
      ));
      final source =
          resolveGeneratedFileSource(document: doc, candidate: candidate)!;
      expect(source.text, '# Отредактированный документ');
      final fromAnswer = resolveGeneratedFileSource(candidate: candidate)!;
      expect(fromAnswer.text, candidate.text);
    });
  });

  group('L34-CARD: карточка и кнопка в чате', () {
    late Directory dir;
    late File stored;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      dir = await Directory.systemTemp.createTemp('l34_card');
      stored = File('${dir.path}/file.pdf');
      await stored.writeAsBytes(<int>[1, 2, 3]);
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    Future<void> pumpMessage(
      WidgetTester tester,
      ChatMessage message, {
      Future<void> Function(String format)? onMakeFile,
      Future<void> Function()? onRebuildFile,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(
                message: message,
                chatId: 'c1',
                onOpenCanvas: () {},
                onMakeFile: onMakeFile,
                onRebuildFile: onRebuildFile,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // Карточка проверяет устаревание реальным async IO (файл на
      // диске + CanvasStore): в fake-async зоне виджет-теста он сам
      // не завершается, даём ему настоящее время.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }

    testWidgets('свежая карточка: без близнецов, заголовок, мета, '
        'страницы, без кнопок экспорта и «Сделать файлом»',
        (tester) async {
      final content = _longMarkdown();
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: content,
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
          generatedFile:
              _meta(localPath: stored.path, sourceText: content.trim()),
        ),
        onMakeFile: (_) async {},
        onRebuildFile: () async {},
      );
      // L36-one-card: компактный блок и карточка файла слиты в одну.
      expect(find.byKey(const ValueKey('document_file_card')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('generated_file_card')),
          findsNothing);
      // L37-no-twins: одна личность — человеческий заголовок
      // один раз и мета одной строкой, имени файла с дефисами
      // и дубля формата на карточке нет.
      expect(find.text('CRISPR сегодня'), findsOneWidget);
      expect(find.text('CRISPR-сегодня.pdf'), findsNothing);
      expect(find.byKey(const ValueKey('document_file_meta')),
          findsOneWidget);
      expect(find.textContaining('PDF · 12 КБ · 3 страницы'),
          findsOneWidget);
      // Действия переехали в просмотрщик (меню сверху справа).
      expect(find.byKey(const ValueKey('generated_file_save')),
          findsNothing);
      expect(find.byKey(const ValueKey('generated_file_share')),
          findsNothing);
      // На карточке явная «Открыть в Canvas» для правок (Tedd),
      // «Открыть документ» нет, дубля-иконки в строке действий нет.
      expect(find.byKey(const ValueKey('document_file_open_canvas')),
          findsOneWidget);
      expect(find.text('Открыть в Canvas'), findsOneWidget);
      expect(find.text('Открыть документ'), findsNothing);
      expect(find.byKey(const ValueKey('canvas_open')), findsNothing);
      // С готовой карточкой «Сделать файлом» из строки действий уходит.
      expect(find.byKey(const ValueKey('make_file_open')), findsNothing);
      // Документ не меняли: ни устаревания, ни пересборки.
      expect(find.byKey(const ValueKey('generated_file_rebuild')),
          findsNothing);
      expect(find.textContaining('изменён после сборки'), findsNothing);
    });

    testWidgets('документ изменили: честное устаревание и пересборка',
        (tester) async {
      final content = _longMarkdown();
      var rebuilt = 0;
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: content,
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
          generatedFile:
              _meta(localPath: stored.path, sourceText: 'старый текст'),
        ),
        onMakeFile: (_) async {},
        onRebuildFile: () async => rebuilt++,
      );
      expect(find.textContaining('изменён после сборки'), findsOneWidget);
      final button = find.byKey(const ValueKey('generated_file_rebuild'));
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pump();
      expect(rebuilt, 1);
    });

    testWidgets('DOCX: одна карточка с честной пометкой, тап открывает '
        'просмотрщик в доступном формате', (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: _longMarkdown(),
          chatToolId: 'create_document',
          requestedFileFormat: 'docx',
        ),
        onMakeFile: (_) async {},
      );
      expect(find.byKey(const ValueKey('generated_file_card')), findsNothing);
      expect(find.byKey(const ValueKey('document_file_card')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('document_file_unavailable')),
          findsOneWidget);
      expect(find.textContaining('Формат DOCX пока не собирается'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('make_file_open')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('document_file_card')));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      // Просмотрщик: честная пометка DOCX и доступный формат сверху
      // (пометка есть и на карточке под просмотрщиком).
      expect(find.byKey(const ValueKey('file_viewer_actions')),
          findsOneWidget);
      expect(find.textContaining('Формат DOCX пока не собирается'),
          findsWidgets);
      expect(find.byKey(const ValueKey('file_viewer_markdown')),
          findsOneWidget);
    });

    testWidgets('уточнение вместо документа: карточки и кнопок файла нет',
        (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: 'УТОЧНЕНИЕ: о чём должен быть документ?',
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
        ),
        onMakeFile: (_) async {},
      );
      expect(find.byKey(const ValueKey('generated_file_card')), findsNothing);
      expect(
          find.byKey(const ValueKey('unavailable_format_card')), findsNothing);
      expect(find.byKey(const ValueKey('make_file_open')), findsNothing);
      expect(find.byKey(const ValueKey('canvas_open')), findsNothing);
    });

    testWidgets('«Сделать файлом»: лист форматов над системной панелью',
        (tester) async {
      tester.view.physicalSize = const Size(412, 800);
      tester.view.devicePixelRatio = 1;
      tester.view.viewPadding = const FakeViewPadding(bottom: 48);
      addTearDown(tester.view.reset);
      String? made;
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: _longMarkdown(),
        ),
        onMakeFile: (format) async => made = format,
      );
      final open = find.byKey(const ValueKey('make_file_open'));
      expect(open, findsOneWidget);
      expect(find.text('Сделать файлом'), findsOneWidget);
      await tester.ensureVisible(open);
      await tester.pump();
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('make_file_format_pdf')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('make_file_format_md')), findsOneWidget);
      final txt = find.byKey(const ValueKey('make_file_format_txt'));
      expect(txt, findsOneWidget);
      // Последний пункт листа не уезжает под системную панель (48px).
      expect(tester.getRect(txt).bottom, lessThanOrEqualTo(800 - 48));
      await tester.tap(find.byKey(const ValueKey('make_file_format_md')));
      await tester.pumpAndSettle();
      expect(made, 'md');
    });

    testWidgets('HTML-документ: в листе HTML и TXT, PDF не предлагается',
        (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: '<!doctype html><html><head><title>Страница</title>'
              '</head><body><h1>Привет</h1></body></html>',
          chatToolId: 'create_document',
        ),
        onMakeFile: (_) async {},
      );
      final open = find.byKey(const ValueKey('make_file_open'));
      expect(open, findsOneWidget);
      await tester.ensureVisible(open);
      await tester.pump();
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('make_file_format_html')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('make_file_format_txt')), findsOneWidget);
      expect(find.byKey(const ValueKey('make_file_format_pdf')), findsNothing);
    });
  });
}
