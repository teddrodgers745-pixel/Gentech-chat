// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';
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
        generatedFilePagesLabel,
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
import 'export_menu.dart';
import 'file_viewer_screen.dart'
    show ChannelPdfPageRenderer, PdfPageRenderer, PdfPagesView;
import 'html_blocks.dart';
import 'generated_file_service.dart'
    show
        GeneratedFileData,
        GeneratedFileSource,
        HtmlPdfPrinter,
        PdfExportService,
        loadCanvasPdfFonts,
        storeGeneratedFileData;
import 'pdf_link_annotations.dart'
    show PdfLinkAnnotation, loadPdfLinkAnnotations;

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
List<String> canvasExportFormats(CanvasDocType type, String language) {
  return switch (type) {
    CanvasDocType.markdown => const <String>['md', 'pdf', 'txt'],
    CanvasDocType.html => const <String>['html', 'pdf', 'txt'],
    CanvasDocType.code => <String>[
        canvasExportExtension(type, language),
        'pdf',
        'txt',
      ].toSet().toList(),
  };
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
    _ => '.$format',
  };
}

/// Формат по умолчанию — по типу документа; предвыбор (например,
/// Canvas открыли из карточки PDF-файла в чате) принимается
/// только если формат этому типу документа доступен.
String canvasInitialExportFormat(
  CanvasDocType type,
  String language,
  String? initial,
) {
  final formats = canvasExportFormats(type, language);
  final wanted = (initial ?? '').trim().toLowerCase();
  return formats.contains(wanted) ? wanted : formats.first;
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
  Future<CanvasPdfFonts> Function()? fontsLoader,
  HtmlPdfPrinter? htmlPdfPrinter,
}) async {
  final data = await PdfExportService.buildSnapshot(
    source: GeneratedFileSource(
      title: title,
      text: text,
      type: type,
      language: language,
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

  /// L46: формат изменён в Canvas и файл пересобран — карточка в
  /// чате показывает новый формат/размер/страницы, как после
  /// смены формата в просмотрщике.
  final void Function(GeneratedFileMeta meta)? onMetaChanged;

  /// Инъекции для тестов: фейковый печатный движок и рендер
  /// страниц PDF без Android.
  final HtmlPdfPrinter? htmlPdfPrinter;
  final PdfPageRenderer? pdfRenderer;

  const CanvasScreen({
    super.key,
    required this.document,
    required this.store,
    this.editRunner,
    this.initialExportFormat,
    this.onMetaChanged,
    this.htmlPdfPrinter,
    this.pdfRenderer,
  });

  @override
  State<CanvasScreen> createState() => _CanvasScreenState();
}

enum _CanvasMode { preview, edit }

class _CanvasScreenState extends State<CanvasScreen> {
  late final TextEditingController _controller;
  final TextEditingController _instruction = TextEditingController();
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

  /// L47: правка HTML текстом по блокам (замечание Tedd: в
  /// «Правке» был исходный код). true — блоки обычным текстом,
  /// false — явный режим «Исходник» с кодом. Снимок HTML и блоки
  /// фиксируются при входе в блочную правку; правки блоков
  /// собираются обратно в _controller.text, дизайн вне изменённых
  /// блоков сохраняется байт-в-байт.
  bool _htmlBlockEdit = true;

  /// L47 (уточнение Tedd): выбранный формат — состояние экрана
  /// целиком. Конвертировал в PDF — правка тоже PDF текстом по
  /// блокам с пересборкой PDF при сохранении, а исходный HTML
  /// доступен только явной кнопкой «Исходник».
  bool _pdfSourceEdit = false;
  String? _mdBlockBase;
  List<String> _mdChunks = const <String>[];
  final Map<int, TextEditingController> _mdBlockControllers =
      <int, TextEditingController>{};
  String? _blockBaseHtml;
  List<HtmlTextBlock> _blocks = const <HtmlTextBlock>[];
  final Map<int, TextEditingController> _blockControllers =
      <int, TextEditingController>{};

  CanvasDocument get _doc => widget.document;
  bool get _dirty => _controller.text != _doc.text;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _doc.text);
    _controller.addListener(_onTextChanged);
    _exportFormat = canvasInitialExportFormat(
      _doc.type,
      _doc.language,
      widget.initialExportFormat,
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _instruction.dispose();
    for (final c in _blockControllers.values) {
      c.dispose();
    }
    for (final c in _mdBlockControllers.values) {
      c.dispose();
    }
    super.dispose();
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
    // Правка в формате PDF/TXT: после сохранения пересобираем
    // файл тем же движком, чтобы просмотр и подпись были про
    // выбранный формат, а не про исходник.
    if (mode == _CanvasMode.preview &&
        (_exportFormat == 'pdf' || _exportFormat == 'txt') &&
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
          canvasExportFormats(_doc.type, _doc.language).first;
      return isDefault
          ? _typeLabel
          : canvasExportFormatLabel(
              _exportFormat, _doc.type, _doc.language);
    }
    final parts = <String>[
      canvasExportFormatLabel(converted.format, _doc.type, _doc.language),
      generatedFileSizeLabel(converted.bytes.length),
      if (converted.pageCount != null)
        generatedFilePagesLabel(converted.pageCount!),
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
      formats: canvasExportFormats(_doc.type, _doc.language),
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
  void _changeExportFormat(String format) {
    if (format == _exportFormat &&
        _converted != null &&
        _convertedHash == generatedFileSourceHash(_controller.text)) {
      return;
    }
    final future = _convertExportFormat(format);
    _converting = future;
  }

  Future<void> _convertExportFormat(String format) async {
    final token = ++_convertToken;
    final previousFormat = _converted?.format ?? _exportFormat;
    // Несохранённая ручная правка сначала становится версией,
    // чтобы карточка и превью соответствовали документу.
    if (_dirty && !await _saveManual()) return;
    if (!mounted || token != _convertToken) return;
    setState(() {
      _busy = true;
      _exportFormat = format;
      _mode = _CanvasMode.preview;
    });
    try {
      final source = GeneratedFileSource(
        title: _doc.title,
        text: _controller.text,
        type: _doc.type,
        language: _doc.language,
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
      if (data.format == 'pdf' && widget.onMetaChanged != null) {
        path = meta != null &&
                meta.localPath.isNotEmpty &&
                await File(meta.localPath).exists()
            ? meta.localPath
            : await _writeTempPdf(data);
      }
      final links = path == null
          ? const <PdfLinkAnnotation>[]
          : await loadPdfLinkAnnotations(path: path, bytes: data.bytes);
      if (!mounted || token != _convertToken) return;
      setState(() {
        _busy = false;
        _converted = data;
        _convertedPath = path;
        _convertedHash = generatedFileSourceHash(source.text);
        _convertedLinks = links;
      });
      if (meta != null) widget.onMetaChanged?.call(meta);
    } catch (_) {
      if (!mounted || token != _convertToken) return;
      setState(() {
        _busy = false;
        _exportFormat = previousFormat;
      });
      _snack('Не удалось собрать файл в формате '
          '${canvasExportFormatLabel(format, _doc.type, _doc.language)}. '
          'Документ не изменён.');
    }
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
                          onSelectionChanged: _busy
                              ? null
                              : (s) => _setMode(s.first),
                          style: const ButtonStyle(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        const Spacer(),
                        if (_dirty)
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
    if (converted != null &&
        _convertedHash == generatedFileSourceHash(_controller.text) &&
        converted.format == _exportFormat) {
      // Показан именно выбранный формат, как в просмотрщике.
      if (converted.format == 'pdf' && _convertedPath != null) {
        return PdfPagesView(
          key: ValueKey('canvas_pdf_preview_${_convertedPath!}'),
          path: _convertedPath!,
          renderer:
              widget.pdfRenderer ?? const ChannelPdfPageRenderer(),
          palette: p,
          onSave: _saveFile,
          onShare: _share,
          links: _convertedLinks,
        );
      }
      if (converted.format == 'txt') {
        return SingleChildScrollView(
          key: const ValueKey('canvas_text_preview'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          child: SelectableText(
            utf8.decode(converted.bytes, allowMalformed: true),
            style: fontStyle(
              settings.codeFont,
              size: 13.5,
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

  Widget _buildEditor(Palette p) {
    if ((_exportFormat == 'pdf' || _exportFormat == 'txt') &&
        _doc.type != CanvasDocType.code) {
      return _buildConvertedFormatEditor(p);
    }
    if (_doc.type == CanvasDocType.html) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
            child: Row(
              children: [
                ChoiceChip(
                  key: const ValueKey('canvas_html_blocks_mode'),
                  label: const Text('Текст по блокам'),
                  selected: _htmlBlockEdit,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                            _htmlBlockEdit = true;
                            _blockBaseHtml = null;
                          }),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  key: const ValueKey('canvas_html_source_mode'),
                  label: const Text('Исходник'),
                  selected: !_htmlBlockEdit,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                            _htmlBlockEdit = false;
                            _blockBaseHtml = null;
                          }),
                ),
              ],
            ),
          ),
          Expanded(
            child: _htmlBlockEdit
                ? _buildHtmlBlockEditor(p)
                : _buildSourceEditor(p),
          ),
        ],
      );
    }
    return _buildSourceEditor(p);
  }

  /// L47: правка в выбранном формате PDF/TXT. Текст правится по
  /// блокам содержимого, сохранение пересобирает файл тем же
  /// движком; исходник — только явной кнопкой.
  Widget _buildConvertedFormatEditor(Palette p) {
    final formatLabel =
        canvasExportFormatLabel(_exportFormat, _doc.type, _doc.language);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: Row(
            children: [
              ChoiceChip(
                key: const ValueKey('canvas_pdf_blocks_mode'),
                label: Text('Правка $formatLabel по блокам'),
                selected: !_pdfSourceEdit,
                onSelected: _busy
                    ? null
                    : (_) => setState(() {
                          _pdfSourceEdit = false;
                          _blockBaseHtml = null;
                          _mdBlockBase = null;
                        }),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                key: const ValueKey('canvas_pdf_source_mode'),
                label: const Text('Исходник'),
                selected: _pdfSourceEdit,
                onSelected: _busy
                    ? null
                    : (_) => setState(() => _pdfSourceEdit = true),
              ),
            ],
          ),
        ),
        if (!_pdfSourceEdit)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Текст правится по блокам, при переходе к просмотру '
                '$formatLabel пересоберётся из обновлённого содержимого.',
                style: TextStyle(fontSize: 12, color: p.muted),
              ),
            ),
          ),
        Expanded(
          child: _pdfSourceEdit
              ? _buildSourceEditor(p)
              : _doc.type == CanvasDocType.html
                  ? _buildHtmlBlockEditor(p)
                  : _buildMarkdownBlockEditor(p),
        ),
      ],
    );
  }

  /// Блоки markdown для правки в формате PDF: абзацы, заголовки и
  /// списки кусками по пустым строкам, разметка внутри куска
  /// сохраняется как текст markdown.
  Widget _buildMarkdownBlockEditor(Palette p) {
    final base = _mdBlockBase;
    if (base == null ||
        (_controller.text != base &&
            _controller.text != _joinMdChunks())) {
      _mdBlockBase = _controller.text;
      _mdChunks = _mdBlockBase!
          .split(RegExp(r'\n\s*\n'))
          .where((c) => c.trim().isNotEmpty)
          .toList();
      for (final c in _mdBlockControllers.values) {
        c.dispose();
      }
      _mdBlockControllers.clear();
    }
    if (_mdChunks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text('Документ пуст.',
            style: TextStyle(color: p.muted, fontSize: 14)),
      );
    }
    return ListView.builder(
      key: const ValueKey('canvas_md_blocks'),
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 16),
      itemCount: _mdChunks.length,
      itemBuilder: (context, i) {
        final controller = _mdBlockControllers.putIfAbsent(
            i, () => TextEditingController(text: _mdChunks[i]));
        final chunk = _mdChunks[i].trimLeft();
        final label = chunk.startsWith('#')
            ? 'Заголовок'
            : chunk.startsWith('- ') ||
                    chunk.startsWith('* ') ||
                    RegExp(r'^\d+[.)]\s').hasMatch(chunk)
                ? 'Список'
                : chunk.startsWith('|')
                    ? 'Таблица'
                    : 'Абзац';
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 11.5, color: p.muted)),
              const SizedBox(height: 3),
              TextField(
                key: ValueKey('canvas_md_block_$i'),
                controller: controller,
                maxLines: null,
                minLines: 1,
                style: fontStyle(settings.bodyFont,
                    size: 15, color: p.text, height: 1.45),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: p.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.accent),
                  ),
                  contentPadding: const EdgeInsets.all(12),
                ),
                onChanged: (_) {
                  final next = _joinMdChunks();
                  if (next != _controller.text) {
                    _controller.value = TextEditingValue(
                      text: next,
                      selection:
                          const TextSelection.collapsed(offset: 0),
                    );
                  }
                },
              ),
            ],
          ),
        );
      },
    );
  }

  String _joinMdChunks() => <String>[
        for (var i = 0; i < _mdChunks.length; i++)
          _mdBlockControllers[i]?.text ?? _mdChunks[i],
      ].join('\n\n');

  /// L47: блоки HTML обычным текстом. Снимок фиксируется при
  /// входе; каждая правка блока пересобирает документ из снимка,
  /// поэтому спаны не плывут, а дизайн вне блоков не трогается.
  Widget _buildHtmlBlockEditor(Palette p) {
    // Внешнее изменение документа (правка моделью, откат) при
    // открытом блочном редакторе: пересобрать блоки заново, а не
    // писать по старым спанам.
    final base = _blockBaseHtml;
    if (base == null ||
        (_controller.text != base &&
            _controller.text !=
                applyHtmlBlockEdits(base, _blocks, _currentBlockEdits()))) {
      _resetBlockEditor();
    }
    if (_blocks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'В этом HTML нет текстовых блоков для правки текстом. '
          'Откройте «Исходник», чтобы править код.',
          style: TextStyle(color: p.muted, fontSize: 14, height: 1.45),
        ),
      );
    }
    return ListView.builder(
      key: const ValueKey('canvas_html_blocks'),
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 16),
      itemCount: _blocks.length,
      itemBuilder: (context, i) {
        final block = _blocks[i];
        final controller = _blockControllers.putIfAbsent(
            i, () => TextEditingController(text: block.text));
        final isHeading = block.tag.startsWith('h');
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                block.hasInlineMarkup
                    ? '${block.label} · оформление внутри блока '
                        'упростится при правке'
                    : block.label,
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
              const SizedBox(height: 3),
              TextField(
                key: ValueKey('canvas_html_block_$i'),
                controller: controller,
                maxLines: null,
                minLines: 1,
                style: fontStyle(
                  settings.bodyFont,
                  size: isHeading ? 17 : 15,
                  color: p.text,
                  height: 1.45,
                ).copyWith(
                    fontWeight:
                        isHeading ? FontWeight.w600 : FontWeight.normal),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: p.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.accent),
                  ),
                  contentPadding: const EdgeInsets.all(12),
                ),
                onChanged: (_) => _applyBlockEdits(),
              ),
            ],
          ),
        );
      },
    );
  }

  Map<int, String> _currentBlockEdits() => <int, String>{
        for (final e in _blockControllers.entries)
          if (e.key < _blocks.length &&
              e.value.text != _blocks[e.key].text)
            e.key: e.value.text,
      };

  void _resetBlockEditor() {
    _blockBaseHtml = _controller.text;
    _blocks = extractHtmlTextBlocks(_blockBaseHtml!);
    for (final c in _blockControllers.values) {
      c.dispose();
    }
    for (final c in _mdBlockControllers.values) {
      c.dispose();
    }
    _blockControllers.clear();
  }

  void _applyBlockEdits() {
    final base = _blockBaseHtml;
    if (base == null) return;
    final next =
        applyHtmlBlockEdits(base, _blocks, _currentBlockEdits());
    if (next == _controller.text) return;
    final selection = _controller.selection;
    _controller.value = TextEditingValue(
      text: next,
      selection: selection.isValid
          ? TextSelection(
              baseOffset: selection.baseOffset.clamp(0, next.length),
              extentOffset:
                  selection.extentOffset.clamp(0, next.length),
            )
          : const TextSelection.collapsed(offset: 0),
    );
  }

  Widget _buildSourceEditor(Palette p) {
    final mono = _doc.type != CanvasDocType.markdown;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: TextField(
        key: const ValueKey('canvas_editor'),
        controller: _controller,
        expands: true,
        maxLines: null,
        minLines: null,
        textAlignVertical: TextAlignVertical.top,
        style: fontStyle(
          mono ? settings.codeFont : settings.bodyFont,
          size: mono ? 13.5 : 15,
          color: p.text,
          height: 1.5,
        ),
        decoration: InputDecoration(
          filled: true,
          fillColor: p.surface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.accent),
          ),
          contentPadding: const EdgeInsets.all(12),
        ),
      ),
    );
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
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('canvas_instruction'),
                  controller: _instruction,
                  enabled: !_busy && runner != null,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _runModelEdit(),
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
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const ValueKey('canvas_model_button'),
                onPressed: _busy || runner == null ? null : _runModelEdit,
                icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                label: const Text('Переписать'),
              ),
            ],
          ),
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
    final request = CanvasEditRequest(
      instruction: instruction,
      type: _doc.type,
      language: _doc.language,
      title: _doc.title,
      documentText: baseText,
      fragment: _fragments.isEmpty ? fragment : null,
      fragments: List<CanvasFragment>.of(_fragments),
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
      fragmentStart: hasFragment ? sel.start : null,
      fragmentEnd: hasFragment ? sel.end : null,
    );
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
      newText = (result as CanvasReplaceOk).text;
    } else {
      if (_controller.text != baseText) {
        _snack('Документ изменился, пока модель работала: '
            'правка целиком не применена.');
        return;
      }
      newText = outcome.text;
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
    try {
      await widget.store.appendVersion(
        _doc,
        text: result.text,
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
      text: result.text,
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
                                    setState(() {});
                                    _snack('Откат выполнен, '
                                        'создана новая версия.');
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
    showDialog<void>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        backgroundColor: p.surface,
        title: Text(
          v.origin.isEmpty ? 'Версия' : v.origin,
          style: TextStyle(fontSize: 15, color: p.text),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              v.text,
              style: fontStyle(
                _doc.type == CanvasDocType.markdown
                    ? settings.bodyFont
                    : settings.codeFont,
                size: 13,
                color: p.text,
                height: 1.45,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dctx).pop(),
            child: const Text('Закрыть'),
          ),
        ],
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
/// Изоляция: CSP режет внешние загрузки (default-src 'none',
/// connect-src 'none', картинки/медиа только data:/blob:, скрипты и
/// стили только inline), навигации на http/https/file блокируются,
/// baseUrl не задаётся — доступа к файлам устройства у страницы нет.
/// Граница честная: inline-JS выполняется (мини-приложения работают),
/// но сети и файлов у него нет.
class CanvasHtmlPreview extends StatefulWidget {
  final String html;

  /// Открытие внешней ссылки по нажатию; в тестах подменяется,
  /// по умолчанию системный браузер.
  final Future<bool> Function(Uri uri)? onOpenExternalLink;

  const CanvasHtmlPreview({
    super.key,
    required this.html,
    this.onOpenExternalLink,
  });

  @override
  State<CanvasHtmlPreview> createState() => _CanvasHtmlPreviewState();
}

class _CanvasHtmlPreviewState extends State<CanvasHtmlPreview> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;

  static const String _csp = "default-src 'none'; "
      "script-src 'unsafe-inline'; "
      "style-src 'unsafe-inline'; "
      'img-src data: blob:; '
      'media-src data: blob:; '
      'font-src data:; '
      "connect-src 'none'; "
      "frame-src 'none'; "
      "form-action 'none'; "
      "base-uri 'none'";

  String _isolatedHtml(String code) {
    final prepared = prepareHtmlDocument(code);
    const meta = '<meta http-equiv="Content-Security-Policy" '
        'content="$_csp">';
    final headRe = RegExp(r'<head[^>]*>', caseSensitive: false);
    if (headRe.hasMatch(prepared)) {
      return prepared.replaceFirstMapped(
          headRe, (m) => '${m.group(0)}$meta');
    }
    return '$meta$prepared';
  }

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
                  "document.addEventListener('click',function(e){"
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
              final url = request.url.toLowerCase();
              if (url.startsWith('http://') ||
                  url.startsWith('https://') ||
                  url.startsWith('file://') ||
                  url.startsWith('content://') ||
                  url.startsWith('javascript:') ||
                  url.startsWith('data:')) {
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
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
