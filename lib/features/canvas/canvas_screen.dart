// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/github.dart';
import 'package:gentech_downloads/gentech_downloads.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../app_state.dart';
import '../../models/generated_file.dart'
    show
        GeneratedFileMeta,
        generatedFileCountLabel,
        generatedFileSizeLabel,
        generatedFileSourceHash;
import '../../theme.dart';
import '../../widgets/file_preview_screen.dart' show prepareHtmlDocument;
import '../../widgets/message_view.dart' show RichMarkdown;
import 'canvas_document.dart';
import 'canvas_export_save.dart';
import 'canvas_pdf.dart';
import 'canvas_edit.dart';
import 'canvas_store.dart';
import 'document_types.dart' show normalizeDocumentMarkdown;
import 'export_menu.dart';
import 'file_intent.dart' show availableGeneratedFormats;
import 'file_viewer_screen.dart'
    show ChannelPdfPageRenderer, PdfPageRenderer, PdfPagesView;
import 'html_blocks.dart';
import 'html_pdf_print.dart' show isolateHtmlDocument;
import 'presentation_slides.dart';
import 'presentation_slides_view.dart';
import 'generated_file_service.dart'
    show
        GeneratedFileData,
        GeneratedFileSource,
        HtmlPdfPrinter,
        PdfExportService,
        loadCanvasPdfFonts,
        storeGeneratedFileData;
import 'pdf_link_annotations.dart'
    show
        PdfLinkAnnotation,
        PdfTextLine,
        loadPdfLinksAndLines,
        matchPdfLineToBlock,
        pdfLineAtPoint,
        pdfTextLinesFromInspect;

/// L36-export-menu-top (Tedd, 2026-12-25): шапка Canvas — просто
/// информация «Markdown · версий: 1», не кнопка. Иконка справа
/// сверху открывает выпадающее меню сверху справа (как старое
/// меню на скрине Tedd), а не лист снизу: всё вертикально —
/// подпись «Формат», под ней название текущего формата с
/// шевроном, нажатие открывает выбор формата списком, ниже
/// ровно «Поделиться» и «Сохранить» без названий форматов.
/// Действия работают с выбранным форматом. L42: для HTML в меню
/// есть PDF — настоящая печать страницы WebView локально одним
/// кликом, HTML при этом не вырезается и остаётся выбором рядом.
List<String> canvasExportFormats(
  CanvasDocType type,
  String language, {
  String contentType = '',
}) {
  // L60: честные форматы по типу содержимого при создании;
  // порядок в меню — привычный для Canvas (исходный формат типа
  // первым), набор тот же, что у карточки файла.
  final formats = availableGeneratedFormats(type, language,
      contentType: contentType);
  final preferred = switch (contentType) {
    'document' => const <String>['md', 'pdf', 'txt'],
    'html' => const <String>['html', 'pdf'],
    'presentation' => const <String>['pptx', 'pdf'],
    'table' => const <String>['csv', 'pdf'],
    'code' => <String>[
        canvasExportExtension(type, language),
        'pdf',
        'txt',
      ],
    _ => switch (type) {
        CanvasDocType.markdown => const <String>['md', 'pdf', 'txt'],
        CanvasDocType.html => const <String>['html', 'pdf', 'txt'],
        CanvasDocType.code => <String>[
            canvasExportExtension(type, language),
            'pdf',
            'txt',
          ],
      },
  };
  return <String>[
    for (final f in preferred)
      if (formats.contains(f)) f,
    for (final f in formats)
      if (!preferred.contains(f)) f,
  ];
}

/// Название формата в строке «Формат» меню экспорта.
String canvasExportFormatLabel(
  String format,
  CanvasDocType type,
  String language,
) {
  return switch (format) {
    'md' => 'Markdown',
    'pdf' => 'PDF',
    'txt' => 'Текст',
    'html' => 'HTML',
    'csv' => 'CSV',
    'pptx' => 'PPTX',
    _ => '.$format',
  };
}

/// Формат по умолчанию — по типу документа; предвыбор (например,
/// Canvas открыли из карточки PDF-файла в чате) принимается
/// только если формат этому типу документа доступен.
String canvasInitialExportFormat(
  CanvasDocType type,
  String language,
  String? initial, {
  String contentType = '',
}) {
  final formats =
      canvasExportFormats(type, language, contentType: contentType);
  final wanted = (initial ?? '').trim().toLowerCase();
  return formats.contains(wanted) ? wanted : formats.first;
}

/// L57: вид формата «Текст» на экране — человеческий plain text
/// без сырой разметки. Раньше превью TXT показывало байты файла
/// как есть: markdown со знаками `#`, `**` и штрихами таблиц
/// `|---|`, HTML — тегами (Tedd: нажатие на глазик «Просмотр»
/// при правке показывает «txt с разметкой»). Правило формата:
/// PDF — страницами, markdown — отрисованный, HTML — документом
/// (код только явной кнопкой «Код» в версиях, #1073), сырая
/// разметка на экране не показывается. Сам экспортируемый .txt
/// не меняется: файл честно содержит исходный текст, меняется
/// только экранный вид. Код документа-кода — его содержание,
/// показывается как есть.
String canvasPlainTextPreview(String text, CanvasDocType type) {
  switch (type) {
    case CanvasDocType.code:
      return text;
    case CanvasDocType.html:
      final blocks = extractHtmlTextBlocks(text);
      if (blocks.isEmpty) {
        final stripped = text
            .replaceAll(
                RegExp(r'<(script|style)[\s\S]*?</\1>',
                    caseSensitive: false),
                '')
            .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
        return htmlBlockPlainText(stripped);
      }
      final parts = <String>[];
      var cells = <String>[];
      void flushCells() {
        if (cells.isEmpty) return;
        parts.add(cells.join(' · '));
        cells = <String>[];
      }

      for (final block in blocks) {
        if (block.tag == 'td' || block.tag == 'th') {
          cells.add(block.text.replaceAll('\n', ' '));
          continue;
        }
        flushCells();
        parts.add(block.tag == 'li' ? '• ${block.text}' : block.text);
      }
      flushCells();
      return parts.join('\n\n');
    case CanvasDocType.markdown:
      return _markdownPlainText(text);
  }
}

String _markdownInlinePlain(String s) {
  var out = s;
  // Картинки и ссылки: виден текст, не адрес и не скобки.
  out = out.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\[[^\]]*\]'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'<((?:https?|mailto):[^>\s]+)>'), (m) => m.group(1)!);
  // Inline-код, жирный, курсив, зачёркнутый: содержание без знаков.
  out = out.replaceAllMapped(
      RegExp(r'`+([^`]+)`+'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'\*\*([^*]+)\*\*'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'__([^_]+)__'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'~~([^~]+)~~'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'\*([^*]+)\*'), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'(^|[^\w])_([^_]+)_([^\w]|$)'),
      (m) => '${m.group(1)}${m.group(2)}${m.group(3)}');
  // HTML внутри markdown: <br> — пробел, остальные теги не видны.
  out = out.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ');
  out = out.replaceAll(RegExp(r'</?[a-zA-Z][^>]*>'), '');
  out = out
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
  // Экранированные знаки разметки — сами знаки.
  out = out.replaceAllMapped(
      RegExp(r'\\([\\`*_{}\[\]()#+\-.!|>])'), (m) => m.group(1)!);
  return out.trim();
}

String _markdownPlainText(String text) {
  final lines = text.replaceAll('\r\n', '\n').split('\n');
  final out = <String>[];
  var inFence = false;
  var i = 0;
  // YAML front matter в начале — служебная шапка, не текст.
  if (lines.isNotEmpty && lines.first.trim() == '---') {
    final end = lines.indexWhere(
        (l) => l.trim() == '---' || l.trim() == '...', 1);
    // Только если внутри похоже на YAML (ключи), а не текст между
    // двумя горизонтальными чертами.
    if (end > 1 &&
        lines
            .sublist(1, end)
            .every((l) =>
                l.trim().isEmpty ||
                RegExp(r'^[\w-]+:').hasMatch(l.trim()) ||
                l.trim().startsWith('- '))) {
      i = end + 1;
    }
  }
  for (; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    if (RegExp(r'^\s*(```|~~~)').hasMatch(line)) {
      inFence = !inFence;
      continue;
    }
    if (inFence) {
      // Содержимое кодового блока — текст как есть, без ограждения.
      out.add(line);
      continue;
    }
    if (trimmed.isEmpty) {
      out.add('');
      continue;
    }
    // Разделитель таблицы и горизонтальная черта: штрихи не видны.
    if (RegExp(r'^\|?[\s:|-]+\|[\s:|-]*$').hasMatch(trimmed) &&
        trimmed.contains('-')) {
      continue;
    }
    if (RegExp(r'^([-*_])(\s*\1){2,}$').hasMatch(trimmed) ||
        RegExp(r'^=+$').hasMatch(trimmed)) {
      continue;
    }
    // Определения ссылок и сносок — служебные строки.
    if (RegExp(r'^\[[^\]]+\]:\s*\S+').hasMatch(trimmed)) continue;
    var s = line;
    // Заголовок: текст без решёток.
    s = s.replaceFirst(RegExp(r'^\s{0,3}#{1,6}\s+'), '');
    s = s.replaceFirst(RegExp(r'\s+#+\s*$'), '');
    // Цитата: без знаков >.
    while (RegExp(r'^\s*>\s?').hasMatch(s)) {
      s = s.replaceFirst(RegExp(r'^\s*>\s?'), '');
    }
    // Сноска в начале строки.
    s = s.replaceFirst(RegExp(r'^\[\^[^\]]+\]:\s*'), '');
    // Пункт списка: человеческий маркер вместо -/*/+.
    final list = RegExp(r'^(\s*)[-*+]\s+(?:\[[ xX]\]\s+)?(.*)$')
        .firstMatch(s);
    if (list != null) {
      out.add('${list.group(1)}• '
          '${_markdownInlinePlain(list.group(2)!)}');
      continue;
    }
    // Строка таблицы: ячейки через разделитель, без вертикальных
    // штрихов.
    if (trimmed.contains('|') &&
        (trimmed.startsWith('|') ||
            trimmed.endsWith('|') ||
            trimmed.contains(' | '))) {
      final cells = trimmed
          .split('|')
          .map((c) => _markdownInlinePlain(c))
          .where((c) => c.isNotEmpty)
          .toList();
      if (cells.isNotEmpty) out.add(cells.join(' · '));
      continue;
    }
    out.add(_markdownInlinePlain(s));
  }
  // Схлопнуть повторные пустые строки и срезать края.
  final collapsed = <String>[];
  for (final line in out) {
    if (line.isEmpty &&
        (collapsed.isEmpty || collapsed.last.isEmpty)) {
      continue;
    }
    collapsed.add(line);
  }
  while (collapsed.isNotEmpty && collapsed.last.isEmpty) {
    collapsed.removeLast();
  }
  return collapsed.join('\n');
}

/// Байты экспорта в выбранном формате. L44: тот же единый путь
/// сборки, что просмотрщик и карточка файла
/// (PdfExportService): PDF печатает адаптер Chromium для
/// HTML, markdown и кода одинаково в обоих местах, текстовые
/// форматы — исходник как есть. Раньше Canvas собирал PDF своим
/// путём и перевод в PDF там не делался, а в просмотрщике
/// делался.
Future<({String name, Uint8List bytes, String mime})>
    buildCanvasExportData({
  required String title,
  required String text,
  required CanvasDocType type,
  required String language,
  required String format,
  String contentType = '',
  Future<CanvasPdfFonts> Function()? fontsLoader,
  HtmlPdfPrinter? htmlPdfPrinter,
}) async {
  final data = await PdfExportService.buildSnapshot(
    source: GeneratedFileSource(
      title: title,
      text: text,
      type: type,
      language: language,
      contentType: contentType,
    ),
    requestedFormat: format,
    fontsLoader: fontsLoader,
    htmlPdfPrinter: htmlPdfPrinter,
  );
  return (name: data.fileName, bytes: data.bytes, mime: data.mimeType);
}

/// Canvas v1: документ отдельным полноэкранным экраном.
/// Режимы «Просмотр» и «Правка», ручные правки и принятые правки
/// модели создают версии, откат к любой версии, экспорт файлом.
/// Правка моделью: выделение в режиме правки + инструкция, результат
/// сначала превью с «Принять»/«Отклонить», документ меняется только
/// после принятия и только если фрагмент по офсетам всё ещё совпадает.
class CanvasScreen extends StatefulWidget {
  final CanvasDocument document;
  final CanvasStore store;

  /// Правка текущей моделью чата; null — кнопка модели недоступна
  /// (например, в тестах без подключения).
  final CanvasEditRunner? editRunner;

  /// Предвыбранный формат в меню экспорта ('pdf', 'md', ...):
  /// Canvas открыли из карточки готового файла в чате — формат
  /// тот же, что у файла. Недоступный этому типу документа
  /// формат игнорируется, берётся формат по типу.
  final String? initialExportFormat;

  /// L49-B7: полный готовый файл, из карточки которого открыли
  /// Canvas. Актуальный по хэшу PDF показывается настоящими
  /// страницами без новой конвертации; устаревший честно
  /// предлагается обновить, отсутствующий собирается заново.
  /// Раньше передавался только формат — шапка говорила PDF, а на
  /// экране был исходный текст.
  final GeneratedFileMeta? generatedFile;

  /// L46: формат изменён в Canvas и файл пересобран — карточка в
  /// чате показывает новый формат/размер/страницы, как после
  /// смены формата в просмотрщике.
  final void Function(GeneratedFileMeta meta)? onMetaChanged;

  /// Инъекции для тестов: фейковый печатный движок и рендер
  /// страниц PDF без Android.
  final HtmlPdfPrinter? htmlPdfPrinter;
  final PdfPageRenderer? pdfRenderer;

  /// L48: строки PDF с координатами для правки на странице;
  /// в тестах подменяется, по умолчанию PDFBox плагина.
  final Future<Map<String, dynamic>?> Function(String path)?
      pdfInspectLoader;

  const CanvasScreen({
    super.key,
    required this.document,
    required this.store,
    this.editRunner,
    this.initialExportFormat,
    this.generatedFile,
    this.onMetaChanged,
    this.htmlPdfPrinter,
    this.pdfRenderer,
    this.pdfInspectLoader,
  });

  @override
  State<CanvasScreen> createState() => _CanvasScreenState();
}

enum _CanvasMode { preview, edit }

class _CanvasScreenState extends State<CanvasScreen> {
  late final TextEditingController _controller;
  final TextEditingController _instruction = TextEditingController();

  /// L57: поле «Что изменить?» при фокусе расширяется почти на
  /// всю ширину, как обычное поле чата (Tedd: «маленькое окошко,
  /// текст уходит влево строчкой»). Развёрнуто, пока в фокусе
  /// или пока в нём есть текст; кнопка «Переписать» уходит под
  /// поле и не перекрывается.
  final FocusNode _instructionFocus = FocusNode();
  bool _instructionExpanded = false;
  _CanvasMode _mode = _CanvasMode.preview;
  bool _busy = false;

  /// L40: добавленные фрагменты мультиправки (несколько участков,
  /// одна общая инструкция). Пусто — прежний одиночный сценарий.
  final List<CanvasFragment> _fragments = <CanvasFragment>[];

  /// Выбранный формат в меню экспорта: с ним работают
  /// «Поделиться» и «Сохранить».
  late String _exportFormat;

  /// L46: результат явной смены формата в Canvas. Раньше выбор
  /// формата только запоминался для «Поделиться»/«Сохранить», а
  /// сам документ на экране не менялся — Tedd: «в канвасе ни в
  /// какую изменить не получается», в просмотрщике получалось,
  /// потому что там выбор сразу пересобирает превью. Теперь
  /// Canvas делает то же: конвертирует общим PdfExportService,
  /// показывает результат (PDF страницами, текст текстом) и
  /// обновляет карточку в чате.
  GeneratedFileData? _converted;
  String? _convertedPath;
  String? _convertedHash;
  List<PdfLinkAnnotation> _convertedLinks =
      const <PdfLinkAnnotation>[];
  Future<void>? _converting;
  int _convertToken = 0;

  /// L56: какая конвертация уже идёт (формат+хэш снимка).
  /// Повторный запрос той же сборки (переключение режима во
  /// время печати) не ставит второе задание в очередь печати.
  String? _convertingKey;

  /// L49-B7: готовый файл, с которым открыли Canvas, устарел
  /// относительно документа (хэш не совпал). Метка в шапке и
  /// предложение обновить; после пересборки снимается.
  bool _generatedFileStale = false;

  /// L48: правка выглядит как документ, а не лента карточек
  /// (скрин Tedd на #1047: «это разве пдф?»). PDF правится прямо
  /// на страницах нажатием на текст, HTML — нажатием в превью,
  /// markdown — нажатием на абзац документа. Исходный код —
  /// Предупреждение об упрощении inline-оформления внутри
  /// изменённого блока показывается один раз, а не перед каждым
  /// блоком.
  bool _warnedInline = false;

  /// Страница PDF, на которой были: правка и пересборка не
  /// бросают в начало документа.
  int _pdfPage = 1;
  List<PdfTextLine> _pdfLines = const <PdfTextLine>[];
  String? _pdfLinesPath;

  CanvasDocument get _doc => widget.document;
  bool get _dirty => _controller.text != _doc.text;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _doc.text);
    _controller.addListener(_onTextChanged);
    _instructionFocus.addListener(_syncInstructionExpanded);
    _instruction.addListener(_syncInstructionExpanded);
    _exportFormat = canvasInitialExportFormat(
      _doc.type,
      _doc.language,
      widget.initialExportFormat ?? widget.generatedFile?.format,
      contentType: _doc.contentType,
    );
    if (widget.generatedFile != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _initFromGeneratedFile();
      });
    }
  }

  /// L49-B7: Canvas из готового файла. Актуальный по хэшу файл
  /// становится превью как есть (PDF — настоящими страницами, без
  /// печати заново); устаревший не показывается как актуальный —
  /// честное предложение обновить существующей пересборкой
  /// (снек с действием, раскладка экрана не меняется);
  /// отсутствующий на устройстве собирается заново тем же путём.
  Future<void> _initFromGeneratedFile() async {
    final meta = widget.generatedFile;
    if (meta == null) return;
    final formats = canvasExportFormats(_doc.type, _doc.language,
          contentType: _doc.contentType);
    if (!formats.contains(meta.format)) return;
    final stale =
        meta.sourceHash != generatedFileSourceHash(_controller.text);
    Uint8List? bytes;
    if (meta.localPath.isNotEmpty) {
      try {
        final file = File(meta.localPath);
        if (await file.exists()) bytes = await file.readAsBytes();
      } catch (_) {
        bytes = null;
      }
    }
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      // Файла на устройстве нет — собираем заново существующим
      // путём конвертации, карточка обновится через onMetaChanged.
      _changeExportFormat(meta.format);
      return;
    }
    final data = GeneratedFileData(
      fileName: meta.fileName,
      format: meta.format,
      mimeType: meta.mimeType,
      bytes: bytes,
      pageCount: meta.pageCount,
    );
    if (!mounted) return;
    // L56: страницы показываем сразу, разбор ссылок/строк
    // PDFBox догружается фоном и не держит экран.
    setState(() {
      _exportFormat = meta.format;
      _converted = data;
      _convertedPath = meta.format == 'pdf' ? meta.localPath : null;
      _convertedHash = meta.sourceHash;
      _convertedLinks = const <PdfLinkAnnotation>[];
      _generatedFileStale = stale;
    });
    if (meta.format == 'pdf') {
      _refreshPdfLinksAndLines(meta.localPath, bytes);
    }
    if (stale) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
              'Документ изменён после сборки файла.'),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Обновить',
            onPressed: () => _changeExportFormat(meta.format),
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _instructionFocus.removeListener(_syncInstructionExpanded);
    _instruction.removeListener(_syncInstructionExpanded);
    _instructionFocus.dispose();
    _instruction.dispose();
    super.dispose();
  }

  /// L57: перестройка экрана только когда развёрнутость поля
  /// инструкции реально меняется, а не на каждый символ.
  void _syncInstructionExpanded() {
    final expanded = _instructionFocus.hasFocus ||
        _instruction.text.trim().isNotEmpty;
    if (expanded != _instructionExpanded && mounted) {
      setState(() => _instructionExpanded = expanded);
    }
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
    );
  }

  Future<bool> _saveManual() async {
    if (!_dirty) return true;
    try {
      await widget.store.appendVersion(
        _doc,
        text: _controller.text,
        origin: 'Ручная правка',
      );
      if (mounted) setState(() {});
      return true;
    } on CanvasTooLargeException catch (e) {
      _snack(e.toString());
      return false;
    } catch (_) {
      _snack('Не удалось сохранить документ.');
      return false;
    }
  }

  Future<void> _setMode(_CanvasMode mode) async {
    if (mode == _mode) return;
    if (mode == _CanvasMode.preview && _dirty) {
      // Переход к просмотру сохраняет ручную правку версией, чтобы
      // превью показывало ровно сохранённый документ.
      if (!await _saveManual()) return;
    }
    if (mounted) setState(() => _mode = mode);
    if (mode == _CanvasMode.edit &&
        _exportFormat == 'pdf' &&
        (_converted == null ||
            _convertedHash !=
                generatedFileSourceHash(_controller.text))) {
      _changeExportFormat('pdf', keepEdit: true);
    }
    // Правка в формате PDF/TXT: после сохранения пересобираем
    // файл тем же движком, чтобы просмотр и подпись были про
    // выбранный формат, а не про исходник.
    if (mode == _CanvasMode.preview &&
        (_exportFormat == 'pdf' ||
            _exportFormat == 'pptx' ||
            _exportFormat == 'txt' ||
            _exportFormat == 'csv') &&
        (_converted == null ||
            _convertedHash !=
                generatedFileSourceHash(_controller.text))) {
      _changeExportFormat(_exportFormat);
    }
  }

  String get _typeLabel => switch (_doc.type) {
        CanvasDocType.html => 'HTML',
        CanvasDocType.code =>
          _doc.language.isEmpty ? 'Код' : 'Код · ${_doc.language}',
        CanvasDocType.markdown => 'Markdown',
      };

  /// L47: шапка показывает текущий формат, а не тип документа:
  /// после смены на PDF под названием было «HTML» (замечание
  /// Tedd). Размер и страницы — когда конвертация актуальна для
  /// текущего текста, как в просмотрщике и карточке.
  String _headerMetaLabel() {
    final converted = _converted;
    final actual = converted != null &&
        converted.format == _exportFormat &&
        _convertedHash == generatedFileSourceHash(_controller.text);
    if (!actual) {
      final isDefault = _exportFormat ==
          canvasExportFormats(_doc.type, _doc.language,
          contentType: _doc.contentType).first;
      final label = isDefault
          ? _typeLabel
          : canvasExportFormatLabel(
              _exportFormat, _doc.type, _doc.language);
      // L49-B7: устаревший готовый файл честно помечен в той же
      // строке шапки, а не выглядит актуальным PDF.
      return _generatedFileStale ? '$label · файл устарел' : label;
    }
    final parts = <String>[
      canvasExportFormatLabel(converted.format, _doc.type, _doc.language),
      generatedFileSizeLabel(converted.bytes.length),
      if (converted.pageCount != null)
        generatedFileCountLabel(converted.format, converted.pageCount!),
    ];
    return parts.join(' · ');
  }

  /// Выпадающее меню экспорта сверху справа от иконки в шапке
  /// (L36, по скрину Tedd): строка «Формат» с названием сверху, под ней
  /// «Поделиться» и «Сохранить» без форматов в подписях. Никакого
  /// листа снизу. Выбор формата запоминается на экране: повторное
  /// открытие меню показывает тот же формат.
  final GlobalKey _exportAnchorKey = GlobalKey();

  Future<void> _showExportMenu(Palette p) async {
    final action = await showExportDropdownMenu(
      context,
      anchorKey: _exportAnchorKey,
      formats: canvasExportFormats(_doc.type, _doc.language,
          contentType: _doc.contentType),
      selectedFormat: _exportFormat,
      labelFor: (format) =>
          canvasExportFormatLabel(format, _doc.type, _doc.language),
      onFormatChanged: _changeExportFormat,
      keyPrefix: 'canvas',
      menuWidth: 224,
      shareKey: 'canvas_export_share',
      saveKey: 'canvas_export_save',
    );
    if (!mounted) return;
    switch (action) {
      case 'share':
        await _share();
      case 'save':
        await _saveFile();
    }
  }

  /// Явный выбор формата в меню: конвертируем снимок документа
  /// тем же путём, что просмотрщик, и показываем результат в
  /// превью. Ошибка честная: прежний формат и прежнее превью
  /// остаются, повторный выбор того же формата снова пытается.
  void _changeExportFormat(String format, {bool keepEdit = false}) {
    final hash = generatedFileSourceHash(_controller.text);
    if (format == _exportFormat &&
        _converted != null &&
        _convertedHash == hash) {
      return;
    }
    // L56: та же сборка уже печатается — второе задание в
    // очередь не ставим, ждём первое.
    if (_convertingKey == '$format|$hash') return;
    final future = _convertExportFormat(format, keepEdit: keepEdit);
    _converting = future;
  }

  Future<void> _convertExportFormat(String format,
      {bool keepEdit = false}) async {
    final token = ++_convertToken;
    _convertingKey =
        '$format|${generatedFileSourceHash(_controller.text)}';
    final previousFormat = _converted?.format ?? _exportFormat;
    // Несохранённая ручная правка сначала становится версией,
    // чтобы карточка и превью соответствовали документу.
    if (_dirty && !await _saveManual()) {
      if (token == _convertToken) _convertingKey = null;
      return;
    }
    if (!mounted || token != _convertToken) return;
    setState(() {
      _busy = true;
      _exportFormat = format;
      if (!keepEdit) _mode = _CanvasMode.preview;
    });
    try {
      final source = GeneratedFileSource(
        title: _doc.title,
        text: _controller.text,
        type: _doc.type,
        language: _doc.language,
        id: _doc.id,
        contentType: _doc.contentType,
      );
      final data = await PdfExportService.buildSnapshot(
        source: source,
        requestedFormat: format,
        fontsLoader: _pdfFonts,
        htmlPdfPrinter: widget.htmlPdfPrinter,
      );
      // Файл в папку приложения и карточку обновляем, когда есть
      // кому отдать метаданные (чат). Без колбэка превью всё
      // равно показывается, а лишний IO не вешает экран.
      GeneratedFileMeta? meta;
      if (widget.onMetaChanged != null) {
        try {
          meta = await storeGeneratedFileData(
            messageId: _doc.messageId,
            // L47-аудит: хэш от снимка, из которого собран файл,
            // а не от текста после печати.
            sourceText: source.text,
            data: data,
          );
        } catch (_) {
          meta = null;
        }
      }
      String? path;
      if (data.format == 'pdf') {
        path = meta != null &&
                meta.localPath.isNotEmpty &&
                await File(meta.localPath).exists()
            ? meta.localPath
            : await _writeTempPdf(data);
      }
      if (!mounted || token != _convertToken) return;
      // L56: новые страницы показываем сразу после печати.
      // Раньше перед показом ждали разбор PDFBox (все глифы и
      // строки 17 страниц) — экран висел на спиннере дольше
      // самой печати. Ссылки и строки догружаются фоном.
      setState(() {
        _busy = false;
        _convertingKey = null;
        _converted = data;
        _convertedPath = path;
        _convertedHash = generatedFileSourceHash(source.text);
        _convertedLinks = const <PdfLinkAnnotation>[];
        _pdfLines = const <PdfTextLine>[];
        _pdfLinesPath = null;
        _generatedFileStale = false;
      });
      if (path != null) _refreshPdfLinksAndLines(path, data.bytes);
      if (meta != null) widget.onMetaChanged?.call(meta);
      if (data.isFallbackPdf) {
        _snack('PDF собран упрощённым способом: печатный движок '
            'недоступен, оформление может отличаться');
      }
    } catch (_) {
      if (!mounted || token != _convertToken) return;
      setState(() {
        _busy = false;
        _convertingKey = null;
        _exportFormat = previousFormat;
      });
      _snack('Не удалось собрать файл в формате '
          '${canvasExportFormatLabel(format, _doc.type, _doc.language)}. '
          'Документ не изменён.');
    }
  }

  /// L56: ссылки и строки PDF одним фоновым разбором после
  /// показа страниц. Результат применяется, только если экран
  /// всё ещё показывает тот же файл.
  void _refreshPdfLinksAndLines(String path, Uint8List bytes) {
    loadPdfLinksAndLines(
      path: path,
      bytes: bytes,
      inspectLoader:
          widget.onMetaChanged == null && widget.pdfInspectLoader == null
              ? (path) async => null
              : widget.pdfInspectLoader,
    ).then((result) {
      if (!mounted || _convertedPath != path) return;
      setState(() {
        _convertedLinks = result.links;
        if (result.lines.isNotEmpty) {
          _pdfLines = result.lines;
          _pdfLinesPath = path;
        }
      });
    }).catchError((_) {});
  }

  Future<String?> _writeTempPdf(GeneratedFileData data) async {
    try {
      final tmp = await getTemporaryDirectory();
      final file = File('${tmp.path}/canvas_${data.fileName}');
      await file.writeAsBytes(data.bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        return PopScope(
          canPop: !_dirty,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            if (await _saveManual() && context.mounted) {
              Navigator.of(context).pop();
            }
          },
          child: Scaffold(
            // L57: клавиатура сжимает тело, поле инструкции и
            // кнопка «Переписать» остаются над ней.
            resizeToAvoidBottomInset: true,
            backgroundColor: p.bg,
            appBar: AppBar(
              backgroundColor: p.bg,
              foregroundColor: p.text,
              elevation: 0,
              titleSpacing: 0,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _doc.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: p.text,
                    ),
                  ),
                  Text(
                    '${_headerMetaLabel()} · версий: '
                    '${_doc.versions.length}'
                    '${_doc.truncated ? ' · исходник обрезан' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.muted),
                  ),
                ],
              ),
              actions: [
                if (_dirty)
                  IconButton(
                    key: const ValueKey('canvas_save'),
                    tooltip: 'Сохранить версию',
                    icon: Icon(Icons.save_rounded, color: p.accent),
                    onPressed: _busy ? null : _saveManual,
                  ),
                IconButton(
                  key: const ValueKey('canvas_history'),
                  tooltip: 'Версии',
                  icon: const Icon(Icons.history_rounded),
                  onPressed: _busy ? null : () => _showVersions(p),
                ),
                KeyedSubtree(
                  key: _exportAnchorKey,
                  child: IconButton(
                    key: const ValueKey('canvas_export'),
                    tooltip: 'Поделиться и сохранить',
                    icon: const Icon(Icons.ios_share_rounded),
                    onPressed: _busy ? null : () => _showExportMenu(p),
                  ),
                ),
              ],
            ),
            body: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                    child: Row(
                      children: [
                        SegmentedButton<_CanvasMode>(
                          segments: const [
                            ButtonSegment(
                              value: _CanvasMode.preview,
                              icon: Icon(Icons.visibility_rounded, size: 16),
                              label: Text('Просмотр'),
                            ),
                            ButtonSegment(
                              value: _CanvasMode.edit,
                              icon: Icon(Icons.edit_rounded, size: 16),
                              label: Text('Правка'),
                            ),
                          ],
                          selected: <_CanvasMode>{_mode},
                          // L56: режим можно переключать и во
                          // время перепечатки PDF — страницы
                          // остаются на экране.
                          onSelectionChanged: (s) => _setMode(s.first),
                          style: const ButtonStyle(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        const Spacer(),
                        if (_busy && _exportFormat == 'pdf')
                          Text(
                            _converted != null &&
                                    _convertedHash !=
                                        generatedFileSourceHash(
                                            _controller.text)
                                ? 'Правка сохранена · PDF обновляется…'
                                : 'PDF собирается…',
                            key: const ValueKey('canvas_pdf_updating'),
                            style: TextStyle(fontSize: 12, color: p.accent),
                          )
                        else if (_dirty)
                          Text(
                            'не сохранено',
                            style: TextStyle(fontSize: 12, color: p.accent),
                          ),
                      ],
                    ),
                  ),
                  if (_busy) const LinearProgressIndicator(minHeight: 2),
                  Expanded(
                    child: _mode == _CanvasMode.preview
                        ? _buildPreview(p)
                        : _buildEditor(p),
                  ),
                  if (_mode == _CanvasMode.edit) _buildModelBar(p),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPreview(Palette p) {
    final converted = _converted;
    // L56: во время перепечатки после правки показываем прежние
    // страницы, а не спиннер/исходник: правка уже сохранена
    // версией, PDF догоняет фоном.
    if (converted != null &&
        (_convertedHash == generatedFileSourceHash(_controller.text) ||
            _busy) &&
        converted.format == _exportFormat) {
      // Показан именно выбранный формат, как в просмотрщике.
      if (converted.format == 'pdf' && _convertedPath != null) {
        return PdfPagesView(
          key: const ValueKey('canvas_pdf_preview'),
          path: _convertedPath!,
          renderer:
              widget.pdfRenderer ?? const ChannelPdfPageRenderer(),
          palette: p,
          onSave: _saveFile,
          onShare: _share,
          links: _convertedLinks,
          initialPage: _pdfPage,
          onPageChanged: (page) => _pdfPage = page,
          // L57: выделение текста долгим нажатием поверх страниц.
          textLines: _pdfLinesPath == _convertedPath
              ? _pdfLines
              : const <PdfTextLine>[],
          onLoadTextLines: () => _ensurePdfLines(_convertedPath!),
          // L62: презентация листается слева направо.
          horizontal: _doc.contentType == 'presentation',
        );
      }
      if (converted.format == 'pptx') {
        // L61: рендера PPTX в приложении нет — честный просмотр
        // слайдами текстом, заметки подписью под слайдом.
        return PresentationSlidesView(
          key: const ValueKey('canvas_pptx_preview'),
          slides: parsePresentationSlides(_controller.text,
              fallbackTitle: _doc.title),
          palette: p,
        );
      }
      if (converted.format == 'txt') {
        // L57: «Текст» на экране — plain text без сырой разметки
        // (раньше здесь были байты файла: markdown со знаками и
        // штрихами таблиц, HTML тегами). Текущий текст документа,
        // а не снимок конвертации: во время пересборки превью не
        // показывает устаревшее. Файл .txt при экспорте прежний.
        final isCode = _doc.type == CanvasDocType.code;
        return SingleChildScrollView(
          key: const ValueKey('canvas_text_preview'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          child: SelectableText(
            canvasPlainTextPreview(_controller.text, _doc.type),
            style: fontStyle(
              isCode ? settings.codeFont : settings.bodyFont,
              size: isCode ? 13.5 : 15,
              color: p.text,
              height: 1.5,
            ),
          ),
        );
      }
      // md/html/код: исходник и есть превью формата ниже.
    }
    final text = _controller.text;
    switch (_doc.type) {
      case CanvasDocType.markdown:
        return SingleChildScrollView(
          key: const ValueKey('canvas_preview'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          child: RichMarkdown(text),
        );
      case CanvasDocType.code:
        final base = p.isDark ? atomOneDarkTheme : githubTheme;
        final theme = Map<String, TextStyle>.from(base);
        theme['root'] = (base['root'] ?? const TextStyle())
            .copyWith(backgroundColor: Colors.transparent);
        return ColoredBox(
          key: const ValueKey('canvas_preview'),
          color: p.bg,
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(16),
              child: HighlightView(
                text,
                language: _doc.language.isEmpty
                    ? 'plaintext'
                    : _doc.language,
                theme: theme,
                textStyle: fontStyle(
                  settings.codeFont,
                  size: 13.5,
                  color: p.text,
                  height: 1.5,
                ),
              ),
            ),
          ),
        );
      case CanvasDocType.html:
        // Ключ по хэшу текста: после принятой правки превью
        // пересоздаётся с новым HTML, а не показывает старый.
        return CanvasHtmlPreview(
          key: ValueKey('canvas_html_${text.hashCode}'),
          html: text,
        );
    }
  }

  Widget _buildEditor(Palette p) => _buildDocumentEditor(p);

  /// L48: правка документа как документа. PDF — сами страницы,
  /// нажатие на текст открывает блок; HTML — превью документа,
  /// нажатие на блок; markdown — отрисованный документ, нажатие
  /// на абзац. Никаких карточек и служебных подписей блоков.
  Widget _buildDocumentEditor(Palette p) {
    if (_exportFormat == 'pdf') {
      final converted = _converted;
      // L56: прежние страницы остаются на экране, пока новый
      // PDF печатается. Раньше хэш после правки не совпадал и
      // весь экран заменялся спиннером на время перепечатки
      // 17 страниц — выглядело зависанием.
      if (converted != null &&
          converted.format == 'pdf' &&
          _convertedPath != null) {
        return PdfPagesView(
          key: const ValueKey('canvas_pdf_edit'),
          path: _convertedPath!,
          renderer:
              widget.pdfRenderer ?? const ChannelPdfPageRenderer(),
          palette: p,
          onSave: _saveFile,
          onShare: _share,
          links: _convertedLinks,
          initialPage: _pdfPage,
          onPageChanged: (page) => _pdfPage = page,
          onTextTap: _onPdfTextTap,
          // L57: долгое нажатие выделяет текст и в правке, короткое
          // по-прежнему открывает блок.
          textLines: _pdfLinesPath == _convertedPath
              ? _pdfLines
              : const <PdfTextLine>[],
          onLoadTextLines: () => _ensurePdfLines(_convertedPath!),
          // L62: презентация листается слева направо.
          horizontal: _doc.contentType == 'presentation',
        );
      }
      return const Center(
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    switch (_doc.type) {
      case CanvasDocType.html:
        return CanvasHtmlPreview(
          key: ValueKey('canvas_html_edit_${_controller.text.hashCode}'),
          html: _controller.text,
          editMode: true,
          onBlockTap: _onHtmlBlockTap,
        );
      case CanvasDocType.markdown:
        return _buildMarkdownDocumentEditor(p);
      case CanvasDocType.code:
        return _buildCodeDocumentEditor(p);
    }
  }

  /// Код правится кусками нажатием, как остальные документы:
  /// исходник как режим интерфейса убран совсем.
  Widget _buildCodeDocumentEditor(Palette p) {
    final chunks = _mdChunks();
    if (chunks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text('Документ пуст.',
            style: TextStyle(color: p.muted, fontSize: 14)),
      );
    }
    return ListView.builder(
      key: const ValueKey('canvas_code_document'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: chunks.length,
      itemBuilder: (context, i) => InkWell(
        key: ValueKey('canvas_code_doc_block_$i'),
        onTap: _busy ? null : () => _editMdChunk(i),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            chunks[i],
            style: fontStyle(settings.codeFont,
                size: 13.5, color: p.text, height: 1.5),
          ),
        ),
      ),
    );
  }


  Widget _buildMarkdownDocumentEditor(Palette p) {
    final chunks = _mdChunks();
    if (chunks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text('Документ пуст.',
            style: TextStyle(color: p.muted, fontSize: 14)),
      );
    }
    return ListView.builder(
      key: const ValueKey('canvas_md_document'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: chunks.length,
      itemBuilder: (context, i) => InkWell(
        key: ValueKey('canvas_md_doc_block_$i'),
        onTap: _busy ? null : () => _editMdChunk(i),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: RichMarkdown(chunks[i]),
        ),
      ),
    );
  }

  List<String> _mdChunks() => _controller.text
      .split(RegExp(r'\n\s*\n'))
      .where((c) => c.trim().isNotEmpty)
      .toList();

  /// Компактный редактор одного блока снизу: текст, «Отмена» и
  /// «Сохранить», кнопки всегда на экране. Возвращает новый
  /// текст или null при отмене.
  Future<({String text, bool fragment, int? selectionStart, int? selectionEnd})?> _editTextSheet({
    required String initial,
    String? note,
  }) {
    return showModalBottomSheet<({String text, bool fragment, int? selectionStart, int? selectionEnd})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: settings.palette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _BlockEditSheet(initial: initial, note: note),
    );
  }

  /// Применить новый текст документа: версия + пересборка PDF
  /// тем же движком, оставаясь в правке на той же странице.
  Future<void> _applyDocumentText(String next) async {
    if (next == _controller.text) return;
    _controller.value = TextEditingValue(
      text: next,
      selection: const TextSelection.collapsed(offset: 0),
    );
    if (!await _saveManual()) return;
    if (_exportFormat == 'pdf' && mounted) {
      _changeExportFormat('pdf', keepEdit: true);
    } else if (_exportFormat == 'pptx' && mounted) {
      _changeExportFormat('pptx', keepEdit: true);
    }
  }

  Future<void> _editHtmlBlock(int index) async {
    final html = _controller.text;
    final blocks = extractHtmlTextBlocks(html);
    if (index < 0 || index >= blocks.length) return;
    final block = blocks[index];
    String? note;
    if (block.hasInlineMarkup && !_warnedInline) {
      _warnedInline = true;
      note = 'Оформление внутри изменённого абзаца '
          '(жирный, ссылки) упростится до текста.';
    }
    final edited =
        await _editTextSheet(initial: block.text, note: note);
    if (edited == null || !mounted) return;
    if (edited.fragment) {
      _addBlockFragment(
        block.innerStart,
        block.innerEnd,
        blockText: block.text,
        selectionStart: edited.selectionStart,
        selectionEnd: edited.selectionEnd,
      );
      return;
    }
    await _applyDocumentText(applyHtmlBlockEdits(
        html, blocks, <int, String>{index: edited.text}));
  }

  Future<void> _editMdChunk(int index) async {
    final chunks = _mdChunks();
    if (index < 0 || index >= chunks.length) return;
    final edited = await _editTextSheet(initial: chunks[index]);
    if (edited == null || !mounted) return;
    if (edited.fragment) {
      final start = _controller.text.indexOf(chunks[index]);
      if (start >= 0) {
        _addBlockFragment(
          start,
          start + chunks[index].length,
          blockText: chunks[index],
          selectionStart: edited.selectionStart,
          selectionEnd: edited.selectionEnd,
        );
      }
      return;
    }
    chunks[index] = edited.text;
    await _applyDocumentText(chunks.join('\n\n'));
  }

  /// Блок — фрагмент для переписывания моделью. L62: если в
  /// окошке блока выделено предложение/часть текста, в
  /// фрагменты добавляется именно выделенное, а не весь блок
  /// (Tedd, живой тест #1082); без выделения — весь блок, как
  /// раньше. Выделение ищется внутри блока документа: для
  /// markdown офсеты точные, для HTML с разметкой — поиском
  /// выделенного текста в сегменте блока.
  void _addBlockFragment(
    int start,
    int end, {
    String? blockText,
    int? selectionStart,
    int? selectionEnd,
  }) {
    final text = _controller.text;
    if (start < 0 || end > text.length || end <= start) return;
    if (blockText != null &&
        selectionStart != null &&
        selectionEnd != null &&
        selectionStart >= 0 &&
        selectionEnd <= blockText.length &&
        selectionEnd > selectionStart) {
      final selected =
          blockText.substring(selectionStart, selectionEnd);
      if (selected.trim().isNotEmpty) {
        final segment = text.substring(start, end);
        if (segment == blockText) {
          start += selectionStart;
          end = start + selected.length;
        } else {
          final at = segment.indexOf(selected);
          if (at >= 0) {
            end = start + at + selected.length;
            start = start + at;
          }
        }
      }
    }
    final candidate = CanvasFragment(
      start: start,
      end: end,
      text: text.substring(start, end),
    );
    final error = validateCanvasFragment(_fragments, candidate);
    if (error != null) {
      _snack(error);
      return;
    }
    setState(() {
      _fragments.add(candidate);
      _fragments.sort((a, b) => a.start.compareTo(b.start));
    });
  }

  void _onHtmlBlockTap(String text) {
    if (_busy) return;
    final blocks = extractHtmlTextBlocks(_controller.text);
    final index = matchPdfLineToBlock(
        text, blocks.map((b) => b.text).toList());
    if (index == null) {
      _snack('Не удалось определить абзац.');
      return;
    }
    _editHtmlBlock(index);
  }

  /// L57: строки PDF для правки нажатием и выделения долгим
  /// нажатием. Фоновый разбор после конвертации мог ещё не
  /// закончиться или быть пропущен (нет onMetaChanged) — тогда
  /// догружаем по первому обращению тем же PDFBox.
  Future<List<PdfTextLine>> _ensurePdfLines(String path) async {
    if (_pdfLinesPath == path) return _pdfLines;
    try {
      final result = widget.pdfInspectLoader != null
          ? await widget.pdfInspectLoader!(path)
          : await GentechDownloads.pdfInspect(path: path);
      _pdfLines = pdfTextLinesFromInspect(result?['lines']);
    } catch (_) {
      _pdfLines = const <PdfTextLine>[];
    }
    _pdfLinesPath = path;
    if (mounted) setState(() {});
    return _pdfLines;
  }

  /// Нажатие на текст страницы PDF: строка под пальцем из
  /// PDFBox, блок исходника по тексту строки, редактор блока.
  Future<void> _onPdfTextTap(int page, Offset normalized) async {
    if (_busy) {
      _snack('PDF ещё обновляется после правки…');
      return;
    }
    final path = _convertedPath;
    if (path == null) return;
    await _ensurePdfLines(path);
    if (!mounted) return;
    final line =
        pdfLineAtPoint(_pdfLines, page, normalized.dx, normalized.dy);
    if (line == null) {
      _snack('Нажмите на текст абзаца, который хотите изменить.');
      return;
    }
    if (_doc.type == CanvasDocType.html) {
      final blocks = extractHtmlTextBlocks(_controller.text);
      final index = matchPdfLineToBlock(
          line.text, blocks.map((b) => b.text).toList());
      if (index == null) {
        _snack('Не удалось определить абзац.');
        return;
      }
      await _editHtmlBlock(index);
    } else {
      final chunks = _mdChunks();
      final index = matchPdfLineToBlock(line.text, chunks);
      if (index == null) {
        _snack('Не удалось определить абзац.');
        return;
      }
      await _editMdChunk(index);
    }
  }

  Widget _buildModelBar(Palette p) {
    final runner = widget.editRunner;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_fragments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _fragments.length; i++)
                    InputChip(
                      key: ValueKey('canvas_fragment_chip_$i'),
                      label: Text(
                        'Фрагмент ${i + 1} · '
                        '${_fragments[i].text.length} симв. · '
                        '${_fragments[i].excerpt}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      onPressed: _busy
                          ? null
                          : () => _controller.selection = TextSelection(
                                baseOffset: _fragments[i].start
                                    .clamp(0, _controller.text.length),
                                extentOffset: _fragments[i].end
                                    .clamp(0, _controller.text.length),
                              ),
                      onDeleted: _busy
                          ? null
                          : () => setState(() => _fragments.removeAt(i)),
                    ),
                ],
              ),
            ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _controller,
            builder: (context, value, _) {
              final sel = value.selection;
              final hasFragment = sel.isValid && !sel.isCollapsed;
              return Row(
                children: [
                  Expanded(
                    child: Text(
                      runner == null
                          ? 'Переписать не получится: нет подключения.'
                          : _fragments.isNotEmpty
                              ? 'Перепишутся фрагменты: '
                                  '${_fragments.length} одной инструкцией.'
                              : hasFragment
                                  ? 'Перепишется выделенный фрагмент '
                                      '(${sel.end - sel.start} симв.).'
                                  : 'Без выделения перепишется весь '
                                      'документ.',
                      style: TextStyle(fontSize: 11.5, color: p.muted),
                    ),
                  ),
                  if (hasFragment && runner != null)
                    TextButton.icon(
                      key: const ValueKey('canvas_add_fragment'),
                      onPressed: _busy ? null : _addFragment,
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('Добавить фрагмент'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 4),
          // L57: свёрнуто — прежняя строка «поле + кнопка справа»;
          // при фокусе (или с текстом) поле почти во всю ширину,
          // текст переносится по словам и растёт до 5 строк с
          // внутренним скроллом дальше, кнопка под полем справа.
          Builder(builder: (_) {
            final expanded = _instructionExpanded;
            final field = TextField(
              key: const ValueKey('canvas_instruction'),
              controller: _instruction,
              focusNode: _instructionFocus,
              enabled: !_busy && runner != null,
              keyboardType: expanded
                  ? TextInputType.multiline
                  : TextInputType.text,
              textInputAction: expanded
                  ? TextInputAction.newline
                  : TextInputAction.send,
              minLines: 1,
              maxLines: expanded ? 5 : 1,
              onSubmitted:
                  expanded ? null : (_) => _runModelEdit(),
              decoration: InputDecoration(
                hintText: 'Что изменить? короче…',
                filled: true,
                fillColor: p.surface,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: p.accent),
                ),
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 10),
              ),
            );
            final button = FilledButton.icon(
              key: const ValueKey('canvas_model_button'),
              onPressed: _busy || runner == null ? null : _runModelEdit,
              icon: const Icon(Icons.auto_awesome_rounded, size: 17),
              label: const Text('Переписать'),
            );
            // Поле всегда на одном месте дерева (Column > Row >
            // Expanded): смена родителя пересоздала бы TextField
            // и потеряла фокус/клавиатуру в момент расширения.
            // Переезжает только кнопка: справа от поля свёрнуто,
            // под полем справа развёрнуто, поле занимает всю
            // ширину строки.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(child: field),
                    if (!expanded) ...[
                      const SizedBox(width: 8),
                      button,
                    ],
                  ],
                ),
                if (expanded) ...[
                  const SizedBox(
                    key: ValueKey('canvas_instruction_expanded'),
                    height: 8,
                  ),
                  Align(
                      alignment: Alignment.centerRight, child: button),
                ],
              ],
            );
          }),
        ],
      ),
    );
  }

  /// L40: закрепить текущее выделение фрагментом мультиправки.
  void _addFragment() {
    final text = _controller.text;
    final sel = _controller.selection;
    if (!sel.isValid || sel.isCollapsed) return;
    final start = sel.start.clamp(0, text.length);
    final end = sel.end.clamp(0, text.length);
    if (end <= start) return;
    final candidate = CanvasFragment(
      start: start,
      end: end,
      text: text.substring(start, end),
    );
    final error = validateCanvasFragment(_fragments, candidate);
    if (error != null) {
      _snack(error);
      return;
    }
    setState(() {
      _fragments.add(candidate);
      _fragments.sort((a, b) => a.start.compareTo(b.start));
    });
    // Схлопнуть выделение в конец участка: следующее выделение
    // человек делает заново, а не расширяет это.
    _controller.selection = TextSelection.collapsed(offset: end);
  }

  Future<void> _runModelEdit() async {
    final runner = widget.editRunner;
    final instruction = _instruction.text.trim();
    if (runner == null || _busy) return;
    if (instruction.isEmpty) {
      _snack('Напишите, что изменить.');
      return;
    }
    // Снимок состояния на момент запроса: пока модель думает,
    // пользователь может править текст дальше — применение потом
    // проверяет совпадение, а не пишет по старым офсетам вслепую.
    final baseText = _controller.text;
    final sel = _controller.selection;
    final hasFragment = sel.isValid && !sel.isCollapsed &&
        sel.start >= 0 &&
        sel.end <= baseText.length;
    final fragment =
        hasFragment ? baseText.substring(sel.start, sel.end) : null;
    // Добавленные фрагменты сверяем с текущим текстом до запроса:
    // документ могли править руками после добавления.
    if (_fragments.isNotEmpty) {
      final stale = _fragments.any((f) =>
          f.end > baseText.length ||
          baseText.substring(f.start, f.end) != f.text);
      if (stale) {
        _snack('Документ изменился после добавления фрагментов: '
            'выделите участки заново.');
        setState(() => _fragments.clear());
        return;
      }
    }
    // Один добавленный блок — обычный одиночный фрагмент, а не
    // мультиформат с разделителями: человек нажал один абзац.
    final singleBlock =
        _fragments.length == 1 ? _fragments.first : null;
    final request = CanvasEditRequest(
      instruction: instruction,
      type: _doc.type,
      language: _doc.language,
      contentType: _doc.contentType,
      title: _doc.title,
      documentText: baseText,
      fragment: singleBlock?.text ??
          (_fragments.isEmpty ? fragment : null),
      fragments: singleBlock != null
          ? const <CanvasFragment>[]
          : List<CanvasFragment>.of(_fragments),
    );
    setState(() => _busy = true);
    CanvasEditOutcome outcome;
    try {
      outcome = await runner(request);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        _snack('Модель не смогла переписать: $e');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (outcome.text.trim().isEmpty) {
      _snack('Модель вернула пустой текст, документ не изменён.');
      return;
    }
    if (request.isMultiFragment) {
      final replacements = parseCanvasMultiEditResult(
          outcome.text, request.fragments.length);
      if (replacements == null) {
        _snack('Модель вернула фрагменты не по форме '
            '(${request.fragments.length} шт. с разделителями), '
            'документ не изменён.');
        return;
      }
      await _showMultiEditPreview(
        request: request,
        replacements: replacements,
        costLabel: outcome.costLabel,
      );
      return;
    }
    await _showEditPreview(
      request: request,
      outcome: outcome,
      baseText: baseText,
      fragmentStart: singleBlock?.start ??
          (hasFragment ? sel.start : null),
      fragmentEnd: singleBlock?.end ?? (hasFragment ? sel.end : null),
    );
  }

  /// L63: принятая правка markdown-документа нормализуется как
  /// при создании: ссылки-домены из абзацев убираются, полные
  /// адреса собираются «Источниками» в конце, [1] сохраняется.
  /// Презентация не трогается: подписи на слайдах и слайд
  /// источников — её контракт (L62).
  String _normalizeAcceptedEdit(String text) {
    if (_doc.type != CanvasDocType.markdown ||
        _doc.contentType == 'presentation') {
      return text;
    }
    return normalizeDocumentMarkdown(text);
  }

  Future<void> _showEditPreview({
    required CanvasEditRequest request,
    required CanvasEditOutcome outcome,
    required String baseText,
    required int? fragmentStart,
    required int? fragmentEnd,
  }) async {
    final p = settings.palette;
    final before = request.fragment ?? baseText;
    final diff = canvasLineDiff(before, outcome.text);
    final accepted = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        // L35-sheet-inset: отступ из контекста шторки, не экрана —
        // вызывающий контекст может оказаться внутри SafeArea, где
        // viewPadding уже ноль (баг листа форматов L34).
        final bottomInset = MediaQuery.viewPaddingOf(ctx).bottom;
        Widget lines(List<String> ls, Color color, String sign) {
          const cap = 40;
          final shown = ls.take(cap).toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final l in shown)
                Text(
                  '$sign $l',
                  style: fontStyle(settings.codeFont,
                      size: 12.5, color: color, height: 1.4),
                ),
              if (ls.length > cap)
                Text(
                  '… и ещё ${ls.length - cap} строк',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
            ],
          );
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                request.isFragment
                    ? 'Переписанный фрагмент'
                    : 'Переписанный документ',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: p.text,
                  ),
                ),
                if (outcome.costLabel.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      outcome.costLabel,
                      style: TextStyle(fontSize: 12, color: p.muted),
                    ),
                  ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (diff.removed.isNotEmpty)
                          lines(diff.removed,
                              const Color(0xFFB3261E), '−'),
                        if (diff.added.isNotEmpty)
                          lines(diff.added, const Color(0xFF2E7D32), '+'),
                        if (diff.removed.isEmpty && diff.added.isEmpty)
                          Text(
                            'Модель вернула тот же текст.',
                            style: TextStyle(color: p.muted),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('canvas_reject'),
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Отклонить'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('canvas_accept'),
                        onPressed: () => Navigator.of(ctx).pop(true),
                        child: const Text('Принять'),
                      ),
                    ),
                  ],
              ),
            ],
          ),
        );
      },
    );
    if (accepted != true || !mounted) return;

    // Применение с проверкой: документ мог измениться, пока запрос
    // летел или висело превью.
    final String newText;
    if (request.isFragment) {
      final result = replaceCanvasFragment(
        currentText: _controller.text,
        start: fragmentStart!,
        end: fragmentEnd!,
        fragment: request.fragment!,
        replacement: outcome.text,
      );
      if (result is CanvasReplaceMismatch) {
        _snack('Документ изменился, пока модель работала: '
            'фрагмент больше не совпадает, правка не применена.');
        return;
      }
      newText = _normalizeAcceptedEdit((result as CanvasReplaceOk).text);
    } else {
      if (_controller.text != baseText) {
        _snack('Документ изменился, пока модель работала: '
            'правка целиком не применена.');
        return;
      }
      newText = _normalizeAcceptedEdit(outcome.text);
    }
    try {
      await widget.store.appendVersion(
        _doc,
        text: newText,
        origin: 'Правка: ${request.instruction}',
      );
    } on CanvasTooLargeException catch (e) {
      _snack(e.toString());
      return;
    } catch (_) {
      _snack('Не удалось сохранить правку.');
      return;
    }
    if (!mounted) return;
    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(
        offset: request.isFragment
            ? (fragmentStart! + outcome.text.length)
                .clamp(0, newText.length)
            : 0,
      ),
    );
    _instruction.clear();
    setState(() {});
    _snack(outcome.costLabel.isEmpty
        ? 'Правка принята, создана версия.'
        : 'Правка принята · ${outcome.costLabel}');
  }

  /// L40: дифф мультиправки по каждому фрагменту с галочками.
  /// Принятые применяются одной версией; изменившийся фрагмент
  /// честно пропускается с пометкой в снеке.
  Future<void> _showMultiEditPreview({
    required CanvasEditRequest request,
    required List<String> replacements,
    required String costLabel,
  }) async {
    final p = settings.palette;
    final accepted = await showModalBottomSheet<Set<int>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final bottomInset = MediaQuery.viewPaddingOf(ctx).bottom;
        final chosen = <int>{
          for (var i = 0; i < request.fragments.length; i++) i
        };
        Widget lines(List<String> ls, Color color, String sign) {
          const cap = 20;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final l in ls.take(cap))
                Text('$sign $l',
                    style: fontStyle(settings.codeFont,
                        size: 12.5, color: color, height: 1.4)),
              if (ls.length > cap)
                Text('… и ещё ${ls.length - cap} строк',
                    style: TextStyle(fontSize: 12, color: p.muted)),
            ],
          );
        }

        return StatefulBuilder(
          builder: (ctx, setSheetState) => Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottomInset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Переписанные фрагменты · ${request.fragments.length}',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: p.text),
                ),
                if (costLabel.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(costLabel,
                        style: TextStyle(fontSize: 12, color: p.muted)),
                  ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0;
                            i < request.fragments.length;
                            i++) ...[
                          CheckboxListTile(
                            key: ValueKey('canvas_fragment_accept_$i'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity:
                                ListTileControlAffinity.leading,
                            value: chosen.contains(i),
                            onChanged: (v) => setSheetState(() {
                              if (v ?? false) {
                                chosen.add(i);
                              } else {
                                chosen.remove(i);
                              }
                            }),
                            title: Text(
                              'Фрагмент ${i + 1} · '
                              '${request.fragments[i].excerpt}',
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: p.text),
                            ),
                          ),
                          Builder(builder: (_) {
                            final diff = canvasLineDiff(
                                request.fragments[i].text,
                                replacements[i]);
                            return Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                if (diff.removed.isNotEmpty)
                                  lines(diff.removed,
                                      const Color(0xFFB3261E), '−'),
                                if (diff.added.isNotEmpty)
                                  lines(diff.added,
                                      const Color(0xFF2E7D32), '+'),
                                if (diff.removed.isEmpty &&
                                    diff.added.isEmpty)
                                  Text('Модель вернула тот же текст.',
                                      style:
                                          TextStyle(color: p.muted)),
                              ],
                            );
                          }),
                          const SizedBox(height: 10),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('canvas_multi_reject'),
                        onPressed: () => Navigator.of(ctx).pop(null),
                        child: const Text('Отклонить'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('canvas_multi_accept'),
                        onPressed: chosen.isEmpty
                            ? null
                            : () => Navigator.of(ctx)
                                .pop(Set<int>.of(chosen)),
                        child: Text('Принять · ${chosen.length}',
                            maxLines: 1, softWrap: false),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (accepted == null || accepted.isEmpty || !mounted) return;
    final result = applyCanvasFragments(
      currentText: _controller.text,
      fragments: request.fragments,
      replacements: replacements,
      accepted: accepted,
    );
    final applied = accepted.length - result.skipped.length;
    if (applied <= 0) {
      _snack('Документ изменился, пока модель работала: '
          'фрагменты больше не совпадают, правки не применены.');
      return;
    }
    final normalizedText = _normalizeAcceptedEdit(result.text);
    try {
      await widget.store.appendVersion(
        _doc,
        text: normalizedText,
        origin: 'Правка: ${request.instruction} '
            '(фрагментов: ${request.fragments.length})',
      );
    } on CanvasTooLargeException catch (e) {
      _snack(e.toString());
      return;
    } catch (_) {
      _snack('Не удалось сохранить правку.');
      return;
    }
    if (!mounted) return;
    _controller.value = TextEditingValue(
      text: normalizedText,
      selection: const TextSelection.collapsed(offset: 0),
    );
    _instruction.clear();
    setState(() => _fragments.clear());
    final skippedNote = result.skipped.isEmpty
        ? ''
        : ' Не применены изменившиеся фрагменты: '
            '${result.skipped.map((i) => i + 1).join(', ')}.';
    _snack('Принято фрагментов: $applied, создана одна версия.'
        '$skippedNote'
        '${costLabel.isEmpty ? '' : ' · $costLabel'}');
  }

  void _showVersions(Palette p) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        // L35-sheet-inset: см. шторку диффа выше.
        final bottomInset = MediaQuery.viewPaddingOf(ctx).bottom;
        final versions = _doc.versions;
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottomInset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Версии · ${versions.length}',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView.builder(
                    key: const ValueKey('canvas_versions_list'),
                    shrinkWrap: true,
                    itemCount: versions.length,
                    itemBuilder: (_, i) {
                      final index = versions.length - 1 - i;
                      final v = versions[index];
                      final isCurrent = index == versions.length - 1;
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          v.origin.isEmpty ? 'Версия' : v.origin,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, color: p.text),
                        ),
                        subtitle: Text(
                          '${_stamp(v.createdAt)} · ${v.text.length} симв.'
                          '${isCurrent ? ' · текущая' : ''}',
                          style: TextStyle(fontSize: 12, color: p.muted),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              key: ValueKey('canvas_version_preview_$index'),
                              tooltip: 'Посмотреть',
                              icon: const Icon(Icons.visibility_rounded,
                                  size: 18),
                              onPressed: () => _previewVersion(ctx, p, v),
                            ),
                            if (!isCurrent)
                              IconButton(
                                key: ValueKey('canvas_rollback_$index'),
                                tooltip: 'Откатить к этой версии',
                                icon: const Icon(Icons.restore_rounded,
                                    size: 18),
                                onPressed: () async {
                                  final ok = await widget.store
                                      .rollbackTo(_doc, index);
                                  if (!ctx.mounted) return;
                                  Navigator.of(ctx).pop();
                                  if (!mounted) return;
                                  if (ok) {
                                    _controller.text = _doc.text;
                                    _fragments.clear();
                                    setState(() {});
                                    _snack('Откат выполнен, '
                                        'создана новая версия.');
                                    // L56: восстановленный документ
                                    // показывается в том же виде,
                                    // что до отката: PDF страницами
                                    // пересобирается сам, без
                                    // выхода и ручной пересборки.
                                    if (_exportFormat == 'pdf' ||
                                        _exportFormat == 'txt' ||
                                        _exportFormat == 'csv') {
                                      _changeExportFormat(
                                        _exportFormat,
                                        keepEdit:
                                            _mode == _CanvasMode.edit,
                                      );
                                    }
                                  }
                                },
                              ),
                          ],
                        ),
                      );
                    },
                  ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _previewVersion(BuildContext ctx, Palette p, CanvasVersion v) {
    // L56: версия показывается документом, а не исходным кодом:
    // HTML отрисованным текстом, markdown отрисованным. Код
    // HTML — только явным выбором пользователя кнопкой «Код»
    // (Tedd: «HTML можно и кодом показывать и нормальным
    // текстом»), неожиданно в код не бросает. Код документа-
    // кода показывается как есть: это его содержание.
    var showCode = false;
    showDialog<void>(
      context: ctx,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setDialogState) => AlertDialog(
          backgroundColor: p.surface,
          title: Text(
            v.origin.isEmpty ? 'Версия' : v.origin,
            style: TextStyle(fontSize: 15, color: p.text),
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: MediaQuery.sizeOf(dctx).height * 0.6,
            child: switch (_doc.type) {
              CanvasDocType.html when !showCode => CanvasHtmlPreview(
                  key: const ValueKey('canvas_version_html'),
                  html: v.text,
                ),
              CanvasDocType.markdown => SingleChildScrollView(
                  child: RichMarkdown(v.text),
                ),
              _ => SingleChildScrollView(
                  child: SelectableText(
                    v.text,
                    style: fontStyle(
                      settings.codeFont,
                      size: 13,
                      color: p.text,
                      height: 1.45,
                    ),
                  ),
                ),
            },
          ),
          actions: [
            if (_doc.type == CanvasDocType.html)
              TextButton(
                key: const ValueKey('canvas_version_code_toggle'),
                onPressed: () =>
                    setDialogState(() => showCode = !showCode),
                child: Text(showCode ? 'Документ' : 'Код'),
              ),
            TextButton(
              onPressed: () => Navigator.of(dctx).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      ),
    );
  }

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.day)}.${two(t.month)}.${t.year} '
        '${two(t.hour)}:${two(t.minute)}';
  }

  // L47-аудит: шрифты — общий кэш процесса, а не 4 загрузки на
  // каждый экспорт мимо него.
  Future<CanvasPdfFonts> _pdfFonts() => loadCanvasPdfFonts();

  /// Байты экспорта в формате, выбранном в шапке.
  Future<({String name, Uint8List bytes, String mime})>
      _exportData() async {
    // «Поделиться»/«Сохранить» сразу после выбора формата в том
    // же меню ждут конвертацию, а не молча ничего не делают.
    if (_converting != null) await _converting;
    final converted = _converted;
    if (converted != null &&
        converted.format == _exportFormat &&
        _convertedHash == generatedFileSourceHash(_controller.text)) {
      return (
        name: converted.fileName,
        bytes: converted.bytes,
        mime: converted.mimeType,
      );
    }
    return buildCanvasExportData(
      title: _doc.title,
      text: _controller.text,
      type: _doc.type,
      language: _doc.language,
      format: _exportFormat,
      contentType: _doc.contentType,
      fontsLoader: _pdfFonts,
      htmlPdfPrinter: widget.htmlPdfPrinter,
    );
  }

  Future<void> _share() async {
    if (_busy && _converting == null) return;
    setState(() => _busy = true);
    try {
      final data = await _exportData();
      final tmp = await getTemporaryDirectory();
      final file = File('${tmp.path}/${data.name}');
      await file.writeAsBytes(data.bytes, flush: true);
      if (mounted) setState(() => _busy = false);
      await Share.shareXFiles([XFile(file.path, mimeType: data.mime)]);
    } catch (_) {
      if (mounted) setState(() => _busy = false);
      _snack(_exportFormat == 'pdf'
          ? 'Не удалось создать PDF, документ не изменён.'
          : 'Не удалось поделиться файлом.');
    }
  }

  /// Сохранение в публичную Download/GenTech через MediaStore;
  /// фолбэк — прежняя папка приложения. Снек показывает точный
  /// путь, чтобы файл находился в файловом менеджере.
  Future<void> _saveFile() async {
    if (_busy && _converting == null) return;
    setState(() => _busy = true);
    try {
      final data = await _exportData();
      final saved = await saveCanvasExport(
        fileName: data.name,
        mimeType: data.mime,
        bytes: data.bytes,
        downloadsSaver: GentechDownloads.saveToDownloads,
        fallbackDirectory: () async {
          final docs = await getApplicationDocumentsDirectory();
          return Directory('${docs.path}/GenTech/files');
        },
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(saved.inPublicDownloads
          ? 'Сохранено: ${saved.path}'
          : 'Сохранено в папку приложения: ${saved.path}');
    } catch (_) {
      if (mounted) setState(() => _busy = false);
      _snack(_exportFormat == 'pdf'
          ? 'Не удалось создать PDF, документ не изменён.'
          : 'Не удалось сохранить файл.');
    }
  }
}

/// L46: внешняя ссылка HTML-превью, которую можно открыть по
/// явному нажатию пользователя. Только http/https/mailto;
/// javascript:, data:, file: и прочее не открывается никогда.
Uri? htmlPreviewExternalUri(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return null;
  if (uri.scheme == 'http' || uri.scheme == 'https') {
    return uri.host.isEmpty ? null : uri;
  }
  if (uri.scheme == 'mailto' && uri.path.isNotEmpty) return uri;
  return null;
}

/// HTML-превью Canvas: локальный HTML из строки в WebView.
/// L49-B4: изоляция как в печатном пути — документ санитизируется
/// (script/iframe/object/embed/form/base/link, on*-обработчики,
/// опасные протоколы и внешние ресурсы вырезаны), CSP script-src
/// 'none' + default-src 'none' режет скрипты, сеть и file/content,
/// навигация разрешена только самой странице about:blank, baseUrl
/// не задаётся. Код модели не выполняется. JavaScriptMode при этом
/// unrestricted ровно ради доверенной логики приложения: слушатель
/// нажатий (ссылки/блоки редактора) вставляется самим приложением
/// через evaluateJavascript после загрузки; в документе скриптов
/// не остаётся, а CSP запрещает inline/eval, поэтому выполнить
/// свой код или дотянуться до каналов страница не может.
/// Лист редактора блока: поле занимает доступную высоту, кнопки
/// закреплены снизу и не уезжают за экран за длинным абзацем.
class _BlockEditSheet extends StatefulWidget {
  final String initial;
  final String? note;

  const _BlockEditSheet({required this.initial, this.note});

  @override
  State<_BlockEditSheet> createState() => _BlockEditSheetState();
}

class _BlockEditSheetState extends State<_BlockEditSheet> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = settings.palette;
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
          16, 14, 16, 14 + media.viewInsets.bottom),
      child: SizedBox(
        height: media.size.height * 0.45,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('canvas_block_sheet_field'),
                controller: _controller,
                autofocus: true,
                enableInteractiveSelection: true,
                expands: true,
                maxLines: null,
                minLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: fontStyle(settings.bodyFont,
                    size: 15, color: p.text, height: 1.45),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  hintText: 'Текст',
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                widget.note ??
                    'Выделите предложение — в фрагменты попадёт '
                        'только оно; без выделения — весь блок.',
                style: TextStyle(fontSize: 12, color: p.muted),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(
                  key: const ValueKey('canvas_block_sheet_fragment'),
                  onPressed: () {
                    // L62: выделение внутри окошка — фрагмент
                    // именно оно. Текст в окошке правили руками —
                    // офсеты к документу не привязать, честно
                    // берём весь блок.
                    final sel = _controller.selection;
                    final hasSelection =
                        _controller.text == widget.initial &&
                            sel.isValid &&
                            !sel.isCollapsed &&
                            sel.start >= 0 &&
                            sel.end <= _controller.text.length;
                    Navigator.of(context).pop((
                      text: _controller.text,
                      fragment: true,
                      selectionStart: hasSelection ? sel.start : null,
                      selectionEnd: hasSelection ? sel.end : null,
                    ));
                  },
                  child: const Text('В фрагменты'),
                ),
                const Spacer(),
                TextButton(
                  key: const ValueKey('canvas_block_sheet_cancel'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Отмена'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey('canvas_block_sheet_save'),
                  onPressed: () => Navigator.of(context).pop((
                        text: _controller.text,
                        fragment: false,
                        selectionStart: null,
                        selectionEnd: null,
                      )),
                  child: const Text('Сохранить'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class CanvasHtmlPreview extends StatefulWidget {
  final String html;

  /// Открытие внешней ссылки по нажатию; в тестах подменяется,
  /// по умолчанию системный браузер.
  final Future<bool> Function(Uri uri)? onOpenExternalLink;

  /// L48: режим правки документа: нажатие на текстовый блок
  /// отдаёт его текст наружу для редактора, ссылки не открываются.
  final bool editMode;
  final void Function(String text)? onBlockTap;

  const CanvasHtmlPreview({
    super.key,
    required this.html,
    this.onOpenExternalLink,
    this.editMode = false,
    this.onBlockTap,
  });

  @override
  State<CanvasHtmlPreview> createState() => _CanvasHtmlPreviewState();
}

class _CanvasHtmlPreviewState extends State<CanvasHtmlPreview> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;

  String _isolatedHtml(String code) =>
      isolateHtmlDocument(prepareHtmlDocument(code));

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      late final WebViewController controller;
      controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFFFFFFFF))
        // L46: клик по внешней ссылке перехватываем в странице и
        // открываем снаружи по явному нажатию. Раньше навигация
        // просто блокировалась: нажатие было, ничего не
        // происходило. Автоматическая навигация и редиректы
        // по-прежнему запрещены делегатом ниже, открывается
        // только то, на что нажал пользователь.
        ..addJavaScriptChannel(
          'GentechBlock',
          onMessageReceived: (message) {
            widget.onBlockTap?.call(message.message);
          },
        )
        ..addJavaScriptChannel(
          'GentechLink',
          onMessageReceived: (message) async {
            final uri = htmlPreviewExternalUri(message.message);
            if (uri == null) return;
            final open = widget.onOpenExternalLink;
            if (open != null) {
              await open(uri);
            } else {
              await launchUrl(uri,
                  mode: LaunchMode.externalApplication);
            }
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) async {
              try {
                await controller.runJavaScript(
                  widget.editMode
                      ? "document.addEventListener('click',function(e){"
                          "var b=e.target.closest?e.target.closest("
                          "'h1,h2,h3,h4,h5,h6,p,li,td,th,blockquote,"
                          "figcaption,dt,dd,caption,summary'):null;"
                          "if(!b)return;e.preventDefault();"
                          "GentechBlock.postMessage("
                          "(b.innerText||b.textContent||'').trim());"
                          "},true);"
                      : "document.addEventListener('click',function(e){"
                          "var a=e.target.closest?e.target.closest('a[href]'):null;"
                          "if(!a)return;"
                          "var h=a.href||'';"
                          "if(h.indexOf('http://')===0||h.indexOf('https://')===0||"
                          "h.indexOf('mailto:')===0){e.preventDefault();"
                          "GentechLink.postMessage(h);}},true);",
                );
              } catch (_) {
                // Страница без DOM/скриптов: ссылки останутся
                // заблокированной навигацией, превью не ломается.
              }
            },
            onNavigationRequest: (request) {
              // Только сама локальная страница и её якоря: внешние
              // ссылки открывает доверенный слушатель снаружи по
              // явному нажатию, навигация документа запрещена вся.
              final url = request.url.toLowerCase();
              if (url == 'about:blank' ||
                  url.startsWith('about:blank#')) {
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
          ),
        );
      _controller = controller;
      await controller
          .loadHtmlString(_isolatedHtml(widget.html))
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Не удалось загрузить HTML-превью.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null || _error != null) {
      final p = settings.palette;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _error ?? 'Не удалось загрузить HTML-превью.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.muted, fontSize: 14),
          ),
        ),
      );
    }
    return Stack(
      children: [
        WebViewWidget(controller: controller),
        if (_loading)
          const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ],
    );
  }
}
