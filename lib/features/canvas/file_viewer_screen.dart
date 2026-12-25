// Copyright (c) 2026 Minkail. All rights reserved.

// L36-file-viewer (Tedd, 2026-12-25): встроенный просмотрщик
// готового файла по тапу на карточку в чате. Не Canvas (там
// правки) и не внешнее приложение: сверху название файла и
// формат, справа сверху иконка действий с выпадающим меню, как в
// Canvas, — чипы форматов (конвертация там же), «Поделиться»,
// «Сохранить», «Открыть в Canvas». Никакого меню снизу.
//
// PDF показывается настоящими страницами системным PdfRenderer
// через локальный плагин gentech_downloads, локально, файл
// никуда не уходит. Markdown — рендер как в Canvas, текст —
// читаемый с выделением, HTML — изолированный WebView, код —
// моноширинно. Смена чипа пересобирает файл существующими
// генераторами и обновляет карточку в чате через onMetaChanged.
//
// Если документ в Canvas изменили после сборки, просмотрщик
// честно показывает прежний файл с пометкой и «Пересобрать», а
// не подменяет его молча.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/github.dart';
import 'package:gentech_downloads/gentech_downloads.dart';
import 'package:path_provider/path_provider.dart';

import '../../app_state.dart';
import '../../models/generated_file.dart';
import '../../theme.dart';
import '../../widgets/message_view.dart' show RichMarkdown;
import 'canvas_document.dart';
import 'canvas_screen.dart'
    show CanvasHtmlPreview, canvasExportFormatLabel, canvasExportFormats,
        canvasInitialExportFormat;
import 'export_menu.dart';
import 'generated_file_service.dart';

/// Рендер страниц PDF для просмотрщика. Боевая реализация — канал
/// локального плагина (Android PdfRenderer); в тестах подменяется
/// фейком, поэтому страницы/индикатор/ошибка проверяются на VM.
abstract class PdfPageRenderer {
  Future<int> pageCount(String path);
  Future<Uint8List> renderPage(String path, int page, int width);
}

class ChannelPdfPageRenderer implements PdfPageRenderer {
  const ChannelPdfPageRenderer();

  @override
  Future<int> pageCount(String path) => GentechDownloads.pdfPageCount(path);

  @override
  Future<Uint8List> renderPage(String path, int page, int width) =>
      GentechDownloads.pdfRenderPage(path: path, page: page, width: width);
}

class FileViewerScreen extends StatefulWidget {
  /// Текущий источник документа (Canvas с правками, если есть).
  final GeneratedFileSource source;

  /// Уже собранный файл карточки; null — файл ещё не собирался
  /// (несобираемый запрошенный формат или сборка не удалась),
  /// просмотрщик соберёт доступный формат сам.
  final GeneratedFileMeta? meta;

  final String messageId;
  final String? initialFormat;

  /// Запрошенный формат, который приложение пока не собирает
  /// ('docx' и т.п.): честная пометка в просмотрщике.
  final String? unavailableFormat;

  /// Открыть документ в Canvas на правку. После возврата
  /// просмотрщик перечитывает источник через [onResolveSource].
  final Future<void> Function()? onOpenCanvas;
  final Future<GeneratedFileSource?> Function()? onResolveSource;

  /// Файл пересобран (смена формата/пересборка): карточка в чате
  /// должна показать новый формат, размер и страницы.
  final void Function(GeneratedFileMeta meta)? onMetaChanged;

  final PdfPageRenderer? pdfRenderer;

  const FileViewerScreen({
    super.key,
    required this.source,
    required this.messageId,
    this.meta,
    this.initialFormat,
    this.unavailableFormat,
    this.onOpenCanvas,
    this.onResolveSource,
    this.onMetaChanged,
    this.pdfRenderer,
  });

  @override
  State<FileViewerScreen> createState() => _FileViewerScreenState();
}

class _FileViewerScreenState extends State<FileViewerScreen> {
  final GlobalKey _actionsAnchorKey = GlobalKey();
  late GeneratedFileSource _source;
  GeneratedFileMeta? _meta;
  late String _format;
  GeneratedFileData? _data;
  String? _pdfPath;
  bool _busy = false;
  String? _error;
  Future<void>? _converting;

  /// Хэш текста, из которого собран показанный файл. Отличается от
  /// хэша текущего источника — файл устарел, показываем пометку.
  String? _previewHash;

  bool get _stale =>
      _previewHash != null &&
      _previewHash != generatedFileSourceHash(_source.text);

  PdfPageRenderer get _renderer =>
      widget.pdfRenderer ?? const ChannelPdfPageRenderer();

  @override
  void initState() {
    super.initState();
    _source = widget.source;
    _meta = widget.meta;
    _format = canvasInitialExportFormat(
      _source.type,
      _source.language,
      widget.initialFormat ?? _meta?.format,
    );
    // Показанный файл — файл карточки: устаревание и подзаголовок
    // честны сразу, не дожидаясь чтения байтов с диска.
    if (_meta != null && _meta!.format == _format) {
      _previewHash = _meta!.sourceHash;
      _pdfPath = _format == 'pdf' ? _meta!.localPath : null;
    }
    _loadInitial();
  }

  Future<void> _loadInitial() async {
    final meta = _meta;
    if (meta != null && meta.format == _format) {
      // Показываем именно файл карточки, даже если документ уже
      // изменили: устаревание честно помечается баннером.
      try {
        final bytes = await File(meta.localPath).readAsBytes();
        if (!mounted) return;
        setState(() {
          _data = GeneratedFileData(
            fileName: meta.fileName,
            format: meta.format,
            mimeType: meta.mimeType,
            bytes: bytes,
            pageCount: meta.pageCount,
          );
          _previewHash = meta.sourceHash;
          _pdfPath = meta.format == 'pdf' ? meta.localPath : null;
        });
        return;
      } catch (_) {
        // Файл пропал с устройства: пересобираем из документа ниже.
      }
    }
    await _convert(_format);
  }

  /// Собирает файл формата [format] из текущего источника,
  /// обновляет превью и карточку в чате.
  Future<void> _convert(String format) {
    final future = _convertInner(format);
    _converting = future;
    return future;
  }

  Future<void> _convertInner(String format) async {
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
        _format = format;
      });
    }
    try {
      final data = await buildGeneratedFileData(
        source: _source,
        requestedFormat: format,
      );
      GeneratedFileMeta meta;
      try {
        meta = await storeGeneratedFileData(
          messageId: widget.messageId,
          sourceText: _source.text,
          data: data,
        );
      } catch (_) {
        // Записать в папку приложения не удалось: превью всё равно
        // показываем из памяти, карточка честно останется с прежним
        // файлом или без файла, а не с выдуманным путём.
        meta = GeneratedFileMeta(
          fileName: data.fileName,
          format: data.format,
          mimeType: data.mimeType,
          sizeBytes: data.bytes.length,
          pageCount: data.pageCount,
          localPath: _meta?.localPath ?? '',
          sourceHash: generatedFileSourceHash(_source.text),
          createdAt: DateTime.now(),
        );
      }
      String? pdfPath;
      if (data.format == 'pdf') {
        pdfPath = meta.localPath.isNotEmpty &&
                await File(meta.localPath).exists()
            ? meta.localPath
            : await _writeTempPdf(data);
      }
      if (!mounted) return;
      setState(() {
        _data = data;
        _meta = meta;
        _pdfPath = pdfPath;
        _previewHash = meta.sourceHash;
        _busy = false;
      });
      widget.onMetaChanged?.call(meta);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Не удалось собрать файл в формате '
            '${generatedFileFormatLabel(format)}. Документ не изменён.';
      });
    }
  }

  Future<String?> _writeTempPdf(GeneratedFileData data) async {
    try {
      final tmp = await getTemporaryDirectory();
      final file = File('${tmp.path}/viewer_${data.fileName}');
      await file.writeAsBytes(data.bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
    );
  }

  Future<GeneratedFileData?> _ensureData() async {
    if (_converting != null) await _converting;
    if (_data != null && _data!.format == _format) return _data;
    await _convert(_format);
    return _data;
  }

  Future<void> _save() async {
    final data = await _ensureData();
    if (data == null || !mounted) return;
    try {
      final saved = await saveGeneratedDataToDownloads(data);
      _snack(saved.inPublicDownloads
          ? 'Сохранено: ${saved.path}'
          : 'Сохранено в папку приложения: ${saved.path}');
    } catch (_) {
      _snack('Не удалось сохранить файл.');
    }
  }

  Future<void> _share() async {
    final data = await _ensureData();
    if (data == null || !mounted) return;
    try {
      await shareGeneratedData(data);
    } catch (_) {
      _snack('Не удалось поделиться файлом.');
    }
  }

  Future<void> _openCanvas() async {
    final open = widget.onOpenCanvas;
    if (open == null) return;
    await open();
    // Документ могли отредактировать: перечитываем источник и
    // честно помечаем показанный файл устаревшим, а не подменяем.
    final resolve = widget.onResolveSource;
    if (resolve == null || !mounted) return;
    final fresh = await resolve();
    if (!mounted || fresh == null) return;
    if (fresh.text != _source.text) {
      setState(() => _source = fresh);
    }
  }

  Future<void> _showActionsMenu() async {
    final action = await showExportDropdownMenu(
      context,
      anchorKey: _actionsAnchorKey,
      formats: canvasExportFormats(_source.type, _source.language),
      selectedFormat: _format,
      labelFor: (format) =>
          canvasExportFormatLabel(format, _source.type, _source.language),
      onFormatChanged: (format) {
        if (format != _format) _convert(format);
      },
      keyPrefix: 'file_viewer',
      includeOpenCanvas: widget.onOpenCanvas != null,
    );
    if (!mounted) return;
    switch (action) {
      case 'share':
        await _share();
      case 'save':
        await _save();
      case 'canvas':
        await _openCanvas();
    }
  }

  String get _title =>
      _data?.fileName ?? _meta?.fileName ?? _source.title;

  String get _subtitle {
    final size = _data?.bytes.length ??
        (_meta != null && _meta!.format == _format
            ? _meta!.sizeBytes
            : null);
    final pages = _data?.pageCount ??
        (_meta != null && _meta!.format == _format
            ? _meta!.pageCount
            : null);
    final parts = <String>[
      generatedFileFormatLabel(_data?.format ?? _format),
      if (size != null) generatedFileSizeLabel(size),
      if (pages != null) generatedFilePagesLabel(pages),
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        return Scaffold(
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
                  _title,
                  key: const ValueKey('file_viewer_title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: p.text,
                  ),
                ),
                Text(
                  _subtitle,
                  key: const ValueKey('file_viewer_subtitle'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
              ],
            ),
            actions: [
              KeyedSubtree(
                key: _actionsAnchorKey,
                child: IconButton(
                  key: const ValueKey('file_viewer_actions'),
                  tooltip: 'Поделиться и сохранить',
                  icon: const Icon(Icons.ios_share_rounded),
                  onPressed: _showActionsMenu,
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (_busy) const LinearProgressIndicator(minHeight: 2),
                if (widget.unavailableFormat != null)
                  _banner(
                    p,
                    'Формат ${generatedFileFormatLabel(widget.unavailableFormat!)} '
                    'пока не собирается. Показан доступный формат, '
                    'другой выбирается в меню сверху справа.',
                  ),
                if (_stale)
                  _banner(
                    p,
                    'Документ в Canvas изменён после сборки файла. '
                    'Показан прежний файл.',
                    actionLabel: 'Пересобрать',
                    actionKey: 'file_viewer_rebuild',
                    onAction: _busy ? null : () => _convert(_format),
                  ),
                Expanded(child: _buildBody(p)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _banner(
    Palette p,
    String text, {
    String? actionLabel,
    String? actionKey,
    VoidCallback? onAction,
  }) {
    return Container(
      width: double.infinity,
      color: p.accent.withValues(alpha: 0.10),
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: p.text, height: 1.35),
            ),
          ),
          if (actionLabel != null)
            TextButton(
              key: ValueKey(actionKey ?? 'file_viewer_banner_action'),
              onPressed: onAction,
              child: Text(actionLabel),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(Palette p) {
    if (_error != null) {
      return _errorPanel(p, _error!);
    }
    final data = _data;
    if (data == null) {
      if (_format == 'pdf' && _pdfPath != null) {
        return _PdfPagesView(
          key: ValueKey('file_viewer_pdf_$_pdfPath'),
          path: _pdfPath!,
          renderer: _renderer,
          palette: p,
          onSave: _save,
          onShare: _share,
        );
      }
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    switch (data.format) {
      case 'pdf':
        final path = _pdfPath;
        if (path == null) {
          return _errorPanel(
            p,
            'Не удалось открыть PDF для просмотра. '
            'Файл можно сохранить или отправить из меню сверху.',
          );
        }
        return _PdfPagesView(
          key: ValueKey('file_viewer_pdf_$path'),
          path: path,
          renderer: _renderer,
          palette: p,
          onSave: _save,
          onShare: _share,
        );
      case 'html':
        return CanvasHtmlPreview(
          key: ValueKey('file_viewer_html_${data.bytes.length}'),
          html: _previewText(data),
        );
      case 'md':
        return SingleChildScrollView(
          key: const ValueKey('file_viewer_markdown'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          child: RichMarkdown(_previewText(data)),
        );
      default:
        // Текст и код: моноширинно, с выделением; код подсвечен.
        final text = _previewText(data);
        if (_source.type == CanvasDocType.code && data.format != 'txt') {
          final base = p.isDark ? atomOneDarkTheme : githubTheme;
          final theme = Map<String, TextStyle>.from(base);
          theme['root'] = (base['root'] ?? const TextStyle())
              .copyWith(backgroundColor: Colors.transparent);
          return SingleChildScrollView(
            key: const ValueKey('file_viewer_code'),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(16),
              child: HighlightView(
                text,
                language:
                    _source.language.isEmpty ? 'plaintext' : _source.language,
                theme: theme,
                textStyle: fontStyle(
                  settings.codeFont,
                  size: 13.5,
                  color: p.text,
                  height: 1.5,
                ),
              ),
            ),
          );
        }
        return SingleChildScrollView(
          key: const ValueKey('file_viewer_text'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          child: SelectableText(
            text,
            style: fontStyle(
              settings.codeFont,
              size: 13.5,
              color: p.text,
              height: 1.5,
            ),
          ),
        );
    }
  }

  /// Текст именно показанного файла (при устаревании — прежней
  /// версии), а не текущего документа.
  String _previewText(GeneratedFileData data) {
    try {
      return utf8.decode(data.bytes);
    } catch (_) {
      return _source.text;
    }
  }

  Widget _errorPanel(Palette p, String text) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 36, color: p.muted),
            const SizedBox(height: 12),
            Text(
              text,
              key: const ValueKey('file_viewer_error'),
              textAlign: TextAlign.center,
              style: TextStyle(color: p.muted, fontSize: 14, height: 1.4),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('file_viewer_error_share'),
                  onPressed: _share,
                  icon: const Icon(Icons.share_rounded, size: 17),
                  label: const Text('Поделиться'),
                ),
                FilledButton.icon(
                  key: const ValueKey('file_viewer_error_save'),
                  onPressed: _save,
                  icon: const Icon(Icons.download_rounded, size: 17),
                  label: const Text('Сохранить'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Страницы PDF вертикальным списком: рендер по ширине экрана
/// лениво по страницам, кэш будущих PNG, индикатор «Страница N / M»
/// и зум щипком на странице. Ошибка рендера — честная панель с
/// «Сохранить»/«Поделиться», а не пустой экран.
class _PdfPagesView extends StatefulWidget {
  final String path;
  final PdfPageRenderer renderer;
  final Palette palette;
  final VoidCallback onSave;
  final VoidCallback onShare;

  const _PdfPagesView({
    super.key,
    required this.path,
    required this.renderer,
    required this.palette,
    required this.onSave,
    required this.onShare,
  });

  @override
  State<_PdfPagesView> createState() => _PdfPagesViewState();
}

class _PdfPagesViewState extends State<_PdfPagesView> {
  final ScrollController _scroll = ScrollController();
  final Map<int, Future<Uint8List>> _cache = <int, Future<Uint8List>>{};
  final Map<int, double> _heights = <int, double>{};
  late final Future<int> _pageCount;
  int _currentPage = 1;
  double _pageWidth = 360;

  @override
  void initState() {
    super.initState();
    _pageCount = widget.renderer.pageCount(widget.path);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final probe = _scroll.offset + _scroll.position.viewportDimension / 3;
    var acc = 16.0;
    var page = 1;
    while (true) {
      final h = (_heights[page - 1] ?? _pageWidth * 1.414) + 12;
      if (probe < acc + h) break;
      acc += h;
      page++;
      if (page > 100000) break;
    }
    if (page != _currentPage && mounted) {
      setState(() => _currentPage = page);
    }
  }

  Future<Uint8List> _pageBytes(int page, int width) {
    return _cache.putIfAbsent(
      page,
      () => widget.renderer.renderPage(widget.path, page, width),
    );
  }

  /// Размер PNG из заголовка IHDR: высота страницы для индикатора
  /// и резерва места до загрузки картинки.
  static double? _pngAspect(Uint8List bytes) {
    if (bytes.length < 24) return null;
    int be32(int offset) =>
        (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    final w = be32(16);
    final h = be32(20);
    if (w <= 0 || h <= 0) return null;
    return h / w;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return FutureBuilder<int>(
      future: _pageCount,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
              child: CircularProgressIndicator(strokeWidth: 2));
        }
        if (snapshot.hasError || (snapshot.data ?? 0) <= 0) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.picture_as_pdf_rounded,
                      size: 36, color: p.muted),
                  const SizedBox(height: 12),
                  Text(
                    'Не удалось показать страницы PDF на этом '
                    'устройстве. Файл целый: его можно сохранить '
                    'или отправить.',
                    key: const ValueKey('file_viewer_pdf_error'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: p.muted, fontSize: 14, height: 1.4),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('file_viewer_pdf_error_share'),
                        onPressed: widget.onShare,
                        icon: const Icon(Icons.share_rounded, size: 17),
                        label: const Text('Поделиться'),
                      ),
                      FilledButton.icon(
                        key: const ValueKey('file_viewer_pdf_error_save'),
                        onPressed: widget.onSave,
                        icon: const Icon(Icons.download_rounded, size: 17),
                        label: const Text('Сохранить'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }
        final count = snapshot.data!;
        final current = _currentPage.clamp(1, count);
        return LayoutBuilder(
          builder: (context, constraints) {
            _pageWidth = (constraints.maxWidth - 32).clamp(200.0, 900.0);
            final dpr = MediaQuery.devicePixelRatioOf(context);
            final renderWidth =
                (_pageWidth * dpr).round().clamp(600, 1600);
            return Stack(
              children: [
                ListView.builder(
                  key: const ValueKey('file_viewer_pdf_pages'),
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 56),
                  itemCount: count,
                  itemBuilder: (context, page) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: FutureBuilder<Uint8List>(
                        future: _pageBytes(page, renderWidth),
                        builder: (context, pageSnapshot) {
                          final bytes = pageSnapshot.data;
                          if (bytes == null) {
                            final failed =
                                pageSnapshot.connectionState ==
                                        ConnectionState.done &&
                                    pageSnapshot.hasError;
                            return Container(
                              height: _pageWidth * 1.414,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: p.card,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: p.border),
                              ),
                              child: failed
                                  ? Text(
                                      'Страница ${page + 1} не '
                                      'отрисовалась.',
                                      style: TextStyle(color: p.muted),
                                    )
                                  : const CircularProgressIndicator(
                                      strokeWidth: 2),
                            );
                          }
                          final aspect = _pngAspect(bytes) ?? 1.414;
                          _heights[page] = _pageWidth * aspect;
                          return InteractiveViewer(
                            minScale: 1,
                            maxScale: 4,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.memory(
                                bytes,
                                key: ValueKey('file_viewer_pdf_page_$page'),
                                width: _pageWidth,
                                fit: BoxFit.fitWidth,
                                gaplessPlayback: true,
                                errorBuilder: (context, error, stack) =>
                                    Container(
                                  height: _pageWidth * 1.414,
                                  alignment: Alignment.center,
                                  color: p.card,
                                  child: Text(
                                    'Страница ${page + 1} не '
                                    'отрисовалась.',
                                    style: TextStyle(color: p.muted),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 12,
                  child: Center(
                    child: Container(
                      key: const ValueKey('file_viewer_page_indicator'),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                        color: p.surface.withValues(alpha: 0.88),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: p.border),
                      ),
                      child: Text(
                        'Страница $current / $count',
                        style: TextStyle(fontSize: 12, color: p.text),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
