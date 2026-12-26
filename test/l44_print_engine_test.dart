// L44-print-engine: печатный движок Chromium для HTML и
// markdown, единый путь Canvas/просмотрщика, расширенная
// срезка мета-преамбул модели.
//
// Живые дефекты #1035 (Tedd, 2026-12-26): HTML про гистоны в
// просмотрщике стал PDF на 38 страниц узкой полоской в одну-две
// буквы, в Canvas перевод в PDF не делался; аналитический обзор
// Хэйфлика — таблицы узкими колонками и полубелые страницы;
// второй Хэйфлик — преамбула «Прикрепить бинарный PDF-файл в
// этом чате я не могу» и экспортная инструкция в конце.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart'
    show buildCanvasExportData;
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';

void main() {
  group('L44-TEMPLATE: markdown в печатный HTML', () {
    const markdown = '# Преодоление предела Хэйфлика\n\n'
        'Краткий вывод с [ссылкой](https://pmc.ncbi.nlm.nih.gov/'
        'articles/PMC4448683/) и DOI 10.1007/s40610-016-0031-9.\n\n'
        '| Вопрос | Ответ | Оценка | Источник |\n'
        '|---|---|---|---|\n'
        '| Бессмертие? | hTERT удлиняет теломеры | Доказано '
        'in vitro | [Science](https://www.science.org) |\n'
        '| Риски? | Онкогенность | Нужен мониторинг | '
        '[PMC](https://pmc.ncbi.nlm.nih.gov) |\n\n'
        '> Цитата про теломеры.\n\n'
        '```dart\nvoid main() {}\n```\n';

    test('таблица с thead, широкая помечена, ссылки кликабельны',
        () {
      final html =
          markdownToPrintHtml(title: 'Хэйфлик', text: markdown);
      expect(html, contains('<thead>'));
      expect(html, contains('table-header-group'));
      expect(html, contains('class="wide-table"'));
      expect(html, contains('href="https://pmc.ncbi.nlm.nih.gov'));
      expect(html, contains('<blockquote>'));
      expect(html, contains('<pre>'));
      expect(html, contains('@page { size: A4;'));
      // Первый вариант вида: без переносов по слогам.
      expect(html, contains('hyphens: none'));
      expect(html, isNot(contains('Оглавление')));
    });

    test('узкая таблица без класса wide-table', () {
      final html = markdownToPrintHtml(
        title: 'T',
        text: '| A | B |\n|---|---|\n| 1 | 2 |\n',
      );
      expect(html, contains('<table>'));
      expect(html, isNot(contains('class="wide-table"')));
    });

    test('HTML-нормализация: поля только @page, CSP режет сеть',
        () {
      final prepared = prepareHtmlForPdfPrint(
          '<html><head><title>Гистоны</title></head>'
          '<body><div class="document"><h1>Гистоны</h1></div>'
          '</body></html>');
      expect(prepared, contains('@page { size: A4; margin: 12mm; }'));
      expect(prepared, contains('padding: 0 !important'));
      expect(prepared, contains("script-src 'none'"));
      expect(prepared, contains("connect-src 'none'"));
    });

    test('недоверенный HTML санитизируется, https-ссылки целы', () {
      final prepared = prepareHtmlForPdfPrint(
          '<html><head><style>@import url(https://evil.example/x.css);'
          'p{color:red}</style><script>alert(1)</script></head>'
          '<body><p onclick="evil()">Текст</p>'
          '<iframe src="https://evil.example"></iframe>'
          '<img src="https://evil.example/x.png" alt="картинка">'
          '<a href="javascript:alert(1)">опасная</a>'
          '<a href="https://pmc.ncbi.nlm.nih.gov/articles/PMC1/">'
          'источник</a></body></html>');
      expect(prepared, isNot(contains('<script')));
      expect(prepared, isNot(contains('<iframe')));
      expect(prepared, isNot(contains('onclick')));
      expect(prepared, isNot(contains('javascript:')));
      expect(prepared, isNot(contains('evil.example')));
      expect(prepared, contains('color:red'));
      expect(prepared,
          contains('href="https://pmc.ncbi.nlm.nih.gov/articles/PMC1/"'));
    });

    test('длинный URL коротким текстом, адрес сохранён', () {
      final html = markdownToPrintHtml(
        title: 'T',
        text: 'Источник https://pmc.ncbi.nlm.nih.gov/articles/'
            'PMC4448683/ с длинным адресом.',
      );
      expect(html,
          contains('href="https://pmc.ncbi.nlm.nih.gov/articles/PMC4448683/"'));
      expect(html, contains('pmc.ncbi.nlm.nih.gov/…'));
    });
  });

  group('L44-PREAMBLE: мета-инструкции начала и конца', () {
    test('вывод сохранён, отказ и ручной экспорт срезаны', () {
      const answer = 'Краткий вывод. Предел Хейфлика можно '
          'отсрочить в культуре клеток. Ниже — готовый текст '
          'документа. Прикрепить бинарный PDF-файл в этом чате я '
          'не могу, но текст можно перенести в Word или Google '
          'Docs и экспортировать в PDF.\n\n'
          '# Преодоление предела Хейфлика\n\nОсновной текст.\n\n'
          'Источники приведены выше.\n\n'
          'Экспорт в PDF: вставьте в Word или Google Docs, '
          'задайте шрифт Times New Roman и выберите '
          'Файл → Скачать → PDF.';
      final stripped = stripModelFilePreamble(answer);
      expect(stripped, contains('Краткий вывод'));
      expect(stripped, contains('# Преодоление предела Хейфлика'));
      expect(stripped, contains('Источники приведены выше'));
      expect(stripped, isNot(contains('Прикрепить бинарный')));
      expect(stripped, isNot(contains('готовый текст документа')));
      expect(stripped, isNot(contains('Экспорт в PDF')));
      expect(stripped, isNot(contains('Google Docs')));
    });

    test('pandoc-инструкция в конце срезана', () {
      const answer = '# Обзор\n\nТекст обзора.\n\n'
          'Готовый текст можно сохранить как .md и '
          'конвертировать в PDF (pandoc, typora, Obsidian и т.п.).';
      final stripped = stripModelFilePreamble(answer);
      expect(stripped, '# Обзор\n\nТекст обзора.');
    });

    test('обычный текст про Word и PDF не калечится', () {
      const normal = '# Как устроен PDF\n\n'
          'Формат PDF создан Adobe, Word умеет экспортировать '
          'документы в PDF одной кнопкой.\n\n'
          'Вторая часть про историю формата.';
      expect(stripModelFilePreamble(normal), normal);
    });
  });

  group('L44-UNIFIED: единый путь Canvas и просмотрщика', () {
    const markdown = '# Хэйфлик\n\n| A | B | C | D |\n'
        '|---|---|---|---|\n| 1 | 2 | 3 | 4 |\n';
    const source = GeneratedFileSource(
      title: 'Хэйфлик',
      text: markdown,
      type: CanvasDocType.markdown,
      language: 'markdown',
    );

    test('markdown PDF печатается шаблоном, не генератором',
        () async {
      String? printedHtml;
      final pdf = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'pdf',
        htmlPdfPrinter: ({required html, required title}) async {
          printedHtml = html;
          return (
            bytes: Uint8List.fromList('%PDF-printed\n%%EOF'.codeUnits),
            pageCount: 2,
          );
        },
      );
      expect(pdf.pageCount, 2);
      expect(printedHtml, contains('<thead>'));
      expect(printedHtml, contains('wide-table'));
      final back = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'md',
      );
      expect(utf8.decode(back.bytes), markdown);
    });

    test('Canvas и просмотрщик дают одни байты PDF', () async {
      Future<({Uint8List bytes, int? pageCount})> printer({
        required String html,
        required String title,
      }) async =>
          (
            bytes: Uint8List.fromList('%PDF-same\n%%EOF'.codeUnits),
            pageCount: 4,
          );
      final viewer = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'pdf',
        htmlPdfPrinter: printer,
      );
      final canvas = await buildCanvasExportData(
        title: source.title,
        text: source.text,
        type: source.type,
        language: source.language,
        format: 'pdf',
        htmlPdfPrinter: printer,
      );
      expect(canvas.bytes, viewer.bytes);
      expect(canvas.name, viewer.fileName);
      expect(canvas.mime, 'application/pdf');
    });

    test('ошибка движка для HTML честная, формат не залипает',
        () async {
      const htmlSource = GeneratedFileSource(
        title: 'Гистоны',
        text: '<html><body><h1>Гистоны</h1></body></html>',
        type: CanvasDocType.html,
        language: 'html',
      );
      await expectLater(
        buildGeneratedFileData(
          source: htmlSource,
          requestedFormat: 'pdf',
          htmlPdfPrinter: ({required html, required title}) async =>
              throw StateError('печать упала'),
        ),
        throwsStateError,
      );
      // Повторный выбор PDF снова пытается, а не молчит.
      final retry = await buildGeneratedFileData(
        source: htmlSource,
        requestedFormat: 'pdf',
        htmlPdfPrinter: ({required html, required title}) async => (
          bytes: Uint8List.fromList('%PDF-retry\n%%EOF'.codeUnits),
          pageCount: 9,
        ),
      );
      expect(retry.pageCount, 9);
    });

    test('битый PDF движка карточку не подменяет', () async {
      await expectLater(
        buildGeneratedFileData(
          source: const GeneratedFileSource(
            title: 'Гистоны',
            text: '<html><body>Гистоны</body></html>',
            type: CanvasDocType.html,
            language: 'html',
          ),
          requestedFormat: 'pdf',
          htmlPdfPrinter: ({required html, required title}) async => (
            bytes: Uint8List.fromList('not-a-pdf'.codeUnits),
            pageCount: 1,
          ),
        ),
        throwsStateError,
      );
      expect(
        () => validateGeneratedPdf(
            Uint8List.fromList('%PDF-x'.codeUnits), 500),
        throwsStateError,
      );
    });
  });
}
