// L35 живые правки по скриншотам Tedd 2026-12-25 (#998):
// 1) клавиатура: фокус снимается при уходе в фон (paused/hidden) —
//    сам сценарий сворачивания проверяется только вживую, здесь
//    фиксируем, что черновик/фокус-логика не ломает композер;
//    основная проверка — живой тест на телефоне;
// 2) лист «Сделать файлом» не уезжает под системную панель, даже
//    когда кнопка внутри SafeArea (viewPadding там уже ноль —
//    именно так баг и жил при зелёном тесте L34);
// 3) меню экспорта Canvas по форматам с явными подписями;
// 4) документное сообщение в чате компактно: заголовок, начало,
//    карточка файла сразу, полный текст по кнопке; обычный
//    длинный ответ и уточнение не сворачиваются.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_pdf.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/canvas_store.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/widgets/generated_file_card.dart';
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

String _longDocument() {
  final buf = StringBuffer()
    ..writeln('# CRISPR: главные новости 2026 года')
    ..writeln()
    ..writeln('CRISPR — семейство технологий направленного '
        'редактирования ДНК, и в этом году клиника заметно '
        'продвинулась вперёд по нескольким направлениям сразу.');
  for (var i = 0; i < 12; i++) {
    buf
      ..writeln()
      ..writeln('Абзац $i про терапию, безопасность, доставку и '
          'стоимость лечения для пациентов разных групп.');
  }
  buf
    ..writeln()
    ..writeln('ФИНАЛЬНЫЙМАРКЕР в самом конце документа.');
  return buf.toString();
}

GeneratedFileMeta _meta(String sourceText) => GeneratedFileMeta(
      fileName: 'CRISPR-главные-новости-2026-года.pdf',
      format: 'pdf',
      mimeType: 'application/pdf',
      sizeBytes: 24576,
      pageCount: 2,
      localPath: '/nonexistent/crispr.pdf',
      sourceHash: generatedFileSourceHash(sourceText),
      createdAt: DateTime(2026, 12, 25, 12, 8),
    );

Future<CanvasPdfFonts> _pdfFonts() async {
  Future<pw.Font> load(String name) async => pw.Font.ttf(
      ByteData.sublistView(await File('assets/fonts/$name').readAsBytes()));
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

  group('L35-SHEET: лист форматов над системной панелью', () {
    testWidgets(
        'кнопка внутри SafeArea, панель 48px: последний пункт виден '
        'целиком и нажимается', (tester) async {
      String? chosen;
      await tester.pumpWidget(
        MaterialApp(
          // Системная панель как на телефоне Tedd: viewPadding 48
          // у корня; SafeArea чата съедает её для своего поддерева,
          // контекст кнопки видит viewPadding == 0.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewPadding: const EdgeInsets.only(bottom: 48),
              padding: const EdgeInsets.only(bottom: 48),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: SafeArea(
              child: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      chosen = await showGeneratedFileFormatSheet(
                        ctx,
                        type: CanvasDocType.markdown,
                        language: '',
                      );
                    },
                    child: const Text('открыть лист'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть лист'));
      await tester.pumpAndSettle();

      final txt = find.byKey(const ValueKey('make_file_format_txt'));
      expect(txt, findsOneWidget);
      final screenHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final rect = tester.getRect(txt);
      // Пункт целиком выше системной панели, а не наполовину под ней.
      expect(rect.bottom, lessThanOrEqualTo(screenHeight - 48 + 0.5),
          reason: 'txt bottom=${rect.bottom}, screen=$screenHeight');
      await tester.tap(txt);
      await tester.pumpAndSettle();
      expect(chosen, 'txt');
    });
  });

  group('L35-MENU + L39: меню экспорта вертикально, строка формата, поделиться/сохранить',
      () {
    Future<void> pumpCanvas(
      WidgetTester tester,
      String content, {
      String? initialExportFormat,
      bool systemPanel = false,
    }) async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
        chatId: 'c',
        messageId: 'm',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: systemPanel
              ? (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      viewPadding: const EdgeInsets.only(bottom: 48),
                      padding: const EdgeInsets.only(bottom: 48),
                    ),
                    child: child!,
                  )
              : null,
          home: CanvasScreen(
            document: doc,
            store: store,
            initialExportFormat: initialExportFormat,
          ),
        ),
      );
      await tester.pump();
    }

    bool formatSelected(WidgetTester tester, String format) {
      // L39: выбор формата — вертикальный список названий,
      // выбранность видна по галочке и Semantics(selected).
      final row = find.byKey(ValueKey('canvas_format_$format'));
      final semantics = tester.widget<Semantics>(
          find.ancestor(of: row, matching: find.byType(Semantics)).first);
      return semantics.properties.selected ?? false;
    }

    Future<void> openFormatPicker(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('canvas_format_row')));
      await tester.pump(const Duration(milliseconds: 150));
    }

    testWidgets(
        'меню сверху справа всё вертикально: строка «Формат» с '
        'названием, выбор списком, ровно «Поделиться» и '
        '«Сохранить», не лист снизу; PDF сохраняет %PDF, '
        'Markdown — исходник',
        (tester) async {
      final saved = <Map<dynamic, dynamic>>[];
      const channel = MethodChannel('app.gentech/downloads');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        // L46: выбор формата в Canvas сразу конвертирует общим
        // печатным движком и разбирает ссылки PDFBox.
        if (call.method == 'htmlToPdf') {
          return <String, dynamic>{
            'bytes': Uint8List.fromList('%PDF-1.4 fake\n%%EOF'.codeUnits),
            'pageCount': 1,
          };
        }
        if (call.method == 'pdfInspect') {
          return <String, dynamic>{
            'links': <dynamic>[],
            'hits': <dynamic>[],
            'hasText': true,
          };
        }
        expect(call.method, 'saveToDownloads');
        final args = call.arguments as Map<dynamic, dynamic>;
        saved.add(args);
        return <String, dynamic>{
          'path': 'Download/GenTech/${args['fileName']}',
        };
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await pumpCanvas(tester, _longDocument(), systemPanel: true);
      // Шапка — просто информация, формат там не меняется.
      expect(find.textContaining('Markdown · версий:'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('canvas_export')));
      await tester.pump(const Duration(milliseconds: 350));
      // L39: чипов нет; подпись «Формат», под ней название
      // текущего формата целиком, список выбора ещё закрыт.
      expect(find.text('Формат'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_row')),
          findsOneWidget);
      expect(find.text('Markdown'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_md')),
          findsNothing);
      expect(find.byKey(const ValueKey('canvas_format_pdf')),
          findsNothing);
      expect(find.byKey(const ValueKey('canvas_format_txt')),
          findsNothing);
      expect(find.text('Поделиться'), findsOneWidget);
      expect(find.text('Сохранить'), findsOneWidget);
      expect(find.textContaining('Поделиться '), findsNothing);
      expect(find.textContaining('Сохранить '), findsNothing);
      expect(find.text('Копировать целиком'), findsNothing);
      // L36: выпадающее меню сверху справа, а не лист снизу.
      expect(find.byType(BottomSheet), findsNothing);
      final menu = find.byKey(const ValueKey('canvas_menu'));
      expect(menu, findsOneWidget);
      expect(tester.getRect(menu).top, lessThan(160),
          reason: 'меню экспорта должно выпадать сверху справа');
      expect(tester.getRect(menu).right, greaterThan(300));
      // L39: узкое меню старого popup, всё вертикально:
      // строка формата выше «Поделиться», та выше «Сохранить».
      expect(tester.getRect(menu).width, lessThanOrEqualTo(252));
    // L40: правый край вплотную к правой стенке экрана.
    expect(tester.getRect(menu).right, greaterThan(800 - 16));
      final formatRowRect =
          tester.getRect(find.byKey(const ValueKey('canvas_format_row')));
      final shareRect =
          tester.getRect(find.byKey(const ValueKey('canvas_export_share')));
      final saveButton =
          find.byKey(const ValueKey('canvas_export_save'));
      expect(formatRowRect.bottom, lessThanOrEqualTo(shareRect.top));
      expect(shareRect.bottom,
          lessThanOrEqualTo(tester.getRect(saveButton).top));
      expect(tester.getRect(saveButton).bottom, lessThan(420));

      // Нажатие на название открывает выбор вертикальным
      // списком с галочкой у текущего; назад — без смены.
      await openFormatPicker(tester);
      expect(find.byKey(const ValueKey('canvas_format_md')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_pdf')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_txt')),
          findsOneWidget);
      expect(find.text('Markdown'), findsOneWidget);
      expect(find.text('Текст'), findsOneWidget);
      expect(formatSelected(tester, 'md'), isTrue);
      expect(formatSelected(tester, 'pdf'), isFalse);
      // Список именно вертикальный: строки одна под другой.
      expect(
          tester.getRect(find.byKey(const ValueKey('canvas_format_md'))).bottom,
          lessThanOrEqualTo(
              tester.getRect(find.byKey(const ValueKey('canvas_format_pdf'))).top));
      expect(
          tester.getRect(find.byKey(const ValueKey('canvas_format_pdf'))).bottom,
          lessThanOrEqualTo(
              tester.getRect(find.byKey(const ValueKey('canvas_format_txt'))).top));
      await tester.tap(find.byKey(const ValueKey('canvas_format_back')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('canvas_format_row')),
          findsOneWidget);
      expect(find.text('Markdown'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_pdf')),
          findsNothing);

      // Выбор PDF в списке возвращает в основное меню с
      // названием PDF в строке формата; сохранение даёт
      // настоящий PDF в Download/GenTech.
      await openFormatPicker(tester);
      await tester.tap(find.byKey(const ValueKey('canvas_format_pdf')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('canvas_format_row')),
          findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_pdf')),
          findsNothing);
      await tester.tap(saveButton);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1500)));
      await tester.pump();
      expect(saved, hasLength(1));
      expect(saved.single['fileName'], endsWith('.pdf'));
      expect(saved.single['mimeType'], 'application/pdf');
      final pdfBytes = saved.single['bytes'] as List<int>;
      expect(String.fromCharCodes(pdfBytes.take(4)), '%PDF');
      expect(find.textContaining('Сохранено: Download/GenTech/'),
          findsOneWidget);

      // Повторное открытие помнит формат PDF в строке; выбор
      // Markdown в списке сохраняет исходник.
      await tester.tap(find.byKey(const ValueKey('canvas_export')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('PDF'), findsOneWidget);
      await openFormatPicker(tester);
      expect(formatSelected(tester, 'pdf'), isTrue);
      await tester.tap(find.byKey(const ValueKey('canvas_format_md')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('Markdown'), findsOneWidget);
      await tester.tap(saveButton);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 600)));
      await tester.pump();
      expect(saved, hasLength(2));
      expect(saved.last['fileName'], endsWith('.md'));
      final mdBytes = saved.last['bytes'] as List<int>;
      expect(String.fromCharCodes(mdBytes.take(2)), '# ');
    });

    testWidgets('предвыбор PDF из карточки файла: в строке формата '
        'PDF, шапка тоже PDF (L47: формат — состояние экрана)', (tester) async {
      await pumpCanvas(tester, _longDocument(),
          initialExportFormat: 'pdf');
      expect(find.textContaining('PDF · версий:'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('canvas_export')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Формат'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      await openFormatPicker(tester);
      expect(formatSelected(tester, 'pdf'), isTrue);
      expect(formatSelected(tester, 'md'), isFalse);
    });

    test('форматы по типам: HTML с PDF печатью, код с расширением языка',
        () {
      expect(canvasExportFormats(CanvasDocType.markdown, ''),
          <String>['md', 'pdf', 'txt']);
      expect(canvasExportFormats(CanvasDocType.html, 'html'),
          <String>['html', 'pdf', 'txt']);
      expect(canvasExportFormats(CanvasDocType.code, 'dart'),
          <String>['dart', 'pdf', 'txt']);
      // L42: предвыбор PDF для HTML принимается (печать WebView),
      // недоступный формат по-прежнему игнорируется.
      expect(
          canvasInitialExportFormat(CanvasDocType.html, 'html', 'pdf'),
          'pdf');
      expect(
          canvasInitialExportFormat(CanvasDocType.html, 'html', 'docx'),
          'html');
      expect(
          canvasInitialExportFormat(CanvasDocType.markdown, '', 'pdf'),
          'pdf');
      expect(canvasInitialExportFormat(CanvasDocType.markdown, '', null),
          'md');
    });

    test('экспорт по выбранному формату: PDF даёт %PDF, Markdown и '
        'Текст — исходник', () async {
      final content = _longDocument();
      final pdf = await buildCanvasExportData(
        title: 'CRISPR: главные новости 2026 года',
        text: content,
        type: CanvasDocType.markdown,
        language: '',
        format: 'pdf',
        fontsLoader: _pdfFonts,
      );
      expect(pdf.name.endsWith('.pdf'), isTrue, reason: pdf.name);
      expect(pdf.mime, 'application/pdf');
      expect(String.fromCharCodes(pdf.bytes.take(4)), '%PDF');

      final md = await buildCanvasExportData(
        title: 'CRISPR: главные новости 2026 года',
        text: content,
        type: CanvasDocType.markdown,
        language: '',
        format: 'md',
      );
      expect(md.name.endsWith('.md'), isTrue, reason: md.name);
      expect(String.fromCharCodes(md.bytes.take(2)), '# ');

      final txt = await buildCanvasExportData(
        title: 'CRISPR: главные новости 2026 года',
        text: content,
        type: CanvasDocType.markdown,
        language: '',
        format: 'txt',
      );
      expect(txt.name.endsWith('.txt'), isTrue, reason: txt.name);
    });
  });

  group('L35-COMPACT: документ в чате компактно', () {
    Future<void> pumpMessage(
      WidgetTester tester,
      ChatMessage message,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(
                message: message,
                chatId: 'c1',
                onOpenCanvas: () {},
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
    }

    testWidgets(
        'запрос файла: одна карточка сразу, хвост документа скрыт '
        'до «Показать текст», «Открыть документ» нет', (tester) async {
      final content = _longDocument();
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: content,
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
          generatedFile: _meta(content.trim()),
        ),
      );
      // L36-one-card: одна карточка вместо блока + карточки файла.
      expect(find.byKey(const ValueKey('document_file_card')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('generated_file_card')),
          findsNothing);
      // L37-no-twins: заголовок один раз, имени файла-дефисами нет.
      expect(find.textContaining('CRISPR: главные новости'),
          findsOneWidget);
      expect(find.textContaining('CRISPR-главные-новости'),
          findsNothing);
      expect(find.byKey(const ValueKey('document_file_meta')),
          findsOneWidget);
      final cardTop = tester
          .getRect(find.byKey(const ValueKey('document_file_card')))
          .top;
      expect(cardTop, lessThan(600),
          reason: 'карточка должна быть в первом экране, top=$cardTop');
      // Хвост документа в чате не рендерится.
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
      expect(find.text('Открыть документ'), findsNothing);
      expect(find.byKey(const ValueKey('document_file_open_canvas')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_open')), findsNothing);
      expect(find.byKey(const ValueKey('make_file_open')), findsNothing);

      await tester.tap(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
      expect(find.text('Скрыть текст'), findsOneWidget);

      await tester.ensureVisible(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      await tester.tap(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
    });

    testWidgets('обычный длинный ответ без файлового намерения '
        'не сворачивается', (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm2',
          role: 'assistant',
          content: _longDocument(),
        ),
      );
      expect(find.byKey(const ValueKey('document_file_card')),
          findsNothing);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
      // Без карточки иконка Canvas в строке действий остаётся.
      expect(find.byKey(const ValueKey('canvas_open')), findsOneWidget);
    });

    testWidgets('уточняющий ответ инструмента показывается целиком',
        (tester) async {
      final content = 'УТОЧНЕНИЕ: для кого документ и какой объём '
          'нужен? ${'Уточните аудиторию и срок. ' * 40}ФИНАЛЬНЫЙМАРКЕР';
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm3',
          role: 'assistant',
          content: content,
          chatToolId: 'create_document',
        ),
      );
      expect(find.byKey(const ValueKey('document_file_card')),
          findsNothing);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
    });

    test('excerpt: без заголовков и разметки, начало документа', () {
      final candidate = canvasCandidateFor(_longDocument())!;
      final excerpt = compactDocumentExcerpt(candidate);
      expect(excerpt, startsWith('CRISPR — семейство технологий'));
      expect(excerpt.contains('#'), isFalse);
      expect(excerpt.contains('ФИНАЛЬНЫЙМАРКЕР'), isFalse);
      expect(excerpt.length, lessThanOrEqualTo(341));
    });
  });
}
