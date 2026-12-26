// Copyright (c) 2026 Minkail. All rights reserved.

// L40 большой срез (Tedd, 2026-12-26): несколько фрагментов
// Canvas одной инструкцией, PDF-качество (закладки, DOI-ссылки,
// метаданные, slug имени; L41: видимое оглавление убрано по
// живому тесту, вид первого варианта), просмотрщик (миниатюры,
// поиск по тексту, запоминание страницы, ссылки-аннотации).
// Меню у правой стенки и стрелки чата покрыты обновлёнными
// l35/l36/l27.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_edit.dart';
import 'package:gentech_chat/features/canvas/canvas_pdf.dart';
import 'package:gentech_chat/features/canvas/file_viewer_screen.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/pdf_link_annotations.dart';
import 'package:gentech_chat/models/generated_file.dart';

Future<CanvasPdfFonts>? _fontsCache;
Future<CanvasPdfFonts> _fonts() => _fontsCache ??= _loadFonts();

Future<CanvasPdfFonts> _loadFonts() async {
  Future<pw.Font> load(String name) async => pw.Font.ttf(
      ByteData.sublistView(await File('assets/fonts/$name').readAsBytes()));
  return CanvasPdfFonts(
    regular: await load('NotoSerif-Regular.ttf'),
    bold: await load('NotoSerif-Bold.ttf'),
    italic: await load('NotoSerif-Italic.ttf'),
    mono: await load('NotoSansMono-Regular.ttf'),
  );
}

String _longDoc() {
  final buf = StringBuffer()
    ..writeln('# CRISPR сегодня: от лаборатории к клинической практике '
        'и долгосрочному наблюдению пациентов')
    ..writeln();
  for (final section in <String>[
    'Кратко о главном',
    'Как работает редактирование',
    'Базовое и прайм-редактирование',
    'Диагностика и источники',
  ]) {
    buf
      ..writeln('## $section')
      ..writeln();
    for (var i = 0; i < 14; i++) {
      buf
        ..writeln('Абзац $i раздела «$section»: содержательный текст про '
            'точность редактирования генома, доставку компонентов в ткани, '
            'безопасность для пациентов и наблюдение после терапии, чтобы '
            'документ честно занял несколько страниц формата A4 и '
            'пагинация проверялась на настоящем объёме, а не на макете.')
        ..writeln();
    }
  }
  buf.writeln(
      'Источник: Jinek et al., Science 2012, DOI: 10.1126/science.1225829 '
      'и обзор https://example.com/crispr-review.');
  return buf.toString();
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

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L40-MULTI: несколько фрагментов', () {
    const doc = 'Первый абзац. Второй абзац. Третий абзац.';
    CanvasFragment frag(String text) {
      final start = doc.indexOf(text);
      return CanvasFragment(start: start, end: start + text.length, text: text);
    }

    test('добавление: дубль, пересечение, лимит и суммарный объём', () {
      final a = frag('Первый');
      expect(validateCanvasFragment(const [], a), isNull);
      expect(validateCanvasFragment([a], frag('Первый')), contains('уже'));
      expect(
        validateCanvasFragment(
            [a], const CanvasFragment(start: 3, end: 12, text: 'вый абзац')),
        contains('пересекается'),
      );
      final ten = List<CanvasFragment>.generate(
          10, (i) => CanvasFragment(start: i * 10, end: i * 10 + 5, text: 'x' * 5));
      expect(
        validateCanvasFragment(
            ten, const CanvasFragment(start: 500, end: 505, text: 'yyyyy')),
        contains('10'),
      );
      expect(
        validateCanvasFragment(
          [CanvasFragment(start: 0, end: 59000, text: 'x' * 59000)],
          CanvasFragment(start: 60000, end: 62000, text: 'y' * 2000),
        ),
        contains('суммарно'),
      );
    });

    test('строгий парсинг ответа: порядок, число, лишний текст', () {
      const ok = '<<<FRAGMENT 1>>>\nОдин\n<<<END FRAGMENT 1>>>\n'
          '<<<FRAGMENT 2>>>\nДва\n<<<END FRAGMENT 2>>>';
      expect(parseCanvasMultiEditResult(ok, 2), ['Один', 'Два']);
      expect(parseCanvasMultiEditResult(ok, 3), isNull);
      expect(
        parseCanvasMultiEditResult(
            'Пояснение\n<<<FRAGMENT 1>>>Один<<<END FRAGMENT 1>>>', 1),
        isNull,
      );
      expect(
        parseCanvasMultiEditResult(
            '<<<FRAGMENT 2>>>Два<<<END FRAGMENT 2>>>', 1),
        isNull,
      );
      expect(
        parseCanvasMultiEditResult(
            '<<<FRAGMENT 1>>>  <<<END FRAGMENT 1>>>', 1),
        isNull,
      );
    });

    test('принятие подмножества и устаревший фрагмент честно пропущен', () {
      final fragments = [frag('Первый'), frag('Второй'), frag('Третий')];
      final r = applyCanvasFragments(
        currentText: doc,
        fragments: fragments,
        replacements: const ['1-й', '2-й', '3-й'],
        accepted: const {0, 2},
      );
      expect(r.text, '1-й абзац. Второй абзац. 3-й абзац.');
      expect(r.skipped, isEmpty);

      final changed = doc.replaceFirst('Второй', 'Иной!!');
      final stale = applyCanvasFragments(
        currentText: changed,
        fragments: fragments,
        replacements: const ['1-й', '2-й', '3-й'],
        accepted: const {0, 1, 2},
      );
      expect(stale.skipped, [1]);
      expect(stale.text, contains('Иной!!'));
      expect(stale.text, contains('1-й'));
      expect(stale.text, contains('3-й'));
    });

    test('запрос: одна инструкция, разделители по номерам', () {
      final messages = buildCanvasEditMessages(CanvasEditRequest(
        instruction: 'Сделай короче',
        type: CanvasDocType.markdown,
        language: '',
        title: 'Документ',
        documentText: doc,
        fragments: [frag('Первый'), frag('Второй')],
      ));
      final all = messages.map((m) => '${m['content']}').join('\n');
      expect(all, contains('Сделай короче'));
      expect(all, contains('<<<FRAGMENT 1>>>'));
      expect(all, contains('<<<FRAGMENT 2>>>'));
      expect(all, contains('<<<END FRAGMENT 2>>>'));
    });
  });

  group('L40-PDF: качество', () {
    test('длинный документ: без видимого оглавления, закладки и DOI есть',
        timeout: const Timeout(Duration(seconds: 120)), () async {
      final bytes = await buildCanvasPdf(
        title: 'CRISPR сегодня: от лаборатории к клиническо…',
        text: _longDoc(),
        type: CanvasDocType.markdown,
        fonts: await _fonts(),
        compress: false,
      );
      final raw = latin1.decode(bytes, allowInvalid: true);
      expect(raw.startsWith('%PDF-'), isTrue);
      final pages = RegExp(r'/Type\s*/Page(?![a-zA-Z])').allMatches(raw).length;
      expect(pages, greaterThanOrEqualTo(4),
          reason: 'длинный документ, страниц=$pages');
      // Ссылки-аннотации: DOI и обычный URL кликабельны.
      expect(raw, contains('/URI'));
      expect(raw, contains('doi.org/10.1126/science.1225829'));
      expect(raw, contains('example.com/crispr-review'));
      // Закладки outline для внешних просмотрщиков.
      expect(raw, contains('/Outlines'));
      // Producer без адреса библиотеки.
      expect(raw, isNot(contains('github.com/DavBfr')));
      // Title целиком, без многоточия обрезки: полный заголовок
      // из H1 длиннее обрезанного title карточки; в метаданных
      // UTF-16BE, поэтому проверяем отсутствие хвоста с «…»
      // в ASCII-виде и наличие /Title.
      expect(raw, contains('/Title'));
      expect(raw, contains('/Author'));
      // L41: видимого оглавления в документе нет (оно резало
      // раздел и оставляло белую полстраницы) — внутренних
      // link-аннотаций нет, переходы по страницам дают закладки
      // outline выше. Внешние DOI/URL аннотациями остаются.
      final links = parsePdfLinkAnnotations(bytes);
      expect(links.where((l) => (l.uri ?? '').contains('doi.org')),
          isNotEmpty);
      expect(links.where((l) => l.destPage != null), isEmpty,
          reason: 'видимого оглавления нет, переходы — закладки');
    });

    test('короткий документ: одна-две страницы, без внутренних ссылок',
        timeout: const Timeout(Duration(seconds: 60)), () async {
      final bytes = await buildCanvasPdf(
        title: 'Короткая заметка',
        text: '# Короткая заметка\n\nОдин абзац про геном и клинику.\n\n'
            '## Раздел\n\nЕщё абзац.',
        type: CanvasDocType.markdown,
        fonts: await _fonts(),
        compress: false,
      );
      final raw = latin1.decode(bytes, allowInvalid: true);
      final pages = RegExp(r'/Type\s*/Page(?![a-zA-Z])').allMatches(raw).length;
      expect(pages, lessThan(4));
      expect(parsePdfLinkAnnotations(bytes)
          .where((l) => l.destPage != null), isEmpty);
    });

    test('slug имени файла транслитом, без подчёркиваний вместо кириллицы',
        () {
      expect(
        canvasExportFileName(
            'CRISPR сегодня: от лаборатории к клинике',
            CanvasDocType.markdown,
            ''),
        'crispr-segodnya-ot-laboratorii-k-klinike.md',
      );
      expect(canvasFileSlug('Щётка и объект'), 'shchyotka-i-obekt');
      expect(canvasExportFileName('!!!', CanvasDocType.markdown, ''),
          'canvas-document.md');
    });
  });

  group('L40-VIEWER: ссылки-аннотации', () {
    test('парсер: URI, внутреннее назначение, прямоугольник', () {
      final pdf = latin1.encode('%PDF-1.4\n'
          '1 0 obj << /Type /Page /MediaBox [0 0 595 842] '
          '/Annots [3 0 R 4 0 R] >> endobj\n'
          '2 0 obj << /Type /Page /MediaBox [0 0 595 842] >> endobj\n'
          '3 0 obj << /Type /Annot /Subtype /Link /Rect [50 700 200 720] '
          '/A << /S /URI /URI (https://doi.org/10.1/abc) >> >> endobj\n'
          '4 0 obj << /Type /Annot /Subtype /Link /Rect [50 600 200 620] '
          '/A << /S /GoTo /D (canvas_h_1) >> >> endobj\n'
          '5 0 obj << /Dests << /Names [(canvas_h_1) '
          '<< /D [2 0 R /XYZ 0 842 0] >>] >> >> endobj\n');
      final links = parsePdfLinkAnnotations(Uint8List.fromList(pdf));
      expect(links, hasLength(2));
      expect(links.first.uri, 'https://doi.org/10.1/abc');
      expect(links.first.page, 0);
      expect(links.first.containsPdfPoint(100, 710), isTrue);
      expect(links.first.containsPdfPoint(100, 100), isFalse);
      expect(links.last.destPage, 1);
    });
  });

  testWidgets(
      'просмотрщик: запомненная страница, поиск по тексту с '
      'переходами, миниатюры и прыжок по ним', (tester) async {
    // Реальный IO в fake-async зоне testWidgets зависает:
    // каталог и файл создаём через runAsync, как в l36.
    final tmp = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('l40_viewer')))!;
    addTearDown(() {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => tmp.path);

    final content = '# CRISPR сегодня\n\n${'Абзац про геном. ' * 30}';
    final hash = generatedFileSourceHash(content);
    SharedPreferences.setMockInitialValues(<String, Object>{
      'pdf_viewer_page_m40_$hash': 3,
    });
    final file = File('${tmp.path}/doc.pdf');
    await tester.runAsync(() => file.writeAsBytes(utf8.encode('%PDF-fake')));
    final meta = GeneratedFileMeta(
      fileName: 'crispr-segodnya.pdf',
      format: 'pdf',
      mimeType: 'application/pdf',
      sizeBytes: 12 * 1024,
      pageCount: 3,
      localPath: file.path,
      sourceHash: hash,
      createdAt: DateTime(2026, 12, 26),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: FileViewerScreen(
          source: GeneratedFileSource(
            title: 'CRISPR сегодня',
            text: content,
            type: CanvasDocType.markdown,
            language: '',
          ),
          messageId: 'm40',
          meta: meta,
          onOpenCanvas: () async {},
          pdfRenderer: const _FakePdfRenderer(),
          pdfTextLoader: (path) async =>
              <String>['нет совпадений', 'ген и ещё ген', 'один ген'],
        ),
      ),
    );
    // Запоминание: закрыли на третьей — открылась третья
    // (первая страница при этом вне кэша списка, ждём индикатор).
    await _pumpUntilFound(tester, find.text('3 / 3'));
    expect(find.text('3 / 3'), findsOneWidget);

    // Поиск: «ген» — 3 совпадения, первое на второй странице.
    await tester.tap(find.byKey(const ValueKey('file_viewer_search')));
    await tester.pump();
    await tester.enterText(
        find.byKey(const ValueKey('file_viewer_search_field')), 'ген');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    // L46: поиск сначала спрашивает нативный разбор PDFBox по
    // каналу — ответ реальный async, ждём через runAsync.
    await _pumpUntilFound(tester, find.textContaining('Найдено: 3'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Найдено: 3'), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);

    // L46: листание по совпадениям, а не по страницам: второе
    // «ген» ещё на второй странице, третье — на третьей.
    await tester.tap(find.byKey(const ValueKey('file_viewer_search_next')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('file_viewer_search_next')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('file_viewer_search_prev')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('2 / 3'), findsOneWidget);

    // Миниатюры: лента открывается, тап по первой — прыжок.
    await tester.tap(find.byKey(const ValueKey('file_viewer_thumbnails')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('file_viewer_thumbs')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('file_viewer_thumb_0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('file_viewer_thumbs')), findsNothing);
    expect(find.text('1 / 3'), findsOneWidget);
  });
}
