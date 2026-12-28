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
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/github.dart';
import 'package:gentech_downloads/gentech_downloads.dart';
import 'package:path_provider/path_provider.dart';
import 'package:read_pdf_text/read_pdf_text.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_state.dart';
import '../../models/generated_file.dart';
import '../../services/document_extractor.dart'
    show DocumentKind, extractZipDocument;
import '../../theme.dart';
import '../../widgets/message_view.dart' show RichMarkdown;
import 'canvas_document.dart';
import 'canvas_screen.dart'
    show CanvasHtmlPreview, canvasExportFormatLabel, canvasExportFormats,
        canvasInitialExportFormat;
import 'export_menu.dart';
import 'generated_file_service.dart';
import 'pdf_link_annotations.dart';
import 'presentation_slides.dart';
import 'presentation_slides_view.dart';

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

  /// L56: актуальные метаданные файла карточки после возврата
  /// из Canvas: Canvas уже пересобрал PDF после правки и
  /// обновил карточку, просмотрщик обязан показать новый файл,
  /// а не прежний с баннером устаревания.
  final Future<GeneratedFileMeta?> Function()? onResolveMeta;

  /// Файл пересобран (смена формата/пересборка): карточка в чате
  /// должна показать новый формат, размер и страницы.
  final void Function(GeneratedFileMeta meta)? onMetaChanged;

  final PdfPageRenderer? pdfRenderer;

  /// Текст PDF по страницам для поиска; по умолчанию канал
  /// read_pdf_text (PDFBox), в тестах подменяется фейком.
  final Future<List<String>> Function(String path)? pdfTextLoader;

  /// L46: нативный разбор PDF (ссылки Chromium + координаты
  /// поиска); в тестах подменяется фейком.
  final Future<Map<String, dynamic>?> Function(
      String path, String? query)? pdfInspectLoader;

  const FileViewerScreen({
    super.key,
    required this.source,
    required this.messageId,
    this.meta,
    this.initialFormat,
    this.unavailableFormat,
    this.onOpenCanvas,
    this.onResolveSource,
    this.onResolveMeta,
    this.onMetaChanged,
    this.pdfRenderer,
    this.pdfTextLoader,
    this.pdfInspectLoader,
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
  int _convertToken = 0;

  /// Хэш текста, из которого собран показанный файл. Отличается от
  /// хэша текущего источника — файл устарел, показываем пометку.
  String? _previewHash;

  bool get _stale =>
      _previewHash != null &&
      _previewHash != generatedFileSourceHash(_source.text);

  PdfPageRenderer get _renderer =>
      widget.pdfRenderer ?? const ChannelPdfPageRenderer();

  // L40-просмотрщик: миниатюры, поиск, запоминание страницы,
  // ссылки-аннотации. Ключ страниц-вью нужен для прыжков поиска
  // и миниатюр извне.
  final GlobalKey<_PdfPagesViewState> _pdfViewKey =
      GlobalKey<_PdfPagesViewState>();
  List<PdfLinkAnnotation> _links = const <PdfLinkAnnotation>[];
  int _initialPage = 1;
  bool _searchOpen = false;
  final TextEditingController _searchController = TextEditingController();
  List<String>? _searchPagesText;
  bool _searchBusy = false;
  String _searchQuery = '';
  // L46: совпадения по одному, с координатами подсветки.
  // Раньше поиск знал только страницу и число вхождений:
  // слово находилось, но где оно на странице, было непонятно.
  List<PdfSearchHit> _searchHits = const <PdfSearchHit>[];
  int _searchHitIndex = -1;
  bool _searchHasText = true;
  int _searchToken = 0;

  int get _searchTotal => _searchHits.length;

  String get _resumeKey =>
      'pdf_viewer_page_${widget.messageId}_${_previewHash ?? ''}';

  Future<void> _loadResumePage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final page = prefs.getInt(_resumeKey) ?? 1;
      if (mounted && page != _initialPage) {
        setState(() => _initialPage = page);
      }
    } catch (_) {
      // Нет хранилища — просто открываем с первой страницы.
    }
  }

  Future<void> _saveResumePage(int page) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_resumeKey, page);
    } catch (_) {}
  }

  void _refreshLinks(Uint8List? bytes) {
    // Текстовый разбор сразу (наши markdown-PDF), затем PDFBox
    // по пути файла заменяет список настоящим: аннотации
    // Chromium в сжатых потоках текстовый разбор не видит.
    _links = bytes == null
        ? const <PdfLinkAnnotation>[]
        : parsePdfLinkAnnotations(bytes);
    _searchPagesText = null;
    _searchToken++;
    _searchQuery = '';
    _searchHits = const <PdfSearchHit>[];
    _searchHitIndex = -1;
    _searchBusy = false;
    final path = _pdfPath;
    if (path != null && bytes != null) {
      loadPdfLinkAnnotations(
        path: path,
        bytes: bytes,
        inspectLoader: widget.pdfInspectLoader == null
            ? null
            : (p) => widget.pdfInspectLoader!(p, null),
      ).then((links) {
        if (mounted && _pdfPath == path && links.isNotEmpty) {
          setState(() => _links = links);
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _source = widget.source;
    _meta = widget.meta;
    _format = canvasInitialExportFormat(
      _source.type,
      _source.language,
      widget.initialFormat ?? _meta?.format,
      contentType: _source.contentType,
    );
    // Показанный файл — файл карточки: устаревание и подзаголовок
    // честны сразу, не дожидаясь чтения байтов с диска.
    if (_meta != null && _meta!.format == _format) {
      _previewHash = _meta!.sourceHash;
      _pdfPath = _format == 'pdf' ? _meta!.localPath : null;
    }
    _loadInitial();
    _loadResumePage();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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
          _refreshLinks(meta.format == 'pdf' ? bytes : null);
        });
        _loadResumePage();
        // L56: документ изменили в Canvas после сборки файла —
        // пересобираем сами, без ручной кнопки и баннера.
        // Прежние страницы остаются на экране, пока идёт печать;
        // баннер появится, только если пересборка упадёт.
        if (_stale) await _convert(_format);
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
    final token = ++_convertToken;
    final previousFormat = _data?.format ?? _format;
    // L47-аудит: снимок источника фиксируется до await; хэш и
    // мета считаются от него, а не от текста после печати —
    // правка во время конвертации честно помечает файл устаревшим.
    final sourceSnapshot = _source;
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
        _format = format;
      });
    }
    try {
      final data = await PdfExportService.buildSnapshot(
        source: sourceSnapshot,
        requestedFormat: format,
      );
      GeneratedFileMeta? meta;
      try {
        meta = await storeGeneratedFileData(
          messageId: widget.messageId,
          sourceText: sourceSnapshot.text,
          data: data,
        );
      } catch (_) {
        // L47-аудит: записать не удалось — превью показываем из
        // памяти, но мету в чат НЕ отправляем: раньше карточка
        // получала новый формат/размер с путём старого файла.
        meta = null;
      }
      String? pdfPath;
      if (data.format == 'pdf') {
        pdfPath = meta != null &&
                meta.localPath.isNotEmpty &&
                await File(meta.localPath).exists()
            ? meta.localPath
            : await _writeTempPdf(data);
      }
      if (!mounted || token != _convertToken) return;
      setState(() {
        _data = data;
        if (meta != null) _meta = meta;
        _pdfPath = pdfPath;
        _previewHash =
            meta?.sourceHash ?? generatedFileSourceHash(sourceSnapshot.text);
        _busy = false;
        _initialPage = 1;
        _refreshLinks(data.format == 'pdf' ? data.bytes : null);
      });
      _loadResumePage();
      if (meta != null) widget.onMetaChanged?.call(meta);
      if (data.isFallbackPdf) {
        _snack('PDF собран упрощённым способом: печатный движок '
            'недоступен, оформление может отличаться');
      }
    } catch (_) {
      if (!mounted || token != _convertToken) return;
      setState(() {
        _busy = false;
        // L43: прежний формат остаётся показанным и выбранным:
        // раньше _format залипал на PDF после ошибки и повторный
        // выбор PDF в меню был no-op — «переход в PDF не работает».
        _format = previousFormat;
        _error = _data == null
            ? 'Не удалось собрать файл в формате '
                '${generatedFileFormatLabel(format)}. Документ не изменён.'
            : null;
      });
      if (_data != null) {
        _snack('Не удалось собрать файл в формате '
            '${generatedFileFormatLabel(format)}. Документ не изменён.');
      }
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
    if (!mounted) return;
    // L56: документ могли отредактировать, а Canvas уже
    // пересобрал файл и обновил карточку. Перечитываем источник
    // И метаданные: актуальный файл показываем сразу, без
    // баннера и ручной пересборки. Если Canvas файл не
    // пересобирал (правили в другом формате) — пересобираем
    // сами. Раньше перечитывался только источник, метаданные
    // оставались прежними и просмотрщик показывал старый файл
    // с предложением пересобрать вручную.
    final resolve = widget.onResolveSource;
    if (resolve != null) {
      final fresh = await resolve();
      if (!mounted) return;
      if (fresh != null && fresh.text != _source.text) {
        setState(() => _source = fresh);
      }
    }
    final resolveMeta = widget.onResolveMeta;
    if (resolveMeta != null) {
      final meta = await resolveMeta();
      if (!mounted) return;
      if (meta != null &&
          meta.format == _format &&
          meta.sourceHash == generatedFileSourceHash(_source.text) &&
          meta.localPath != _pdfPath) {
        try {
          final bytes = await File(meta.localPath).readAsBytes();
          if (!mounted) return;
          setState(() {
            _meta = meta;
            _data = GeneratedFileData(
              fileName: meta.fileName,
              format: meta.format,
              mimeType: meta.mimeType,
              bytes: bytes,
              pageCount: meta.pageCount,
            );
            _previewHash = meta.sourceHash;
            _pdfPath = meta.format == 'pdf' ? meta.localPath : null;
            _refreshLinks(meta.format == 'pdf' ? bytes : null);
          });
          return;
        } catch (_) {
          // Файл не прочитался — пересборка ниже.
        }
      }
    }
    if (_stale && !_busy) await _convert(_format);
  }

  /// L40: поиск по тексту PDF. Текст извлекается локально по
  /// страницам тем же PDFBox, что чтение вложений. Подсветка
  /// слов на битмапе недоступна без координат — честно прыгаем
  /// на страницу и показываем число совпадений на ней.
  /// L47: закрытие поиска убирает подсветку полностью
  /// (замечание Tedd: жёлтые и оранжевые пометки оставались).
  /// Токен отменяет ещё летящий поиск, чтобы он не вернул
  /// пометки после закрытия.
  void _closeSearch() {
    _searchToken++;
    _searchController.clear();
    setState(() {
      _searchOpen = false;
      _searchBusy = false;
      _searchQuery = '';
      _searchHits = const <PdfSearchHit>[];
      _searchHitIndex = -1;
    });
  }

  Future<void> _runSearch(String query) async {
    final q = query.trim();
    final token = ++_searchToken;
    setState(() {
      _searchQuery = q;
      _searchHitIndex = -1;
    });
    if (q.isEmpty) {
      setState(() => _searchHits = const <PdfSearchHit>[]);
      return;
    }
    final path = _pdfPath;
    if (path == null) return;
    setState(() => _searchBusy = true);
    try {
      // L46: сначала PDFBox с координатами подсветки.
      List<PdfSearchHit>? hits;
      var hasText = true;
      try {
        final inspected = widget.pdfInspectLoader != null
            ? await widget.pdfInspectLoader!(path, q)
            : await GentechDownloads.pdfInspect(path: path, query: q);
        if (inspected != null && inspected.containsKey('hits')) {
          hits = pdfSearchHitsFromInspect(inspected['hits']);
          hasText = inspected['hasText'] != false;
          final links = pdfLinksFromInspect(inspected['links']);
          if (links.isNotEmpty) _links = links;
        }
      } catch (_) {
        hits = null;
      }
      if (hits == null) {
        // Канала нет: прежний текстовый поиск по страницам,
        // совпадения без координат подсветки.
        _searchPagesText ??=
            await (widget.pdfTextLoader ?? ReadPdfText.getPDFtextPaginated)(
                path);
        final lower = q.toLowerCase();
        hits = <PdfSearchHit>[];
        hasText = _searchPagesText!.any((t) => t.trim().isNotEmpty);
        for (var i = 0; i < _searchPagesText!.length; i++) {
          final count =
              lower.allMatches(_searchPagesText![i].toLowerCase()).length;
          for (var k = 0; k < count; k++) {
            hits.add(PdfSearchHit(
              page: i,
              rects: const <PdfPageRect>[],
              pageWidth: 595.28,
              pageHeight: 841.89,
            ));
          }
        }
      }
      if (!mounted || token != _searchToken) return;
      final found = hits;
      setState(() {
        _searchBusy = false;
        _searchHits = found;
        _searchHasText = hasText;
        _searchHitIndex = found.isEmpty ? -1 : 0;
      });
      if (found.isNotEmpty) {
        _pdfViewKey.currentState?.jumpToMatch(found.first);
      }
    } catch (_) {
      if (!mounted || token != _searchToken) return;
      setState(() => _searchBusy = false);
      _snack('Не удалось прочитать текст PDF для поиска.');
    }
  }

  void _searchStep(int delta) {
    if (_searchHits.isEmpty) return;
    final next =
        (_searchHitIndex + delta) % _searchHits.length;
    setState(() => _searchHitIndex =
        next < 0 ? next + _searchHits.length : next);
    _pdfViewKey.currentState
        ?.jumpToMatch(_searchHits[_searchHitIndex]);
  }

  Widget _searchBar(Palette p) {
    final label = _searchBusy
        ? 'Ищу…'
        : _searchQuery.isEmpty
            ? ''
            : _searchHits.isEmpty
                ? _searchHasText
                    ? 'Не найдено'
                    : 'В PDF нет текстового слоя'
                : 'Найдено: $_searchTotal · '
                    '${_searchHitIndex.clamp(0, _searchHits.length - 1) + 1}'
                    ' из $_searchTotal · стр. '
                    '${_searchHits[_searchHitIndex.clamp(0, _searchHits.length - 1)].page + 1}';
    return Container(
      color: p.surface,
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('file_viewer_search_field'),
              controller: _searchController,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onSubmitted: _runSearch,
              onChanged: (v) {
                if (v.trim().isEmpty && _searchHits.isNotEmpty) {
                  _searchToken++;
                  setState(() {
                    _searchQuery = '';
                    _searchHits = const <PdfSearchHit>[];
                    _searchHitIndex = -1;
                    _searchBusy = false;
                  });
                }
              },
              decoration: const InputDecoration(
                hintText: 'Найти в документе',
                isDense: true,
                border: InputBorder.none,
              ),
              style: TextStyle(fontSize: 14, color: p.text),
            ),
          ),
          if (label.isNotEmpty)
            Flexible(
              child: Text(
                label,
                key: const ValueKey('file_viewer_search_result'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
            ),
          IconButton(
            key: const ValueKey('file_viewer_search_prev'),
            tooltip: 'Предыдущее совпадение',
            icon: const Icon(Icons.keyboard_arrow_up_rounded),
            onPressed: _searchHits.isEmpty ? null : () => _searchStep(-1),
          ),
          IconButton(
            key: const ValueKey('file_viewer_search_next'),
            tooltip: 'Следующее совпадение',
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            onPressed: _searchHits.isEmpty ? null : () => _searchStep(1),
          ),
          IconButton(
            key: const ValueKey('file_viewer_search_close'),
            tooltip: 'Закрыть поиск',
            icon: const Icon(Icons.close_rounded),
            onPressed: _closeSearch,
          ),
        ],
      ),
    );
  }

  Future<void> _showActionsMenu() async {
    final action = await showExportDropdownMenu(
      context,
      anchorKey: _actionsAnchorKey,
      formats: canvasExportFormats(_source.type, _source.language,
          contentType: _source.contentType),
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
      if (pages != null)
        generatedFileCountLabel(shownFormat, pages),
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
              if (_isPdf)
                IconButton(
                  key: const ValueKey('file_viewer_search'),
                  tooltip: 'Найти в документе',
                  icon: const Icon(Icons.search_rounded),
                  onPressed: () =>
                      _searchOpen
                          ? _closeSearch()
                          : setState(() => _searchOpen = true),
                ),
              if (_isPdf)
                IconButton(
                  key: const ValueKey('file_viewer_thumbnails'),
                  tooltip: 'Миниатюры страниц',
                  icon: const Icon(Icons.grid_view_rounded),
                  onPressed: () =>
                      _pdfViewKey.currentState?.showThumbnails(),
                ),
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
                if (_searchOpen && _isPdf) _searchBar(p),
                if (widget.unavailableFormat != null)
                  _banner(
                    p,
                    'Формат ${generatedFileFormatLabel(widget.unavailableFormat!)} '
                    'пока не собирается. Показан доступный формат, '
                    'другой выбирается в меню сверху справа.',
                  ),
                if (_stale && !_busy)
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
        return PdfPagesView(
          key: _pdfViewKey,
          path: _pdfPath!,
          renderer: _renderer,
          palette: p,
          onSave: _save,
          onShare: _share,
          initialPage: _initialPage,
          onPageChanged: _saveResumePage,
          links: _links,
          highlights: _searchOpen ? _searchHits : const <PdfSearchHit>[],
          currentHighlight: _searchHitIndex,
          // L62: PDF презентации листается слева направо.
          horizontal: _source.contentType == 'presentation',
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
        return PdfPagesView(
          key: _pdfViewKey,
          path: path,
          renderer: _renderer,
          palette: p,
          onSave: _save,
          onShare: _share,
          initialPage: _initialPage,
          onPageChanged: _saveResumePage,
          links: _links,
          highlights: _searchOpen ? _searchHits : const <PdfSearchHit>[],
          currentHighlight: _searchHitIndex,
          // L62: PDF презентации листается слева направо.
          horizontal: _source.contentType == 'presentation',
        );
      case 'pptx':
        // L61: рендера PPTX нет — слайды текстом из самого файла
        // (парсер приложения), заметки подписью под слайдом.
        // Настоящий вид — PDF сменой формата сверху справа.
        return PresentationSlidesView(
          key: const ValueKey('file_viewer_pptx'),
          slides: _pptxSlides(data),
          palette: p,
        );
      case 'html':
        return CanvasHtmlPreview(
          key: ValueKey('file_viewer_html_${_previewHash ?? data.bytes.length}'),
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

  /// Слайды именно показанного PPTX-файла: разбор байтов парсером
  /// приложения; не разобрался — слайды текущего источника.
  List<PresentationSlide> _pptxSlides(GeneratedFileData data) {
    try {
      final result = extractZipDocument(DocumentKind.pptx, data.bytes);
      final doc = result.document;
      if (result.ok && doc != null && doc.sections.isNotEmpty) {
        return <PresentationSlide>[
          for (var i = 0; i < doc.sections.length; i++)
            _slideFromExtracted(doc.sections[i].text, i == 0),
        ];
      }
    } catch (_) {}
    return parsePresentationSlides(_source.text,
        fallbackTitle: _source.title);
  }

  PresentationSlide _slideFromExtracted(String text, bool isTitle) {
    final lines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) {
      return PresentationSlide(title: _source.title, isTitle: isTitle);
    }
    var notes = '';
    final bullets = <String>[];
    for (final line in lines.skip(1)) {
      if (line.startsWith('Заметки докладчика:')) {
        notes = line.substring('Заметки докладчика:'.length).trim();
      } else if (!RegExp(r'^\d+ / \d+$').hasMatch(line)) {
        bullets.add(line);
      }
    }
    return PresentationSlide(
      title: lines.first,
      bullets: bullets,
      notes: notes,
      isTitle: isTitle,
    );
  }

  /// Текст именно показанного файла (при устаревании — прежней
  /// версии), а не текущего документа.
  GeneratedFileData? _previewTextData;
  String? _previewTextCache;

  String _previewText(GeneratedFileData data) {
    if (identical(_previewTextData, data) && _previewTextCache != null) {
      return _previewTextCache!;
    }
    String text;
    try {
      // BOM CSV для Excel на экране не показываем.
      text = utf8.decode(data.bytes).replaceFirst('\uFEFF', '');
    } catch (_) {
      // L47-аудит: битые байты не подменяем текущим текстом
      // документа — это был бы чужой текст под видом файла.
      text = 'Не удалось прочитать текст этого файла.';
    }
    _previewTextData = data;
    _previewTextCache = text;
    return text;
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
class PdfPagesView extends StatefulWidget {
  final String path;
  final PdfPageRenderer renderer;
  final Palette palette;
  final VoidCallback onSave;
  final VoidCallback onShare;

  /// L40: страница, с которой открыть (запоминание), и колбэк
  /// смены страницы для сохранения позиции.
  final int initialPage;
  final ValueChanged<int>? onPageChanged;

  /// Ссылки-аннотации PDF: тап по области ссылки на странице
  /// открывает URI или прыгает на страницу оглавления.
  final List<PdfLinkAnnotation> links;

  /// L46: совпадения поиска с координатами подсветки и индекс
  /// текущего; подсветка рисуется поверх страницы и
  /// пересчитывается под текущий масштаб.
  final List<PdfSearchHit> highlights;
  final int currentHighlight;

  /// L48: правка прямо на странице (Canvas, формат PDF):
  /// короткое неподвижное нажатие отдаёт страницу и нормированную
  /// точку 0..1 слева сверху, ссылки при этом не открываются.
  /// null — обычный просмотр со ссылками.
  final void Function(int page, Offset normalized)? onTextTap;

  /// L57: строки текстового слоя PDF для выделения долгим
  /// нажатием поверх страниц-картинок. Пустой список и нет
  /// [onLoadTextLines] — выделение выключено (просмотрщик файла:
  /// строки туда не передаются, поведение прежнее).
  final List<PdfTextLine> textLines;

  /// L57: догрузка строк по первому долгому нажатию, если
  /// фоновый разбор PDFBox ещё не закончился.
  final Future<List<PdfTextLine>> Function()? onLoadTextLines;

  /// L62: горизонтальный пейджер страниц для презентации:
  /// свайп влево — следующая страница-слайд, вправо —
  /// предыдущая, одна страница на экран, номер виден всегда.
  /// Обычный документ (false) — прежняя вертикальная лента с
  /// зумом, поиском и ссылками без изменений. В горизонтальном
  /// режиме поиск прыгает на страницу, ссылки нажимаются как
  /// раньше, щипок/зум не ведётся (свайп листает слайды).
  final bool horizontal;

  const PdfPagesView({
    super.key,
    required this.path,
    required this.renderer,
    required this.palette,
    required this.onSave,
    required this.onShare,
    this.initialPage = 1,
    this.onPageChanged,
    this.links = const <PdfLinkAnnotation>[],
    this.highlights = const <PdfSearchHit>[],
    this.currentHighlight = -1,
    this.onTextTap,
    this.textLines = const <PdfTextLine>[],
    this.onLoadTextLines,
    this.horizontal = false,
  });

  @override
  State<PdfPagesView> createState() => _PdfPagesViewState();
}

class _PdfPagesViewState extends State<PdfPagesView>
    with SingleTickerProviderStateMixin {
  static const double _margin = 12;
  static const double _gap = 12;
  static const double _minScale = 1;
  static const double _maxScale = 4;
  static const double _doubleTapScale = 2.5;

  final ScrollController _vScroll = ScrollController();
  final ScrollController _hScroll = ScrollController();
  late final PageController _pageController = PageController(
    initialPage: (widget.initialPage < 1 ? 1 : widget.initialPage) - 1,
  );
  // Кэш рендера по странице и ширине: при зуме страница
  // перерендеривается шире, прежние байты показываются, пока
  // новые не готовы, — без спиннера и мигания.
  final Map<String, Future<Uint8List>> _cache =
      <String, Future<Uint8List>>{};
  final Map<int, Uint8List> _lastBytes = <int, Uint8List>{};
  final Map<int, double> _heights = <int, double>{};
  late Future<int> _pageCount;
  int? _lastPageCount;
  int _currentPage = 1;
  double _pageWidth = 360;
  Size _viewport = Size.zero;
  bool _indicatorVisible = true;
  Timer? _indicatorTimer;

  /// L63: номер страницы и видимость индикатора — нотифаерами, а
  /// не setState всего PdfPagesView. Раньше смена страницы при
  /// листании перестраивала все видимые страницы-картинки
  /// (Image.memory заново), а таймер индикатора пересоздавался на
  /// каждый тик скролла — дёргания и артефакты при листании
  /// (живой тест #1084). Теперь перестраивается только плашка.
  final ValueNotifier<int> _pageNotifier = ValueNotifier<int>(1);
  final ValueNotifier<bool> _indicatorNotifier =
      ValueNotifier<bool>(true);
  DateTime? _indicatorPokeAt;

  void _setCurrentPage(int page) {
    _currentPage = page;
    if (_pageNotifier.value != page) _pageNotifier.value = page;
  }

  // Один общий масштаб документа. Страницы в списке имеют
  // ширину _pageWidth * _scale; горизонталь при зуме — отдельный
  // скролл вокруг списка, вертикаль — сам список. Поэтому все
  // страницы всегда одного масштаба и выровнены, а листание
  // вниз сохраняет зум и горизонтальную позицию.
  double _scale = 1;
  double _renderScale = 1;
  Timer? _renderTimer;

  // Щипок считаем сами по двум указателям Listener;
  // GestureDetector с onScale воровал бы одно-пальцевую
  // прокрутку у списка. Двойной тап — отдельным
  // распознавателем GestureDetector поверх скроллов.
  final Map<int, Offset> _pointers = <int, Offset>{};
  Timer? _linkTapTimer;
  Offset? _linkDownPos;
  Duration? _linkDownTime;
  bool _pinching = false;
  double _pinchStartDistance = 1;
  double _pinchStartScale = 1;
  Offset _pinchStartFocal = Offset.zero;
  double _pinchStartH = 0;
  double _pinchStartV = 0;
  Offset _doubleTapFocal = Offset.zero;

  // L57: выделение текста долгим нажатием. Детект — таймером в
  // том же Listener страницы, что тап по ссылке/блоку, а не
  // GestureDetector: арена жестов (двойной тап зума, щипок,
  // скролл) не меняется. Пока палец тянет выделение, скроллы
  // заморожены как при щипке, иначе список уезжает под пальцем.
  Timer? _longPressTimer;
  int? _pressPointer;
  int _pressPage = 0;
  Offset? _pressLocal;
  double _pressWidth = 0;
  double _pressAspect = 1.414;
  bool _selecting = false;
  int? _selectingPointer;
  PdfTextSelection? _selection;
  int? _selAnchorPage;
  double _selAnchorNx = 0;
  double _selAnchorNy = 0;
  List<PdfTextLine> _loadedLines = const <PdfTextLine>[];
  String? _loadedLinesPath;

  List<PdfTextLine> get _effectiveLines => widget.textLines.isNotEmpty
      ? widget.textLines
      : (_loadedLinesPath == widget.path
          ? _loadedLines
          : const <PdfTextLine>[]);

  bool get _selectionEnabled =>
      _effectiveLines.isNotEmpty || widget.onLoadTextLines != null;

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

  bool _initialJumpDone = false;

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPage < 1 ? 1 : widget.initialPage;
    _pageNotifier.value = _currentPage;
    _pageCount = widget.renderer.pageCount(widget.path);
    _vScroll.addListener(_onScroll);
    _anim.addListener(_applyAnimation);
    _scheduleIndicatorHide();
    // Запоминание страницы: после первой вёрстки прыгаем на
    // сохранённую страницу без анимации.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialJumpDone) return;
      _initialJumpDone = true;
      if (_currentPage > 1) jumpToPage(_currentPage, animate: false);
    });
  }

  @override
  void didUpdateWidget(PdfPagesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialPage != widget.initialPage &&
        oldWidget.path == widget.path) {
      // Сохранённая страница подгрузилась после первой вёрстки.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.initialPage > 1) {
          jumpToPage(widget.initialPage, animate: false);
        }
      });
    }
    if (oldWidget.path != widget.path) {
      // L56: тот же документ пересобран после правки — масштаб,
      // позиция, высоты и уже отрисованные страницы сохраняются,
      // новые рендеры догоняют поверх прежних картинок. Раньше
      // всё сбрасывалось: зум пропадал, список прыгал в начало,
      // страницы перерисовывались со спиннерами.
      _pageCount = widget.renderer.pageCount(widget.path);
      _cache.clear();
      // L57: новый файл — прежнее выделение и строки не про него.
      _longPressTimer?.cancel();
      _selecting = false;
      _selectingPointer = null;
      _selection = null;
      _selAnchorPage = null;
      _loadedLines = const <PdfTextLine>[];
      _loadedLinesPath = null;
    }
  }

  double _pageOffset(int page) {
    var acc = _margin;
    for (var i = 1; i < page; i++) {
      acc += (_heights[i - 1] ?? _pageWidth * 1.414) * _scale + _gap;
    }
    return acc;
  }

  /// Прыжок на страницу (миниатюры, поиск, оглавление-ссылки).
  void jumpToPage(int page, {bool animate = true}) {
    if (widget.horizontal) {
      _setCurrentPage(page);
      widget.onPageChanged?.call(page);
      _showIndicator();
      if (_pageController.hasClients) {
        if (animate) {
          _pageController.animateToPage(
            page - 1,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
          );
        } else {
          _pageController.jumpToPage(page - 1);
        }
      }
      return;
    }
    if (!_vScroll.hasClients) return;
    final target = _pageOffset(page).clamp(
        0.0, _vScroll.position.maxScrollExtent);
    _setCurrentPage(page);
    widget.onPageChanged?.call(page);
    _showIndicator();
    if (animate) {
      _vScroll.animateTo(target,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic);
    } else {
      _vScroll.jumpTo(target);
    }
  }

  /// L46: прыжок к совпадению поиска: страница и место слова
  /// на ней, а не только начало страницы.
  void jumpToMatch(PdfSearchHit hit) {
    final page = hit.page + 1;
    if (widget.horizontal) {
      jumpToPage(page);
      return;
    }
    if (!_vScroll.hasClients) return;
    var target = _pageOffset(page);
    if (hit.rects.isNotEmpty && hit.pageHeight > 0) {
      final pageDisplayHeight =
          (_heights[hit.page] ?? _pageWidth * 1.414) * _scale;
      target += hit.rects.first.top / hit.pageHeight * pageDisplayHeight;
      target -= _viewport.height / 3;
    }
    target = target.clamp(0.0, _vScroll.position.maxScrollExtent);
    _setCurrentPage(page);
    widget.onPageChanged?.call(page);
    _showIndicator();
    _vScroll.animateTo(target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic);
  }

  /// L40: лента миниатюр страниц снизу, тап — переход.
  Future<void> showThumbnails() async {
    int count;
    try {
      count = await _pageCount;
    } catch (_) {
      return;
    }
    if (!mounted || count <= 0) return;
    final p = widget.palette;
    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final bottomInset = MediaQuery.viewPaddingOf(ctx).bottom;
        return Padding(
          padding: EdgeInsets.fromLTRB(12, 14, 12, 12 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Страницы · $count',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: p.text)),
              const SizedBox(height: 10),
              SizedBox(
                height: 150,
                child: ListView.builder(
                  key: const ValueKey('file_viewer_thumbs'),
                  scrollDirection: Axis.horizontal,
                  itemCount: count,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: InkWell(
                      key: ValueKey('file_viewer_thumb_$i'),
                      onTap: () => Navigator.of(ctx).pop(i + 1),
                      child: Column(
                        children: [
                          Container(
                            width: 84,
                            height: 118,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: i + 1 == _currentPage
                                    ? p.accent
                                    : p.border,
                                width: i + 1 == _currentPage ? 2 : 1,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: FutureBuilder<Uint8List>(
                              future: _pageBytes(i, 220),
                              builder: (_, snap) => snap.hasError
                                  ? const Center(
                                      child: Icon(
                                          Icons.broken_image_rounded,
                                          size: 20))
                                  : snap.data == null
                                      ? const Center(
                                          child:
                                              CircularProgressIndicator(
                                                  strokeWidth: 2))
                                  : Image.memory(snap.data!,
                                      fit: BoxFit.cover,
                                      gaplessPlayback: true),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text('${i + 1}',
                              style: TextStyle(
                                  fontSize: 11.5, color: p.muted)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
    if (chosen != null && mounted) jumpToPage(chosen);
  }

  // --- L57: выделение текста долгим нажатием ---

  /// Локальная точка страницы -> (страница, nx, ny). Протягивание
  /// за край страницы переходит на соседнюю (зазор между
  /// страницами не учитываем: для выбора строки точности хватает).
  (int, double, double) _normalizedFor(
      int page, Offset local, double width, double aspect) {
    var p = page;
    var ny = width * aspect <= 0 ? 0.0 : local.dy / (width * aspect);
    final nx = width <= 0 ? 0.0 : local.dx / width;
    while (ny > 1) {
      p++;
      ny -= 1;
    }
    while (ny < 0) {
      p--;
      ny += 1;
    }
    if (p < 0) {
      p = 0;
      ny = 0;
    }
    return (p, nx.clamp(0.0, 1.0), ny.clamp(0.0, 1.0));
  }

  void _clearSelection() {
    if (_selection == null && _selAnchorPage == null) return;
    setState(() {
      _selection = null;
      _selAnchorPage = null;
    });
  }

  /// Долгое нажатие сработало: заморозить скролл, выбрать строку
  /// под пальцем. Если выделение уже есть, повторное долгое
  /// нажатие расширяет его от прежнего якоря до новой точки;
  /// сброс — нажатием в пустое место или крестиком на плашке.
  Future<void> _beginSelection() async {
    final local = _pressLocal;
    if (local == null || !_selectionEnabled) return;
    _selecting = true;
    _selectingPointer = _pressPointer;
    _linkTapTimer?.cancel();
    if (mounted) setState(() {});
    HapticFeedback.selectionClick();
    final (page, nx, ny) =
        _normalizedFor(_pressPage, local, _pressWidth, _pressAspect);
    var lines = _effectiveLines;
    if (lines.isEmpty && widget.onLoadTextLines != null) {
      try {
        lines = await widget.onLoadTextLines!();
      } catch (_) {
        lines = const <PdfTextLine>[];
      }
      if (!mounted) return;
      _loadedLines = lines;
      _loadedLinesPath = widget.path;
    }
    if (lines.isEmpty) {
      // Скан без текстового слоя: честно сказать, а не молчать.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('В этом PDF нет текстового слоя: '
                'выделить текст нельзя.'),
            duration: Duration(seconds: 3),
          ),
        );
      }
      return;
    }
    final extending = _selection != null && _selAnchorPage != null;
    final selection = pdfSelectionBetween(
      lines,
      anchorPage: extending ? _selAnchorPage! : page,
      anchorNx: extending ? _selAnchorNx : nx,
      anchorNy: extending ? _selAnchorNy : ny,
      extentPage: page,
      extentNy: ny,
    );
    if (!mounted) return;
    if (selection == null) {
      // Долгое нажатие в пустом поле страницы: сброс, строку не
      // выдумываем.
      _clearSelection();
      return;
    }
    setState(() {
      _selection = selection;
      if (!extending) {
        _selAnchorPage = page;
        _selAnchorNx = nx;
        _selAnchorNy = ny;
      }
    });
  }

  void _extendSelection(int page, Offset local, double width,
      double aspect) {
    final anchorPage = _selAnchorPage;
    if (anchorPage == null || _effectiveLines.isEmpty) return;
    final norm = _normalizedFor(page, local, width, aspect);
    final p = norm.$1;
    final ny = norm.$3;
    final selection = pdfSelectionBetween(
      _effectiveLines,
      anchorPage: anchorPage,
      anchorNx: _selAnchorNx,
      anchorNy: _selAnchorNy,
      extentPage: p,
      extentNy: ny,
    );
    if (selection != null && mounted) {
      setState(() => _selection = selection);
    }
  }

  Future<void> _copySelection() async {
    final text = _selection?.text ?? '';
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Скопировано'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  /// Тап по странице: если под пальцем ссылка-аннотация —
  /// открыть URI снаружи или прыгнуть на страницу оглавления.
  Future<void> _onPageTap(int page, Offset local, double width) async {
    final pageLinks =
        widget.links.where((l) => l.page == page).toList();
    if (pageLinks.isEmpty || width <= 0) return;
    final aspect = _heights[page] != null && _pageWidth > 0
        ? _heights[page]! / _pageWidth
        : 1.414;
    final height = width * aspect;
    for (final link in pageLinks) {
      final x = local.dx / width * link.pageWidth;
      final y = link.pageHeight * (1 - local.dy / height);
      if (!link.containsPdfPoint(x, y)) continue;
      if (link.destPage != null) {
        jumpToPage(link.destPage! + 1);
        return;
      }
      final uri = Uri.tryParse(link.uri ?? '');
      if (uri != null &&
          (uri.scheme == 'http' ||
              uri.scheme == 'https' ||
              uri.scheme == 'mailto')) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      return;
    }
  }

  @override
  void dispose() {
    _indicatorTimer?.cancel();
    _renderTimer?.cancel();
    _linkTapTimer?.cancel();
    _longPressTimer?.cancel();
    _anim.dispose();
    _pageNotifier.dispose();
    _indicatorNotifier.dispose();
    _vScroll.removeListener(_onScroll);
    _vScroll.dispose();
    _hScroll.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _scheduleIndicatorHide() {
    _indicatorTimer?.cancel();
    _indicatorTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted && _indicatorVisible) {
        _indicatorVisible = false;
        _indicatorNotifier.value = false;
      }
    });
  }

  void _showIndicator() {
    if (!_indicatorVisible) {
      _indicatorVisible = true;
      _indicatorNotifier.value = true;
    }
    // L63: _onScroll зовёт сюда на каждый тик листания; таймер
    // пересоздаём не чаще раза в 300 мс, а не на каждый тик.
    final now = DateTime.now();
    if (_indicatorPokeAt != null &&
        now.difference(_indicatorPokeAt!) <
            const Duration(milliseconds: 300)) {
      return;
    }
    _indicatorPokeAt = now;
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
      _setCurrentPage(page);
      widget.onPageChanged?.call(page);
    }
  }

  Future<Uint8List> _pageBytes(int page, int width) {
    final key = '$page@$width';
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
      return hit;
    }
    // L47-аудит: LRU-потолок кэша рендера и ошибки не кэшируются
    // навсегда — упавшая страница перерендерится при показе.
    late final Future<Uint8List> future;
    future = widget.renderer
        .renderPage(widget.path, page, width)
        .then((bytes) => bytes, onError: (Object e) {
      if (identical(_cache[key], future)) _cache.remove(key);
      throw e;
    });
    _cache[key] = future;
    while (_cache.length > 24) {
      _cache.remove(_cache.keys.first);
    }
    return future;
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
    if (widget.horizontal) return;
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
      // На время щипка скроллы заморожены: масштаб ведём сами,
      // иначе список уезжает под пальцами в другую сторону.
      setState(() {});
      return;
    }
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
    _pointers.remove(event.pointer);
    if (_pointers.length < 2 && _pinching) {
      _pinching = false;
      _scheduleRenderScale();
      if (mounted) setState(() {});
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2 && _pinching) {
      _pinching = false;
      _scheduleRenderScale();
      if (mounted) setState(() {});
    }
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
            // L63: резерв высоты — по уже известному aspect этой
            // страницы, а для альбомной презентации 0.707, а не
            // портретный A4 1.414: иначе страница до рендера вдвое
            // выше настоящей и список прыгает при её появлении.
            final knownHeight = _heights[page];
            final placeholderAspect = knownHeight != null &&
                    _pageWidth > 0
                ? knownHeight / _pageWidth
                : (widget.horizontal ? 0.707 : 1.414);
            return _pageShell(
              p,
              Container(
                width: width,
                height: width * placeholderAspect,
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
            // Listener, а не GestureDetector: тап по ссылке не
            // должен входить в арену жестов и ломать двойной тап
            // зума и щипок. Короткое неподвижное касание с
            // задержкой: второй тап (зум) отменяет ссылку.
            Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                _linkTapTimer?.cancel();
                _linkDownPos = event.localPosition;
                _linkDownTime = event.timeStamp;
                // L57: долгое нажатие таймером. Второй палец
                // (щипок) выделение отменяет: _pointers внешнего
                // Listener ещё не содержит текущий указатель
                // (события идут от внутреннего к внешнему), но
                // содержит первый палец щипка.
                _longPressTimer?.cancel();
                if (_pointers.isNotEmpty || _selecting) {
                  _selecting = false;
                  _selectingPointer = null;
                  return;
                }
                _pressPointer = event.pointer;
                _pressPage = page;
                _pressLocal = event.localPosition;
                _pressWidth = width;
                _pressAspect = aspect;
                if (_selectionEnabled) {
                  _longPressTimer = Timer(
                    const Duration(milliseconds: 500),
                    _beginSelection,
                  );
                }
              },
              onPointerMove: (event) {
                // L57: протягивание после долгого нажатия
                // расширяет выделение; движение до него —
                // скролл, долгое нажатие отменяется.
                if (_selecting && event.pointer == _selectingPointer) {
                  _extendSelection(
                      page, event.localPosition, width, aspect);
                  return;
                }
                if (event.pointer == _pressPointer &&
                    _pressLocal != null &&
                    (event.localPosition - _pressLocal!).distance >
                        18) {
                  _longPressTimer?.cancel();
                }
              },
              onPointerCancel: (event) {
                _longPressTimer?.cancel();
                if (_selecting && event.pointer == _selectingPointer) {
                  _selecting = false;
                  _selectingPointer = null;
                  if (mounted) setState(() {});
                }
              },
              onPointerUp: (event) {
                _longPressTimer?.cancel();
                if (_selecting && event.pointer == _selectingPointer) {
                  // Конец протягивания: выделение остаётся,
                  // плашка копирования на экране, тап блока/
                  // ссылки не срабатывает.
                  _selecting = false;
                  _selectingPointer = null;
                  _linkDownPos = null;
                  if (mounted) setState(() {});
                  return;
                }
                final down = _linkDownPos;
                final since = _linkDownTime;
                _linkDownPos = null;
                if (down == null || since == null) return;
                if ((event.localPosition - down).distance > 14) return;
                if (event.timeStamp - since >
                    const Duration(milliseconds: 400)) {
                  return;
                }
                final pos = event.localPosition;
                _linkTapTimer?.cancel();
                _linkTapTimer =
                    Timer(const Duration(milliseconds: 280), () {
                  if (!mounted) return;
                  // L57: нажатие при активном выделении сбрасывает
                  // его и не правит блок/не открывает ссылку этим
                  // же нажатием. Двойной тап зума таймер отменяет
                  // вторым касанием — выделение при зуме живёт.
                  if (_selection != null) {
                    _clearSelection();
                    return;
                  }
                  final onTextTap = widget.onTextTap;
                  if (onTextTap != null) {
                    // L48: режим правки — нажатие правит текст,
                    // ссылки случайно не открываются.
                    final height = width * aspect;
                    onTextTap(
                      page,
                      Offset(
                        (pos.dx / width).clamp(0.0, 1.0),
                        height <= 0
                            ? 0
                            : (pos.dy / height).clamp(0.0, 1.0),
                      ),
                    );
                  } else {
                    _onPageTap(page, pos, width);
                  }
                });
              },
              child: Stack(
                children: [
                  Image.memory(
              bytes,
              key: ValueKey('file_viewer_pdf_page_$page'),
              width: width,
              height: width * aspect,
              fit: BoxFit.fill,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => Container(
                width: width,
                height: width * aspect,
                alignment: Alignment.center,
                color: p.card,
                child: Text(
                  'Страница ${page + 1} не отрисовалась.',
                  style: TextStyle(color: p.muted),
                ),
              ),
                  ),
                  // L46: подсветка совпадений поиска поверх
                  // страницы; текущее — сильнее остальных.
                  for (var hi = 0; hi < widget.highlights.length; hi++)
                    if (widget.highlights[hi].page == page)
                      for (final rect in widget.highlights[hi].rects)
                        Positioned(
                          key: ValueKey(
                              'file_viewer_search_highlight_${page}_$hi'),
                          left: rect.left /
                              widget.highlights[hi].pageWidth *
                              width,
                          top: rect.top /
                              widget.highlights[hi].pageHeight *
                              width *
                              aspect,
                          width: (rect.right - rect.left) /
                              widget.highlights[hi].pageWidth *
                              width,
                          height: (rect.bottom - rect.top) /
                              widget.highlights[hi].pageHeight *
                              width *
                              aspect,
                          child: ColoredBox(
                            color: hi == widget.currentHighlight
                                ? const Color(0x99FF9800)
                                : const Color(0x55FFEB3B),
                          ),
                        ),
                  // L57: подсветка выделенных строк поверх поиска,
                  // акцентным цветом, пересчёт под масштаб как у
                  // подсветки поиска.
                  if (_selection != null)
                    for (var si = 0;
                        si < _selection!.lines.length;
                        si++)
                      if (_selection!.lines[si].page == page)
                        Positioned(
                          key: ValueKey(
                              'pdf_selection_highlight_${page}_$si'),
                          left: _selection!.lines[si].rect.left /
                                  _selection!.lines[si].pageWidth *
                                  width -
                              2,
                          top: _selection!.lines[si].rect.top /
                                  _selection!.lines[si].pageHeight *
                                  width *
                                  aspect -
                              1,
                          width: (_selection!.lines[si].rect.right -
                                      _selection!.lines[si].rect.left) /
                                  _selection!.lines[si].pageWidth *
                                  width +
                              4,
                          height: (_selection!.lines[si].rect.bottom -
                                      _selection!.lines[si].rect.top) /
                                  _selection!.lines[si].pageHeight *
                                  width *
                                  aspect +
                              2,
                          child: ColoredBox(
                            color: p.accent.withValues(alpha: 0.35),
                          ),
                        ),
                ],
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
        if (snapshot.connectionState == ConnectionState.done &&
            (snapshot.data ?? 0) > 0) {
          _lastPageCount = snapshot.data;
        }
        if (snapshot.connectionState != ConnectionState.done &&
            _lastPageCount == null) {
          return const Center(
              child: CircularProgressIndicator(strokeWidth: 2));
        }
        if (snapshot.connectionState == ConnectionState.done &&
            (snapshot.hasError || (snapshot.data ?? 0) <= 0)) {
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
        final count = snapshot.data ?? _lastPageCount ?? 0;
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
            // L57: протягивание выделения замораживает скроллы,
            // как щипок.
            final frozen = _pinching || _selecting;
            return Stack(
              children: [
                GestureDetector(
                  key: const ValueKey('file_viewer_pdf_zoom'),
                  behavior: HitTestBehavior.translucent,
                  onDoubleTapDown: (details) =>
                      _doubleTapFocal = details.localPosition,
                  onDoubleTap: widget.horizontal
                      ? null
                      : () => _doubleTapZoom(_doubleTapFocal),
                  child: Listener(
                    onPointerDown: _onPointerDown,
                    onPointerMove: _onPointerMove,
                    onPointerUp: _onPointerUp,
                    onPointerCancel: _onPointerCancel,
                    child: widget.horizontal
                        ? PageView.builder(
                            key: const ValueKey(
                                'file_viewer_pdf_pages_horizontal'),
                            controller: _pageController,
                            scrollDirection: Axis.horizontal,
                            physics: frozen
                                ? const NeverScrollableScrollPhysics()
                                : const PageScrollPhysics(),
                            itemCount: count,
                            onPageChanged: (i) {
                              _setCurrentPage(i + 1);
                              widget.onPageChanged?.call(i + 1);
                              _showIndicator();
                            },
                            itemBuilder: (context, page) => Padding(
                              padding: const EdgeInsets.fromLTRB(
                                  _margin, _margin, _margin, 28),
                              child: Center(
                                child: SingleChildScrollView(
                                  child: RepaintBoundary(
                                    child: _page(p, page, renderWidth),
                                  ),
                                ),
                              ),
                            ),
                          )
                        : SingleChildScrollView(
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
                        // L63: страница — отдельный слой: перерисовка
                        // соседней/индикатора не трогает её картинку.
                        itemBuilder: (context, page) => RepaintBoundary(
                          child: _page(p, page, renderWidth),
                        ),
                        ),
                      ),
                    ),
                  ),
                ),
                // L57: плашка выделения слева внизу (индикатор
                // страницы справа не перекрывается): копирование
                // в буфер и сброс.
                if (_selection != null && !_selection!.isEmpty)
                  Positioned(
                    left: 16,
                    bottom: 16,
                    child: Container(
                      key: const ValueKey('pdf_selection_bar'),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: p.border),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      padding: const EdgeInsets.fromLTRB(6, 4, 2, 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FilledButton.icon(
                            key: const ValueKey('pdf_selection_copy'),
                            onPressed: _copySelection,
                            icon: const Icon(Icons.content_copy_rounded,
                                size: 16),
                            label: const Text('Копировать'),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('pdf_selection_clear'),
                            tooltip: 'Сбросить выделение',
                            onPressed: _clearSelection,
                            icon: const Icon(Icons.close_rounded,
                                size: 18),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _indicatorNotifier,
                    builder: (context, visible, _) => IgnorePointer(
                      ignoring: !widget.horizontal && !visible,
                      child: GestureDetector(
                        onTap: showThumbnails,
                        child: AnimatedOpacity(
                          key: const ValueKey(
                              'file_viewer_page_indicator'),
                          opacity: widget.horizontal || visible ? 1 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color:
                                  Colors.black.withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: ValueListenableBuilder<int>(
                              valueListenable: _pageNotifier,
                              builder: (context, page, _) => Text(
                                '${page.clamp(1, count)} / $count',
                                style: const TextStyle(
                                    fontSize: 11.5, color: Colors.white),
                              ),
                            ),
                          ),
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
