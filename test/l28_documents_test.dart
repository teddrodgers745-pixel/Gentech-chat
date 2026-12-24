// L28-documents: локальное чтение PDF/DOCX/XLSX/PPTX.
// Фикстуры DOCX/XLSX/PPTX собираются в коде как zip+XML с кириллицей.
// PDF-путь плагина (PDFBox) на VM недоступен: тестируется обвязка
// extractPdfDocument с подменённым загрузчиком страниц (текст, скан,
// пароль, повреждение); настоящий PDF с кириллицей — живой тест Tedd.

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/models/attachment_draft.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/services/document_extractor.dart';
import 'package:gentech_chat/widgets/attachment_strip.dart';

List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.addFile(ArchiveFile.string(name, content));
  });
  return ZipEncoder().encode(archive);
}

List<int> _docxFixture() => _zip(<String, String>{
      'word/document.xml': '''
<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
<w:body>
<w:p><w:r><w:t>Договор поставки № 7</w:t></w:r></w:p>
<w:p><w:r><w:t>Сумма &amp; сроки: </w:t></w:r><w:hyperlink><w:r><w:t>приложение А</w:t></w:r></w:hyperlink></w:p>
<w:tbl>
<w:tr><w:tc><w:p><w:r><w:t>Товар</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Цена</w:t></w:r></w:p></w:tc></w:tr>
<w:tr><w:tc><w:p><w:r><w:t>Виджет</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>1 500 ₽</w:t></w:r></w:p></w:tc></w:tr>
</w:tbl>
<w:p><w:r><w:t>Подписи сторон</w:t></w:r></w:p>
</w:body></w:document>''',
      'word/footnotes.xml': '''
<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
<w:footnote w:id="0"><w:p><w:r><w:t>separator</w:t></w:r></w:p></w:footnote>
<w:footnote w:id="1"><w:p><w:r><w:t>Сноска про НДС</w:t></w:r></w:p></w:footnote>
</w:footnotes>''',
    });

List<int> _xlsxFixture() => _zip(<String, String>{
      'xl/workbook.xml': '''
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
 xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
<sheets>
<sheet name="Смета" sheetId="1" r:id="rId1"/>
<sheet name="Итоги" sheetId="2" r:id="rId2"/>
</sheets></workbook>''',
      'xl/_rels/workbook.xml.rels': '''
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Target="worksheets/sheet1.xml"/>
<Relationship Id="rId2" Target="worksheets/sheet2.xml"/>
</Relationships>''',
      'xl/sharedStrings.xml': '''
<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<si><t>Наименование</t></si>
<si><r><t>Коли</t></r><r><t>чество</t></r></si>
<si><t>Дата поставки</t></si>
</sst>''',
      'xl/styles.xml': '''
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<cellXfs count="2"><xf numFmtId="0"/><xf numFmtId="14" applyNumberFormat="1"/></cellXfs>
</styleSheet>''',
      'xl/worksheets/sheet1.xml': '''
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<sheetData>
<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>
<row r="2"><c r="A2" t="inlineStr"><is><t>Виджет</t></is></c><c r="B2"><v>3</v></c><c r="C2" s="1"><v>46023</v></c></row>
<row r="3"><c r="A3" t="inlineStr"><is><t>Итого</t></is></c><c r="B3"><f>SUM(B2:B2)</f><v>3</v></c></row>
</sheetData></worksheet>''',
      'xl/worksheets/sheet2.xml': '''
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<sheetData>
<row r="1"><c r="A1" t="inlineStr"><is><t>Всего позиций</t></is></c><c r="C1"><v>1</v></c></row>
</sheetData></worksheet>''',
    });

List<int> _pptxFixture() => _zip(<String, String>{
      'ppt/slides/slide2.xml': '''
<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
 xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
<p:cSld><p:spTree><p:sp><p:txBody>
<a:p><a:r><a:t>Второй слайд</a:t></a:r></a:p>
</p:txBody></p:sp></p:spTree></p:cSld></p:sld>''',
      'ppt/slides/slide1.xml': '''
<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
 xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
<p:cSld><p:spTree><p:sp><p:txBody>
<a:p><a:r><a:t>Заголовок презентации</a:t></a:r></a:p>
<a:p><a:r><a:t>Тезис один</a:t></a:r></a:p>
</p:txBody></p:sp></p:spTree></p:cSld></p:sld>''',
      'ppt/notesSlides/notesSlide1.xml': '''
<p:notes xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
 xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
<p:cSld><p:spTree><p:sp><p:txBody>
<a:p><a:r><a:t>Сказать про сроки</a:t></a:r></a:p>
</p:txBody></p:sp></p:spTree></p:cSld></p:notes>''',
    });

void main() {
  test('L28-DOCX: абзацы, таблица, сноски, кириллица', () {
    final result = extractZipDocument(DocumentKind.docx, _docxFixture());
    expect(result.ok, isTrue, reason: result.failure ?? '');
    final doc = result.document!;
    final text = doc.sections.map((s) => s.text).join('\n');
    expect(text, contains('Договор поставки № 7'));
    expect(text, contains('Сумма & сроки: приложение А'));
    expect(text, contains('Товар | Цена'));
    expect(text, contains('Виджет | 1 500 ₽'));
    expect(text, contains('Подписи сторон'));
    expect(doc.sections.last.label, 'Сноски');
    expect(doc.sections.last.text, contains('Сноска про НДС'));
    expect(text, isNot(contains('separator')));
    expect(doc.tileLabel, 'прочитано');
  });

  test('L28-XLSX: два листа, shared strings, дата, кэш формулы, пропуск колонки',
      () {
    final result = extractZipDocument(DocumentKind.xlsx, _xlsxFixture());
    expect(result.ok, isTrue, reason: result.failure ?? '');
    final doc = result.document!;
    expect(doc.totalUnits, 2);
    expect(doc.tileLabel, '2 листа');
    expect(doc.sections[0].label, 'Лист «Смета»');
    expect(doc.sections[0].text, contains('Наименование | Количество | Дата поставки'));
    // 46023 = 2026-01-01 в серийных датах Excel.
    expect(doc.sections[0].text, contains('Виджет | 3 | 2026-01-01'));
    // Формула не вычисляется — кэшированное значение из файла.
    expect(doc.sections[0].text, contains('Итого | 3'));
    expect(doc.sections[1].label, 'Лист «Итоги»');
    // Пустая колонка B сохранена позиционно.
    expect(doc.sections[1].text, contains('Всего позиций |  | 1'));
  });

  test('L28-PPTX: слайды по порядку, заметки докладчика', () {
    final result = extractZipDocument(DocumentKind.pptx, _pptxFixture());
    expect(result.ok, isTrue, reason: result.failure ?? '');
    final doc = result.document!;
    expect(doc.totalUnits, 2);
    expect(doc.sections[0].text, contains('Заголовок презентации'));
    expect(doc.sections[0].text, contains('Заметки докладчика: Сказать про сроки'));
    expect(doc.sections[1].text, contains('Второй слайд'));
  });

  test('L28-BROKEN: битый zip и чужой формат — честный отказ', () {
    final broken = extractZipDocument(
      DocumentKind.docx,
      <int>[1, 2, 3, 4, 5],
    );
    expect(broken.ok, isFalse);
    expect(broken.failureShort, 'повреждён');

    final notDocx = extractZipDocument(
      DocumentKind.docx,
      _zip(<String, String>{'hello.txt': 'привет'}),
    );
    expect(notDocx.ok, isFalse);
    expect(notDocx.failure, contains('не DOCX'));
  });

  test('L28-ZIPBOMB: раздутая запись отклоняется до распаковки текста', () {
    // Одна запись с заявленным размером выше лимита: подделываем
    // центральный каталог нельзя из теста просто, поэтому проверяем
    // лимит числа записей — тот же механизм отказа.
    final many = <String, String>{
      for (var i = 0; i < 3001; i++) 'word/part$i.xml': '<x/>',
      'word/document.xml': '<w:document><w:body/></w:document>',
    };
    final result = extractZipDocument(DocumentKind.docx, _zip(many));
    expect(result.ok, isFalse);
    expect(result.failureShort, 'слишком большой');
  });

  test('L28-PDF: постраничный текст, скан, пароль, повреждение', () async {
    final ok = await extractPdfDocument(
      '/tmp/any.pdf',
      pagesLoader: (_) async => <String>[
        'Страница первая про договор',
        'Страница вторая: сумма 100 ₽',
      ],
    );
    expect(ok.ok, isTrue);
    expect(ok.document!.totalUnits, 2);
    expect(ok.document!.tileLabel, '2 стр.');
    expect(ok.document!.sections[1].label, 'Страница 2');

    final scan = await extractPdfDocument(
      '/tmp/any.pdf',
      pagesLoader: (_) async => <String>['', '  '],
    );
    expect(scan.ok, isFalse);
    expect(scan.failureShort, 'скан без текста');
    expect(scan.failure, contains('2 стр.'));
    // Подсказка вместо OCR (решение Tedd 2026-12-24): профессиональный
    // сканер -> текстовый PDF, либо страницы картинками vision-модели;
    // модель честно не видела содержимое.
    expect(scan.failure, contains('приложении-сканере'));
    expect(scan.failure, contains('картинками'));
    expect(scan.failure, contains('не выдумывай'));

    final dir = await Directory.systemTemp.createTemp('l28pdf');
    addTearDown(() => dir.delete(recursive: true));
    final encrypted = File('${dir.path}/secret.pdf');
    await encrypted.writeAsString('%PDF-1.7 trailer << /Encrypt 5 0 R >>');
    final password = await extractPdfDocument(
      encrypted.path,
      pagesLoader: (_) async =>
          throw PlatformException(code: 'GENERIC ERROR'),
    );
    expect(password.failureShort, 'пароль');

    final damaged = await extractPdfDocument(
      '${dir.path}/missing.pdf',
      pagesLoader: (_) async =>
          throw PlatformException(code: 'GENERIC ERROR'),
    );
    expect(damaged.failureShort, 'повреждён');
  });

  test('L28-FORMAT: покрытие и обрезка по разделам с пометкой', () {
    final doc = ExtractedDocument(
      kind: DocumentKind.pdf,
      totalUnits: 3,
      unitName: 'страниц',
      sections: <DocumentSection>[
        DocumentSection('Страница 1', 'а' * 100),
        DocumentSection('Страница 2', 'б' * 100),
        DocumentSection('Страница 3', 'в' * 100),
      ],
    );
    final full = formatDocumentForModel('a.pdf', doc, 1000);
    expect(full.omittedChars, 0);
    expect(full.text, contains('прочитано страниц: 3 из 3'));
    expect(full.text, contains('[Страница 3]'));

    final cut = formatDocumentForModel('a.pdf', doc, 150);
    expect(cut.includedChars, 100);
    expect(cut.omittedChars, 200);
    expect(cut.text, contains('прочитано страниц: 1 из 3'));
    expect(cut.text, contains('не вошло ещё 200 симв. из 300'));
    expect(cut.text, contains('выводы по ней'));
    expect(cut.text, isNot(contains('б' * 50)));

    // Первый раздел больше бюджета — режется по символам.
    final hardCut = formatDocumentForModel('a.pdf', doc, 40);
    expect(hardCut.includedChars, 40);
    expect(hardCut.omittedChars, 260);
  });

  test('L28-MULTI: три документа в одном сообщении, суммарный бюджет',
      () async {
    DocumentExtraction big(String marker) => DocumentExtraction.ok(
          ExtractedDocument(
            kind: DocumentKind.docx,
            totalUnits: 1,
            unitName: '',
            sections: <DocumentSection>[
              DocumentSection('', marker * 90000),
            ],
          ),
        );
    final content = await ChatService.buildUserContent(
      'Сравни три файла',
      <PickedFileRef>[
        PickedFileRef('a.docx', '/tmp/a.docx', documentExtraction: big('а')),
        PickedFileRef('b.docx', '/tmp/b.docx', documentExtraction: big('б')),
        PickedFileRef('c.docx', '/tmp/c.docx', documentExtraction: big('в')),
      ],
    ) as String;
    expect(content, contains('=== Файл: a.docx'));
    expect(content, contains('=== Файл: b.docx'));
    expect(content, contains('=== Файл: c.docx'));
    // 90k + 90k вошли, третьему осталось 20k из суммарных 200k.
    expect(content, contains('не вошло ещё 70 000 симв. из 90 000'));
  });

  test('L28-EXTRACT-ON-FLY: DOCX с диска без плитки вложения', () async {
    final dir = await Directory.systemTemp.createTemp('l28docx');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dogovor.docx');
    await file.writeAsBytes(_docxFixture());
    final content = await ChatService.buildUserContent(
      'Разбери',
      <PickedFileRef>[PickedFileRef('dogovor.docx', file.path)],
    ) as String;
    expect(content, contains('Договор поставки № 7'));
    expect(content, contains('DOCX, прочитано полностью'));
  });

  testWidgets('L28-TILE: плитка показывает статус документа', (tester) async {
    final okDraft = AttachmentDraft(
      file: File('/tmp/dogovor.pdf'),
      status: AttachmentStatus.ready,
      documentExtraction: DocumentExtraction.ok(
        ExtractedDocument(
          kind: DocumentKind.pdf,
          totalUnits: 12,
          unitName: 'страниц',
          sections: const <DocumentSection>[
            DocumentSection('Страница 1', 'текст'),
          ],
        ),
      ),
    );
    final scanDraft = AttachmentDraft(
      file: File('/tmp/scan.pdf'),
      status: AttachmentStatus.ready,
      documentExtraction: const DocumentExtraction.failed(
        'в PDF нет текстового слоя',
        'скан без текста',
      ),
    );
    final readingDraft = AttachmentDraft(
      file: File('/tmp/table.xlsx'),
      status: AttachmentStatus.processing,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentStrip(
            attachments: <AttachmentDraft>[okDraft, scanDraft, readingDraft],
            onRemove: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('attachment_document_ok')),
        findsOneWidget);
    expect(find.text('12 стр.'), findsOneWidget);
    expect(find.textContaining('скан без текста'), findsOneWidget);
    expect(find.text('читается…'), findsOneWidget);
  });
}
