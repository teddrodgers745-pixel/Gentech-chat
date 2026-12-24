// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:gentech_ocr/gentech_ocr.dart';
import 'package:read_pdf_text/read_pdf_text.dart';

/// L28-documents: локальное извлечение текста из документов на телефоне.
///
/// PDF читается плагином read_pdf_text (MIT; Android — PDFBox-Android,
/// настоящий текстовый слой постранично, кириллица через ToUnicode).
/// DOCX/XLSX/PPTX — zip+XML, парсятся здесь поверх archive (MIT):
/// файл никуда не отправляется, платных вызовов нет. Syncfusion не взят
/// сознательно: коммерческая лицензия с ловушками для публичного релиза.
///
/// Границы честные: скан-PDF без текстового слоя уходит в локальный
/// OCR (PaddleOCR PP-OCRv5 eslav на устройстве, пакет gentech_ocr;
/// ML Kit кириллицу не читает) с пометкой и уверенностью, формулы XLSX
/// берутся кэшированными значениями из файла, колонтитулы DOCX не
/// включаются, сноски включаются отдельным разделом.
enum DocumentKind { pdf, docx, xlsx, pptx }

/// Предел размера документа (картинки/аудио — прежние 8 МБ).
const int kDocumentMaxBytes = 25 * 1024 * 1024;

/// Сколько символов одного документа уходит модели максимум.
const int kDocumentPerFileChars = 100000;

/// Суммарный бюджет символов документов в одном сообщении.
const int kDocumentTotalChars = 200000;

// Zip-bomb защита: заявленные размеры проверяются до распаковки,
// фактический размер записи — после.
const int _kZipMaxEntries = 3000;
const int _kZipMaxTotalUncompressed = 96 * 1024 * 1024;
const int _kZipMaxEntryBytes = 32 * 1024 * 1024;

DocumentKind? documentKindForName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  switch (name.substring(dot + 1).toLowerCase()) {
    case 'pdf':
      return DocumentKind.pdf;
    case 'docx':
      return DocumentKind.docx;
    case 'xlsx':
      return DocumentKind.xlsx;
    case 'pptx':
      return DocumentKind.pptx;
    default:
      return null;
  }
}

bool isDocumentName(String name) => documentKindForName(name) != null;

String documentKindLabel(DocumentKind kind) {
  switch (kind) {
    case DocumentKind.pdf:
      return 'PDF';
    case DocumentKind.docx:
      return 'DOCX';
    case DocumentKind.xlsx:
      return 'XLSX';
    case DocumentKind.pptx:
      return 'PPTX';
  }
}

/// Раздел документа: страница PDF, лист XLSX, слайд PPTX, тело DOCX.
class DocumentSection {
  final String label;
  final String text;
  const DocumentSection(this.label, this.text);
}

class ExtractedDocument {
  final DocumentKind kind;
  final List<DocumentSection> sections;

  /// Всего единиц в файле: страниц/листов/слайдов (для DOCX — 1).
  final int totalUnits;

  /// «страниц» / «листов» / «слайдов» / '' для DOCX.
  final String unitName;

  /// L29-ocr: текст получен локальным OCR скана, а не текстовым слоем.
  final bool isOcr;

  /// Средняя уверенность OCR 0..1 (null — не OCR).
  final double? ocrConfidence;

  const ExtractedDocument({
    required this.kind,
    required this.sections,
    required this.totalUnits,
    required this.unitName,
    this.isOcr = false,
    this.ocrConfidence,
  });

  /// Сколько единиц реально прочитано (OCR режется лимитом страниц:
  /// разделов меньше, чем страниц в файле).
  int get readUnits => isOcr ? sections.length : totalUnits;

  int get charCount =>
      sections.fold<int>(0, (sum, s) => sum + s.text.length);

  /// Короткая подпись для плитки вложения.
  String get tileLabel {
    switch (kind) {
      case DocumentKind.pdf:
        return isOcr ? 'скан, OCR, $readUnits стр.' : '$totalUnits стр.';
      case DocumentKind.xlsx:
        return '$totalUnits ${_plural(totalUnits, 'лист', 'листа', 'листов')}';
      case DocumentKind.pptx:
        return '$totalUnits ${_plural(totalUnits, 'слайд', 'слайда', 'слайдов')}';
      case DocumentKind.docx:
        return 'прочитано';
    }
  }

  /// Полное описание покрытия для снека и записки модели.
  String get summaryLabel {
    final chars = _thousands(charCount);
    if (isOcr) {
      final conf = ocrConfidence == null
          ? ''
          : ', средняя уверенность ${(ocrConfidence! * 100).round()}%';
      return 'скан, локальный OCR: распознано страниц $readUnits '
          'из $totalUnits$conf, $chars симв.';
    }
    if (unitName.isEmpty) return 'прочитано, $chars симв.';
    return 'прочитано $unitName: $totalUnits из $totalUnits, $chars симв.';
  }
}

String _plural(int n, String one, String few, String many) {
  final mod10 = n % 10;
  final mod100 = n % 100;
  if (mod10 == 1 && mod100 != 11) return one;
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) return few;
  return many;
}

String _thousands(int n) {
  final s = n.toString();
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(' ');
    out.write(s[i]);
  }
  return out.toString();
}

/// Результат извлечения: либо документ, либо честная причина отказа.
class DocumentExtraction {
  final ExtractedDocument? document;

  /// Причина для пользователя и модели («скан без текстового слоя»…).
  final String? failure;

  /// Короткая причина для плитки (одна строка).
  final String? failureShort;

  const DocumentExtraction.ok(ExtractedDocument doc)
      : document = doc,
        failure = null,
        failureShort = null;

  const DocumentExtraction.failed(String reason, String short)
      : document = null,
        failure = reason,
        failureShort = short;

  bool get ok => document != null;
}

/// Блок документа для запроса модели с точным покрытием и обрезкой.
class FormattedDocument {
  final String text;
  final int includedChars;
  final int omittedChars;
  const FormattedDocument(this.text, this.includedChars, this.omittedChars);
}

/// Собирает блок файла для модели в пределах [budget] символов текста
/// разделов. Разделы включаются целиком, пока влезают; если не влезает
/// даже первый — режется по символам. Обрезка помечается явно: сколько
/// символов не вошло и что выводы по обрезанной части делать нельзя.
FormattedDocument formatDocumentForModel(
  String name,
  ExtractedDocument doc,
  int budget,
) {
  final total = doc.charCount;
  final included = <DocumentSection>[];
  var used = 0;
  String? cutText;
  for (final section in doc.sections) {
    if (used + section.text.length <= budget) {
      included.add(section);
      used += section.text.length;
    } else {
      if (included.isEmpty && budget > 0) {
        cutText = section.text.substring(0, budget);
        included.add(DocumentSection(section.label, cutText));
        used = budget;
      }
      break;
    }
  }
  final omitted = total - used;
  final kind = documentKindLabel(doc.kind);
  final String coverage;
  if (doc.unitName.isEmpty) {
    coverage = omitted == 0
        ? '$kind, прочитано полностью, ${_thousands(total)} симв.'
        : '$kind, прочитано частично: вошло ${_thousands(used)} '
            'из ${_thousands(total)} симв.';
  } else if (doc.isOcr) {
    coverage = '$kind-скан, распознано OCR страниц: '
        '${included.length} из ${doc.totalUnits}, '
        'символов вошло ${_thousands(used)} из ${_thousands(total)}';
  } else {
    coverage = '$kind, прочитано ${doc.unitName}: '
        '${included.length} из ${doc.totalUnits}, '
        'символов вошло ${_thousands(used)} из ${_thousands(total)}';
  }
  final out = StringBuffer()
    ..writeln('=== Файл: $name ($coverage) ===');
  if (doc.isOcr) {
    final conf = doc.ocrConfidence == null
        ? ''
        : ' Средняя уверенность распознавания '
            '${(doc.ocrConfidence! * 100).round()}%.';
    out.writeln('(текст получен локальным OCR со скана, текстового слоя '
        'в файле нет.$conf Возможны ошибки распознавания, особенно в '
        'цифрах, таблицах, печатях и рукописном тексте: критичные '
        'значения сверяй с пользователем и не считай OCR-текст точной '
        'копией документа)');
    if (doc.readUnits < doc.totalUnits) {
      out.writeln('(OCR ограничен первыми ${doc.readUnits} страницами '
          'из ${doc.totalUnits}: остальные страницы не распознавались '
          'и тебе недоступны, выводы по ним делать нельзя)');
    }
  }
  for (final section in included) {
    if (section.label.isNotEmpty) out.writeln('[${section.label}]');
    out.writeln(section.text);
  }
  if (omitted > 0) {
    out.writeln('(обрезано по лимиту: не вошло ещё '
        '${_thousands(omitted)} симв. из ${_thousands(total)}; '
        'содержимое обрезанной части тебе недоступно, выводы по ней '
        'делать нельзя — если она нужна, попроси пользователя прислать '
        'файл частями)');
  }
  out.write('=== Конец файла: $name ===');
  return FormattedDocument(out.toString(), used, omitted);
}

// ---------------------------------------------------------------------------
// PDF: постраничный текст через плагин (PDFBox на Android).
// ---------------------------------------------------------------------------

/// Лимит страниц локального OCR на один скан-документ.
const int kOcrMaxPages = 30;

/// Ниже этой средней уверенности OCR-текст не отдаём как «прочитано»:
/// это скорее шум печатей и рамок, чем документ.
const double kOcrMinConfidence = 0.4;

/// Запуск OCR; подменяется в тестах фейком.
typedef PdfOcrRunner = Future<OcrPdfResult> Function(
  String path, {
  required int maxPages,
  OcrProgressCallback? onProgress,
  bool Function()? isCancelled,
});

Future<OcrPdfResult> _defaultOcrRunner(
  String path, {
  required int maxPages,
  OcrProgressCallback? onProgress,
  bool Function()? isCancelled,
}) =>
    GentechOcr.ocrPdf(
      path,
      maxPages: maxPages,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );

/// Читает PDF постранично. [pagesLoader] подменяется в тестах; по
/// умолчанию — канал плагина read_pdf_text. Пароль от повреждения
/// отличаем по маркеру /Encrypt в файле: плагин отдаёт общую ошибку.
/// Текстовый слой отсутствует или почти пуст (в среднем меньше 20
/// символов на страницу — штамп/номер поверх скана) — документ уходит
/// в локальный OCR (L29); PDF с нормальным слоем OCR не трогает,
/// парольный и битый в OCR не уходят.
Future<DocumentExtraction> extractPdfDocument(
  String path, {
  Future<List<String>> Function(String path)? pagesLoader,
  Duration timeout = const Duration(seconds: 90),
  PdfOcrRunner? ocrRunner,
  OcrProgressCallback? onOcrProgress,
  bool Function()? isOcrCancelled,
}) async {
  final loader = pagesLoader ?? ReadPdfText.getPDFtextPaginated;
  final List<String> pages;
  try {
    pages = await loader(path).timeout(timeout);
  } on TimeoutException {
    return const DocumentExtraction.failed(
      'чтение PDF заняло слишком долго и было прервано',
      'слишком долго',
    );
  } on PlatformException {
    if (await _pdfLooksEncrypted(path)) {
      return const DocumentExtraction.failed(
        'PDF защищён паролем, текст недоступен',
        'пароль',
      );
    }
    return const DocumentExtraction.failed(
      'PDF повреждён или не поддерживается, текст недоступен',
      'повреждён',
    );
  } catch (_) {
    return const DocumentExtraction.failed(
      'PDF не удалось прочитать, текст недоступен',
      'повреждён',
    );
  }
  final sections = <DocumentSection>[
    for (var i = 0; i < pages.length; i++)
      DocumentSection('Страница ${i + 1}', pages[i].trim()),
  ];
  final chars = sections.fold<int>(0, (sum, s) => sum + s.text.length);
  if (pages.isEmpty) {
    return const DocumentExtraction.failed(
      'в PDF нет страниц, текст недоступен',
      'повреждён',
    );
  }
  if (chars < pages.length * 20) {
    return _ocrScanPdf(
      path,
      pageCount: pages.length,
      runner: ocrRunner ?? _defaultOcrRunner,
      onProgress: onOcrProgress,
      isCancelled: isOcrCancelled,
    );
  }
  return DocumentExtraction.ok(
    ExtractedDocument(
      kind: DocumentKind.pdf,
      sections: sections,
      totalUnits: pages.length,
      unitName: 'страниц',
    ),
  );
}

/// L29-ocr: скан без текстового слоя распознаётся локально
/// (PaddleOCR PP-OCRv5 eslav на устройстве). Пустой или совсем
/// неуверенный результат — честный отказ, а не пустое «прочитано»;
/// недоступный плагин (VM, не Android) — прежний отказ про скан.
Future<DocumentExtraction> _ocrScanPdf(
  String path, {
  required int pageCount,
  required PdfOcrRunner runner,
  OcrProgressCallback? onProgress,
  bool Function()? isCancelled,
}) async {
  final OcrPdfResult result;
  try {
    result = await runner(
      path,
      maxPages: kOcrMaxPages,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  } on MissingPluginException {
    return DocumentExtraction.failed(
      'в PDF нет текстового слоя ($pageCount стр.) — похоже на скан; '
      'локальный OCR на этом устройстве недоступен',
      'скан без текста',
    );
  } on PlatformException catch (e) {
    return DocumentExtraction.failed(
      'в PDF нет текстового слоя ($pageCount стр.) — похоже на скан; '
      'локальный OCR не сработал (${e.code}), текст недоступен',
      'скан без текста',
    );
  } catch (_) {
    return DocumentExtraction.failed(
      'в PDF нет текстового слоя ($pageCount стр.) — похоже на скан; '
      'локальный OCR не сработал, текст недоступен',
      'скан без текста',
    );
  }
  if (result.cancelled) {
    return const DocumentExtraction.failed(
      'OCR скана отменён, текст недоступен',
      'OCR отменён',
    );
  }
  if (result.charCount == 0 || result.confidence < kOcrMinConfidence) {
    final conf = (result.confidence * 100).round();
    return DocumentExtraction.failed(
      'в PDF нет текстового слоя ($pageCount стр.), локальный OCR не '
      'смог уверенно распознать текст (средняя уверенность $conf%): '
      'скан слишком плохой, повёрнут или это не текст; содержимое '
      'файла недоступно',
      'OCR не распознал',
    );
  }
  return DocumentExtraction.ok(
    ExtractedDocument(
      kind: DocumentKind.pdf,
      sections: <DocumentSection>[
        for (final page in result.pages)
          DocumentSection('Страница ${page.pageNumber}', page.text.trim()),
      ],
      totalUnits: result.totalPages,
      unitName: 'страниц',
      isOcr: true,
      ocrConfidence: result.confidence,
    ),
  );
}

Future<bool> _pdfLooksEncrypted(String path) async {
  try {
    final bytes = await File(path).readAsBytes();
    // Словарь шифрования лежит в трейлере; ищем маркер по всему файлу
    // (размер уже ограничен kDocumentMaxBytes на этапе вложения).
    return latin1.decode(bytes, allowInvalid: true).contains('/Encrypt');
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------------------------
// DOCX / XLSX / PPTX: zip + XML.
// ---------------------------------------------------------------------------

/// Синхронное извлечение zip-документа; вызывать в изоляте.
/// Битый/парольный/раздутый архив — честный отказ, не исключение.
DocumentExtraction extractZipDocument(DocumentKind kind, List<int> bytes) {
  try {
    final zip = _ZipEntries.open(bytes);
    switch (kind) {
      case DocumentKind.docx:
        return _extractDocx(zip);
      case DocumentKind.xlsx:
        return _extractXlsx(zip);
      case DocumentKind.pptx:
        return _extractPptx(zip);
      case DocumentKind.pdf:
        return const DocumentExtraction.failed(
          'PDF читается другим путём',
          'повреждён',
        );
    }
  } on _DocumentProblem catch (e) {
    return DocumentExtraction.failed(e.reason, e.short);
  } catch (e) {
    if (e.toString().toLowerCase().contains('password')) {
      return const DocumentExtraction.failed(
        'файл защищён паролем, текст недоступен',
        'пароль',
      );
    }
    return const DocumentExtraction.failed(
      'файл повреждён или не является документом этого формата, '
      'текст недоступен',
      'повреждён',
    );
  }
}

class _DocumentProblem implements Exception {
  final String reason;
  final String short;
  const _DocumentProblem(this.reason, this.short);
}

/// Доступ к записям zip с проверкой лимитов до распаковки.
class _ZipEntries {
  final Map<String, ArchiveFile> _byName;

  _ZipEntries._(this._byName);

  factory _ZipEntries.open(List<int> bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = archive.files.where((f) => !f.name.endsWith('/')).toList();
    if (files.length > _kZipMaxEntries) {
      throw const _DocumentProblem(
        'в архиве документа слишком много записей, чтение отклонено',
        'слишком большой',
      );
    }
    var total = 0;
    final byName = <String, ArchiveFile>{};
    for (final f in files) {
      total += f.size;
      if (total > _kZipMaxTotalUncompressed) {
        throw const _DocumentProblem(
          'распакованный объём документа слишком большой, чтение отклонено',
          'слишком большой',
        );
      }
      byName[f.name.replaceAll('\\', '/')] = f;
    }
    return _ZipEntries._(byName);
  }

  bool has(String name) => _byName.containsKey(name);

  List<String> get names => _byName.keys.toList();

  /// Текст записи как UTF-8 XML; null — записи нет.
  String? xmlText(String name) {
    final file = _byName[name];
    if (file == null) return null;
    if (file.size > _kZipMaxEntryBytes) {
      throw const _DocumentProblem(
        'внутренняя часть документа слишком большая, чтение отклонено',
        'слишком большой',
      );
    }
    final content = file.content;
    if (content.length > _kZipMaxEntryBytes) {
      throw const _DocumentProblem(
        'внутренняя часть документа слишком большая, чтение отклонено',
        'слишком большой',
      );
    }
    return utf8.decode(content, allowMalformed: true);
  }

  _XmlNode? xml(String name) {
    final text = xmlText(name);
    if (text == null) return null;
    return _XmlNode.parse(text);
  }
}

// --- DOCX -------------------------------------------------------------------

DocumentExtraction _extractDocx(_ZipEntries zip) {
  final root = zip.xml('word/document.xml');
  if (root == null) {
    throw const _DocumentProblem(
      'в файле нет word/document.xml — это не DOCX, текст недоступен',
      'повреждён',
    );
  }
  final body = root.firstDescendant('body') ?? root;
  final lines = <String>[];
  _docxBlocks(body, lines);
  final sections = <DocumentSection>[
    DocumentSection('', lines.where((l) => l.trim().isNotEmpty).join('\n')),
  ];
  // Сноски — отдельным разделом; колонтитулы сознательно не включаем
  // (повторяются на каждой странице и только шумят в контексте).
  for (final entry in const <String, String>{
    'word/footnotes.xml': 'Сноски',
    'word/endnotes.xml': 'Концевые сноски',
  }.entries) {
    final notes = zip.xml(entry.key);
    if (notes == null) continue;
    final noteLines = <String>[];
    for (final note in notes.childrenNamed(
      entry.key.contains('endnotes') ? 'endnote' : 'footnote',
    )) {
      final id = int.tryParse(note.attrs['id'] ?? '') ?? 0;
      if (id <= 0) continue; // служебные separator/continuation
      final text = _docxParagraphsText(note);
      if (text.trim().isNotEmpty) noteLines.add(text.trim());
    }
    if (noteLines.isNotEmpty) {
      sections.add(DocumentSection(entry.value, noteLines.join('\n')));
    }
  }
  if (sections.first.text.trim().isEmpty && sections.length == 1) {
    return const DocumentExtraction.failed(
      'в DOCX не нашлось текста (возможно, только картинки)',
      'нет текста',
    );
  }
  return DocumentExtraction.ok(
    ExtractedDocument(
      kind: DocumentKind.docx,
      sections: sections,
      totalUnits: 1,
      unitName: '',
    ),
  );
}

/// Блоки тела документа по порядку: абзацы и таблицы.
void _docxBlocks(_XmlNode node, List<String> lines) {
  for (final child in node.elementChildren) {
    switch (child.name) {
      case 'p':
        final text = _docxParagraphText(child);
        if (text.trim().isNotEmpty) lines.add(text);
      case 'tbl':
        lines.addAll(_docxTableLines(child));
      case 'sdt':
        final content = child.firstDescendant('sdtContent');
        if (content != null) _docxBlocks(content, lines);
      default:
        break;
    }
  }
}

String _docxParagraphsText(_XmlNode node) {
  final lines = <String>[];
  _docxBlocks(node, lines);
  return lines.join('\n');
}

/// Текст абзаца: w:t по порядку, w:tab и w:br сохраняются.
/// instrText (коды полей) и delText (удалённые правки) не берём —
/// это не видимый текст документа.
String _docxParagraphText(_XmlNode p) {
  final out = StringBuffer();
  void walk(_XmlNode node) {
    for (final child in node.children) {
      if (child is _XmlNode) {
        switch (child.name) {
          case 't':
            out.write(child.textContent);
          case 'tab':
            out.write('\t');
          case 'br':
          case 'cr':
            out.write('\n');
          case 'instrText':
          case 'delText':
          case 'del':
            break;
          default:
            walk(child);
        }
      }
    }
  }

  walk(p);
  return out.toString();
}

List<String> _docxTableLines(_XmlNode tbl) {
  final lines = <String>[];
  for (final tr in tbl.childrenNamed('tr')) {
    final cells = <String>[];
    for (final tc in tr.childrenNamed('tc')) {
      final cellLines = <String>[];
      _docxBlocks(tc, cellLines);
      cells.add(
        cellLines
            .map((l) => l.replaceAll('\n', ' ').trim())
            .where((l) => l.isNotEmpty)
            .join(' / '),
      );
    }
    if (cells.any((c) => c.isNotEmpty)) lines.add(cells.join(' | '));
  }
  return lines;
}

// --- XLSX -------------------------------------------------------------------

DocumentExtraction _extractXlsx(_ZipEntries zip) {
  final workbook = zip.xml('xl/workbook.xml');
  if (workbook == null) {
    throw const _DocumentProblem(
      'в файле нет xl/workbook.xml — это не XLSX, текст недоступен',
      'повреждён',
    );
  }
  final rels = <String, String>{};
  final relsRoot = zip.xml('xl/_rels/workbook.xml.rels');
  if (relsRoot != null) {
    for (final rel in relsRoot.descendantsNamed('Relationship')) {
      final id = rel.attrs['Id'];
      final target = rel.attrs['Target'];
      if (id != null && target != null) rels[id] = target;
    }
  }
  final shared = _xlsxSharedStrings(zip);
  final dateStyles = _xlsxDateStyles(zip);

  final sheetsNode = workbook.firstDescendant('sheets');
  final sheetNodes = (sheetsNode?.childrenNamed('sheet') ??
          workbook.descendantsNamed('sheet'))
      .toList();
  if (sheetNodes.isEmpty) {
    return const DocumentExtraction.failed(
      'в XLSX не нашлось листов',
      'нет текста',
    );
  }
  final sections = <DocumentSection>[];
  for (var i = 0; i < sheetNodes.length; i++) {
    final sheet = sheetNodes[i];
    final name = sheet.attrs['name'] ?? 'Лист ${i + 1}';
    final rid = sheet.attrs['id'];
    var target = rid != null ? rels[rid] : null;
    target ??= 'worksheets/sheet${i + 1}.xml';
    final path = target.startsWith('/')
        ? target.substring(1)
        : (target.startsWith('xl/') ? target : 'xl/$target');
    final sheetRoot = zip.xml(path.replaceAll('xl/xl/', 'xl/'));
    final text = sheetRoot == null
        ? '(лист не удалось прочитать)'
        : _xlsxSheetText(sheetRoot, shared, dateStyles);
    sections.add(DocumentSection('Лист «$name»', text));
  }
  final chars = sections.fold<int>(0, (sum, s) => sum + s.text.length);
  if (chars == 0) {
    return const DocumentExtraction.failed(
      'в XLSX не нашлось значений (листы пустые)',
      'нет текста',
    );
  }
  return DocumentExtraction.ok(
    ExtractedDocument(
      kind: DocumentKind.xlsx,
      sections: sections,
      totalUnits: sections.length,
      unitName: 'листов',
    ),
  );
}

List<String> _xlsxSharedStrings(_ZipEntries zip) {
  final root = zip.xml('xl/sharedStrings.xml');
  if (root == null) return const <String>[];
  return <String>[
    for (final si in root.childrenNamed('si')) _richText(si),
  ];
}

/// Текст rich-text узла: все t по порядку, фонетические подсказки
/// (rPh) пропускаются — это не содержимое ячейки/сноски.
String _richText(_XmlNode node) {
  final out = StringBuffer();
  void walk(_XmlNode n) {
    for (final child in n.children) {
      if (child is _XmlNode) {
        if (child.name == 't') {
          out.write(child.textContent);
        } else if (child.name != 'rPh') {
          walk(child);
        }
      }
    }
  }

  walk(node);
  return out.toString();
}

/// Индексы стилей ячеек, чей числовой формат — дата/время.
Set<int> _xlsxDateStyles(_ZipEntries zip) {
  final root = zip.xml('xl/styles.xml');
  if (root == null) return const <int>{};
  const builtinDateIds = <int>{
    14, 15, 16, 17, 18, 19, 20, 21, 22, 27, 28, 29, 30, 31, 32, 33, 34,
    35, 36, 45, 46, 47, 50, 57,
  };
  final custom = <int, String>{};
  final numFmts = root.firstDescendant('numFmts');
  if (numFmts != null) {
    for (final fmt in numFmts.childrenNamed('numFmt')) {
      final id = int.tryParse(fmt.attrs['numFmtId'] ?? '');
      final code = fmt.attrs['formatCode'];
      if (id != null && code != null) custom[id] = code;
    }
  }
  bool isDateFormat(int id) {
    if (builtinDateIds.contains(id)) return true;
    final code = custom[id];
    if (code == null) return false;
    // Убираем литералы в кавычках и [$-...] локали, остальное —
    // признаки даты: y/d и m рядом с разделителями даты.
    final cleaned = code
        .replaceAll(RegExp(r'"[^"]*"'), '')
        .replaceAll(RegExp(r'\[[^\]]*\]'), '')
        .toLowerCase();
    return cleaned.contains('y') ||
        cleaned.contains('d') ||
        (cleaned.contains('m') &&
            (cleaned.contains('/') || cleaned.contains('-') ||
                cleaned.contains('.') || cleaned.contains(':')));
  }

  final result = <int>{};
  final cellXfs = root.firstDescendant('cellXfs');
  if (cellXfs != null) {
    final xfs = cellXfs.childrenNamed('xf').toList();
    for (var i = 0; i < xfs.length; i++) {
      final id = int.tryParse(xfs[i].attrs['numFmtId'] ?? '') ?? 0;
      if (isDateFormat(id)) result.add(i);
    }
  }
  return result;
}

String _xlsxSheetText(
  _XmlNode root,
  List<String> shared,
  Set<int> dateStyles,
) {
  final sheetData = root.firstDescendant('sheetData');
  if (sheetData == null) return '';
  final lines = <String>[];
  for (final row in sheetData.childrenNamed('row')) {
    final cells = <int, String>{};
    var maxCol = -1;
    var nextCol = 0;
    for (final c in row.childrenNamed('c')) {
      final ref = c.attrs['r'] ?? '';
      final col = _columnIndex(ref) ?? nextCol;
      nextCol = col + 1;
      final value = _xlsxCellValue(c, shared, dateStyles);
      cells[col] = value;
      if (value.isNotEmpty && col > maxCol) maxCol = col;
    }
    if (maxCol < 0) continue;
    lines.add(
      <String>[for (var i = 0; i <= maxCol; i++) cells[i] ?? ''].join(' | '),
    );
  }
  return lines.join('\n');
}

/// Значение ячейки. Формулы не вычисляются: берётся кэшированное
/// значение <v>, которое Excel/LibreOffice записали в файл.
String _xlsxCellValue(
  _XmlNode c,
  List<String> shared,
  Set<int> dateStyles,
) {
  final type = c.attrs['t'] ?? 'n';
  final v = c.firstChild('v')?.textContent.trim() ?? '';
  switch (type) {
    case 's':
      final idx = int.tryParse(v);
      return (idx != null && idx >= 0 && idx < shared.length)
          ? shared[idx]
          : '';
    case 'inlineStr':
      final isNode = c.firstChild('is');
      return isNode == null ? '' : _richText(isNode);
    case 'str':
    case 'e':
      return v;
    case 'b':
      return v == '1' ? 'TRUE' : 'FALSE';
    default:
      if (v.isEmpty) return '';
      final styleIdx = int.tryParse(c.attrs['s'] ?? '');
      final num = double.tryParse(v);
      if (num != null && styleIdx != null && dateStyles.contains(styleIdx)) {
        return _excelSerialToDate(num);
      }
      if (num != null &&
          num == num.truncateToDouble() &&
          num.abs() < 1e15) {
        return num.toInt().toString();
      }
      return v;
  }
}

int? _columnIndex(String ref) {
  var col = 0;
  var seen = false;
  for (final unit in ref.codeUnits) {
    if (unit >= 65 && unit <= 90) {
      col = col * 26 + (unit - 64);
      seen = true;
    } else if (unit >= 97 && unit <= 122) {
      col = col * 26 + (unit - 96);
      seen = true;
    } else {
      break;
    }
  }
  return seen ? col - 1 : null;
}

/// Серийная дата Excel (база 1899-12-30 корректна после 1900-03-01).
String _excelSerialToDate(double serial) {
  final days = serial.floor();
  final fraction = serial - days;
  final date = DateTime.utc(1899, 12, 30).add(Duration(days: days));
  final base = '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
  if (fraction <= 0) return base;
  final minutes = (fraction * 24 * 60).round();
  final hh = (minutes ~/ 60).toString().padLeft(2, '0');
  final mm = (minutes % 60).toString().padLeft(2, '0');
  return '$base $hh:$mm';
}

// --- PPTX -------------------------------------------------------------------

DocumentExtraction _extractPptx(_ZipEntries zip) {
  final slidePattern = RegExp(r'^ppt/slides/slide(\d+)\.xml$');
  final slides = <int, String>{};
  for (final name in zip.names) {
    final match = slidePattern.firstMatch(name);
    if (match != null) slides[int.parse(match.group(1)!)] = name;
  }
  if (slides.isEmpty) {
    throw const _DocumentProblem(
      'в файле нет слайдов ppt/slides — это не PPTX, текст недоступен',
      'повреждён',
    );
  }
  final numbers = slides.keys.toList()..sort();
  final sections = <DocumentSection>[];
  for (var i = 0; i < numbers.length; i++) {
    final n = numbers[i];
    final root = zip.xml(slides[n]!);
    final lines = <String>[];
    if (root != null) _pptxBlocks(root, lines, inTable: false);
    final notes = zip.xml('ppt/notesSlides/notesSlide$n.xml');
    if (notes != null) {
      final noteLines = <String>[];
      _pptxBlocks(notes, noteLines, inTable: false);
      final noteText = noteLines
          .where((l) => l.trim().isNotEmpty && l.trim() != '$n')
          .join('\n');
      if (noteText.trim().isNotEmpty) {
        lines.add('Заметки докладчика: $noteText');
      }
    }
    sections.add(
      DocumentSection(
        'Слайд ${i + 1}',
        lines.where((l) => l.trim().isNotEmpty).join('\n'),
      ),
    );
  }
  final chars = sections.fold<int>(0, (sum, s) => sum + s.text.length);
  if (chars == 0) {
    return const DocumentExtraction.failed(
      'в PPTX не нашлось текста (возможно, только картинки)',
      'нет текста',
    );
  }
  return DocumentExtraction.ok(
    ExtractedDocument(
      kind: DocumentKind.pptx,
      sections: sections,
      totalUnits: sections.length,
      unitName: 'слайдов',
    ),
  );
}

void _pptxBlocks(_XmlNode node, List<String> lines, {required bool inTable}) {
  for (final child in node.elementChildren) {
    if (child.name == 'tbl') {
      for (final tr in child.childrenNamed('tr')) {
        final cells = <String>[];
        for (final tc in tr.childrenNamed('tc')) {
          final cellLines = <String>[];
          _pptxBlocks(tc, cellLines, inTable: true);
          cells.add(cellLines.join(' / '));
        }
        if (cells.any((c) => c.trim().isNotEmpty)) {
          lines.add(cells.join(' | '));
        }
      }
    } else if (child.name == 'p') {
      final text = _pptxParagraphText(child);
      if (text.trim().isNotEmpty) lines.add(text.trim());
    } else {
      _pptxBlocks(child, lines, inTable: inTable);
    }
  }
}

String _pptxParagraphText(_XmlNode p) {
  final out = StringBuffer();
  void walk(_XmlNode node) {
    for (final child in node.children) {
      if (child is _XmlNode) {
        if (child.name == 't') {
          out.write(child.textContent);
        } else if (child.name == 'br') {
          out.write('\n');
        } else {
          walk(child);
        }
      }
    }
  }

  walk(p);
  return out.toString();
}

// ---------------------------------------------------------------------------
// Мини-DOM для XML внутри zip-документов. Имена — локальные, без префиксов
// пространств имён (w:p -> p, r:id -> id): для OOXML этого достаточно,
// а парсер остаётся маленьким и тестируемым. Лимиты глубины и числа
// узлов защищают от патологических файлов.
// ---------------------------------------------------------------------------

class _XmlNode {
  final String name;
  final Map<String, String> attrs;

  /// Дети: _XmlNode и String (текст).
  final List<Object> children;

  _XmlNode(this.name, this.attrs, this.children);

  Iterable<_XmlNode> get elementChildren =>
      children.whereType<_XmlNode>();

  Iterable<_XmlNode> childrenNamed(String name) =>
      elementChildren.where((c) => c.name == name);

  _XmlNode? firstChild(String name) {
    for (final child in elementChildren) {
      if (child.name == name) return child;
    }
    return null;
  }

  Iterable<_XmlNode> descendantsNamed(String name) sync* {
    for (final child in elementChildren) {
      if (child.name == name) yield child;
      yield* child.descendantsNamed(name);
    }
  }

  _XmlNode? firstDescendant(String name) {
    for (final node in descendantsNamed(name)) {
      return node;
    }
    return null;
  }

  String get textContent {
    final out = StringBuffer();
    for (final child in children) {
      if (child is String) {
        out.write(child);
      } else if (child is _XmlNode) {
        out.write(child.textContent);
      }
    }
    return out.toString();
  }

  static _XmlNode parse(String xml) {
    final root = _XmlNode('#root', const <String, String>{}, <Object>[]);
    final stack = <_XmlNode>[root];
    var nodeCount = 0;
    var i = 0;
    final len = xml.length;
    while (i < len) {
      final lt = xml.indexOf('<', i);
      if (lt < 0) {
        _addText(stack.last, xml.substring(i));
        break;
      }
      if (lt > i) _addText(stack.last, xml.substring(i, lt));
      if (xml.startsWith('<!--', lt)) {
        final end = xml.indexOf('-->', lt + 4);
        i = end < 0 ? len : end + 3;
        continue;
      }
      if (xml.startsWith('<![CDATA[', lt)) {
        final end = xml.indexOf(']]>', lt + 9);
        final text = end < 0 ? xml.substring(lt + 9) : xml.substring(lt + 9, end);
        stack.last.children.add(text);
        i = end < 0 ? len : end + 3;
        continue;
      }
      if (xml.startsWith('<?', lt) || xml.startsWith('<!', lt)) {
        final end = xml.indexOf('>', lt + 2);
        i = end < 0 ? len : end + 1;
        continue;
      }
      final gt = _tagEnd(xml, lt);
      if (gt < 0) break;
      var inside = xml.substring(lt + 1, gt).trim();
      i = gt + 1;
      if (inside.startsWith('/')) {
        // Закрывающий тег: поднимаемся до совпадающего имени.
        final name = _localName(inside.substring(1).trim());
        while (stack.length > 1 && stack.last.name != name) {
          stack.removeLast();
        }
        if (stack.length > 1) stack.removeLast();
        continue;
      }
      final selfClosing = inside.endsWith('/');
      if (selfClosing) inside = inside.substring(0, inside.length - 1).trim();
      final spaceAt = inside.indexOf(RegExp(r'\s'));
      final rawName = spaceAt < 0 ? inside : inside.substring(0, spaceAt);
      final attrText = spaceAt < 0 ? '' : inside.substring(spaceAt + 1);
      final node = _XmlNode(
        _localName(rawName),
        _parseAttrs(attrText),
        <Object>[],
      );
      if (++nodeCount > 1500000 || stack.length > 200) {
        throw const _DocumentProblem(
          'структура документа слишком сложная, чтение отклонено',
          'слишком большой',
        );
      }
      stack.last.children.add(node);
      if (!selfClosing) stack.add(node);
    }
    final elements = root.elementChildren.toList();
    return elements.length == 1 ? elements.first : root;
  }

  static void _addText(_XmlNode parent, String raw) {
    if (raw.isEmpty) return;
    parent.children.add(_decodeEntities(raw));
  }

  /// Конец тега с учётом кавычек в атрибутах.
  static int _tagEnd(String xml, int lt) {
    String? quote;
    for (var i = lt + 1; i < xml.length; i++) {
      final ch = xml[i];
      if (quote != null) {
        if (ch == quote) quote = null;
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == '>') {
        return i;
      }
    }
    return -1;
  }

  static String _localName(String raw) {
    final colon = raw.lastIndexOf(':');
    return colon >= 0 ? raw.substring(colon + 1) : raw;
  }

  static Map<String, String> _parseAttrs(String text) {
    final attrs = <String, String>{};
    final pattern = RegExp(r'''([\w:.-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''');
    for (final match in pattern.allMatches(text)) {
      final name = _localName(match.group(1)!);
      // r:id и sheetId оба важны: локальное имя id не должно затираться
      // порядком атрибутов — первое вхождение выигрывает только для
      // одинаковых локальных имён, что для OOXML безвредно.
      attrs.putIfAbsent(
        name,
        () => _decodeEntities(match.group(2) ?? match.group(3) ?? ''),
      );
    }
    return attrs;
  }

  static String _decodeEntities(String text) {
    if (!text.contains('&')) return text;
    return text.replaceAllMapped(
      RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);'),
      (match) {
        final body = match.group(1)!;
        switch (body) {
          case 'amp':
            return '&';
          case 'lt':
            return '<';
          case 'gt':
            return '>';
          case 'quot':
            return '"';
          case 'apos':
            return "'";
          default:
            final code = body.startsWith('#x')
                ? int.tryParse(body.substring(2), radix: 16)
                : int.tryParse(body.substring(1));
            return code == null ? match.group(0)! : String.fromCharCode(code);
        }
      },
    );
  }
}
