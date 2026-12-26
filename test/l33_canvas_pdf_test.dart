// Copyright (c) 2026 Minkail. All rights reserved.

// L33 Canvas PDF + Download (Tedd: «хороший качественный сборщик
// пдф, современный» и «в обычной папке download нет этого md»):
// - генератор пакета pdf с встроенной кириллической гарнитурой:
//   валидный %PDF, несколько страниц, таблица, кликабельная ссылка,
//   метаданные с кириллическим заголовком;
// - HTML в PDF не предлагается (исходник не выдаём за рендер);
// - сохранение экспорта: публичный Download/GenTech через плагин,
//   фолбэк в папку приложения при недоступности/отказе;
// - меню экспорта Canvas содержит PDF для markdown.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_downloads/gentech_downloads.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pdf/widgets.dart' as pw;

import '../lib/features/canvas/canvas_document.dart';
import '../lib/features/canvas/canvas_export_save.dart';
import '../lib/features/canvas/canvas_pdf.dart';
import '../lib/features/canvas/canvas_screen.dart';
import '../lib/features/canvas/canvas_store.dart';

class _FakeBackend implements CanvasStorageBackend {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

Future<CanvasPdfFonts>? _fontsCache;
Future<CanvasPdfFonts> _fonts() => _fontsCache ??= _loadFonts();

Future<CanvasPdfFonts> _loadFonts() async {
  // Шрифты файлами из репозитория: rootBundle в plain test() в CI
  // зависал на канале ассетов; генерация локально быстрая. В
  // приложении шрифты грузит loadCanvasPdfFonts через rootBundle.
  Future<pw.Font> load(String name) async => pw.Font.ttf(
      ByteData.sublistView(await File('assets/fonts/$name').readAsBytes()));
  return CanvasPdfFonts(
    regular: await load('NotoSerif-Regular.ttf'),
    bold: await load('NotoSerif-Bold.ttf'),
    italic: await load('NotoSerif-Italic.ttf'),
    mono: await load('NotoSansMono-Regular.ttf'),
  );
}

String _crisprMarkdown() {
  final buf = StringBuffer()
    ..writeln('# CRISPR сегодня: от лаборатории к клинике')
    ..writeln()
    ..writeln('## Кратко о главном')
    ..writeln()
    ..writeln(
        'CRISPR уже перестал быть исключительно лабораторной технологией. '
        'Система **программируемого редактирования генома** прошла путь до '
        'первых одобренных лекарств, а β-талассемия стала одним из первых '
        'показаний. Цена вопроса — 12 340 ₽ и стрелка -> в тексте, '
        'эмодзи 🚀 в PDF не попадёт.')
    ..writeln()
    ..writeln('- первый пункт списка')
    ..writeln('- второй пункт с `кодом` внутри')
    ..writeln()
    ..writeln('1. шаг один')
    ..writeln('2. шаг два')
    ..writeln()
    ..writeln('> Цитата: точность и долгосрочная безопасность решают всё.')
    ..writeln()
    ..writeln('| Препарат | Показание | Год |')
    ..writeln('|---|---|---:|')
    ..writeln('| Casgevy | серповидноклеточная анемия | 2023 |')
    ..writeln('| Lyfgenia | серповидноклеточная анемия | 2023 |')
    ..writeln()
    ..writeln('```dart')
    ..writeln('void main() { print("привет"); }')
    ..writeln('```')
    ..writeln()
    ..writeln(
        'Источник: [Jinek et al., Science 2012](https://example.com/crispr).')
    ..writeln();
  for (var i = 0; i < 18; i++) {
    buf.writeln(
        'Абзац $i: длинный содержательный текст про клиническую практику, '
        'точность редактирования, доставку в ткани и наблюдение пациентов, '
        'чтобы документ честно занял несколько страниц A4.');
    buf.writeln();
  }
  return buf.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L33-PDF: генерация', () {
    test('markdown с кириллицей, таблицей и ссылкой — валидный многостраничный PDF',
        timeout: const Timeout(Duration(seconds: 90)), () async {
      final bytes = await buildCanvasPdf(
        title: 'CRISPR сегодня',
        text: _crisprMarkdown(),
        type: CanvasDocType.markdown,
        fonts: await _fonts(),
        compress: false,
      );
      final raw = latin1.decode(bytes, allowInvalid: true);
      expect(raw.startsWith('%PDF-'), isTrue);
      expect(bytes.length, greaterThan(30000));
      // Несколько страниц, а не одна простыня.
      final pages = RegExp(r'/Type\s*/Page[^s]').allMatches(raw).length;
      expect(pages, greaterThan(1));
      // Кликабельная ссылка-аннотация с настоящим URL.
      expect(raw, contains('https://example.com/crispr'));
      // Встроенная кириллическая гарнитура с ToUnicode: текст в PDF
      // настоящий, его прочитает и наш импорт PDF из #968.
      expect(raw, contains('NotoSerif'));
      expect(raw, contains('ToUnicode'));
      // Метаданные: заголовок кириллицей литеральными байтами
      // UTF-16BE с BOM внутри /Title(...), не hex-строкой.
      final titleUtf16 = String.fromCharCodes([
        0xFE, 0xFF,
        for (final unit in 'CRISPR сегодня'.codeUnits) ...[
          unit >> 8,
          unit & 0xFF,
        ],
      ]);
      expect(raw, contains(titleUtf16));
      expect(raw, contains('GenTech Chat'));
    });

    test('кодовый документ — PDF моноширинно, длинная строка не ломает',
        timeout: const Timeout(Duration(seconds: 90)), () async {
      final code = List<String>.generate(
        80,
        (i) => 'final value$i = computeSomething(argument$i, "значение $i");'
            ' // комментарий $i ${'x' * 80}',
      ).join('\n');
      final bytes = await buildCanvasPdf(
        title: 'Код примера',
        text: code,
        type: CanvasDocType.code,
        fonts: await _fonts(),
        compress: false,
      );
      final raw = latin1.decode(bytes, allowInvalid: true);
      expect(raw.startsWith('%PDF-'), isTrue);
      expect(raw, contains('NotoSansMono'));
    });

    test('HTML в PDF не предлагается, markdown и код — да', () {
      expect(canvasPdfExportAvailable(CanvasDocType.markdown), isTrue);
      expect(canvasPdfExportAvailable(CanvasDocType.code), isTrue);
      expect(canvasPdfExportAvailable(CanvasDocType.html), isFalse);
    });

    test('санитайзер: стрелки и галочки в текст, эмодзи долой', () {
      expect(sanitizeForPdfFont('а → б ✓ ₽ β'), 'а -> б + ₽ β');
      expect(sanitizeForPdfFont('привет 🚀 мир'), 'привет  мир');
      expect(sanitizeForPdfFont('中文'), '??');
    });
  });

  group('L33-SAVE: Download и фолбэк', () {
    test('плагин вернул публичный путь — он и показывается', () async {
      final saved = await saveCanvasExport(
        fileName: 'CRISPR-сегодня.pdf',
        mimeType: 'application/pdf',
        bytes: Uint8List.fromList([1, 2, 3]),
        downloadsSaver: ({required fileName, required mimeType, required bytes}) async =>
            'Download/GenTech/$fileName',
        fallbackDirectory: () async =>
            throw StateError('фолбэк не должен вызываться'),
      );
      expect(saved.inPublicDownloads, isTrue);
      expect(saved.path, 'Download/GenTech/CRISPR-сегодня.pdf');
    });

    test('плагин недоступен (null) — фолбэк в папку приложения', () async {
      final tmp = await Directory.systemTemp.createTemp('canvas_save_');
      addTearDown(() => tmp.delete(recursive: true));
      final saved = await saveCanvasExport(
        fileName: 'документ.md',
        mimeType: 'text/markdown',
        bytes: Uint8List.fromList(utf8.encode('# Привет')),
        downloadsSaver: ({required fileName, required mimeType, required bytes}) async =>
            null,
        fallbackDirectory: () async => tmp,
      );
      expect(saved.inPublicDownloads, isFalse);
      expect(saved.path, '${tmp.path}/документ.md');
      expect(await File(saved.path).readAsString(), '# Привет');
    });

    test('плагин бросил — фолбэк, файл не потерян, дубль не затирает',
        () async {
      final tmp = await Directory.systemTemp.createTemp('canvas_save_');
      addTearDown(() => tmp.delete(recursive: true));
      await File('${tmp.path}/документ.md').writeAsString('старый');
      final saved = await saveCanvasExport(
        fileName: 'документ.md',
        mimeType: 'text/markdown',
        bytes: Uint8List.fromList(utf8.encode('новый')),
        downloadsSaver: ({required fileName, required mimeType, required bytes}) async =>
            throw PlatformException(code: 'save_failed'),
        fallbackDirectory: () async => tmp,
      );
      expect(saved.inPublicDownloads, isFalse);
      expect(saved.path, isNot('${tmp.path}/документ.md'));
      expect(await File('${tmp.path}/документ.md').readAsString(), 'старый');
      expect(await File(saved.path).readAsString(), 'новый');
    });

    test('mime по расширению', () {
      expect(canvasMimeTypeForFile('a.pdf'), 'application/pdf');
      expect(canvasMimeTypeForFile('a.md'), 'text/markdown');
      expect(canvasMimeTypeForFile('a.html'), 'text/html');
      expect(canvasMimeTypeForFile('a.dart'), 'text/plain');
      expect(canvasMimeTypeForFile('a.bin'), 'application/octet-stream');
    });

    test('канал плагина отдаёт фактический путь Download/GenTech', () async {
      const channel = MethodChannel('app.gentech/downloads');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        // L46: выбор PDF в Canvas сразу конвертирует печатным
        // движком и разбирает ссылки.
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
        expect(args['fileName'], 'CRISPR.pdf');
        expect(args['mimeType'], 'application/pdf');
        return <String, dynamic>{'path': 'Download/GenTech/CRISPR (1).pdf'};
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final path = await GentechDownloads.saveToDownloads(
        fileName: 'CRISPR.pdf',
        mimeType: 'application/pdf',
        bytes: Uint8List.fromList([37, 80, 68, 70]),
      );
      expect(path, 'Download/GenTech/CRISPR (1).pdf');
    });
  });

  group('L33-MENU: экспорт в Canvas', () {
    testWidgets('меню markdown-документа содержит PDF и Download',
        timeout: const Timeout(Duration(seconds: 60)), (tester) async {
      final store = CanvasStore(_FakeBackend());
      final simple = StringBuffer('# Документ\n\n');
      for (var i = 0; i < 8; i++) {
        simple.writeln(
            'Абзац $i с обычным текстом достаточной длины для Canvas, '
            'без таблиц и кодовых блоков в превью.');
      }
      final doc = await store.openOrCreate(
        chatId: 'c',
        messageId: 'm',
        candidate: canvasCandidateFor(simple.toString())!,
      );
      await tester.pumpWidget(
        MaterialApp(home: CanvasScreen(document: doc, store: store)),
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.ios_share_rounded));
      await tester.pumpAndSettle();
      // L39-export-menu-vertical (финальное решение Tedd): меню
      // сверху справа как старое popup, всё вертикально —
      // подпись «Формат», под ней название текущего формата,
      // нажатие открывает выбор списком; под разделителем
      // ровно «Поделиться» и «Сохранить» без форматов в
      // подписях; шапка просто информация «Markdown · версий:
      // 1», не кнопка. Чипов нет.
      expect(find.text('Формат'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_row')),
          findsOneWidget);
      // Точный «Markdown» — название в строке формата; шапка
      // одним текстом с версиями.
      expect(find.text('Markdown'), findsOneWidget);
      expect(find.textContaining('Markdown · версий:'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_pdf')),
          findsNothing);
      expect(find.text('Поделиться'), findsOneWidget);
      expect(find.text('Сохранить'), findsOneWidget);
      expect(find.textContaining('Поделиться '), findsNothing);
      expect(find.textContaining('Сохранить '), findsNothing);
      expect(find.text('Копировать текст'), findsNothing);
      expect(find.text('Копировать целиком'), findsNothing);
      // Нажатие на название открывает вертикальный выбор:
      // Markdown / PDF / Текст строками.
      await tester.tap(find.byKey(const ValueKey('canvas_format_row')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('canvas_format_md')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_pdf')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('canvas_format_txt')),
          findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('Текст'), findsOneWidget);
      // Выбор PDF возвращает в основное меню с названием PDF.
      await tester.tap(find.byKey(const ValueKey('canvas_format_pdf')));
      // Конвертация асинхронна (печать/файл), индикатор загрузки
      // не даёт pumpAndSettle завершиться.
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 100));
        if (find.byKey(const ValueKey('canvas_format_row'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(const ValueKey('canvas_format_row')),
          findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('Поделиться'), findsOneWidget);
      expect(find.text('Сохранить'), findsOneWidget);
    });
  });
}
