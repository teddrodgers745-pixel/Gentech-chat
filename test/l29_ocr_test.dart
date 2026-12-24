// L29-ocr: локальный OCR сканов PDF (PaddleOCR PP-OCRv5 eslav).
// Нативный инференс (PdfRenderer + ONNX Runtime) на VM недоступен:
// здесь тестируются настоящие Dart-алгоритмы плагина (постобработка
// детектора, порядок чтения, CTC) и обвязка extractPdfDocument с
// фейковым OCR-раннером. Настоящий скан — живой тест Tedd.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/models/attachment_draft.dart';
import 'package:gentech_chat/services/document_extractor.dart';
import 'package:gentech_chat/widgets/attachment_strip.dart';
import 'package:gentech_ocr/gentech_ocr.dart';

void main() {
  test('L29-CTC: blank, повторы, пробел последним индексом, уверенность',
      () {
    final dict = <String>['а', 'б', 'в'];
    // 1,1 -> одна «а»; blank разделяет; 2 -> «б»; 4 = dict.length+1
    // -> пробел; 3,3 -> одна «в».
    final line = ctcDecode(
      <int>[1, 1, 0, 2, 4, 3, 3, 0],
      <double>[0.9, 0.8, 0.99, 0.7, 0.6, 0.95, 0.9, 0.99],
      dict,
    );
    expect(line.text, 'аб в');
    expect(line.confidence, closeTo((0.9 + 0.7 + 0.6 + 0.95) / 4, 0.001));

    // Одинаковые буквы без blank схлопываются, с blank — нет.
    expect(ctcDecode(<int>[1, 1], <double>[0.9, 0.9], dict).text, 'а');
    expect(
      ctcDecode(<int>[1, 0, 1], <double>[0.9, 0.9, 0.9], dict).text,
      'аа',
    );
    expect(ctcDecode(const <int>[], const <double>[], dict).text, '');
  });

  test('L29-DET: компоненты, порог box_thresh, unclip и масштаб', () {
    const w = 200;
    const h = 100;
    final prob = Float32List(w * h);
    void blob(int x0, int y0, int x1, int y1, double v) {
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          prob[y * w + x] = v;
        }
      }
    }

    blob(10, 10, 110, 24, 0.95); // строка 1
    blob(10, 40, 90, 54, 0.92); // строка 2
    blob(150, 70, 190, 84, 0.35); // слабая область: score < 0.6, мимо
    blob(180, 5, 184, 9, 0.99); // мелкий шум: площадь < 20, мимо

    final boxes = boxesFromProbabilityMap(prob, w, h, scaleX: 2, scaleY: 2);
    expect(boxes, hasLength(2));
    final sorted = List<OcrBox>.of(boxes)
      ..sort((a, b) => a.top.compareTo(b.top));
    // Координаты в пространстве рендера (x2) и расширены unclip'ом
    // за пределы исходного блоба 10..110 x 10..24.
    expect(sorted[0].left, lessThan(20));
    expect(sorted[0].right, greaterThan(220));
    expect(sorted[0].top, lessThan(20));
    expect(sorted[0].score, closeTo(0.95, 0.01));
    // Unclip на сплошных синтетических блобах расширяет боксы с
    // перекрытием по вертикали (у настоящего детектора компонента —
    // сжатое ядро строки); порядок строк при этом сохраняется.
    expect(sorted[1].centerY, greaterThan(sorted[0].centerY));
    expect(sorted[1].top, lessThan(80));
  });

  test('L29-ORDER: две колонки не перемешиваются построчно', () {
    OcrBox box(double l, double t) => OcrBox(l, t, l + 380, t + 30, 0.9);
    final boxes = <OcrBox>[
      box(520, 100), // правая колонка вперемешку на входе
      box(40, 100),
      box(520, 150),
      box(40, 150),
      box(520, 200),
      box(40, 200),
    ];
    final groups = groupBoxesIntoLines(boxes, 1000);
    expect(groups, hasLength(6));
    // Сначала вся левая колонка сверху вниз, потом правая.
    expect(groups.map((g) => g.boxes.first.left).toList(),
        <double>[40, 40, 40, 520, 520, 520]);
    expect(groups.map((g) => g.top).toList(),
        <double>[100, 150, 200, 100, 150, 200]);
    expect(groups[3].breakBefore, isTrue);
  });

  test('L29-ORDER: сегменты строки слева направо, разрыв абзаца', () {
    final boxes = <OcrBox>[
      const OcrBox(300, 100, 500, 130, 0.9),
      const OcrBox(40, 102, 280, 132, 0.9),
      const OcrBox(40, 260, 500, 290, 0.9), // большой зазор — абзац
    ];
    final groups = groupBoxesIntoLines(boxes, 1000);
    expect(groups, hasLength(2));
    expect(groups[0].boxes.map((b) => b.left).toList(), <double>[40, 300]);
    expect(groups[1].breakBefore, isTrue);
    final text = assemblePageText(groups, const <OcrLine>[
      OcrLine('Договор', 0.9),
      OcrLine('аренды', 0.9),
      OcrLine('Сумма 45 000 ₽', 0.9),
    ]);
    expect(text, 'Договор аренды\n\nСумма 45 000 ₽');
  });

  test('L29-TRIGGER: текстовый PDF в OCR не уходит, скан уходит', () async {
    var ocrCalls = 0;
    Future<OcrPdfResult> fakeRunner(
      String path, {
      required int maxPages,
      OcrProgressCallback? onProgress,
      bool Function()? isCancelled,
    }) async {
      ocrCalls++;
      expect(maxPages, kOcrMaxPages);
      onProgress?.call(1, 2, 45);
      onProgress?.call(2, 2, 45);
      return const OcrPdfResult(
        totalPages: 45,
        truncated: true,
        pages: <OcrPage>[
          OcrPage(
            pageNumber: 1,
            text: 'Договор аренды квартиры',
            confidence: 0.92,
            lineCount: 20,
          ),
          OcrPage(
            pageNumber: 2,
            text: 'Сумма 45 000 рублей',
            confidence: 0.88,
            lineCount: 18,
          ),
        ],
      );
    }

    final textPdf = await extractPdfDocument(
      '/tmp/text.pdf',
      pagesLoader: (_) async => <String>[
        'Страница с настоящим текстовым слоем про договор аренды',
        'Вторая страница тоже с текстом, сумма и подписи сторон',
      ],
      ocrRunner: fakeRunner,
    );
    expect(textPdf.ok, isTrue);
    expect(textPdf.document!.isOcr, isFalse);
    expect(ocrCalls, 0);

    final progress = <String>[];
    final scan = await extractPdfDocument(
      '/tmp/scan.pdf',
      // Штамп поверх скана: слой почти пуст, это всё равно скан.
      pagesLoader: (_) async => <String>['стр. 1', ''],
      ocrRunner: fakeRunner,
      onOcrProgress: (page, toRead, total) =>
          progress.add('$page/$toRead/$total'),
    );
    expect(ocrCalls, 1);
    expect(progress, <String>['1/2/45', '2/2/45']);
    expect(scan.ok, isTrue);
    final doc = scan.document!;
    expect(doc.isOcr, isTrue);
    expect(doc.totalUnits, 45);
    expect(doc.readUnits, 2);
    expect(doc.tileLabel, 'скан, OCR, 2 стр.');
    expect(doc.summaryLabel, contains('локальный OCR'));
    expect(doc.summaryLabel, contains('2 из 45'));

    final formatted = formatDocumentForModel('scan.pdf', doc, 100000);
    expect(formatted.text, contains('распознано OCR страниц: 2 из 45'));
    expect(formatted.text, contains('локальным OCR со скана'));
    expect(formatted.text, contains('ошибки распознавания'));
    expect(formatted.text, contains('OCR ограничен первыми 2 страницами'));
    expect(formatted.text, contains('[Страница 1]'));
    expect(formatted.text, contains('Договор аренды квартиры'));
  });

  test('L29-HONEST: неуверенный OCR и недоступный плагин — отказ',
      () async {
    Future<OcrPdfResult> weakRunner(
      String path, {
      required int maxPages,
      OcrProgressCallback? onProgress,
      bool Function()? isCancelled,
    }) async =>
        const OcrPdfResult(
          totalPages: 3,
          truncated: false,
          pages: <OcrPage>[
            OcrPage(pageNumber: 1, text: 'шум', confidence: 0.2, lineCount: 1),
          ],
        );
    final weak = await extractPdfDocument(
      '/tmp/scan.pdf',
      pagesLoader: (_) async => <String>['', '', ''],
      ocrRunner: weakRunner,
    );
    expect(weak.ok, isFalse);
    expect(weak.failureShort, 'OCR не распознал');
    expect(weak.failure, contains('уверенность 20%'));

    Future<OcrPdfResult> missingRunner(
      String path, {
      required int maxPages,
      OcrProgressCallback? onProgress,
      bool Function()? isCancelled,
    }) async =>
        throw MissingPluginException('no plugin');
    final missing = await extractPdfDocument(
      '/tmp/scan.pdf',
      pagesLoader: (_) async => <String>['', ''],
      ocrRunner: missingRunner,
    );
    expect(missing.ok, isFalse);
    expect(missing.failureShort, 'скан без текста');
    expect(missing.failure, contains('2 стр.'));
  });

  testWidgets('L29-TILE: прогресс OCR и плитка готового скана',
      (tester) async {
    final processing = AttachmentDraft(
      file: File('/tmp/scan.pdf'),
      status: AttachmentStatus.processing,
    )..processingLabel = 'OCR: страница 3 из 12';
    final done = AttachmentDraft(
      file: File('/tmp/dogovor-scan.pdf'),
      status: AttachmentStatus.ready,
      documentExtraction: DocumentExtraction.ok(
        ExtractedDocument(
          kind: DocumentKind.pdf,
          totalUnits: 12,
          unitName: 'страниц',
          isOcr: true,
          ocrConfidence: 0.9,
          sections: <DocumentSection>[
            for (var i = 1; i <= 12; i++)
              DocumentSection('Страница $i', 'текст страницы $i'),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentStrip(
            attachments: <AttachmentDraft>[processing, done],
            onRemove: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('OCR: страница 3 из 12'), findsOneWidget);
    expect(find.text('скан, OCR, 12 стр.'), findsOneWidget);
  });
}
