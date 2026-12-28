// L54: fallback PDF помечен и не кэшируется как Chromium,
// чистка старых внутренних файлов сообщения.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('падение печатного движка: fallback помечен', () async {
    final data = await buildGeneratedFileData(
      source: const GeneratedFileSource(
        title: 'Тест',
        text: '# Заголовок\n\nТекст документа.',
        type: CanvasDocType.markdown,
        language: '',
      ),
      requestedFormat: 'pdf',
      htmlPdfPrinter: ({required html, required title}) async =>
          throw StateError('engine down'),
    );
    expect(data.format, 'pdf');
    expect(data.isFallbackPdf, isTrue);
    expect(String.fromCharCodes(data.bytes.sublist(0, 5)), '%PDF-');
  });

  test('успешная печать: не fallback', () async {
    final fake = Uint8List.fromList(
        '%PDF-1.4\n/Type /Page\n%%EOF'.codeUnits);
    final data = await buildGeneratedFileData(
      source: const GeneratedFileSource(
        title: 'Тест',
        text: '# Заголовок\n\nТекст.',
        type: CanvasDocType.markdown,
        language: '',
      ),
      requestedFormat: 'pdf',
      htmlPdfPrinter: ({required html, required title}) async =>
          (bytes: fake, pageCount: 1),
    );
    expect(data.isFallbackPdf, isFalse);
  });

  test('чистка старых файлов сообщения, чужие не трогаются', () async {
    final dir = await Directory.systemTemp.createTemp('l54_');
    addTearDown(() => dir.delete(recursive: true));
    final old = File('${dir.path}/msg1_aaaaaaaaaaaa.pdf');
    final other = File('${dir.path}/msg2_bbbbbbbbbbbb.pdf');
    await old.writeAsBytes([1]);
    await other.writeAsBytes([2]);
    final meta = await storeGeneratedFileData(
      messageId: 'msg1',
      sourceText: 'новый текст',
      data: GeneratedFileData(
        fileName: 'doc.pdf',
        format: 'pdf',
        mimeType: 'application/pdf',
        bytes: Uint8List.fromList([3]),
      ),
      baseDirectory: dir,
    );
    expect(await old.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await File(meta.localPath).exists(), isTrue);
  });
}
