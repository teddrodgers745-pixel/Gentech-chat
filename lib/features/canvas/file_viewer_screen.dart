// Copyright (c) 2026 Minkail. All rights reserved.

// L36-file-viewer + L37-viewer-form (Tedd, 2026-12-25):
// встроенный просмотрщик готового файла по тапу на карточку в
// чате. Не Canvas (там правки) и не внешнее приложение: сверху
// человеческий заголовок документа и мета «PDF · 24 КБ ·
// 2 страницы», справа сверху иконка действий с компактным
// выпадающим меню, как в Canvas, — строка «Формат» с названием (конвертация
// там же), «Поделиться», «Сохранить», «Открыть в Canvas».
// Никакого меню снизу. PDF — страницами во весь экран: поля
// около 12dp, без белых плит со скруглениями на чёрном,
// индикатор страницы маленький в правом нижнем углу и прячется,
// зум щипком и двойным тапом.
//
// PDF показывается настоящими страницами системным PdfRenderer
// через локальный плагин gentech_downloads, локально, файл
// никуда не уходит. Markdown — рендер как в Canvas, текст —
// читаемый с выделением, HTML — изолированный WebView, код —
// моноширинно. Смена формата пересобирает файл существующими
// генераторами и обновляет карточку в чате через onMetaChanged.
//
// Если документ в Canvas изменили после сборки, просмотрщик
// честно показывает прежний файл с пометкой и «Пересобрать», а
// не подменяет его молча.

import 'dart:async';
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

  /// Человеческий заголовок документа, а не имя файла с
  /// дефисами (L37): имя файла показывается при сохранении/
  /// шаринге и в снеке пути, в шапке ему не место.
  String get _title {
    final title = _source.title.trim();
    if (title.isNotEmpty) return title;
    final name = _data?.fileName ?? _meta?.fileName ?? 'Документ';
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final human = stem.replaceAll(RegExp(r'[-_]+'), ' ').trim();
    return human.isEmpty ? 'Документ' : human;
  }

  bool get _isPdf => (_data?.format ?? _format) == 'pdf';

  /// Фон просмотрщика PDF: нейтральный серый, на котором белая
  /// страница читается как страница, а не плита на чёрном.
  Color _viewerBackground(Palette p) {
    if (!_isPdf) return p.bg;
    return p.isDark ? const Color(0xFF2B2B2B) : const Color(0xFFE9E5DE);
  }

  String get _subtitle {
    // Мета показанного файла: размер/страницы из метаданных
    // карточки, когда формат совпадает, — подзаголовок не прыгает
    // между загрузкой байтов и конвертацией.
    final shownFormat = _data?.format ?? _format;
    final metaMatches = _meta != null && _meta!.format == shownFormat;
    final size = metaMatches ? _meta!.sizeBytes : _data?.bytes.length;
    final pages = metaMatches ? _meta!.pageCount : _data?.pageCount;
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
        final background = _viewerBackground(p);
        return Scaffold(
          backgroundColor: background,
          appBar: AppBar(
            backgroundColor: background,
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
                Expanded(
                  child: _isPdf
                      ? _buildBody(p)
                      : ColoredBox(color: p.bg, child: _buildBody(p)),
                ),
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

/// Страницы PDF непрерывной прокруткой во весь экран (L37):
/// страница во всю ширину с полями около 12dp, без скруглений-
/// плит, лёгкая тень, небольшой зазор между страницами.
/// Индикатор страницы маленький в правом нижнем углу,
/// полупрозрачный, появляется при прокрутке и прячется через
/// короткую паузу; текст по центру не закрывает. Зум — один
/// общий масштаб на весь документ (L39, живой баг Tedd:
/// страницы жили отдельными листами в разном масштабе): щипок
/// и двойной тап увеличивают документ целиком, все страницы
/// одной ширины, переход к следующей сохраняет масштаб и
/// горизонтальную позицию; повторный двойной тап — обратно
/// к fit-width. После зума страницы перерендериваются в
/// повышенном разрешении, чтобы текст не был мыльным.
/// Ошибка рендера — честная панель с
/// «Сохранить»/«Поделиться», а не пустой экран. Ссылки внутри
/// PDF — картинка страницы, не нажимаются.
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

class _PdfPagesViewState extends State<_PdfPagesView>
    with SingleTickerProviderStateMixin {
  static const double _margin = 12;
  static const double _gap = 12;
  static const double _minScale = 1;
  static const double _maxScale = 4;
  static const double _doubleTapScale = 2.5;

  final ScrollController _vScroll = ScrollController();
  final ScrollController _hScroll = ScrollController();
  // Кэш рендера по странице и ширине: при зуме страница
  // перерендеривается шире, прежние байты показываются, пока
  // новые не готовы, — без спиннера и мигания.
  final Map<String, Future<Uint8List>> _cache =
      <String, Future<Uint8List>>{};
  final Map<int, Uint8List> _lastBytes = <int, Uint8List>{};
  final Map<int, double> _heights = <int, double>{};
  late final Future<int> _pageCount;
  int _currentPage = 1;
  double _pageWidth = 360;
  Size _viewport = Size.zero;
  bool _indicatorVisible = true;
  Timer? _indicatorTimer;

  // Один общий масштаб документа. Страницы в списке имеют
  // ширину _pageWidth * _scale; горизонталь при зуме — отдельный
  // скролл вокруг списка, вертикаль — сам список. Поэтому все
  // страницы всегда одного масштаба и выровнены, а листание
  // вниз сохраняет зум и горизонтальную позицию.
  double _scale = 1;
  double _renderScale = 1;
  Timer? _renderTimer;

  // Сырые указатели Listener: щипок считаем сами по двум
  // пальцам, двойной тап — по времени и месту. GestureDetector
  // с onScale воровал бы одно-пальцевую прокрутку у списка.
  final Map<int, Offset> _pointers = <int, Offset>{};
  bool _pinching = false;
  double _pinchStartDistance = 1;
  double _pinchStartScale = 1;
  Offset _pinchStartFocal = Offset.zero;
  double _pinchStartH = 0;
  double _pinchStartV = 0;
  Offset? _downPosition;
  Offset? _lastTapPosition;
  Duration? _lastTapTime;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  double _animFromScale = 1;
  double _animToScale = 1;
  double _animFromH = 0;
  double _animToH = 0;
  double _animFromV = 0;
  double _animToV = 0;

  @override
  void initState() {
    super.initState();
    _pageCount = widget.renderer.pageCount(widget.path);
    _vScroll.addListener(_onScroll);
    _anim.addListener(_applyAnimation);
    _scheduleIndicatorHide();
  }

  @override
  void dispose() {
    _indicatorTimer?.cancel();
    _renderTimer?.cancel();
    _anim.dispose();
    _vScroll.removeListener(_onScroll);
    _vScroll.dispose();
    _hScroll.dispose();
    super.dispose();
  }

  void _scheduleIndicatorHide() {
    _indicatorTimer?.cancel();
    _indicatorTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted && _indicatorVisible) {
        setState(() => _indicatorVisible = false);
      }
    });
  }

  void _showIndicator() {
    if (!_indicatorVisible && mounted) {
      setState(() => _indicatorVisible = true);
    }
    _scheduleIndicatorHide();
  }

  void _onScroll() {
    _showIndicator();
    if (!_vScroll.hasClients) return;
    final probe = _vScroll.offset + _vScroll.position.viewportDimension / 3;
    var acc = _margin;
    var page = 1;
    while (true) {
      final h = (_heights[page - 1] ?? _pageWidth * 1.414) * _scale + _gap;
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
      '$page@$width',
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

  double get _contentWidth => _margin * 2 + _pageWidth * _scale;

  double _clampH(double h, double scale) {
    final maxH = (_margin * 2 + _pageWidth * scale - _viewport.width)
        .clamp(0.0, double.infinity);
    return h.clamp(0.0, maxH);
  }

  double _clampV(double v) {
    if (!_vScroll.hasClients) return v.clamp(0.0, double.infinity);
    return v.clamp(0.0, _vScroll.position.maxScrollExtent);
  }

  /// Смещение скроллов, при котором точка документа под [focal]
  /// остаётся под пальцем при смене масштаба [from] -> [to].
  (double, double) _anchoredOffsets({
    required Offset focal,
    required double from,
    required double to,
    required double h,
    required double v,
  }) {
    final x = (focal.dx + h - _margin) / from;
    final y = (focal.dy + v - _margin) / from;
    return (
      _clampH(_margin + x * to - focal.dx, to),
      (_margin + y * to - focal.dy).clamp(0.0, double.infinity),
    );
  }

  void _jumpTo(double h, double v) {
    if (_hScroll.hasClients) _hScroll.jumpTo(_clampH(h, _scale));
    if (_vScroll.hasClients) _vScroll.jumpTo(_clampV(v));
  }

  /// После смены масштаба перерендерить страницы шире (резкость),
  /// с дебаунсом: во время щипка картинка тянется, чёткий рендер
  /// догоняет после паузы. Ступени, чтобы кэш не плодил ширины.
  void _scheduleRenderScale() {
    _renderTimer?.cancel();
    _renderTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final bucket = _scale <= 1.05
          ? 1.0
          : _scale <= 1.6
              ? 1.6
              : _scale <= 2.6
                  ? 2.6
                  : 3.2;
      if (bucket != _renderScale) {
        setState(() => _renderScale = bucket);
      }
    });
  }

  void _setScaleAnchored(double newScale, Offset focal,
      {required double fromScale, required double fromH, required double fromV}) {
    final clamped = newScale.clamp(_minScale, _maxScale);
    final (h, v) = _anchoredOffsets(
        focal: focal, from: fromScale, to: clamped, h: fromH, v: fromV);
    setState(() => _scale = clamped);
    _showIndicator();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpTo(h, v);
    });
  }

  // --- Указатели: щипок двумя пальцами и двойной тап ---

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList();
      _anim.stop();
      _pinching = true;
      _pinchStartDistance = (pts[0] - pts[1]).distance.clamp(1, 10000);
      _pinchStartScale = _scale;
      _pinchStartFocal = (pts[0] + pts[1]) / 2;
      _pinchStartH = _hScroll.hasClients ? _hScroll.offset : 0;
      _pinchStartV = _vScroll.hasClients ? _vScroll.offset : 0;
      _downPosition = null;
      _lastTapPosition = null;
      _lastTapTime = null;
      // На время щипка скроллы заморожены: масштаб ведём сами,
      // иначе список уезжает под пальцами в другую сторону.
      setState(() {});
      return;
    }
    if (_pointers.length > 2) return;
    _downPosition = event.localPosition;
    final lastPos = _lastTapPosition;
    final lastTime = _lastTapTime;
    _lastTapPosition = null;
    _lastTapTime = null;
    if (lastPos == null || lastTime == null) return;
    final delta = event.timeStamp - lastTime;
    if (delta < const Duration(milliseconds: 40) ||
        delta > const Duration(milliseconds: 300)) {
      return;
    }
    if ((event.localPosition - lastPos).distance > 100) return;
    _doubleTapZoom(event.localPosition);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    if (!_pinching || _pointers.length < 2) return;
    final pts = _pointers.values.take(2).toList();
    final distance = (pts[0] - pts[1]).distance.clamp(1, 10000);
    final focal = (pts[0] + pts[1]) / 2;
    // Якорь — стартовая точка щипка; сдвиг фокуса двумя
    // пальцами дополнительно панорамирует документ.
    final pan = focal - _pinchStartFocal;
    _setScaleAnchored(
      _pinchStartScale * distance / _pinchStartDistance,
      _pinchStartFocal,
      fromScale: _pinchStartScale,
      fromH: _pinchStartH - pan.dx,
      fromV: _pinchStartV - pan.dy,
    );
  }

  void _onPointerUp(PointerUpEvent event) {
    final wasPinching = _pinching;
    _pointers.remove(event.pointer);
    if (_pointers.length < 2 && _pinching) {
      _pinching = false;
      _scheduleRenderScale();
      if (mounted) setState(() {});
    }
    if (wasPinching || _pointers.isNotEmpty) return;
    final down = _downPosition;
    _downPosition = null;
    if (down == null || (event.localPosition - down).distance > 18) return;
    _lastTapPosition = event.localPosition;
    _lastTapTime = event.timeStamp;
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2 && _pinching) {
      _pinching = false;
      _scheduleRenderScale();
      if (mounted) setState(() {});
    }
    _downPosition = null;
  }

  void _doubleTapZoom(Offset focal) {
    final zoomIn = _scale <= 1.01;
    final target = zoomIn ? _doubleTapScale : _minScale;
    final h = _hScroll.hasClients ? _hScroll.offset : 0.0;
    final v = _vScroll.hasClients ? _vScroll.offset : 0.0;
    final (toH, toV) = _anchoredOffsets(
        focal: focal, from: _scale, to: target, h: h, v: v);
    _animFromScale = _scale;
    _animToScale = target;
    _animFromH = h;
    _animToH = toH;
    _animFromV = v;
    _animToV = toV;
    _anim.forward(from: 0).whenComplete(_scheduleRenderScale);
  }

  void _applyAnimation() {
    final t = Curves.easeOutCubic.transform(_anim.value);
    double lerp(double a, double b) => a + (b - a) * t;
    setState(() => _scale = lerp(_animFromScale, _animToScale));
    final h = lerp(_animFromH, _animToH);
    final v = lerp(_animFromV, _animToV);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpTo(h, v);
    });
  }

  Widget _pageShell(Palette p, Widget child) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _page(Palette p, int page, int renderWidth) {
    final width = _pageWidth * _scale;
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: FutureBuilder<Uint8List>(
        future: _pageBytes(page, renderWidth),
        builder: (context, snapshot) {
          final fresh = snapshot.data;
          if (fresh != null) _lastBytes[page] = fresh;
          final bytes = fresh ?? _lastBytes[page];
          if (bytes == null) {
            final failed = snapshot.connectionState == ConnectionState.done &&
                snapshot.hasError;
            return _pageShell(
              p,
              Container(
                width: width,
                height: width * 1.414,
                alignment: Alignment.center,
                color: p.card,
                child: failed
                    ? Text(
                        'Страница ${page + 1} не отрисовалась.',
                        style: TextStyle(color: p.muted),
                      )
                    : const CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          final aspect = _pngAspect(bytes) ?? 1.414;
          _heights[page] = _pageWidth * aspect;
          return _pageShell(
            p,
            Image.memory(
              bytes,
              key: ValueKey('file_viewer_pdf_page_$page'),
              width: width,
              height: width * aspect,
              fit: BoxFit.fill,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => Container(
                width: width,
                height: width * 1.414,
                alignment: Alignment.center,
                color: p.card,
                child: Text(
                  'Страница ${page + 1} не отрисовалась.',
                  style: TextStyle(color: p.muted),
                ),
              ),
            ),
          );
        },
      ),
    );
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
            _viewport = constraints.biggest;
            _pageWidth =
                (constraints.maxWidth - _margin * 2).clamp(200.0, 1100.0);
            final dpr = MediaQuery.devicePixelRatioOf(context);
            // Резкость под масштаб: в fit-width прежняя ширина,
            // при зуме шире (потолок — лимит битмапа плагина).
            final renderWidth = (_pageWidth * dpr * _renderScale)
                .round()
                .clamp(600, 2600);
            final frozen = _pinching;
            return Stack(
              children: [
                Listener(
                  key: const ValueKey('file_viewer_pdf_zoom'),
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerUp,
                  onPointerCancel: _onPointerCancel,
                  child: SingleChildScrollView(
                    controller: _hScroll,
                    scrollDirection: Axis.horizontal,
                    physics: frozen || _scale <= 1.01
                        ? const NeverScrollableScrollPhysics()
                        : const ClampingScrollPhysics(),
                    child: SizedBox(
                      width: _contentWidth,
                      height: constraints.maxHeight,
                      child: ListView.builder(
                        key: const ValueKey('file_viewer_pdf_pages'),
                        controller: _vScroll,
                        physics: frozen
                            ? const NeverScrollableScrollPhysics()
                            : const ClampingScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(
                            _margin, _margin, _margin, 28),
                        cacheExtent: 600,
                        itemCount: count,
                        itemBuilder: (context, page) =>
                            _page(p, page, renderWidth),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      key: const ValueKey('file_viewer_page_indicator'),
                      opacity: _indicatorVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '$current / $count',
                          style: const TextStyle(
                              fontSize: 11.5, color: Colors.white),
                        ),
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
