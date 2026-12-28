// Copyright (c) 2026 Minkail. All rights reserved.

// L34-file-card: локальная сборка готового файла из документа
// Canvas для карточки в чате. Содержание пишет модель, файл собирает
// приложение существующими механизмами: PDF — генератор L33
// (пакет pdf, Noto Serif с кириллицей), текстовые форматы — исходный
// текст документа. Никакого нового запроса к модели и никакой
// отправки документа наружу.
//
// Байты хранятся в приватной папке приложения
// (Documents/GenTech/generated), метаданные — на сообщении
// (GeneratedFileMeta), поэтому карточка переживает перезапуск.
// «Сохранить в Download» идёт тем же путём, что экспорт Canvas:
// MediaStore Download/GenTech, фолбэк в папку приложения, снек с
// фактическим путём показывает вызывающий код.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:gentech_downloads/gentech_downloads.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../../models/generated_file.dart';
import 'canvas_document.dart';
import 'canvas_export_save.dart';
import 'canvas_pdf.dart';
import 'document_types.dart';
import 'file_intent.dart';
import 'html_pdf_print.dart';
import 'presentation_pptx.dart';

/// Источник сборки файла: текущий документ Canvas, если он уже
/// открывался и мог быть отредактирован, иначе кандидат из текста
/// ответа. Правки в Canvas важнее исходного ответа — пересборка
/// файла берёт именно их.
class GeneratedFileSource {
  final String title;
  final String text;
  final CanvasDocType type;
  final String language;

  /// L56: стабильный id документа для очереди печати: новое
  /// задание того же документа отменяет устаревшие задания в
  /// очереди, а не ждёт за ними полную перепечатку.
  final String? id;

  /// L60: тип содержимого при создании ('' — обычный документ).
  /// Задаёт честные форматы и сборку: презентация — PPTX и
  /// альбомный PDF слайдами (L61), таблица — CSV/PDF.
  final String contentType;

  const GeneratedFileSource({
    required this.title,
    required this.text,
    required this.type,
    required this.language,
    this.id,
    this.contentType = '',
  });
}

GeneratedFileSource? resolveGeneratedFileSource({
  CanvasDocument? document,
  CanvasCandidate? candidate,
}) {
  if (document != null && document.text.trim().isNotEmpty) {
    return GeneratedFileSource(
      title: document.title,
      text: document.text,
      type: document.type,
      language: document.language,
      id: document.id,
      contentType: document.contentType,
    );
  }
  if (candidate != null && candidate.text.trim().isNotEmpty) {
    return GeneratedFileSource(
      title: candidate.title,
      text: candidate.text,
      type: candidate.type,
      language: candidate.language,
      contentType: candidate.contentType,
    );
  }
  return null;
}

/// Собранные байты файла до записи на диск.
class GeneratedFileData {
  final String fileName;
  final String format;
  final String mimeType;
  final Uint8List bytes;
  final int? pageCount;

  /// L54: PDF собран запасным генератором package:pdf, а не
  /// Chromium. Такой результат не кэшируется как полноценный и
  /// пользователю честно показывается упрощённая сборка.
  final bool isFallbackPdf;

  const GeneratedFileData({
    required this.fileName,
    required this.format,
    required this.mimeType,
    required this.bytes,
    this.pageCount,
    this.isFallbackPdf = false,
  });
}

/// L42+L44: печать HTML в PDF печатным адаптером Chromium в
/// локальном плагине. Инъекция для тестов: фейковый принтер даёт
/// байты без Android.
typedef HtmlPdfPrinter = Future<({Uint8List bytes, int? pageCount})>
    Function({required String html, required String title});

Future<({Uint8List bytes, int? pageCount})> _defaultHtmlPdfPrinter({
  required String html,
  required String title,
  String? jobGroup,
  bool landscape = false,
}) =>
    GentechDownloads.htmlToPdf(
        html: html,
        title: title,
        jobGroup: jobGroup,
        landscape: landscape);

Future<CanvasPdfFonts>? _fontsCache;

/// Шрифты PDF из ассетов, один раз на процесс (тот же набор, что
/// экспорт Canvas в L33).
Future<CanvasPdfFonts> loadCanvasPdfFonts() {
  final cached = _fontsCache;
  if (cached != null) return cached;
  final future = _loadCanvasPdfFonts();
  _fontsCache = future;
  // L47-аудит: упавшая загрузка шрифтов не должна отравлять кэш
  // на весь процесс — следующий экспорт попробует снова.
  future.then((_) {}, onError: (_) {
    if (identical(_fontsCache, future)) _fontsCache = null;
  });
  return future;
}

Future<CanvasPdfFonts> _loadCanvasPdfFonts() async {
  Future<pw.Font> load(String name) async =>
      pw.Font.ttf(await rootBundle.load('assets/fonts/$name'));
  return CanvasPdfFonts(
    regular: await load('NotoSerif-Regular.ttf'),
    bold: await load('NotoSerif-Bold.ttf'),
    italic: await load('NotoSerif-Italic.ttf'),
    mono: await load('NotoSansMono-Regular.ttf'),
  );
}

/// Число страниц из готового PDF: объекты страниц в файле пакета pdf
/// не сжаты в объектные потоки, поэтому считаются по маркерам
/// /Type /Page. Не нашлось — null, карточка число страниц просто не
/// покажет, а не выдумает.
int? pdfPageCount(Uint8List bytes) {
  final raw = latin1.decode(bytes, allowInvalid: true);
  final count = RegExp(r'/Type\s*/Page(?![a-zA-Z])').allMatches(raw).length;
  return count > 0 ? count : null;
}

String _fileNameFor(String title, CanvasDocType type, String language,
    String format) {
  final base = canvasExportFileName(title, type, language);
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  return '$stem.$format';
}

/// Валидация готового PDF перед карточкой: заголовок %PDF-,
/// непустота и разумное число страниц. Битый/пустой результат
/// карточку не подменяет — вызывающий показывает честную ошибку
/// и прежний формат остаётся.
void validateGeneratedPdf(Uint8List bytes, int? pageCount) {
  if (bytes.length < 5 ||
      String.fromCharCodes(bytes.sublist(0, 5)) != '%PDF-') {
    throw StateError('Печатный движок не отдал PDF');
  }
  // L47-аудит: обрезанный/битый PDF без %%EOF не должен заменять
  // хороший файл на карточке.
  final tailStart = bytes.length > 2048 ? bytes.length - 2048 : 0;
  final tail = String.fromCharCodes(bytes.sublist(tailStart));
  if (!tail.contains('%%EOF')) {
    throw StateError('Печатный движок отдал обрезанный PDF');
  }
  final pages = pageCount ?? pdfPageCount(bytes);
  if (pages != null && (pages <= 0 || pages > 200)) {
    throw StateError('Печатный движок отдал PDF с числом страниц '
        '$pages');
  }
}

/// Собирает байты файла запрошенного формата из документа.
/// Неподдерживаемый формат (DOCX/XLSX) — ArgumentError:
/// вызывающий код обязан проверить [isSupportedGeneratedFormat] и
/// честно предложить доступные форматы, а не изображать готовность.
///
/// L44: PDF для всех типов документа собирает один печатный
/// движок Chromium: HTML как есть с нормализацией полей,
/// markdown — через печатный шаблон первого варианта вида, код —
/// моноширинным блоком. Единый путь Canvas, просмотрщика и
/// карточки: расхождения «в просмотрщике работает, в Canvas нет»
/// больше нет. Старый генератор package:pdf остался только
/// запасным путём для markdown/кода, если печатный движок на
/// конкретном устройстве упал; для HTML запасного захвата нет —
/// ошибка честная, прежний формат остаётся.
Future<GeneratedFileData> buildGeneratedFileData({
  required GeneratedFileSource source,
  required String requestedFormat,
  Future<CanvasPdfFonts> Function()? fontsLoader,
  HtmlPdfPrinter? htmlPdfPrinter,
}) async {
  if (!isSupportedGeneratedFormat(
      requestedFormat, source.type, source.language,
      contentType: source.contentType)) {
    throw ArgumentError(
        'Формат $requestedFormat не собирается из документа '
        '${source.type.name}');
  }
  final format = resolveGeneratedFormat(
      requestedFormat, source.type, source.language,
      contentType: source.contentType);
  // L60: локальная проверка перед сборкой файла. УТОЧНЕНИЕ и
  // пустой документ в файл не оформляются; таблица без таблицы
  // CSV не даст. Остальное (битые строки таблицы, незакрытый
  // блок, списки одной строкой, голые домены) чинит нормализация
  // в печатном шаблоне/CSV, платного повтора нет.
  final typed = DocumentContentType.fromId(source.contentType);
  if (source.type == CanvasDocType.markdown) {
    final issues = validateDocumentMarkdown(
      source.text,
      contentType: typed,
    );
    if (issues.contains('clarification') ||
        issues.contains('empty')) {
      throw StateError('Документ не собран: вместо документа '
          'уточняющий вопрос или пустой текст');
    }
    if (format == 'csv' && issues.contains('no_table')) {
      throw StateError('В документе нет таблицы для CSV');
    }
  }
  final fileName =
      _fileNameFor(source.title, source.type, source.language, format);
  if (format == 'pdf') {
    final printHtml = switch (source.type) {
      CanvasDocType.html => prepareHtmlForPdfPrint(source.text),
      CanvasDocType.markdown =>
        typed == DocumentContentType.presentation
            ? presentationToPrintHtml(
                title: source.title, text: source.text)
            : markdownToPrintHtml(
                title: source.title, text: source.text),
      CanvasDocType.code =>
        codeToPrintHtml(title: source.title, text: source.text),
    };
    final isPresentation =
        typed == DocumentContentType.presentation &&
            source.type == CanvasDocType.markdown;
    ({Uint8List bytes, int? pageCount}) printed;
    try {
      printed = htmlPdfPrinter != null
          ? await htmlPdfPrinter(html: printHtml, title: source.title)
          : await _defaultHtmlPdfPrinter(
              html: printHtml,
              title: source.title,
              jobGroup: source.id,
              // L61: PDF презентации альбомный, остальные типы
              // книжным A4 как раньше.
              landscape: isPresentation,
            );
    } catch (_) {
      if (source.type == CanvasDocType.html) rethrow;
      // Запасной путь markdown/кода: прежний генератор L33.
      // Его вид хуже на таблицах, но файл честнее ошибки, когда
      // WebView устройства капризничает. Презентация и запасным
      // путём альбомная и без заметок докладчика на слайдах.
      final bytes = await buildCanvasPdf(
        title: source.title,
        text: isPresentation
            ? presentationTextWithoutNotes(source.text,
                fallbackTitle: source.title)
            : source.text,
        type: source.type,
        fonts: await (fontsLoader ?? loadCanvasPdfFonts)(),
        landscape: isPresentation,
      );
      validateGeneratedPdf(bytes, pdfPageCount(bytes));
      return GeneratedFileData(
        fileName: fileName,
        format: format,
        mimeType: 'application/pdf',
        bytes: bytes,
        pageCount: pdfPageCount(bytes),
        isFallbackPdf: true,
      );
    }
    // Валидация вне catch: битый/слишком длинный результат печати
    // не маскируется запасным генератором другого вида.
    validateGeneratedPdf(printed.bytes, printed.pageCount);
    return GeneratedFileData(
      fileName: fileName,
      format: format,
      mimeType: 'application/pdf',
      bytes: printed.bytes,
      pageCount: printed.pageCount ?? pdfPageCount(printed.bytes),
    );
  }
  if (format == 'pptx') {
    // L61: PPTX локально из готового текста слайдов открытым
    // OOXML (archive уже в зависимостях), заметки докладчика в
    // notes слайдов. Нового запроса модели нет.
    final pptx = buildPresentationPptx(
      title: source.title,
      text: source.text,
    );
    return GeneratedFileData(
      fileName: fileName,
      format: format,
      mimeType: 'application/vnd.openxmlformats-officedocument.'
          'presentationml.presentation',
      bytes: pptx.bytes,
      // Число слайдов для карточки («10 слайдов», не страниц).
      pageCount: pptx.slideCount,
    );
  }
  if (format == 'csv') {
    // L60: CSV из markdown-таблицы локально, числа числами,
    // неизвестное пустой ячейкой, защита от CSV-инъекции внутри
    // markdownTablesToCsv. Таблицы нет — честная ошибка выше.
    final csv = markdownTablesToCsv(source.text);
    if (csv == null) {
      throw StateError('В документе нет таблицы для CSV');
    }
    return GeneratedFileData(
      fileName: fileName,
      format: format,
      mimeType: 'text/csv',
      bytes: Uint8List.fromList(utf8.encode(csv)),
    );
  }
  // Текстовые форматы: исходный текст документа как есть. Markdown
  // в .txt не «улучшаем» и не режем разметку молча — файл честно
  // содержит тот же текст, что видит пользователь в Canvas.
  // L49-B4: экспортируемый HTML — исключение: он санитизируется
  // так же, как превью и печатный путь (скрипты, обработчики,
  // внешние загрузки и file/content вырезаны, CSP script-src
  // 'none' в head), иначе сохранённый файл выполнял бы код модели
  // при открытии в браузере. Документ в Canvas не меняется.
  final text = format == 'html'
      ? isolateHtmlDocument(source.text)
      : source.text;
  return GeneratedFileData(
    fileName: fileName,
    format: format,
    mimeType: canvasMimeTypeForFile(fileName),
    bytes: Uint8List.fromList(utf8.encode(text)),
  );
}


/// L44 (ревью Астры): единый сервис экспорта снимка документа.
/// Canvas и просмотрщик вызывают только его, собственных
/// конвертаций у экранов нет — расхождения форматов между
/// экранами исключены по построению.
class PdfExportService {
  const PdfExportService._();

  /// L47-аудит (эффективность): кэш собранных PDF по хэшу
  /// исходника. Смена формата туда-обратно и повторный экспорт
  /// неизменённого документа не печатают заново. Только боевой
  /// движок: инжекции тестов кэш обходят, чтобы фейк вызывался
  /// предсказуемо. Держим последние 4 результата.
  static final Map<String, GeneratedFileData> _pdfCache =
      <String, GeneratedFileData>{};

  static Future<GeneratedFileData> buildSnapshot({
    required GeneratedFileSource source,
    required String requestedFormat,
    Future<CanvasPdfFonts> Function()? fontsLoader,
    HtmlPdfPrinter? htmlPdfPrinter,
  }) async {
    final cacheable =
        htmlPdfPrinter == null && requestedFormat.toLowerCase() == 'pdf';
    final key = cacheable
        ? '${generatedFileSourceHash(source.text)}|${source.type.name}|'
            '${source.language}|${source.title}|${source.contentType}'
        : null;
    if (key != null) {
      final hit = _pdfCache.remove(key);
      if (hit != null) {
        _pdfCache[key] = hit;
        return hit;
      }
    }
    final data = await buildGeneratedFileData(
      source: source,
      requestedFormat: requestedFormat,
      fontsLoader: fontsLoader,
      htmlPdfPrinter: htmlPdfPrinter,
    );
    if (key != null && data.format == 'pdf' && !data.isFallbackPdf) {
      _pdfCache[key] = data;
      // L54: кэш ограничен и количеством, и суммарной памятью.
      var totalBytes =
          _pdfCache.values.fold<int>(0, (sum, d) => sum + d.bytes.length);
      while (_pdfCache.length > 4 || totalBytes > 32 * 1024 * 1024) {
        final evicted = _pdfCache.remove(_pdfCache.keys.first);
        if (evicted == null) break;
        totalBytes -= evicted.bytes.length;
        if (_pdfCache.isEmpty) break;
      }
    }
    return data;
  }
}

/// Собирает файл и пишет байты в приватную папку приложения.
/// Имя на диске детерминировано парой сообщение+хэш исходника:
/// пересборка после правки пишет новый файл и не трогает старый,
/// пока метаданные на сообщении не обновлены вызывающим кодом.
Future<GeneratedFileMeta> generateAndStoreFile({
  required String messageId,
  required GeneratedFileSource source,
  required String requestedFormat,
  Directory? baseDirectory,
  Future<CanvasPdfFonts> Function()? fontsLoader,
  HtmlPdfPrinter? htmlPdfPrinter,
  DateTime? now,
}) async {
  final data = await buildGeneratedFileData(
    source: source,
    requestedFormat: requestedFormat,
    fontsLoader: fontsLoader,
    htmlPdfPrinter: htmlPdfPrinter,
  );
  return storeGeneratedFileData(
    messageId: messageId,
    sourceText: source.text,
    data: data,
    baseDirectory: baseDirectory,
    now: now,
  );
}

/// L36-viewer: пишет уже собранные байты (просмотрщик собрал их для
/// превью при смене формата) в приватную папку и возвращает
/// метаданные для карточки — файл не собирается второй раз.
Future<GeneratedFileMeta> storeGeneratedFileData({
  required String messageId,
  required String sourceText,
  required GeneratedFileData data,
  Directory? baseDirectory,
  DateTime? now,
}) async {
  final hash = generatedFileSourceHash(sourceText);
  final base = baseDirectory ??
      Directory(
          '${(await getApplicationDocumentsDirectory()).path}/GenTech/generated');
  await base.create(recursive: true);
  final safeId = messageId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  final file = File(
      '${base.path}/${safeId}_${hash.substring(0, 12)}.${data.format}');
  await file.writeAsBytes(data.bytes, flush: true);
  // L54: старые внутренние файлы этого сообщения по прежним хэшам
  // больше ни на что не ссылаются — чистим только папку generated
  // приложения, Download/GenTech не трогаем никогда.
  try {
    await for (final entity in base.list()) {
      if (entity is File &&
          entity.path != file.path &&
          entity.uri.pathSegments.last.startsWith('${safeId}_')) {
        await entity.delete();
      }
    }
  } catch (_) {}
  return GeneratedFileMeta(
    fileName: data.fileName,
    format: data.format,
    mimeType: data.mimeType,
    sizeBytes: data.bytes.length,
    pageCount: data.pageCount,
    localPath: file.path,
    sourceHash: hash,
    createdAt: now ?? DateTime.now(),
  );
}

/// «Сохранить в Download» с карточки: тот же MediaStore-путь, что
/// экспорт Canvas. Возвращает фактический путь для снека.
Future<CanvasExportSaved> saveGeneratedFileToDownloads(
  GeneratedFileMeta meta, {
  CanvasDownloadsSaver? downloadsSaver,
  Future<Directory> Function()? fallbackDirectory,
}) async {
  final bytes = await File(meta.localPath).readAsBytes();
  return saveCanvasExport(
    fileName: meta.fileName,
    mimeType: meta.mimeType,
    bytes: bytes,
    downloadsSaver: downloadsSaver ?? GentechDownloads.saveToDownloads,
    fallbackDirectory: fallbackDirectory ??
        () async {
          final docs = await getApplicationDocumentsDirectory();
          return Directory('${docs.path}/GenTech/files');
        },
  );
}

/// «Поделиться» с карточки: системный шэринг готового файла.
Future<void> shareGeneratedFile(GeneratedFileMeta meta) async {
  if (!await File(meta.localPath).exists()) {
    throw StateError('Файл ${meta.fileName} не найден на устройстве');
  }
  await Share.shareXFiles(
      [XFile(meta.localPath, mimeType: meta.mimeType, name: meta.fileName)]);
}


/// L36-viewer: «Сохранить» из просмотрщика — те же байты, что на
/// экране, в публичную Download/GenTech тем же MediaStore-путём.
Future<CanvasExportSaved> saveGeneratedDataToDownloads(
  GeneratedFileData data, {
  CanvasDownloadsSaver? downloadsSaver,
  Future<Directory> Function()? fallbackDirectory,
}) {
  return saveCanvasExport(
    fileName: data.fileName,
    mimeType: data.mimeType,
    bytes: data.bytes,
    downloadsSaver: downloadsSaver ?? GentechDownloads.saveToDownloads,
    fallbackDirectory: fallbackDirectory ??
        () async {
          final docs = await getApplicationDocumentsDirectory();
          return Directory('${docs.path}/GenTech/files');
        },
  );
}

/// L36-viewer: «Поделиться» из просмотрщика — системный шэринг тех
/// же байтов, что на экране, через временный файл.
Future<void> shareGeneratedData(GeneratedFileData data) async {
  final tmp = await getTemporaryDirectory();
  final file = File('${tmp.path}/${data.fileName}');
  await file.writeAsBytes(data.bytes, flush: true);
  await Share.shareXFiles(
      [XFile(file.path, mimeType: data.mimeType, name: data.fileName)]);
}
